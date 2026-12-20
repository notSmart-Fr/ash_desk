defmodule AshDesk.BookingDomain.NegotiationOffer do
  @moduledoc """
  Deterministic negotiation arbiter.

  Call `submit_offer/6`:

      AshDesk.BookingDomain.NegotiationOffer.submit_offer(
        facility_id,
        start_time,
        hours,
        max_budget,
        caller_fingerprint,
        include_flexible_cancellation \\\\ false
      )

  Pricing rules (no LLM involved, fully deterministic):

    * `:non_refundable` quote = `facility.listed_hourly_rate`
    * `:flexible_24h` quote = `facility.listed_hourly_rate * (1 + facility.cancellation_premium)`
      (only offered when the facility offers `:flexible_24h`; otherwise the
      standard non-refundable quote is used)
    * The hidden minimum (`min_acceptable_rate`, with the same premium
      multiplier) is compared against `max_budget / hours`; the floor is never
      returned, quoted, or mentioned in any error message.

  Input rules:

    * `start_time` must be in the future and within the next 365 days.
    * `caller_fingerprint` is trimmed, lowercased (canonical caller id, so
      `"Agent-A"` and `"agent-a"` share identity and budget), and limited to
      255 characters; blank or whitespace-only values are rejected.

  Outcomes:

    * `{:ok, %{status: :agreed, agreed_rate: hourly_rate, total_price: total, cancellation_policy: policy, expires_at: dt, status_url: url, ...}}`
      A `:pending` booking is created for the slot.
    * `{:ok, %{status: :rejected, reason: "budget_not_accepted", message: "..."}}`
      The attempt is recorded; the response is generic and reveals nothing about the floor.
    * `{:ok, %{status: :rejected, reason: "offer_limit_reached", message: "..."}}`
      The caller already spent the probe budget for this facility inside the
      rolling window; no attempt row or booking is created and the response is
      generic.
    * `{:error, %Ash.Error.Invalid{}}` when the caller already submitted an offer
      for the same slot parameters (anti-probing, enforced by a unique identity),
      when the facility does not exist, when the arguments are invalid, or when
      the slot is already booked. Slot conflicts return a clean generic message
      that never exposes database constraint details.

  Anti-probing budget: per `(caller_fingerprint, facility_id)` at most three
  probe-consuming outcomes are counted within a rolling 24-hour window. An
  outcome consumes budget when it is `:rejected`, `:conflict`, or `:agreed` at
  an hourly rate below the applicable public quote (`listed_hourly_rate`
  including the flexible-cancellation premium when that policy is requested and
  offered). Agreed offers at or above the public quote reveal nothing and do not
  consume budget. Once the budget is spent, further `submit_offer/6` calls for
  that caller and facility are refused regardless of `start_time`, `hours` or
  `include_flexible_cancellation`; the refusal does not depend on the budget or
  the floor. Different fingerprints or facilities are unaffected; identical slot
  parameters still return the duplicate-attempt error (checked before the
  budget); invalid input consumes no budget.

  Concurrent claims are enforced atomically: each attempt is inserted with a
  single conditional `INSERT ... SELECT ... WHERE (count of probe-consuming
  rows for this caller and facility in the window) < 3`, inside a transaction
  holding a transaction-scoped advisory lock keyed on
  `caller_fingerprint:facility_id`. Attempts are provisionally counted as
  probes; an agreed-at-or-above-quote outcome releases its probe flag after
  settlement. This keeps concurrent submissions from exceeding the budget.

  Residual risk: a caller can rotate arbitrary fingerprints because there is no
  edge IP/session rate limiting in this scope (deferred).

  Agreed rate rule: the agreed hourly rate is the public quote when
  `max_budget` covers it; otherwise it is `max_budget / hours` rounded down to
  cents, i.e. derived only from the caller's own budget. `agreed_rate` is the
  hourly rate; `total_price = agreed_rate * hours`.
  """

  use Ash.Resource,
    domain: AshDesk.BookingDomain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshJsonApi.Resource],
    authorizers: [Ash.Policy.Authorizer]

  alias AshDesk.BookingDomain.Booking
  alias AshDesk.BookingDomain.Facility
  alias AshDesk.Repo

  require Ash.Query

  @offer_ttl_seconds 600
  @probe_budget 3
  @probe_window_seconds 86_400

  @rejection_message "The proposed budget was not accepted for this request."
  @probe_limit_reason "offer_limit_reached"
  @probe_limit_message "Too many offer attempts for this facility. Try again later."
  @duplicate_message "An offer for these slot parameters has already been submitted by this caller."
  @conflict_message "That time slot is already booked for this facility."

  @claim_sql """
  INSERT INTO negotiation_offers
    (facility_id, start_time, hours, max_budget, caller_fingerprint,
     include_flexible_cancellation, outcome, counts_as_probe)
  SELECT $1::uuid, $2::timestamp, $3::bigint, $4::text::numeric, $5::text, $6::boolean,
         'rejected', true
  WHERE (
    SELECT count(*)
    FROM negotiation_offers
    WHERE caller_fingerprint = $5::text
      AND facility_id = $1::uuid
      AND counts_as_probe = true
      AND inserted_at >= $7::timestamp
  ) < $8::integer
  RETURNING id::text
  """

  json_api do
    type "negotiation_offer"

    routes do
      route :post, "/negotiations", :submit_offer
    end
  end

  postgres do
    table "negotiation_offers"
    repo AshDesk.Repo
  end

  actions do
    read :read do
      primary? true
    end

    create :create do
      primary? true

      accept [
        :facility_id,
        :start_time,
        :hours,
        :max_budget,
        :caller_fingerprint,
        :include_flexible_cancellation,
        :outcome,
        :agreed_hourly_rate,
        :booking_id,
        :counts_as_probe
      ]
    end

    update :update do
      primary? true
      accept [:outcome, :agreed_hourly_rate, :booking_id, :counts_as_probe]
    end

    action :submit_offer, :map do
      description "Deterministically evaluate a negotiation offer against a facility's pricing rules."

      argument :facility_id, :uuid do
        allow_nil? false
      end

      argument :start_time, :utc_datetime_usec do
        allow_nil? false
      end

      argument :hours, :integer do
        allow_nil? false
        constraints min: 1, max: 720
      end

      argument :max_budget, :decimal do
        allow_nil? false
        constraints min: 0
      end

      argument :caller_fingerprint, :string do
        allow_nil? false
        constraints trim?: true, allow_empty?: false, min_length: 1, max_length: 255
      end

      argument :include_flexible_cancellation, :boolean do
        allow_nil? false
        default false
      end

      validate compare(:start_time,
                 greater_than: &AshDesk.BookingDomain.TimeWindow.now/0
               ) do
        message "must be in the future"
      end

      validate compare(:start_time,
                 less_than_or_equal_to: &AshDesk.BookingDomain.TimeWindow.latest_start/0
               ) do
        message "must be within the next 365 days"
      end

      run fn input, _context ->
        AshDesk.BookingDomain.NegotiationOffer.perform_submit_offer(input)
      end
    end
  end

  policies do
    policy action(:submit_offer) do
      authorize_if always()
    end

    policy action(:read) do
      access_type :strict
      authorize_if actor_attribute_equals(:admin, true)
    end

    policy action([:create, :update]) do
      authorize_if actor_attribute_equals(:admin, true)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :start_time, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    attribute :hours, :integer do
      allow_nil? false
      public? true
      constraints min: 1
    end

    attribute :max_budget, :decimal do
      allow_nil? false
      public? true
      constraints min: 0
    end

    attribute :caller_fingerprint, :string do
      allow_nil? false
      public? true
      constraints max_length: 255
    end

    attribute :counts_as_probe, :boolean do
      allow_nil? false
      default true
      public? true
    end

    attribute :include_flexible_cancellation, :boolean do
      allow_nil? false
      default false
      public? true
    end

    attribute :outcome, :atom do
      allow_nil? false
      default :rejected
      public? true
      constraints one_of: [:agreed, :rejected, :conflict]
    end

    attribute :agreed_hourly_rate, :decimal do
      allow_nil? true
      public? true
    end

    attribute :booking_id, :uuid do
      allow_nil? true
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :facility, AshDesk.BookingDomain.Facility do
      allow_nil? false
      public? true
    end
  end

  identities do
    # One attempt per caller + facility + start_time + hours. Deliberately
    # excludes include_flexible_cancellation so toggling it cannot probe floors.
    identity :unique_offer_attempt, [:caller_fingerprint, :facility_id, :start_time, :hours]
  end

  @doc """
  Positional code-interface entry point for the deterministic arbiter.

  Returns `{:ok, %{status: :agreed, ...}}`, `{:ok, %{status: :rejected, ...}}`
  or `{:error, error}`.
  """
  def submit_offer(
        facility_id,
        start_time,
        hours,
        max_budget,
        caller_fingerprint,
        include_flexible_cancellation \\ false
      ) do
    params = %{
      facility_id: facility_id,
      start_time: start_time,
      hours: hours,
      max_budget: max_budget,
      caller_fingerprint: caller_fingerprint,
      include_flexible_cancellation: include_flexible_cancellation
    }

    __MODULE__
    |> Ash.ActionInput.for_action(:submit_offer, params)
    |> Ash.run_action()
  end

  @doc false
  def perform_submit_offer(%Ash.ActionInput{arguments: args}) do
    args = Map.put(args, :caller_fingerprint, normalize_fingerprint(args.caller_fingerprint))

    with {:ok, facility} <- fetch_facility(args.facility_id),
         :ok <- check_duplicate(args),
         {:ok, offer} <- claim_attempt(args) do
      settle(offer, facility, args)
    else
      {:refuse, response} -> {:ok, response}
      {:error, error} -> {:error, error}
    end
  end

  defp normalize_fingerprint(fingerprint) when is_binary(fingerprint) do
    fingerprint |> String.trim() |> String.downcase()
  end

  defp normalize_fingerprint(other), do: other

  defp fetch_facility(facility_id) do
    Facility
    |> Ash.Query.filter(id == ^facility_id)
    |> Ash.Query.select([
      :id,
      :listed_hourly_rate,
      :cancellation_policy,
      :cancellation_premium,
      :min_acceptable_rate
    ])
    |> Ash.read_one(actor: %{admin: true})
    |> case do
      {:ok, %Facility{} = facility} ->
        {:ok, facility}

      {:ok, nil} ->
        {:error,
         Ash.Error.Query.NotFound.exception(resource: Facility, primary_key: [id: facility_id])}

      {:error, error} ->
        {:error, error}
    end
  end

  # Identical slot parameters always report the duplicate-attempt error, checked
  # before the probe budget so repeats after lockout are still duplicates.
  defp check_duplicate(args) do
    existing_query =
      __MODULE__
      |> Ash.Query.filter(
        caller_fingerprint == ^args.caller_fingerprint and facility_id == ^args.facility_id and
          start_time == ^args.start_time and hours == ^args.hours
      )
      |> Ash.Query.limit(1)

    case Ash.read(existing_query, actor: %{admin: true}) do
      {:ok, []} -> :ok
      {:ok, [_existing]} -> {:error, duplicate_error()}
      {:error, error} -> {:error, error}
    end
  end

  # Atomically claims one probe slot and inserts the attempt row in a single
  # conditional INSERT ... SELECT. The advisory transaction lock serializes
  # real multi-connection traffic; the single statement remains correct when
  # test tasks share one sandbox connection.
  defp claim_attempt(args) do
    facility_id = args.facility_id
    fingerprint = args.caller_fingerprint
    start_time = DateTime.to_naive(args.start_time)

    window_start =
      DateTime.utc_now()
      |> DateTime.add(-@probe_window_seconds, :second)
      |> DateTime.to_naive()

    params = [
      Ecto.UUID.dump!(facility_id),
      start_time,
      args.hours,
      Decimal.to_string(args.max_budget),
      fingerprint,
      args.include_flexible_cancellation || false,
      window_start,
      @probe_budget
    ]

    lock_key = "#{fingerprint}:#{facility_id}"

    try do
      result =
        Repo.transaction(fn ->
          # Intentional advisory-lock / atomic-claim SQL for the probe budget.
          # credo:disable-for-next-line AshCredo.Check.Warning.RepoCallInResource
          Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [lock_key])

          # credo:disable-for-next-line AshCredo.Check.Warning.RepoCallInResource
          case Repo.query!(@claim_sql, params).rows do
            [[offer_id]] -> {:claimed, offer_id}
            [] -> :refused
          end
        end)

      case result do
        {:ok, {:claimed, offer_id}} ->
          Ash.get(__MODULE__, offer_id, actor: %{admin: true})

        {:ok, :refused} ->
          {:refuse, probe_limit_response()}

        {:error, error} ->
          {:error, error}
      end
    rescue
      error in Postgrex.Error ->
        if duplicate_attempt?(error) do
          {:error, duplicate_error()}
        else
          {:error, error}
        end
    end
  end

  defp probe_limit_response do
    %{status: :rejected, reason: @probe_limit_reason, message: @probe_limit_message}
  end

  defp duplicate_error do
    Ash.Error.Invalid.exception(
      errors: [
        Ash.Error.Changes.InvalidAttribute.exception(
          field: :caller_fingerprint,
          message: @duplicate_message
        )
      ]
    )
  end

  defp conflict_error do
    Ash.Error.Invalid.exception(
      errors: [
        Ash.Error.Changes.InvalidAttribute.exception(
          field: :start_time,
          message: @conflict_message
        )
      ]
    )
  end

  defp duplicate_attempt?(%Postgrex.Error{postgres: %{code: :unique_violation}}), do: true

  defp duplicate_attempt?(error) do
    error
    |> flatten_errors()
    |> Enum.any?(fn
      %Ash.Error.Changes.InvalidAttribute{private_vars: private_vars}
      when is_list(private_vars) ->
        Keyword.get(private_vars, :constraint_type) == :unique

      %Ash.Error.Changes.InvalidAttribute{message: message} when is_binary(message) ->
        String.contains?(message, "has already been taken")

      _ ->
        false
    end)
  end

  @doc false
  def booking_conflict_error?(%Postgrex.Error{postgres: %{code: :exclusion_violation}}), do: true

  def booking_conflict_error?(error) do
    error
    |> flatten_errors()
    |> Enum.any?(fn
      %Ash.Error.Changes.InvalidAttribute{private_vars: private_vars}
      when is_list(private_vars) ->
        Keyword.get(private_vars, :constraint_type) == :exclusion or
          String.contains?(
            to_string(Keyword.get(private_vars, :constraint, "")),
            "bookings_no_overlap"
          )

      %Postgrex.Error{postgres: %{code: :exclusion_violation}} ->
        true

      _ ->
        false
    end)
  end

  defp flatten_errors(%{errors: errors}) when is_list(errors) do
    Enum.flat_map(errors, &flatten_errors/1)
  end

  defp flatten_errors(error), do: [error]

  defp settle(offer, facility, args) do
    hours = Decimal.new(args.hours)
    premium = facility.cancellation_premium || Decimal.new(0)

    {policy, multiplier} =
      if args.include_flexible_cancellation and facility.cancellation_policy == :flexible_24h do
        {:flexible_24h, Decimal.add(1, premium)}
      else
        {:non_refundable, Decimal.new(1)}
      end

    public_hourly_rate = Decimal.mult(facility.listed_hourly_rate, multiplier)
    effective_min_hourly_rate = Decimal.mult(facility.min_acceptable_rate, multiplier)
    effective_min_total = Decimal.mult(effective_min_hourly_rate, hours)

    if Decimal.compare(args.max_budget, effective_min_total) == :lt do
      with :ok <- record_outcome(offer, :rejected, nil, nil, true) do
        {:ok,
         %{
           status: :rejected,
           reason: "budget_not_accepted",
           message: @rejection_message
         }}
      end
    else
      agreed_hourly_rate = agreed_rate(args.max_budget, hours, public_hourly_rate)
      total_price = Decimal.mult(agreed_hourly_rate, hours)
      expires_at = DateTime.add(DateTime.utc_now(), @offer_ttl_seconds, :second)
      end_time = DateTime.add(args.start_time, args.hours * 3600, :second)

      booking_params = %{
        facility_id: facility.id,
        start_time: args.start_time,
        end_time: end_time,
        hours: args.hours,
        agreed_hourly_rate: agreed_hourly_rate,
        total_price: total_price,
        cancellation_policy: policy,
        caller_fingerprint: args.caller_fingerprint,
        expires_at: expires_at
      }

      case Ash.create(Booking, booking_params, actor: %{admin: true}) do
        {:ok, booking} ->
          # Agreed below the public quote is a probe; at/above the quote is free.
          probe? = Decimal.compare(agreed_hourly_rate, public_hourly_rate) == :lt

          with :ok <- record_outcome(offer, :agreed, agreed_hourly_rate, booking.id, probe?) do
            {:ok,
             %{
               status: :agreed,
               agreed_rate: agreed_hourly_rate,
               agreed_rate_unit: :hourly,
               hours: args.hours,
               total_price: total_price,
               cancellation_policy: policy,
               expires_at: expires_at,
               booking_id: booking.id,
               status_url: "/api/bookings/#{booking.id}/status"
             }}
          end

        {:error, error} ->
          if booking_conflict_error?(error) do
            with :ok <- record_outcome(offer, :conflict, nil, nil, true) do
              {:error, conflict_error()}
            end
          else
            {:error, error}
          end
      end
    end
  end

  # The agreed rate is either the public quote (when the caller's budget covers it)
  # or the caller's own budget spread over the requested hours, rounded down to cents.
  # It never depends on `min_acceptable_rate`.
  defp agreed_rate(max_budget, hours, public_hourly_rate) do
    public_total = Decimal.mult(public_hourly_rate, hours)

    if Decimal.compare(max_budget, public_total) == :lt do
      max_budget
      |> Decimal.div(hours)
      |> Decimal.round(2, :down)
    else
      public_hourly_rate
    end
  end

  defp record_outcome(offer, outcome, agreed_hourly_rate, booking_id, counts_as_probe?) do
    params = %{
      outcome: outcome,
      agreed_hourly_rate: agreed_hourly_rate,
      booking_id: booking_id,
      counts_as_probe: counts_as_probe?
    }

    case offer
         |> Ash.Changeset.for_update(:update, params)
         |> Ash.update(actor: %{admin: true}) do
      {:ok, _updated} -> :ok
      {:error, error} -> {:error, error}
    end
  end
end
