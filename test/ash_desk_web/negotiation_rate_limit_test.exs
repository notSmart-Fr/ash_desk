defmodule AshDeskWeb.NegotiationRateLimitTest do
  @moduledoc """
  Tests the per-IP fixed-window limiter on `POST /api/negotiations`.
  """

  use AshDeskWeb.ConnCase, async: false

  import AshDesk.Fixtures

  alias AshDesk.NegotiationRateLimit
  alias AshDeskWeb.Plugs.NegotiationRateLimit, as: RateLimitPlug

  @json_api "application/vnd.api+json"
  @hidden_floor Decimal.new("71.23")

  setup do
    previous = Application.get_env(:ash_desk, :negotiation_rate_limit)
    NegotiationRateLimit.reset()

    on_exit(fn ->
      restore_rate_limit(previous)
      NegotiationRateLimit.reset()
    end)

    :ok
  end

  describe "POST /api/negotiations" do
    test "allows requests within the per-IP limit", %{conn: conn} do
      put_rate_limit(3)
      facility = agreed_facility()

      statuses =
        for offset <- 2..4 do
          conn
          |> put_req_header("x-forwarded-for", "203.0.113.10")
          |> json_api_post(
            "/api/negotiations",
            offer_payload(facility, offset, "within-limit-#{offset}")
          )
          |> Map.get(:status)
        end

      assert statuses == [201, 201, 201]
    end

    test "returns a generic 429 once the limit is exceeded even when caller_fingerprint rotates",
         %{conn: conn} do
      put_rate_limit(2)
      facility = agreed_facility()

      responses =
        for offset <- 2..4 do
          conn
          |> put_req_header("x-forwarded-for", "203.0.113.11")
          |> json_api_post(
            "/api/negotiations",
            offer_payload(facility, offset, "rotating-fingerprint-#{offset}")
          )
        end

      assert Enum.map(Enum.take(responses, 2), & &1.status) == [201, 201]

      denied = List.last(responses)
      assert denied.status == 429

      assert [content_type | _] = get_resp_header(denied, "content-type")
      assert content_type =~ "application/json"
      assert %{"errors" => [%{"detail" => detail}]} = json_response(denied, 429)
      assert detail =~ "Too many requests"

      raw = String.downcase(denied.resp_body)
      refute raw =~ "min_acceptable_rate"
      refute raw =~ "caller_fingerprint"
      refute raw =~ "floor"
      refute raw =~ "probe"
      refute raw =~ "budget"
      refute raw =~ "71.23"
    end

    test "tracks x-forwarded-for client IPs independently", %{conn: conn} do
      put_rate_limit(1)
      facility = agreed_facility()

      assert conn
             |> put_req_header("x-forwarded-for", "198.51.100.1")
             |> json_api_post("/api/negotiations", offer_payload(facility, 2, "ip-one"))
             |> Map.get(:status) == 201

      assert conn
             |> put_req_header("x-forwarded-for", "198.51.100.1")
             |> json_api_post("/api/negotiations", offer_payload(facility, 3, "ip-one-again"))
             |> Map.get(:status) == 429

      assert conn
             |> put_req_header("x-forwarded-for", "198.51.100.2")
             |> json_api_post("/api/negotiations", offer_payload(facility, 4, "ip-two"))
             |> Map.get(:status) == 201
    end

    test "emits a telemetry event on denial with safe metadata", %{conn: conn} do
      put_rate_limit(1)
      facility = agreed_facility()
      handler_id = "negotiation-rate-limit-test-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler_id,
        [:ash_desk, :negotiation_rate_limit, :denied],
        fn event, measurements, metadata, pid ->
          send(pid, {:denied, event, measurements, metadata})
        end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      first =
        conn
        |> put_req_header("x-forwarded-for", "203.0.113.12")
        |> json_api_post("/api/negotiations", offer_payload(facility, 2, "telemetry-one"))

      assert first.status == 201

      second =
        conn
        |> put_req_header("x-forwarded-for", "203.0.113.12")
        |> json_api_post("/api/negotiations", offer_payload(facility, 3, "telemetry-two"))

      assert second.status == 429

      assert_receive {:denied, [:ash_desk, :negotiation_rate_limit, :denied], %{count: 1},
                      %{method: "POST", path: "/api/negotiations"}}

      refute_receive {:denied, _, _, _}, 50
    end

    test "shares the limit across path variants and both JSON:API mounts", %{conn: conn} do
      put_rate_limit(1)
      facility = agreed_facility()
      variants = path_variants()
      canonical_ip = "203.0.113.30"

      assert conn
             |> put_req_header("x-forwarded-for", canonical_ip)
             |> json_api_post(
               "/api/negotiations",
               offer_payload(facility, 2, "variant-canonical")
             )
             |> Map.get(:status) == 201

      denied_responses =
        variants
        |> Enum.with_index(3)
        |> Enum.map(fn {path, offset} ->
          conn
          |> put_req_header("x-forwarded-for", canonical_ip)
          |> json_api_post(path, offer_payload(facility, offset, "variant-denied-#{offset}"))
        end)

      assert Enum.map(denied_responses, & &1.status) == [429, 429, 429, 429]

      assert Enum.all?(denied_responses, fn response ->
               response.resp_body =~ "Too many requests" and
                 get_resp_header(response, "retry-after") != []
             end)

      # JSON:API compares raw forwarded segments, so the percent-encoded
      # variant reaches the limiter (and is counted) before the downstream
      # router returns 404; the other variants reach the submit action.
      expected_statuses = %{
        "/api/negotiations/" => 201,
        "/api//negotiations" => 201,
        "/api/%6eegotiations" => 404,
        "/api/json/negotiations" => 201
      }

      variants
      |> Enum.with_index(10)
      |> Enum.each(fn {path, offset} ->
        ip = "203.0.113.#{offset}"

        allowed =
          conn
          |> put_req_header("x-forwarded-for", ip)
          |> json_api_post(
            path,
            offer_payload(facility, offset, "variant-allowed-#{offset}")
          )

        assert allowed.status == Map.fetch!(expected_statuses, path)

        assert conn
               |> put_req_header("x-forwarded-for", ip)
               |> json_api_post(
                 "/api/negotiations",
                 offer_payload(facility, offset + 20, "variant-followup-#{offset}")
               )
               |> Map.get(:status) == 429
      end)
    end

    test "leaves other methods, nearby paths and malformed encodings untouched", %{conn: conn} do
      put_rate_limit(1)
      facility = agreed_facility()
      ip = "203.0.113.40"

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> json_api_post("/api/negotiations", offer_payload(facility, 2, "nearby-one"))
             |> Map.get(:status) == 201

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> json_api_post("/api/negotiations", offer_payload(facility, 3, "nearby-two"))
             |> Map.get(:status) == 429

      for path <- ["/api/negotiations/extra", "/api/negotiations-other", "/api/%ZZ", "/api/%"] do
        response =
          conn
          |> put_req_header("x-forwarded-for", ip)
          |> json_api_post(path, offer_payload(facility, 4, "nearby-other"))

        refute response.status == 429
        refute response.status == 500
      end

      get_response =
        conn
        |> put_req_header("x-forwarded-for", ip)
        |> get("/api/negotiations")

      refute get_response.status == 429
    end

    test "does not rate-limit other endpoints or methods", %{conn: conn} do
      put_rate_limit(1)
      facility = agreed_facility()
      booking = booking_fixture(facility, %{caller_fingerprint: "other-endpoints-agent"})
      ip = "203.0.113.13"

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> json_api_post(
               "/api/negotiations",
               offer_payload(facility, 2, "other-endpoints-one")
             )
             |> Map.get(:status) == 201

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> json_api_post(
               "/api/negotiations",
               offer_payload(facility, 3, "other-endpoints-two")
             )
             |> Map.get(:status) == 429

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> get("/api/facilities")
             |> Map.get(:status) == 200

      patch_payload = %{data: %{type: "booking", id: booking.id, attributes: %{}}}

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> put_req_header("content-type", @json_api)
             |> put_req_header("accept", @json_api)
             |> patch("/api/bookings/#{booking.id}/confirm", Jason.encode!(patch_payload))
             |> Map.get(:status) == 200

      assert conn
             |> put_req_header("x-forwarded-for", ip)
             |> get("/healthz")
             |> Map.get(:status) == 200
    end
  end

  describe "client IP extraction" do
    test "uses the first valid x-forwarded-for hop and falls back safely" do
      conn = Plug.Test.conn(:post, "/api/negotiations")
      assert RateLimitPlug.client_ip(conn) == "127.0.0.1"

      conn = put_req_header(conn, "x-forwarded-for", "203.0.113.7, 10.0.0.1")
      assert RateLimitPlug.client_ip(conn) == "203.0.113.7"

      conn = put_req_header(conn, "x-forwarded-for", " 2001:DB8::1 , 10.0.0.1")
      assert RateLimitPlug.client_ip(conn) == "2001:db8::1"

      conn = put_req_header(conn, "x-forwarded-for", "not-an-ip, 10.0.0.1")
      assert RateLimitPlug.client_ip(conn) == "127.0.0.1"

      conn = put_req_header(conn, "x-forwarded-for", "")
      assert RateLimitPlug.client_ip(conn) == "127.0.0.1"

      conn = put_req_header(conn, "x-forwarded-for", String.duplicate("1", 2048))
      assert RateLimitPlug.client_ip(conn) == "127.0.0.1"
    end

    test "falls back to remote_ip when x-forwarded-for is duplicated" do
      conn = Plug.Test.conn(:post, "/api/negotiations")
      conn = put_req_header(conn, "x-forwarded-for", "203.0.113.7")

      conn = %{
        conn
        | req_headers: [{"x-forwarded-for", "203.0.113.8"} | conn.req_headers]
      }

      assert RateLimitPlug.client_ip(conn) == "127.0.0.1"
    end
  end

  describe "NegotiationRateLimit" do
    test "fixed windows reset cleanly and deny with retry-after" do
      assert {:allow, 1} = NegotiationRateLimit.hit("203.0.113.50", 2, 60_000, 0)
      assert {:allow, 2} = NegotiationRateLimit.hit("203.0.113.50", 2, 60_000, 0)
      assert {:deny, 60} = NegotiationRateLimit.hit("203.0.113.50", 2, 60_000, 0)
      assert {:allow, 1} = NegotiationRateLimit.hit("203.0.113.50", 2, 60_000, 60_000)
    end

    test "negative monotonic clock values report retry-after within the active window" do
      assert {:allow, 1} = NegotiationRateLimit.hit("negative-clock", 1, 60_000, -30_000)
      assert {:deny, 30} = NegotiationRateLimit.hit("negative-clock", 1, 60_000, -30_000)
      assert {:deny, 1} = NegotiationRateLimit.hit("negative-clock", 1, 60_000, -1)
      assert {:allow, 1} = NegotiationRateLimit.hit("negative-clock", 1, 60_000, 0)
    end

    test "concurrent requests cannot overshoot the limit" do
      put_rate_limit(5)

      results =
        1..25
        |> Task.async_stream(
          fn _ ->
            conn =
              Plug.Test.conn(:post, "/api/negotiations")
              |> put_req_header("x-forwarded-for", "203.0.113.60")

            RateLimitPlug.call(conn, RateLimitPlug.init([]))
          end,
          max_concurrency: 25,
          timeout: 5_000
        )
        |> Enum.map(fn {:ok, conn} -> conn end)

      assert Enum.count(results, &(&1.status == nil)) == 5
      assert Enum.count(results, &(&1.status == 429 and &1.halted)) == 20
    end
  end

  defp agreed_facility do
    facility_fixture(%{
      listed_hourly_rate: Decimal.new("100.00"),
      cancellation_policy: :non_refundable,
      min_acceptable_rate: @hidden_floor
    })
  end

  defp path_variants do
    [
      "/api/negotiations/",
      "/api//negotiations",
      "/api/%6eegotiations",
      "/api/json/negotiations"
    ]
  end

  defp put_rate_limit(limit) do
    now_ms = System.monotonic_time(:millisecond)

    remaining_ms = fn window_ms ->
      (Integer.floor_div(now_ms, window_ms) + 1) * window_ms - now_ms
    end

    # Pick a large window whose current bucket has ample time left so the
    # integration test never straddles a fixed-window boundary.
    window_ms =
      [3_600_000, 3_540_000, 3_480_000, 3_420_000, 3_360_000]
      |> Enum.find(&(remaining_ms.(&1) > 120_000))
      |> Kernel.||(abs(now_ms) + 300_000)

    Application.put_env(:ash_desk, :negotiation_rate_limit, limit: limit, window_ms: window_ms)
    NegotiationRateLimit.reset()
  end

  defp restore_rate_limit(nil), do: Application.delete_env(:ash_desk, :negotiation_rate_limit)

  defp restore_rate_limit(value),
    do: Application.put_env(:ash_desk, :negotiation_rate_limit, value)

  defp offer_payload(facility, offset_days, fingerprint) do
    %{
      data: %{
        facility_id: facility.id,
        start_time:
          DateTime.utc_now()
          |> DateTime.add(offset_days, :day)
          |> DateTime.truncate(:second)
          |> DateTime.to_iso8601(),
        hours: 2,
        max_budget: "200.00",
        include_flexible_cancellation: false,
        caller_fingerprint: fingerprint
      }
    }
  end

  defp json_api_post(conn, path, payload) do
    conn
    |> put_req_header("content-type", @json_api)
    |> put_req_header("accept", @json_api)
    |> post(path, Jason.encode!(payload))
  end
end
