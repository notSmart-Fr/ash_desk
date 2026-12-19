defmodule AshDeskWeb.DiscoveryControllerTest do
  @moduledoc """
  Tests the Markdown discovery endpoints `GET /.well-known/search` and
  `GET /llms.txt`.
  """

  use AshDeskWeb.ConnCase, async: false

  import AshDesk.Fixtures

  alias AshDesk.BookingDomain.Facility

  @hidden_floor Decimal.new("71.23")

  test "GET /llms.txt returns a plain-text Markdown index with no private fields", %{conn: conn} do
    conn = get(conn, "/llms.txt")

    assert conn.status == 200
    [content_type] = get_resp_header(conn, "content-type")
    assert content_type == "text/plain; charset=utf-8"

    body = conn.resp_body
    assert body =~ "# AshDesk"
    assert body =~ "/.well-known/search"
    assert body =~ "/agent-manifest.json"
    assert body =~ "/ash_desk.network.json"
    assert body =~ "/links.json"
    assert body =~ "/actions.js"
    assert body =~ "/runtime/"
    assert body =~ "/api/facilities"
    assert body =~ "/api/bookings/:id/status"
    assert body =~ "/api/negotiations"
    assert body =~ "Negotiation flow"
    assert body =~ "Privacy"
    assert body =~ "deterministic"

    refute body =~ "min_acceptable_rate"
    refute body =~ "caller_fingerprint"
  end

  test "GET /.well-known/search lists public details and cancellation trade-offs", %{conn: conn} do
    flexible =
      facility_fixture(%{
        name: "Amber Studio",
        category: "Studio",
        listed_hourly_rate: Decimal.new("120.00"),
        cancellation_policy: :flexible_24h,
        cancellation_premium: Decimal.new("0.25"),
        min_acceptable_rate: @hidden_floor
      })

    non_refundable =
      facility_fixture(%{
        name: "Birch Loft",
        category: "Loft",
        listed_hourly_rate: Decimal.new("80.00"),
        cancellation_policy: :non_refundable,
        cancellation_premium: Decimal.new("0"),
        min_acceptable_rate: @hidden_floor
      })

    conn = get(conn, "/.well-known/search")

    assert conn.status == 200
    [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "text/markdown"
    assert content_type =~ "charset=utf-8"
    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

    body = conn.resp_body
    assert body =~ "# AshDesk facility search"
    assert body =~ "2 matching facilities."

    # Deterministic ordering: name ascending.
    assert :binary.match(body, "## Amber Studio") |> elem(0) <
             :binary.match(body, "## Birch Loft") |> elem(0)

    assert body =~ flexible.id
    assert body =~ "category: Studio"
    assert body =~ "required tier: standard"
    assert body =~ "capacity: 8"
    assert body =~ "listed hourly rate: $120.00"
    assert body =~ "cancellation policy: flexible_24h"
    assert body =~ "cancellation premium: 0.25"
    assert body =~ "- standard non-refundable hourly rate: $120.00"
    assert body =~ "- flexible 24h hourly rate: $150.00"

    assert body =~ non_refundable.id
    assert body =~ "listed hourly rate: $80.00"
    assert body =~ "cancellation policy: non_refundable"
    assert body =~ "- standard non-refundable hourly rate: $80.00"
    assert body =~ "- flexible 24h hourly rate: not offered"

    refute body =~ "min_acceptable_rate"
    refute body =~ "caller_fingerprint"
    refute body =~ "71.23"
  end

  test "GET /.well-known/search filters case-insensitively over public text fields", %{conn: conn} do
    flexible =
      facility_fixture(%{
        name: "Amber Studio",
        category: "Studio",
        required_tier: :standard,
        cancellation_policy: :flexible_24h,
        cancellation_premium: Decimal.new("0.10"),
        min_acceptable_rate: @hidden_floor
      })

    pro =
      facility_fixture(%{
        name: "Birch Loft",
        category: "Loft",
        required_tier: :pro,
        cancellation_policy: :non_refundable,
        min_acceptable_rate: @hidden_floor
      })

    # Blank q returns every facility.
    for path <- ["/.well-known/search", "/.well-known/search?q=", "/.well-known/search?q=%20%20"] do
      body = conn |> get(path) |> response(200)
      assert body =~ flexible.id
      assert body =~ pro.id
    end

    # A non-string q parameter falls back to an unfiltered listing.
    body = conn |> get("/.well-known/search?q[x]=y") |> response(200)
    assert body =~ flexible.id
    assert body =~ pro.id
    assert body =~ "# AshDesk facility search"

    # Name / category match, case-insensitive.
    body = conn |> get("/.well-known/search?q=%20STUDIO%20") |> response(200)
    assert body =~ flexible.id
    refute body =~ pro.id

    # Required tier match.
    body = conn |> get("/.well-known/search?q=Pro") |> response(200)
    assert body =~ pro.id
    refute body =~ flexible.id

    # Cancellation policy match.
    body = conn |> get("/.well-known/search?q=flexible_24h") |> response(200)
    assert body =~ flexible.id
    refute body =~ pro.id

    # No matches.
    body = conn |> get("/.well-known/search?q=zzzz-no-such-facility") |> response(200)
    assert body =~ "No matching facilities."
    refute body =~ flexible.id
    refute body =~ pro.id
  end

  test "GET /.well-known/search only selects public listing attributes", %{conn: conn} do
    facility_fixture(%{
      name: "Public Fields Only",
      listed_hourly_rate: Decimal.new("99.00"),
      min_acceptable_rate: @hidden_floor
    })

    body = conn |> get("/.well-known/search?q=public%20fields%20only") |> response(200)

    assert body =~ "Public Fields Only"
    refute body =~ "71.23"
    refute body =~ "min_acceptable_rate"

    # Reading as an anonymous actor never exposes the hidden floor column.
    {:ok, facilities} = Ash.read(Facility, actor: nil)
    public_facility = Enum.find(facilities, &(&1.name == "Public Fields Only"))
    refute inspect(public_facility) =~ "71.23"
    refute match?(%Decimal{}, Map.get(public_facility, :min_acceptable_rate))
  end
end
