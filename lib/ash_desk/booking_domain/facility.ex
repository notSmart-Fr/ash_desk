defmodule AshDesk.BookingDomain.Facility do
  @moduledoc """
  A bookable space.

  Public attributes describe the listing. `min_acceptable_rate` is the private
  seller floor: it is never selected by default, is protected by a field policy
  (admin actors only) and is redacted from error messages.
  """

  use Ash.Resource,
    domain: AshDesk.BookingDomain,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "facilities"
    repo AshDesk.Repo
  end

  field_policies do
    # Include private fields (like :min_acceptable_rate) in field policy coverage.
    private_fields :include

    field_policy :min_acceptable_rate do
      authorize_if actor_attribute_equals(:admin, true)
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    read :read do
      primary? true
    end

    read :read_floor do
      description "Admin-only read that exposes the hidden minimum acceptable rate."

      prepare build(select: [:id, :min_acceptable_rate])
    end

    create :create do
      primary? true

      accept [
        :name,
        :category,
        :listed_hourly_rate,
        :capacity,
        :required_tier,
        :cancellation_policy,
        :cancellation_premium,
        :min_acceptable_rate
      ]
    end

    update :update do
      primary? true

      accept [
        :name,
        :category,
        :listed_hourly_rate,
        :capacity,
        :required_tier,
        :cancellation_policy,
        :cancellation_premium,
        :min_acceptable_rate
      ]
    end

    destroy :destroy do
      primary? true
    end
  end

  policies do
    policy action(:read) do
      authorize_if always()
    end

    policy action(:read_floor) do
      access_type :strict

      authorize_if actor_attribute_equals(:admin, true)
    end

    policy action([:create, :update, :destroy]) do
      authorize_if actor_attribute_equals(:admin, true)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
    end

    attribute :category, :string do
      allow_nil? false
      public? true
    end

    attribute :listed_hourly_rate, :decimal do
      allow_nil? false
      public? true
      constraints min: 0
    end

    attribute :capacity, :integer do
      allow_nil? false
      public? true
      constraints min: 1
    end

    attribute :required_tier, :atom do
      allow_nil? false
      default :standard
      public? true
      constraints one_of: [:standard, :pro, :enterprise]
    end

    attribute :cancellation_policy, :atom do
      allow_nil? false
      default :non_refundable
      public? true
      constraints one_of: [:non_refundable, :flexible_24h]
    end

    attribute :cancellation_premium, :decimal do
      allow_nil? false
      default 0
      public? true
      constraints min: 0
    end

    attribute :min_acceptable_rate, :decimal do
      allow_nil? false
      public? false
      select_by_default? false
      sensitive? true
      constraints min: 0
    end

    timestamps()
  end
end
