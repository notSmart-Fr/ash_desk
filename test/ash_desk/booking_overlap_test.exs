defmodule AshDesk.BookingOverlapTest do
  @moduledoc """
  Proves that the PostgreSQL exclusion constraint `bookings_no_overlap`
  prevents overlapping active (`pending` / `confirmed`) bookings on the same
  facility.
  """

  use AshDesk.DataCase, async: false

  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.Booking

  setup do
    facility = facility_fixture()
    start_time = DateTime.add(DateTime.utc_now(), 86_400, :second) |> DateTime.truncate(:second)
    {:ok, facility: facility, start_time: start_time}
  end

  test "rejects an overlapping pending booking for the same facility", %{
    facility: facility,
    start_time: start_time
  } do
    booking_fixture(facility, %{start_time: start_time})

    overlapping_params = %{
      facility_id: facility.id,
      start_time: DateTime.add(start_time, 1800, :second),
      end_time: DateTime.add(start_time, 5400, :second),
      hours: 1,
      agreed_hourly_rate: Decimal.new("90.00"),
      total_price: Decimal.new("90.00"),
      caller_fingerprint: "overlap-1"
    }

    assert {:error, error} = Ash.create(Booking, overlapping_params, actor: admin_actor())
    assert Exception.message(error) =~ "that time slot is already booked for this facility"
    assert length(bookings_for_facility(facility)) == 1
  end

  test "allows an adjacent booking because the range is half-open", %{
    facility: facility,
    start_time: start_time
  } do
    booking_fixture(facility, %{
      start_time: start_time,
      end_time: DateTime.add(start_time, 3600, :second)
    })

    adjacent = %{
      facility_id: facility.id,
      start_time: DateTime.add(start_time, 3600, :second),
      end_time: DateTime.add(start_time, 7200, :second),
      hours: 1,
      agreed_hourly_rate: Decimal.new("90.00"),
      total_price: Decimal.new("90.00"),
      caller_fingerprint: "adjacent-1"
    }

    assert {:ok, %Booking{}} = Ash.create(Booking, adjacent, actor: admin_actor())
    assert length(bookings_for_facility(facility)) == 2
  end

  test "a confirmed booking still blocks overlapping pending bookings", %{
    facility: facility,
    start_time: start_time
  } do
    booking = booking_fixture(facility, %{start_time: start_time})

    {:ok, %Booking{status: :confirmed}} =
      booking
      |> Ash.Changeset.for_update(:confirm, %{}, actor: nil)
      |> Ash.update(actor: nil)

    assert {:error, error} =
             Ash.create(
               Booking,
               %{
                 facility_id: facility.id,
                 start_time: start_time,
                 end_time: DateTime.add(start_time, 3600, :second),
                 hours: 1,
                 agreed_hourly_rate: Decimal.new("90.00"),
                 total_price: Decimal.new("90.00"),
                 caller_fingerprint: "confirmed-conflict"
               },
               actor: admin_actor()
             )

    assert Exception.message(error) =~ "that time slot is already booked for this facility"
  end

  test "a cancelled booking frees the slot for a new booking", %{
    facility: facility,
    start_time: start_time
  } do
    booking = booking_fixture(facility, %{start_time: start_time})

    {:ok, %Booking{status: :cancelled}} =
      booking
      |> Ash.Changeset.for_update(:cancel, %{}, actor: nil)
      |> Ash.update(actor: nil)

    assert {:ok, %Booking{status: :pending}} =
             Ash.create(
               Booking,
               %{
                 facility_id: facility.id,
                 start_time: start_time,
                 end_time: DateTime.add(start_time, 3600, :second),
                 hours: 1,
                 agreed_hourly_rate: Decimal.new("90.00"),
                 total_price: Decimal.new("90.00"),
                 caller_fingerprint: "after-cancel"
               },
               actor: admin_actor()
             )
  end

  test "overlapping bookings on different facilities are allowed", %{
    facility: facility,
    start_time: start_time
  } do
    other_facility = facility_fixture(%{name: "Second Facility"})

    booking_fixture(facility, %{start_time: start_time})

    assert {:ok, %Booking{}} =
             Ash.create(
               Booking,
               %{
                 facility_id: other_facility.id,
                 start_time: start_time,
                 end_time: DateTime.add(start_time, 3600, :second),
                 hours: 1,
                 agreed_hourly_rate: Decimal.new("90.00"),
                 total_price: Decimal.new("90.00"),
                 caller_fingerprint: "other-facility"
               },
               actor: admin_actor()
             )
  end
end
