defmodule AshDesk.BookingLifecycleTest do
  @moduledoc """
  Covers booking creation bounds, end_time consistency and the confirm expiry guard.
  """

  use AshDesk.DataCase, async: false

  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.Booking

  setup do
    facility = facility_fixture()
    start_time = DateTime.add(DateTime.utc_now(), 2, :day) |> DateTime.truncate(:second)
    {:ok, facility: facility, start_time: start_time}
  end

  defp booking_params(facility, start_time, overrides \\ %{}) do
    Map.merge(
      %{
        facility_id: facility.id,
        start_time: start_time,
        end_time: DateTime.add(start_time, 3600, :second),
        hours: 1,
        agreed_hourly_rate: Decimal.new("90.00"),
        total_price: Decimal.new("90.00"),
        caller_fingerprint: "lifecycle-agent"
      },
      Map.new(overrides)
    )
  end

  describe "booking creation validations" do
    test "rejects a start_time in the past", %{facility: facility} do
      past = DateTime.add(DateTime.utc_now(), -3600, :second) |> DateTime.truncate(:second)

      assert {:error, error} =
               Ash.create(Booking, booking_params(facility, past), actor: admin_actor())

      assert Exception.message(error) =~ "must be in the future"
      assert bookings_for_facility(facility) == []
    end

    test "rejects a start_time more than 365 days in the future", %{facility: facility} do
      too_far = DateTime.add(DateTime.utc_now(), 366 * 86_400, :second)

      assert {:error, error} =
               Ash.create(Booking, booking_params(facility, too_far), actor: admin_actor())

      assert Exception.message(error) =~ "must be within the next 365 days"
      assert bookings_for_facility(facility) == []
    end

    test "rejects an end_time that does not equal start_time plus hours", %{
      facility: facility,
      start_time: start_time
    } do
      params =
        booking_params(facility, start_time, %{
          end_time: DateTime.add(start_time, 7200, :second),
          hours: 1
        })

      assert {:error, error} = Ash.create(Booking, params, actor: admin_actor())
      assert Exception.message(error) =~ "must equal start_time plus hours"
      assert bookings_for_facility(facility) == []
    end

    test "accepts a valid near-future slot", %{facility: facility} do
      soon = DateTime.add(DateTime.utc_now(), 600, :second) |> DateTime.truncate(:second)

      assert {:ok, %Booking{status: :pending}} =
               Ash.create(Booking, booking_params(facility, soon), actor: admin_actor())
    end

    test "rejects hours beyond the 720-hour maximum", %{
      facility: facility,
      start_time: start_time
    } do
      params = %{booking_params(facility, start_time) | hours: 721}

      assert {:error, error} = Ash.create(Booking, params, actor: admin_actor())
      assert Exception.message(error) =~ "720"
      assert bookings_for_facility(facility) == []
    end
  end

  describe "transitions after start_time has passed" do
    test "admin can expire a pending booking whose start_time is in the past", %{
      facility: facility,
      start_time: start_time
    } do
      booking =
        booking_fixture(facility, %{
          start_time: start_time,
          end_time: DateTime.add(start_time, 3600, :second)
        })

      started = backdate_start(booking, 3600)
      assert started.status == :pending
      assert DateTime.compare(started.start_time, DateTime.utc_now()) == :lt

      assert {:ok, expired} = update_booking(started, :expire, admin_actor())
      assert expired.status == :expired
    end

    test "a confirmed booking whose start_time is in the past can still be cancelled", %{
      facility: facility,
      start_time: start_time
    } do
      booking =
        booking_fixture(facility, %{
          start_time: start_time,
          end_time: DateTime.add(start_time, 3600, :second)
        })

      assert {:ok, %Booking{status: :confirmed}} = update_booking(booking, :confirm, nil)

      started = backdate_start(booking, 3600)
      assert started.status == :confirmed
      assert DateTime.compare(started.start_time, DateTime.utc_now()) == :lt

      assert {:ok, cancelled} = update_booking(started, :cancel, nil)
      assert cancelled.status == :cancelled
    end
  end

  describe "confirm expiry guard" do
    test "rejects confirming a pending booking whose expires_at has passed", %{
      facility: facility,
      start_time: start_time
    } do
      expired_at = DateTime.add(DateTime.utc_now(), -5, :second) |> DateTime.truncate(:second)

      booking =
        booking_fixture(facility, %{
          start_time: start_time,
          end_time: DateTime.add(start_time, 3600, :second),
          expires_at: expired_at
        })

      assert booking.status == :pending

      assert {:error, error} = update_booking(booking, :confirm, nil)
      assert Exception.message(error) =~ "booking has expired"
      assert Ash.get!(Booking, booking.id, actor: admin_actor()).status == :pending

      # cancel remains available for a past-due pending booking
      {:ok, cancelled} = update_booking(booking, :cancel, nil)
      assert cancelled.status == :cancelled

      other_start = DateTime.add(start_time, 3600, :second)

      other =
        booking_fixture(facility, %{
          start_time: other_start,
          end_time: DateTime.add(other_start, 3600, :second),
          expires_at: expired_at
        })

      {:ok, expired} = update_booking(other, :expire, admin_actor())
      assert expired.status == :expired
    end

    test "still confirms a pending booking before expires_at", %{
      facility: facility,
      start_time: start_time
    } do
      booking = booking_fixture(facility, %{start_time: start_time})
      assert DateTime.compare(booking.expires_at, DateTime.utc_now()) == :gt

      assert {:ok, confirmed} = update_booking(booking, :confirm, nil)
      assert confirmed.status == :confirmed
    end
  end

  defp update_booking(booking, action, actor) do
    booking
    |> Ash.Changeset.for_update(action, %{}, actor: actor)
    |> Ash.update(actor: actor)
  end

  # Moves the booking's slot into the past via SQL (bypassing create validations)
  # and returns the reloaded Ash struct.
  defp backdate_start(booking, seconds_ago) do
    new_start =
      DateTime.add(DateTime.utc_now(), -seconds_ago, :second) |> DateTime.truncate(:second)

    new_end = DateTime.add(new_start, booking.hours * 3600, :second)

    Repo.update_all(
      from(b in Booking, where: b.id == ^booking.id),
      set: [start_time: new_start, end_time: new_end]
    )

    Ash.get!(Booking, booking.id, actor: admin_actor())
  end
end
