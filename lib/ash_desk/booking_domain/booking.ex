defmodule AshDesk.BookingDomain.Booking do
  @moduledoc """
  A booking for a facility slot.

  Lifecycle is enforced by `AshStateMachine`:

      :pending -> :confirmed -> :cancelled
      :pending -> :cancelled
      :pending -> :expired

  Overlapping `:pending` / `:confirmed` bookings for the same facility are
  rejected by a PostgreSQL exclusion constraint (`bookings_no_overlap`).
  Pending bookings are expired by an `AshOban` trigger once `expires_at` passes.
  """

  use Ash.Resource,
    domain: AshDesk.BookingDomain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshStateMachine, AshJsonApi.Resource, AshOban],
    notifiers: [Ash.Notifier.PubSub],
    authorizers: [Ash.Policy.Authorizer]

  json_api do
    type "booking"

    routes do
      base "/bookings"

      get :booking_status, route: "/:id/status", default_fields: [:id, :status, :expires_at]
      patch :confirm, route: "/:id/confirm"
      patch :cancel, route: "/:id/cancel"
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:pending]
    default_initial_state :pending

    transitions do
      transition :confirm, from: :pending, to: :confirmed
      transition :cancel, from: [:pending, :confirmed], to: :cancelled
      transition :expire, from: :pending, to: :expired
    end
  end

  postgres do
    table "bookings"
    repo AshDesk.Repo

    custom_statements do
      statement :btree_gist_extension do
        up "CREATE EXTENSION IF NOT EXISTS btree_gist"
        down "DROP EXTENSION IF EXISTS btree_gist CASCADE"
      end

      statement :bookings_no_overlap do
        after_tables ["bookings"]

        up """
        ALTER TABLE bookings
          ADD CONSTRAINT bookings_no_overlap
          EXCLUDE USING gist (
            facility_id WITH =,
            tsrange(start_time, end_time, '[)') WITH &&
          )
          WHERE (status IN ('pending', 'confirmed'))
        """

        down "ALTER TABLE bookings DROP CONSTRAINT IF EXISTS bookings_no_overlap"
      end
    end

    exclusion_constraint_names [
      {:facility_id, "bookings_no_overlap", "that time slot is already booked for this facility"}
    ]
  end

  oban do
    triggers do
      trigger :expire do
        action :expire
        scheduler_cron "* * * * *"
        queue :default
        read_action :read
        worker_read_action :read
        max_attempts 1
        default_actor %{admin: true}
        worker_module_name AshDesk.BookingDomain.Booking.ExpireWorker
        scheduler_module_name AshDesk.BookingDomain.Booking.ExpireScheduler
        where expr(status == :pending and expires_at <= now())
      end
    end
  end

  field_policies do
    private_fields :include

    field_policy :caller_fingerprint do
      authorize_if actor_attribute_equals(:admin, true)
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    read :read do
      primary? true
      pagination keyset?: true, required?: false, paginate_by_default?: false
    end

    read :booking_status do
      description "Public status lookup for a booking: id, status and expires_at."

      prepare build(select: [:id, :status, :expires_at])
    end

    create :create do
      primary? true

      accept [
        :facility_id,
        :start_time,
        :end_time,
        :hours,
        :agreed_hourly_rate,
        :total_price,
        :cancellation_policy,
        :caller_fingerprint,
        :expires_at
      ]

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

      validate fn changeset, _context ->
        start_time = Ash.Changeset.get_attribute(changeset, :start_time)
        hours = Ash.Changeset.get_attribute(changeset, :hours)
        end_time = Ash.Changeset.get_attribute(changeset, :end_time)

        if is_nil(start_time) or is_nil(hours) or is_nil(end_time) or
             DateTime.compare(end_time, DateTime.add(start_time, hours * 3600, :second)) == :eq do
          :ok
        else
          {:error, field: :end_time, message: "must equal start_time plus hours"}
        end
      end

      change after_action(fn _changeset, booking, _context ->
               booking
               |> AshOban.build_trigger(:expire, scheduled_at: booking.expires_at)
               |> Oban.insert!()

               {:ok, booking}
             end)
    end

    update :confirm do
      description "Confirm a pending booking whose offer has not expired."

      validate compare(:expires_at,
                 greater_than: &AshDesk.BookingDomain.TimeWindow.now/0
               ) do
        message "booking has expired"
      end

      change transition_state(:confirmed)
    end

    update :cancel do
      description "Cancel a pending or confirmed booking."
      change transition_state(:cancelled)
    end

    update :expire do
      description "Expire a pending booking whose expires_at has passed."
      change transition_state(:expired)
    end

    destroy :destroy do
      primary? true
    end
  end

  policies do
    policy action(:read) do
      authorize_if always()
    end

    policy action(:booking_status) do
      authorize_if always()
    end

    policy action([:confirm, :cancel]) do
      authorize_if always()
    end

    policy action([:create, :expire, :destroy]) do
      authorize_if actor_attribute_equals(:admin, true)
    end
  end

  pub_sub do
    module AshDeskWeb.Endpoint
    prefix "bookings"

    publish_all :create, "changes", event: "booking_changed"
    publish_all :update, "changes", event: "booking_changed"
    publish_all :destroy, "changes", event: "booking_changed"
  end

  validations do
    validate compare(:end_time, greater_than: {:ref, :start_time}),
      message: "must be after start_time"
  end

  attributes do
    uuid_primary_key :id

    attribute :start_time, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    attribute :end_time, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    attribute :hours, :integer do
      allow_nil? false
      public? true
      constraints min: 1, max: 720
    end

    attribute :agreed_hourly_rate, :decimal do
      allow_nil? false
      public? true
      constraints min: 0
    end

    attribute :total_price, :decimal do
      allow_nil? false
      public? true
      constraints min: 0
    end

    attribute :cancellation_policy, :atom do
      allow_nil? false
      default :non_refundable
      public? true
      constraints one_of: [:non_refundable, :flexible_24h]
    end

    attribute :caller_fingerprint, :string do
      allow_nil? true
      public? false
      select_by_default? false
      sensitive? true
    end

    attribute :expires_at, :utc_datetime_usec do
      allow_nil? false
      public? true
      default fn -> DateTime.add(DateTime.utc_now(), 600, :second) end
    end

    timestamps()
  end

  relationships do
    belongs_to :facility, AshDesk.BookingDomain.Facility do
      allow_nil? false
      public? true
    end
  end
end
