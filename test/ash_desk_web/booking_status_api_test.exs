defmodule AshDeskWeb.BookingStatusApiTest do
  @moduledoc """
  Tests the public JSON:API booking status endpoint at
  `GET /api/bookings/:id/status`.
  """

  use AshDeskWeb.ConnCase, async: false

  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.{Booking, NegotiationOffer}

  test "returns only the booking id, status and expires_at", %{conn: conn} do
    facility = facility_fixture()
    booking = booking_fixture(facility)

    conn = get(conn, "/api/bookings/#{booking.id}/status")
    body = json_response(conn, 200)

    assert %{"data" => data} = body
    assert data["id"] == booking.id
    assert data["type"] == "booking"

    attributes = data["attributes"]
    assert Map.keys(attributes) |> Enum.sort() == ["expires_at", "status"]
    assert attributes["status"] == "pending"

    assert {:ok, expires_at, _offset} = DateTime.from_iso8601(attributes["expires_at"])
    assert DateTime.compare(expires_at, booking.expires_at) == :eq

    refute inspect(body) =~ "min_acceptable_rate"
    refute inspect(body) =~ "caller_fingerprint"
    refute inspect(body) =~ "total_price"
  end

  test "reflects status transitions and stays readable for cancelled and expired bookings", %{
    conn: conn
  } do
    facility = facility_fixture()
    booking = booking_fixture(facility)

    {:ok, confirmed} =
      booking
      |> Ash.Changeset.for_update(:confirm, %{}, actor: nil)
      |> Ash.update(actor: admin_actor())

    conn = get(conn, "/api/bookings/#{confirmed.id}/status")
    assert %{"data" => %{"attributes" => %{"status" => "confirmed"}}} = json_response(conn, 200)

    {:ok, cancelled} =
      confirmed
      |> Ash.Changeset.for_update(:cancel, %{}, actor: nil)
      |> Ash.update(actor: admin_actor())

    conn = get(conn, "/api/bookings/#{cancelled.id}/status")
    assert %{"data" => %{"attributes" => %{"status" => "cancelled"}}} = json_response(conn, 200)

    expired = booking_fixture(facility)

    {:ok, expired} =
      expired
      |> Ash.Changeset.for_update(:expire, %{}, actor: admin_actor())
      |> Ash.update(actor: admin_actor())

    conn = get(conn, "/api/bookings/#{expired.id}/status")
    assert %{"data" => %{"attributes" => %{"status" => "expired"}}} = json_response(conn, 200)
  end

  test "returns 404 for an unknown booking id", %{conn: conn} do
    conn = get(conn, "/api/bookings/#{Ecto.UUID.generate()}/status")
    body = json_response(conn, 404)
    assert %{"errors" => [_ | _]} = body
  end

  test "the status_url returned by submit_offer resolves to the created booking", %{conn: conn} do
    facility = facility_fixture()

    start_time =
      DateTime.add(DateTime.utc_now(), 2, :day) |> DateTime.truncate(:second)

    assert {:ok, agreement} =
             NegotiationOffer.submit_offer(
               facility.id,
               start_time,
               1,
               Decimal.new("500.00"),
               "status-agent"
             )

    conn = get(conn, agreement.status_url)
    body = json_response(conn, 200)

    assert %{"data" => data} = body
    assert data["id"] == agreement.booking_id
    assert data["attributes"]["status"] == "pending"

    assert {:ok, expires_at, _offset} = DateTime.from_iso8601(data["attributes"]["expires_at"])
    assert DateTime.compare(expires_at, agreement.expires_at) == :eq

    assert Ash.get!(Booking, agreement.booking_id, actor: admin_actor()).status == :pending
  end
end
