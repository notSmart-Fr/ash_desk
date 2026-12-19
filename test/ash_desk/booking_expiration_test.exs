defmodule AshDesk.BookingExpirationTest do
  @moduledoc """
  Verifies the AshOban expiry trigger for pending bookings.
  """

  use AshDesk.DataCase, async: false
  use AshOban.Test, repo: AshDesk.Repo

  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.Booking
  alias AshDesk.BookingDomain.Booking.ExpireWorker

  setup do
    facility = facility_fixture()
    base = DateTime.add(DateTime.utc_now(), 2, :day) |> DateTime.truncate(:second)
    {:ok, facility: facility, base: base}
  end

  defp slot(base, offset_hours), do: DateTime.add(base, offset_hours * 3600, :second)

  test "creating a pending booking enqueues the expire trigger at expires_at", %{
    facility: facility
  } do
    expires_at = DateTime.add(DateTime.utc_now(), 600, :second) |> DateTime.truncate(:second)
    booking = booking_fixture(facility, %{expires_at: expires_at})

    [job] = assert_triggered(booking, :expire)

    assert job.worker == Oban.Worker.to_string(ExpireWorker)
    assert job.args["primary_key"] == %{"id" => booking.id}
    assert job.max_attempts == 1
    assert Kernel.abs(DateTime.diff(job.scheduled_at, booking.expires_at, :second)) <= 1
  end

  test "performing the expire job expires a past-due pending booking", %{
    facility: facility,
    base: base
  } do
    expires_at = DateTime.add(DateTime.utc_now(), -5, :second) |> DateTime.truncate(:second)

    booking =
      booking_fixture(facility, %{
        start_time: slot(base, 0),
        end_time: slot(base, 1),
        expires_at: expires_at
      })

    [job] = all_enqueued(worker: ExpireWorker)
    assert job.args["primary_key"] == %{"id" => booking.id}

    assert :ok = perform_job(ExpireWorker, job.args)

    reloaded = Ash.get!(Booking, booking.id, actor: admin_actor())
    assert reloaded.status == :expired
    assert DateTime.compare(reloaded.expires_at, expires_at) == :eq
  end

  test "only past-due pending bookings are eligible and a scheduler run expires just those", %{
    facility: facility,
    base: base
  } do
    future = DateTime.add(DateTime.utc_now(), 600, :second) |> DateTime.truncate(:second)
    past = DateTime.add(DateTime.utc_now(), -5, :second) |> DateTime.truncate(:second)

    future_pending =
      booking_fixture(facility, %{
        start_time: slot(base, 0),
        end_time: slot(base, 1),
        expires_at: future
      })

    confirmed =
      booking_fixture(facility, %{
        start_time: slot(base, 1),
        end_time: slot(base, 2),
        expires_at: future
      })

    {:ok, confirmed} = transition(confirmed, :confirm)
    assert confirmed.status == :confirmed

    cancelled =
      booking_fixture(facility, %{
        start_time: slot(base, 2),
        end_time: slot(base, 3),
        expires_at: future
      })

    {:ok, cancelled} = transition(cancelled, :cancel)
    assert cancelled.status == :cancelled

    past_due =
      booking_fixture(facility, %{
        start_time: slot(base, 3),
        end_time: slot(base, 4),
        expires_at: past
      })

    assert_would_schedule(past_due, :expire)
    refute_would_schedule(future_pending, :expire)
    refute_would_schedule(confirmed, :expire)
    refute_would_schedule(cancelled, :expire)

    result =
      AshOban.Test.schedule_and_run_triggers({Booking, :expire},
        with_scheduled: DateTime.utc_now()
      )

    assert result.failure == 0
    assert result.success >= 1

    assert Ash.get!(Booking, past_due.id, actor: admin_actor()).status == :expired
    assert Ash.get!(Booking, future_pending.id, actor: admin_actor()).status == :pending
    assert Ash.get!(Booking, confirmed.id, actor: admin_actor()).status == :confirmed
    assert Ash.get!(Booking, cancelled.id, actor: admin_actor()).status == :cancelled
  end

  defp transition(booking, action) do
    booking
    |> Ash.Changeset.for_update(action, %{}, actor: nil)
    |> Ash.update(actor: nil)
  end
end
