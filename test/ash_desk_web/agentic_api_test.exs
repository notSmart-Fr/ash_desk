defmodule AshDeskWeb.AgenticApiTest do
  @moduledoc """
  Tests the JSON:API routes added for the browser actions:
  `GET /api/facilities`, `POST /api/negotiations`,
  `PATCH /api/bookings/:id/confirm` and `PATCH /api/bookings/:id/cancel`.
  """

  use AshDeskWeb.ConnCase, async: false

  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.Booking

  @hidden_floor Decimal.new("71.23")
  @json_api "application/vnd.api+json"

  test "GET /api/facilities lists public fields and never exposes the hidden floor", %{conn: conn} do
    facility =
      facility_fixture(%{
        name: "Api List Gallery",
        category: "Gallery",
        listed_hourly_rate: Decimal.new("150.00"),
        capacity: 12,
        required_tier: :pro,
        cancellation_policy: :flexible_24h,
        cancellation_premium: Decimal.new("0.20"),
        min_acceptable_rate: @hidden_floor
      })

    conn = get(conn, "/api/facilities")
    body = json_response(conn, 200)

    assert %{"data" => data} = body
    assert is_list(data)

    entry = Enum.find(data, &(&1["id"] == facility.id))
    assert entry["type"] == "facility"

    attrs = entry["attributes"]
    assert attrs["name"] == "Api List Gallery"
    assert attrs["category"] == "Gallery"
    assert attrs["listed_hourly_rate"] == "150.00"
    assert attrs["capacity"] == 12
    assert attrs["required_tier"] == "pro"
    assert attrs["cancellation_policy"] == "flexible_24h"
    assert attrs["cancellation_premium"] == "0.20"
    refute Map.has_key?(attrs, "min_acceptable_rate")

    raw = Jason.encode!(body)
    refute raw =~ "min_acceptable_rate"
    refute raw =~ "caller_fingerprint"
    refute raw =~ "71.23"
  end

  test "POST /api/negotiations returns an agreed offer and creates a pending booking", %{
    conn: conn
  } do
    facility =
      facility_fixture(%{
        name: "Api Agree Hall",
        listed_hourly_rate: Decimal.new("100.00"),
        cancellation_policy: :non_refundable,
        min_acceptable_rate: @hidden_floor
      })

    conn =
      json_api_post(conn, "/api/negotiations", %{
        data: %{
          facility_id: facility.id,
          start_time: future_start(),
          hours: 2,
          max_budget: "200.00",
          include_flexible_cancellation: false,
          caller_fingerprint: "api-agree-agent"
        }
      })

    body = json_response(conn, 201)

    assert body["status"] == "agreed"
    assert body["agreed_rate"] == "100.00"
    assert body["agreed_rate_unit"] == "hourly"
    assert body["hours"] == 2
    assert body["total_price"] == "200.00"
    assert body["cancellation_policy"] == "non_refundable"
    assert is_binary(body["expires_at"])
    assert body["booking_id"]

    assert body["status_url"] == "/api/bookings/#{body["booking_id"]}/status"

    booking = Ash.get!(Booking, body["booking_id"], actor: admin_actor())
    assert booking.status == :pending
    assert booking.agreed_hourly_rate == Decimal.new("100.00")
    assert booking.total_price == Decimal.new("200.00")

    raw = Jason.encode!(body)
    refute raw =~ "min_acceptable_rate"
    refute raw =~ "caller_fingerprint"
    refute raw =~ "api-agree-agent"
    refute raw =~ "71.23"
  end

  test "POST /api/negotiations rejects a low budget without leaking the floor", %{conn: conn} do
    facility =
      facility_fixture(%{
        name: "Api Reject Hall",
        listed_hourly_rate: Decimal.new("100.00"),
        min_acceptable_rate: @hidden_floor
      })

    conn =
      json_api_post(conn, "/api/negotiations", %{
        data: %{
          facility_id: facility.id,
          start_time: future_start(),
          hours: 1,
          max_budget: "50.00",
          include_flexible_cancellation: false,
          caller_fingerprint: "api-reject-agent"
        }
      })

    body = json_response(conn, 201)
    assert body["status"] == "rejected"
    assert body["reason"] == "budget_not_accepted"
    assert is_binary(body["message"]) and body["message"] != ""

    assert bookings_for_facility(facility) == []

    raw = Jason.encode!(body)
    refute raw =~ "min_acceptable_rate"
    refute raw =~ "caller_fingerprint"
    refute raw =~ "api-reject-agent"
    refute raw =~ "71.23"
  end

  test "POST /api/negotiations returns a clean 4xx error for invalid input", %{conn: conn} do
    facility = facility_fixture(%{min_acceptable_rate: @hidden_floor})

    conn =
      json_api_post(conn, "/api/negotiations", %{
        data: %{
          facility_id: facility.id,
          start_time: past_start(),
          hours: 1,
          max_budget: "100.00",
          include_flexible_cancellation: false,
          caller_fingerprint: "api-invalid-agent"
        }
      })

    assert conn.status in [400, 422]
    body = json_response(conn, conn.status)
    assert %{"errors" => [_ | _]} = body

    raw = Jason.encode!(body)
    refute raw =~ "min_acceptable_rate"
    refute raw =~ "caller_fingerprint"
    refute raw =~ "71.23"
  end

  test "PATCH /api/bookings/:id/confirm confirms a pending booking", %{conn: conn} do
    facility = facility_fixture(%{min_acceptable_rate: @hidden_floor})
    booking = booking_fixture(facility, %{caller_fingerprint: "confirm-api-agent"})

    conn = json_api_patch(conn, "/api/bookings/#{booking.id}/confirm", booking.id)
    body = json_response(conn, 200)

    assert body["data"]["id"] == booking.id
    assert body["data"]["type"] == "booking"
    assert body["data"]["attributes"]["status"] == "confirmed"

    assert Ash.get!(Booking, booking.id, actor: admin_actor()).status == :confirmed

    raw = Jason.encode!(body)
    refute raw =~ "caller_fingerprint"
    refute raw =~ "confirm-api-agent"
    refute raw =~ "71.23"
  end

  test "PATCH /api/bookings/:id/cancel cancels a booking", %{conn: conn} do
    facility = facility_fixture(%{min_acceptable_rate: @hidden_floor})
    booking = booking_fixture(facility, %{caller_fingerprint: "cancel-api-agent"})

    conn = json_api_patch(conn, "/api/bookings/#{booking.id}/cancel", booking.id)
    body = json_response(conn, 200)

    assert body["data"]["id"] == booking.id
    assert body["data"]["attributes"]["status"] == "cancelled"

    assert Ash.get!(Booking, booking.id, actor: admin_actor()).status == :cancelled

    raw = Jason.encode!(body)
    refute raw =~ "caller_fingerprint"
    refute raw =~ "cancel-api-agent"
    refute raw =~ "71.23"
  end

  test "PATCH /api/bookings/:id/confirm refuses an expired offer with a 4xx error", %{conn: conn} do
    facility = facility_fixture(%{min_acceptable_rate: @hidden_floor})

    booking =
      booking_fixture(facility, %{
        expires_at: DateTime.add(DateTime.utc_now(), -60, :second) |> DateTime.truncate(:second)
      })

    conn = json_api_patch(conn, "/api/bookings/#{booking.id}/confirm", booking.id)
    assert conn.status in [400, 409, 422]

    body = json_response(conn, conn.status)
    assert %{"errors" => [_ | _]} = body

    assert Ash.get!(Booking, booking.id, actor: admin_actor()).status == :pending

    raw = Jason.encode!(body)
    refute raw =~ "caller_fingerprint"
    refute raw =~ "71.23"
    refute raw =~ "fingerprint"
  end

  defp json_api_post(conn, path, payload) do
    conn
    |> put_req_header("content-type", @json_api)
    |> put_req_header("accept", @json_api)
    |> post(path, Jason.encode!(payload))
  end

  defp json_api_patch(conn, path, booking_id) do
    payload = %{data: %{type: "booking", id: booking_id, attributes: %{}}}

    conn
    |> put_req_header("content-type", @json_api)
    |> put_req_header("accept", @json_api)
    |> patch(path, Jason.encode!(payload))
  end

  defp future_start do
    DateTime.utc_now()
    |> DateTime.add(2, :day)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp past_start do
    DateTime.utc_now()
    |> DateTime.add(-2, :day)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end
end
