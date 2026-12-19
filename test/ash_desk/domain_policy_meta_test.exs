defmodule AshDesk.DomainPolicyMetaTest do
  @moduledoc """
  Proves that the booking domain is guarded by explicit Ash policies and a
  bounded state machine, and that `min_acceptable_rate` and caller fingerprints
  never leak through any public surface.
  """

  use AshDesk.DataCase, async: false

  import AshDesk.Fixtures

  require Ash.Query

  alias AshDesk.BookingDomain
  alias AshDesk.BookingDomain.{Booking, Facility, NegotiationOffer}

  @resources [Booking, Facility, NegotiationOffer]

  # Actions that are intentionally callable without an admin actor.
  @public_actions MapSet.new([
                    {Booking, :read},
                    {Booking, :booking_status},
                    {Booking, :confirm},
                    {Booking, :cancel},
                    {Facility, :read},
                    {NegotiationOffer, :submit_offer}
                  ])

  # Framework-managed timestamp attributes (non-public by default in Ash).
  @system_attributes [:inserted_at, :updated_at]

  describe "domain policy coverage" do
    test "the domain exposes exactly the booking resources" do
      assert Enum.sort(Ash.Domain.Info.resources(BookingDomain)) == Enum.sort(@resources)
    end

    test "every resource uses the policy authorizer and defines at least one policy" do
      for resource <- Ash.Domain.Info.resources(BookingDomain) do
        assert Ash.Policy.Authorizer in Ash.Resource.Info.authorizers(resource),
               "#{inspect(resource)} is missing Ash.Policy.Authorizer"

        refute Enum.empty?(Ash.Policy.Info.policies(BookingDomain, resource)),
               "#{inspect(resource)} has no policies"
      end
    end

    test "no resource policy bypasses authorization" do
      for resource <- Ash.Domain.Info.resources(BookingDomain),
          policy <- Ash.Policy.Info.policies(BookingDomain, resource) do
        refute policy.bypass? == true,
               "#{inspect(resource)} has a bypass policy: #{inspect(policy)}"
      end

      for resource <- Ash.Domain.Info.resources(BookingDomain),
          field_policy <- Ash.Policy.Info.field_policies(resource) do
        refute field_policy.bypass? == true,
               "#{inspect(resource)} has a bypass field policy: #{inspect(field_policy)}"
      end
    end

    test "every non-public action is covered by an admin-only policy and denied to non-admin actors" do
      for resource <- Ash.Domain.Info.resources(BookingDomain),
          action <- Ash.Resource.Info.actions(resource),
          not MapSet.member?(@public_actions, {resource, action.name}) do
        policies = Ash.Policy.Info.policies(BookingDomain, resource)

        covering =
          Enum.filter(policies, fn policy ->
            actions = policy_actions(policy)
            action.name in actions or :* in actions
          end)

        assert Enum.any?(covering, &admin_requiring_policy?/1),
               "#{inspect(resource)} action #{inspect(action.name)} must be covered by an admin-only policy"

        refute Ash.can?({resource, action.name}, nil),
               "#{inspect(resource)} action #{inspect(action.name)} must be denied to non-admin actors"

        assert Ash.can?({resource, action.name}, %{admin: true}),
               "#{inspect(resource)} action #{inspect(action.name)} must be allowed to admin actors"
      end
    end

    test "allowlisted public actions still work for anonymous actors" do
      for resource <- Ash.Domain.Info.resources(BookingDomain),
          action <- Ash.Resource.Info.actions(resource),
          MapSet.member?(@public_actions, {resource, action.name}) do
        policies = Ash.Policy.Info.policies(BookingDomain, resource)

        covering =
          Enum.filter(policies, fn policy ->
            actions = policy_actions(policy)
            action.name in actions or :* in actions
          end)

        assert covering != [],
               "#{inspect(resource)} public action #{inspect(action.name)} must be covered by a policy"

        assert Ash.can?({resource, action.name}, nil),
               "#{inspect(resource)} public action #{inspect(action.name)} must be allowed for anonymous actors"
      end

      facility_fixture()
      booking_fixture(facility_fixture())

      assert Facility |> Ash.Query.for_read(:read) |> Ash.read!(actor: nil) != []
      assert is_list(Booking |> Ash.Query.for_read(:read) |> Ash.read!(actor: nil))
    end

    test "non-admin calls to admin-only actions are forbidden at runtime" do
      facility = facility_fixture()
      booking = booking_fixture(facility)
      start_time = DateTime.add(DateTime.utc_now(), 2, :day) |> DateTime.truncate(:second)

      offer =
        Ash.create!(
          NegotiationOffer,
          %{
            facility_id: facility.id,
            start_time: start_time,
            hours: 1,
            max_budget: Decimal.new("100.00"),
            caller_fingerprint: "meta-offer",
            include_flexible_cancellation: false,
            outcome: :rejected
          },
          actor: admin_actor()
        )

      assert {:error, %Ash.Error.Forbidden{}} =
               facility
               |> Ash.Changeset.for_update(:update, %{name: "Nope"})
               |> Ash.update(actor: nil)

      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(facility, actor: nil)

      booking_attrs = %{
        facility_id: facility.id,
        start_time: start_time,
        end_time: DateTime.add(start_time, 3600, :second),
        hours: 1,
        agreed_hourly_rate: Decimal.new("90.00"),
        total_price: Decimal.new("90.00"),
        caller_fingerprint: "meta-booking"
      }

      assert {:error, %Ash.Error.Forbidden{}} = Ash.create(Booking, booking_attrs, actor: nil)

      assert {:error, %Ash.Error.Forbidden{}} =
               booking
               |> Ash.Changeset.for_update(:expire, %{})
               |> Ash.update(actor: nil)

      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(booking, actor: nil)

      assert {:error, %Ash.Error.Forbidden{}} =
               NegotiationOffer
               |> Ash.Query.for_read(:read)
               |> Ash.read(actor: nil)

      offer_attrs = %{
        facility_id: facility.id,
        start_time: DateTime.add(start_time, 7200, :second),
        hours: 1,
        max_budget: Decimal.new("100.00"),
        caller_fingerprint: "meta-offer-2"
      }

      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.create(NegotiationOffer, offer_attrs, actor: nil)

      assert {:error, %Ash.Error.Forbidden{}} =
               offer
               |> Ash.Changeset.for_update(:update, %{outcome: :rejected})
               |> Ash.update(actor: nil)
    end

    test "every non-public domain attribute is hidden by default and guarded by an admin-only field policy" do
      for resource <- Ash.Domain.Info.resources(BookingDomain),
          attribute <- Ash.Resource.Info.attributes(resource),
          not attribute.public?,
          attribute.name not in @system_attributes do
        assert attribute.select_by_default? == false,
               "#{inspect(resource)}.#{attribute.name} must not be selected by default"

        assert attribute.sensitive?,
               "#{inspect(resource)}.#{attribute.name} must be marked sensitive"

        assert admin_field_policy_covers?(resource, attribute.name),
               "#{inspect(resource)}.#{attribute.name} must be covered by an admin-only field policy"
      end
    end
  end

  defp policy_actions(policy) do
    policy_condition_actions(policy.condition)
  end

  defp policy_condition_actions(condition) do
    condition
    |> List.wrap()
    |> Enum.flat_map(fn
      {Ash.Policy.Check.Action, opts} ->
        List.wrap(opts[:action])

      %Ash.Policy.Check{check_module: Ash.Policy.Check.Action, check_opts: opts} ->
        List.wrap(opts[:action])

      {operator, nested} when operator in [:and, :or, :not] ->
        policy_condition_actions(nested)

      nested when is_list(nested) ->
        policy_condition_actions(nested)

      _ ->
        []
    end)
  end

  defp authorize_checks(policy) do
    policy.policies
    |> List.wrap()
    |> Enum.flat_map(&flatten_checks/1)
    |> Enum.filter(&match?(%Ash.Policy.Check{type: :authorize_if}, &1))
  end

  defp flatten_checks(%Ash.Policy.Check{check_opts: opts} = check) do
    nested =
      opts
      |> Keyword.get(:checks, [])
      |> List.wrap()
      |> Enum.flat_map(&flatten_checks/1)

    [check | nested]
  end

  defp flatten_checks(other), do: [other]

  defp admin_requiring_policy?(policy) do
    checks = authorize_checks(policy)

    policy.bypass? != true and
      policy.policies != [] and
      checks != [] and
      Enum.all?(checks, &admin_check?/1)
  end

  defp admin_check?(%Ash.Policy.Check{
         type: :authorize_if,
         check_module: Ash.Policy.Check.ActorAttributeEquals,
         check_opts: opts
       }) do
    opts[:attribute] == :admin and opts[:value] == true
  end

  defp admin_check?(_check), do: false

  defp admin_field_policy_covers?(resource, attribute_name) do
    resource
    |> Ash.Policy.Info.field_policies()
    |> Enum.any?(fn field_policy ->
      field_policy.bypass? != true and
        attribute_name in List.wrap(field_policy.fields) and
        field_policy.policies != [] and
        Enum.any?(field_policy.policies, &admin_check?/1)
    end)
  end

  describe "booking state machine" do
    test "allows only the bounded pending -> confirmed/cancelled/expired lifecycle" do
      assert Enum.sort(AshStateMachine.Info.state_machine_all_states(Booking)) ==
               [:cancelled, :confirmed, :expired, :pending]

      assert AshStateMachine.Info.state_machine_initial_states!(Booking) == [:pending]
      assert AshStateMachine.Info.state_machine_default_initial_state!(Booking) == :pending
      assert AshStateMachine.Info.state_machine_state_attribute!(Booking) == :status

      transitions = AshStateMachine.Info.state_machine_transitions(Booking)

      assert Enum.sort(Enum.map(transitions, &{&1.action, List.wrap(&1.from), List.wrap(&1.to)})) ==
               Enum.sort([
                 {:confirm, [:pending], [:confirmed]},
                 {:cancel, [:pending, :confirmed], [:cancelled]},
                 {:expire, [:pending], [:expired]}
               ])

      refute Enum.any?(transitions, fn transition ->
               :* in [transition.action | List.wrap(transition.from) ++ List.wrap(transition.to)]
             end)

      for state <- [:cancelled, :expired], transition <- transitions do
        refute state in List.wrap(transition.from),
               "terminal state #{inspect(state)} must not have outgoing transitions"
      end
    end

    test "rejects transitions out of terminal states at runtime" do
      facility = facility_fixture()

      cancelled = booking_fixture(facility)
      {:ok, cancelled} = update_booking(cancelled, :cancel, nil)
      assert cancelled.status == :cancelled

      assert {:error, error} = update_booking(cancelled, :confirm, nil)
      assert Exception.message(error) =~ "no matching transition"

      expired =
        booking_fixture(facility, %{
          start_time:
            DateTime.add(DateTime.utc_now(), 7200, :second) |> DateTime.truncate(:second)
        })

      {:ok, expired} = update_booking(expired, :expire, admin_actor())
      assert expired.status == :expired

      assert {:error, error} = update_booking(expired, :confirm, nil)
      assert Exception.message(error) =~ "no matching transition"
    end

    test "cannot expire a confirmed booking" do
      facility = facility_fixture()
      booking = booking_fixture(facility)

      {:ok, confirmed} = update_booking(booking, :confirm, nil)
      assert confirmed.status == :confirmed

      assert {:error, error} = update_booking(confirmed, :expire, admin_actor())
      assert Exception.message(error) =~ "no matching transition"
    end
  end

  describe "min_acceptable_rate is never public" do
    setup do
      facility = facility_fixture(%{min_acceptable_rate: Decimal.new("70.00")})
      {:ok, facility: facility}
    end

    test "is not a public attribute and is not selected by default", %{facility: facility} do
      attribute = Ash.Resource.Info.attribute(Facility, :min_acceptable_rate)
      refute attribute.public?
      assert attribute.sensitive?

      refute :min_acceptable_rate in Enum.map(
               Ash.Resource.Info.public_attributes(Facility),
               & &1.name
             )

      default = Ash.get!(Facility, facility.id, actor: nil)
      refute match?(%Decimal{}, default.min_acceptable_rate)
    end

    test "is not exposed by any public action input or JSON API surface" do
      action = Ash.Resource.Info.action(NegotiationOffer, :submit_offer)
      refute :min_acceptable_rate in Enum.map(action.arguments, & &1.name)

      # Facilities are not routed through the JSON API at all, and the single
      # Booking JSON API route is restricted to id/status/expires_at.
      assert AshJsonApi.Resource.Info.routes(Facility, [BookingDomain]) == []
      refute Ash.Resource.Info.attribute(Booking, :min_acceptable_rate)
      refute :min_acceptable_rate in (AshJsonApi.Resource.Info.default_fields(Booking) || [])

      route =
        Enum.find(AshJsonApi.Resource.Info.routes(Booking, [BookingDomain]), fn route ->
          route.action == :booking_status
        end)

      assert route
      assert Enum.sort(route.default_fields) == [:expires_at, :id, :status]
    end

    test "runtime non-admin read of the floor is forbidden and admin read succeeds", %{
      facility: facility
    } do
      facility_id = facility.id

      floor_query =
        Facility
        |> Ash.Query.for_read(:read_floor)
        |> Ash.Query.filter(id == ^facility_id)

      assert {:error, %Ash.Error.Forbidden{}} = Ash.read_one(floor_query, actor: nil)

      admin_floor = Ash.read_one!(floor_query, actor: admin_actor())
      assert Decimal.equal?(admin_floor.min_acceptable_rate, Decimal.new("70.00"))

      selected_query =
        Facility
        |> Ash.Query.filter(id == ^facility_id)
        |> Ash.Query.select([:id, :min_acceptable_rate])

      case Ash.read_one(selected_query, actor: nil) do
        {:error, %Ash.Error.Forbidden{}} ->
          :ok

        {:ok, %Facility{min_acceptable_rate: %Ash.ForbiddenField{}}} ->
          :ok

        other ->
          flunk("unexpected non-admin selected read result: #{inspect(other)}")
      end

      admin_selected = Ash.read_one!(selected_query, actor: admin_actor())
      assert Decimal.equal?(admin_selected.min_acceptable_rate, Decimal.new("70.00"))
    end

    test "non-admin writes to facilities are forbidden" do
      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.create(
                 Facility,
                 %{
                   name: "Sneaky Room",
                   category: "Studio",
                   listed_hourly_rate: Decimal.new("50.00"),
                   capacity: 2,
                   min_acceptable_rate: Decimal.new("1.00")
                 },
                 actor: nil
               )
    end
  end

  describe "caller_fingerprint is private at runtime" do
    test "non-admin reads never expose it while admin reads can load it" do
      facility = facility_fixture()
      booking = booking_fixture(facility, %{caller_fingerprint: "private-caller"})

      attribute = Ash.Resource.Info.attribute(Booking, :caller_fingerprint)
      refute attribute.public?
      refute attribute.select_by_default?
      assert attribute.sensitive?

      default = Ash.get!(Booking, booking.id, actor: nil)
      refute default.caller_fingerprint == "private-caller"
      refute inspect(default) =~ "private-caller"

      selected_query =
        Booking
        |> Ash.Query.filter(id == ^booking.id)
        |> Ash.Query.select([:id, :caller_fingerprint])

      case Ash.read_one(selected_query, actor: nil) do
        {:error, %Ash.Error.Forbidden{}} ->
          :ok

        {:ok, %Booking{caller_fingerprint: %Ash.ForbiddenField{}}} ->
          :ok

        other ->
          flunk("unexpected non-admin selected booking read result: #{inspect(other)}")
      end

      admin_selected = Ash.read_one!(selected_query, actor: admin_actor())
      assert admin_selected.caller_fingerprint == "private-caller"
    end
  end

  defp update_booking(booking, action, actor) do
    booking
    |> Ash.Changeset.for_update(action, %{}, actor: actor)
    |> Ash.update(actor: actor)
  end
end
