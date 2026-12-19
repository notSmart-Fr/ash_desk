defmodule AshDesk.Fixtures do
  @moduledoc """
  Test helpers for creating booking-domain records as an admin actor.
  """

  alias AshDesk.BookingDomain.{Booking, Facility, NegotiationOffer}

  require Ash.Query

  @admin %{admin: true}

  def admin_actor, do: @admin

  def facility_fixture(attrs \\ %{}) do
    defaults = %{
      name: "Test Facility #{System.unique_integer([:positive])}",
      category: "Studio",
      listed_hourly_rate: Decimal.new("100.00"),
      capacity: 8,
      required_tier: :standard,
      cancellation_policy: :non_refundable,
      cancellation_premium: Decimal.new("0"),
      min_acceptable_rate: Decimal.new("70.00")
    }

    {:ok, facility} = Ash.create(Facility, Map.merge(defaults, Map.new(attrs)), actor: @admin)
    facility
  end

  def booking_fixture(facility, attrs \\ %{}) do
    attrs = Map.new(attrs)
    hours = Map.get(attrs, :hours, 1)

    start_time =
      Map.get(
        attrs,
        :start_time,
        DateTime.add(DateTime.utc_now(), 3600, :second) |> DateTime.truncate(:second)
      )

    end_time = Map.get(attrs, :end_time, DateTime.add(start_time, hours * 3600, :second))

    defaults = %{
      facility_id: facility.id,
      start_time: start_time,
      end_time: end_time,
      hours: hours,
      agreed_hourly_rate: Decimal.new("90.00"),
      total_price: Decimal.new("90.00"),
      cancellation_policy: :non_refundable,
      caller_fingerprint: "fp-#{System.unique_integer([:positive])}"
    }

    {:ok, booking} = Ash.create(Booking, Map.merge(defaults, Map.new(attrs)), actor: @admin)
    booking
  end

  def offer_attempts_for(caller_fingerprint) do
    NegotiationOffer
    |> Ash.Query.filter(caller_fingerprint == ^caller_fingerprint)
    |> Ash.read!(actor: @admin)
  end

  def bookings_for_facility(facility) do
    facility_id = facility.id

    Booking
    |> Ash.Query.filter(facility_id == ^facility_id)
    |> Ash.read!(actor: @admin)
  end
end
