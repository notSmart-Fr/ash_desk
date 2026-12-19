defmodule AshDeskWeb.DiscoveryController do
  @moduledoc """
  Markdown discovery endpoints backed directly by the public Ash reads.

  * `GET /.well-known/search` - human and agent readable facility listing with
    public pricing and cancellation trade-offs.
  * `GET /llms.txt` - index of AshDesk capabilities and endpoints.

  Only public listing attributes are selected and rendered. Internal pricing
  thresholds and caller identifiers are never touched here.
  """

  use AshDeskWeb, :controller

  alias AshDesk.BookingDomain.Facility

  @public_fields [
    :id,
    :name,
    :category,
    :listed_hourly_rate,
    :capacity,
    :required_tier,
    :cancellation_policy,
    :cancellation_premium
  ]

  def search(conn, params) do
    q = normalize_query(Map.get(params, "q", ""))

    facilities =
      Facility
      |> Ash.Query.select(@public_fields)
      |> Ash.read!(actor: nil)
      |> filter_by_query(q)
      |> sort_facilities()

    body = render_search(q, facilities)

    conn
    |> put_resp_content_type("text/markdown")
    |> send_resp(200, body)
  end

  def llms(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(200, llms_text())
  end

  defp normalize_query(value) when is_binary(value), do: String.trim(value)
  defp normalize_query(_value), do: ""

  defp filter_by_query(facilities, ""), do: facilities

  defp filter_by_query(facilities, q) do
    needle = String.downcase(q)

    Enum.filter(facilities, fn facility ->
      [
        facility.name,
        facility.category,
        to_string(facility.required_tier),
        to_string(facility.cancellation_policy)
      ]
      |> Enum.any?(fn value ->
        value |> to_string() |> String.downcase() |> String.contains?(needle)
      end)
    end)
  end

  defp sort_facilities(facilities) do
    Enum.sort_by(facilities, fn facility ->
      {String.downcase(facility.name), facility.name, facility.id}
    end)
  end

  defp render_search(_q, []) do
    "# AshDesk facility search\n\nNo matching facilities.\n"
  end

  defp render_search(q, facilities) do
    query_block = if q == "", do: "", else: "Query: #{q}\n\n"

    [
      "# AshDesk facility search\n\n",
      query_block,
      "#{length(facilities)} matching facilities.\n\n",
      Enum.map_join(facilities, "\n", &render_facility/1)
    ]
    |> IO.iodata_to_binary()
  end

  defp render_facility(facility) do
    listed = format_amount(facility.listed_hourly_rate)
    premium = facility.cancellation_premium || Decimal.new(0)

    lines =
      [
        "## #{facility.name}",
        "",
        "- id: #{facility.id}",
        "- name: #{facility.name}",
        "- category: #{facility.category}",
        "- required tier: #{facility.required_tier}",
        "- capacity: #{facility.capacity}",
        "- listed hourly rate: #{listed}",
        "- cancellation policy: #{facility.cancellation_policy}",
        "- cancellation premium: #{format_ratio(premium)}"
      ] ++ cancellation_lines(facility, listed, premium)

    Enum.join(lines, "\n") <> "\n"
  end

  defp cancellation_lines(%{cancellation_policy: :flexible_24h} = facility, listed, premium) do
    flexible_rate =
      facility.listed_hourly_rate
      |> Decimal.mult(Decimal.add(1, premium))
      |> format_amount()

    [
      "- standard non-refundable hourly rate: #{listed}",
      "- flexible 24h hourly rate: #{flexible_rate}",
      "- cancellation trade-off: non-refundable is #{listed} per hour; flexible 24h cancellation is #{flexible_rate} per hour (listed rate times 1 + #{format_ratio(premium)})."
    ]
  end

  defp cancellation_lines(_facility, listed, _premium) do
    [
      "- standard non-refundable hourly rate: #{listed}",
      "- flexible 24h hourly rate: not offered",
      "- cancellation trade-off: only the standard non-refundable rate of #{listed} per hour is available."
    ]
  end

  defp format_amount(%Decimal{} = value) do
    value
    |> Decimal.round(2, :half_up)
    |> Decimal.to_string(:normal)
    |> pad_cents()
    |> then(&("$" <> &1))
  end

  defp pad_cents(string) do
    case String.split(string, ".") do
      [integer] ->
        integer <> ".00"

      [integer, fraction] ->
        integer <> "." <> String.pad_trailing(String.slice(fraction, 0, 2), 2, "0")
    end
  end

  defp format_ratio(%Decimal{} = value) do
    value |> Decimal.normalize() |> Decimal.to_string(:normal)
  end

  defp llms_text do
    """
    # AshDesk

    AshDesk is a booking system for bookable facilities such as studios and rooms.

    ## Discovery

    - Facility search: `GET /.well-known/search` returns Markdown with each facility's public details, standard non-refundable hourly rate and available cancellation options. Add `?q=` to filter by name, category, required tier or cancellation policy.
    - Index: `GET /llms.txt` is this document.

    ## Agent assets

    - Agent manifest: `GET /agent-manifest.json`
    - Agent network: `GET /ash_desk.network.json`
    - Links: `GET /links.json`
    - Browser actions: `GET /actions.js` registers the tools `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking` and `cancel_booking`.
    - Universal bridge: `GET /universal-bridge.js` is a standalone module that loads the manifest and actions and registers them with the Cognizant runtime and Chrome WebMCP when available.
    - Agent facts card: `GET /.well-known/agent-facts.json` is a NANDA Agent Facts Card describing the public tools and endpoints.
    - MCP descriptor: `GET /agent-mcp.json` describes the published agent MCP binding.
    - Runtime: `/runtime/` contains the static agentic web runtime.

    ## API

    - `GET /api/facilities` lists public facility listings as JSON:API.
    - `GET /api/bookings/:id/status` returns a booking's `id`, `status` and `expires_at`.
    - `PATCH /api/bookings/:id/confirm` confirms a pending booking that has not expired.
    - `PATCH /api/bookings/:id/cancel` cancels a pending or confirmed booking.
    - `POST /api/negotiations` submits an offer for a facility slot.

    ## Negotiation flow

    1. Discover facilities with `GET /api/facilities` or `GET /.well-known/search`.
    2. Submit an offer with `facility_id`, `start_time`, `hours`, `max_budget`, `include_flexible_cancellation` and a caller identifier.
    3. The arbiter is deterministic and compares the caller's budget with the facility's pricing rules. An accepted offer returns the agreed hourly rate, total price, cancellation policy, expiry, booking id and a status URL, and holds the slot as a pending booking.
    4. A rejected offer returns a generic response without revealing pricing thresholds. Repeated probing is limited per caller and facility.
    5. Check `GET /api/bookings/:id/status`, then confirm or cancel the pending booking before it expires.

    ## Privacy

    Only public listing data is exposed. Internal pricing thresholds and caller identifiers are never included in discovery output, static assets or API responses.
    """
  end
end
