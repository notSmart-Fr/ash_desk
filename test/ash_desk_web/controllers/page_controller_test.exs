defmodule AshDeskWeb.PageControllerTest do
  use AshDeskWeb.ConnCase

  import AshDesk.Fixtures

  test "GET / renders the live schedule board", %{conn: conn} do
    facility = facility_fixture(%{name: "Root Route Loft"})

    start_time =
      DateTime.utc_now() |> DateTime.add(5, :second) |> DateTime.truncate(:second)

    booking =
      booking_fixture(facility, %{
        start_time: start_time,
        end_time: DateTime.add(start_time, 3600, :second),
        hours: 1,
        caller_fingerprint: "root-route-agent"
      })

    conn = get(conn, ~p"/")
    html = html_response(conn, 200)

    assert html =~ "schedule board"
    assert html =~ "Root Route Loft"
    assert html =~ "booking-#{booking.id}"
    refute html =~ "root-route-agent"
  end
end
