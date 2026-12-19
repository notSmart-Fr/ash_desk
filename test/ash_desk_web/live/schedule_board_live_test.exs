defmodule AshDeskWeb.ScheduleBoardLiveTest do
  @moduledoc """
  Tests the live schedule board at `/`: rendering, actions and real-time
  updates across multiple mounted LiveViews via Phoenix PubSub.
  """

  use AshDeskWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.Booking

  defp upcoming_start do
    DateTime.utc_now()
    |> DateTime.add(5, :second)
    |> DateTime.truncate(:second)
  end

  test "renders facilities with pricing, policy and today's bookings", %{conn: conn} do
    facility =
      facility_fixture(%{
        name: "Harbor View Podcast Studio",
        category: "Studio",
        listed_hourly_rate: Decimal.new("95.00"),
        capacity: 4,
        required_tier: :standard,
        cancellation_policy: :flexible_24h,
        cancellation_premium: Decimal.new("0.10"),
        min_acceptable_rate: Decimal.new("60.00")
      })

    start = upcoming_start()
    finish = DateTime.add(start, 3600, :second)

    booking =
      booking_fixture(facility, %{
        start_time: start,
        end_time: finish,
        hours: 1,
        agreed_hourly_rate: Decimal.new("90.00"),
        total_price: Decimal.new("90.00"),
        caller_fingerprint: "agent-board-1"
      })

    {:ok, view, html} = live(conn, ~p"/")

    assert html =~ "schedule board"
    assert html =~ "Harbor View Podcast Studio"
    assert html =~ "Studio"
    assert html =~ "Standard tier"
    assert html =~ "Up to 4"
    assert html =~ "$95.00"
    assert html =~ "Flexible 24h"
    assert html =~ "+10% flexible premium"

    assert html =~
             "#{Calendar.strftime(start, "%H:%M")} – #{Calendar.strftime(finish, "%H:%M")}"

    assert html =~ "$90.00"

    # Caller fingerprints and the hidden floor must never reach the page
    refute html =~ "agent-board-1"
    refute html =~ "Caller"
    refute html =~ "min_acceptable_rate"
    refute html =~ "$60.00"
    refute html =~ "60.00"

    # Booking card is present and actionable
    assert view |> element("#booking-#{booking.id}") |> render() =~ "Pending"
    assert view |> element("#booking-#{booking.id} button[phx-click='confirm']") |> has_element?()
    assert view |> element("#booking-#{booking.id} button[phx-click='cancel']") |> has_element?()
  end

  test "shows an empty state when there are no bookings today", %{conn: conn} do
    facility_fixture(%{name: "Quiet Loft"})

    {:ok, _view, html} = live(conn, ~p"/")

    assert html =~ "Quiet Loft"
    assert html =~ "No bookings today"
  end

  test "hides the confirm button for pending bookings whose expires_at has passed", %{
    conn: conn
  } do
    past_due_facility = facility_fixture(%{name: "Past Due Loft"})
    active_facility = facility_fixture(%{name: "Active Loft"})

    start = upcoming_start()
    finish = DateTime.add(start, 3600, :second)
    past = DateTime.add(DateTime.utc_now(), -60, :second) |> DateTime.truncate(:second)

    past_due =
      booking_fixture(past_due_facility, %{
        start_time: start,
        end_time: finish,
        hours: 1,
        expires_at: past,
        caller_fingerprint: "past-due-agent"
      })

    valid =
      booking_fixture(active_facility, %{
        start_time: start,
        end_time: finish,
        hours: 1,
        caller_fingerprint: "valid-agent"
      })

    {:ok, view, html} = live(conn, ~p"/")

    assert view |> element("#booking-#{past_due.id}") |> render() =~ "Pending"

    refute view
           |> element("#booking-#{past_due.id} button[phx-click='confirm']")
           |> has_element?()

    assert view |> element("#booking-#{past_due.id} button[phx-click='cancel']") |> has_element?()
    assert view |> element("#booking-#{valid.id} button[phx-click='confirm']") |> has_element?()

    refute html =~ "past-due-agent"
    refute html =~ "valid-agent"
  end

  test "updates in real time across two mounted board views", %{conn: conn} do
    facility = facility_fixture(%{name: "Board Facility"})
    start = upcoming_start()
    finish = DateTime.add(start, 3600, :second)

    {:ok, view_a, html_a} = live(conn, ~p"/")
    {:ok, view_b, html_b} = live(build_conn(), ~p"/")

    assert html_a =~ "Board Facility"
    assert html_b =~ "Board Facility"
    refute html_a =~ "live-agent"

    # A booking created outside the LiveViews shows up in both boards
    booking =
      booking_fixture(facility, %{
        start_time: start,
        end_time: finish,
        hours: 1,
        caller_fingerprint: "live-agent"
      })

    assert render(view_a) =~ "booking-#{booking.id}"
    assert render(view_b) =~ "booking-#{booking.id}"
    assert render(view_a) =~ "Pending"
    assert render(view_b) =~ "Pending"
    refute render(view_a) =~ "live-agent"
    refute render(view_b) =~ "live-agent"

    # Confirming from view A broadcasts the change to view B
    view_a
    |> element("#booking-#{booking.id} button[phx-click='confirm']")
    |> render_click()

    assert render(view_a) =~ "Booking confirmed."
    assert view_a |> element("#booking-#{booking.id}") |> render() =~ "Confirmed"
    assert view_b |> element("#booking-#{booking.id}") |> render() =~ "Confirmed"

    assert Ash.get!(Booking, booking.id, actor: admin_actor()).status == :confirmed

    # Cancelling from view B broadcasts the change back to view A
    view_b
    |> element("#booking-#{booking.id} button[phx-click='cancel']")
    |> render_click()

    assert render(view_b) =~ "Booking cancelled."
    assert view_a |> element("#booking-#{booking.id}") |> render() =~ "Cancelled"
    assert view_b |> element("#booking-#{booking.id}") |> render() =~ "Cancelled"

    assert Ash.get!(Booking, booking.id, actor: admin_actor()).status == :cancelled

    # A booking expiring outside the LiveViews also updates both boards
    second_start = DateTime.add(start, 1, :second)
    second_finish = DateTime.add(second_start, 3600, :second)

    second =
      booking_fixture(facility, %{
        start_time: second_start,
        end_time: second_finish,
        hours: 1,
        caller_fingerprint: "outside-agent"
      })

    assert render(view_a) =~ "booking-#{second.id}"
    assert render(view_b) =~ "booking-#{second.id}"
    refute render(view_a) =~ "outside-agent"
    refute render(view_b) =~ "outside-agent"

    {:ok, _expired} =
      second
      |> Ash.Changeset.for_update(:expire, %{}, actor: admin_actor())
      |> Ash.update(actor: admin_actor())

    assert view_a |> element("#booking-#{second.id}") |> render() =~ "Expired"
    assert view_b |> element("#booking-#{second.id}") |> render() =~ "Expired"
  end
end
