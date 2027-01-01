# Discovery Endpoints (GET /.well-known/search, GET /llms.txt)

<cite>
**Referenced Files in This Document**
- [discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [negotiation_rate_limit.ex](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Project Structure](#project-structure)
3. [Core Components](#core-components)
4. [Architecture Overview](#architecture-overview)
5. [Detailed Component Analysis](#detailed-component-analysis)
6. [Dependency Analysis](#dependency-analysis)
7. [Performance Considerations](#performance-considerations)
8. [Troubleshooting Guide](#troubleshooting-guide)
9. [Conclusion](#conclusion)

## Introduction

This document describes two Markdown-based discovery endpoints that expose public booking-facility data directly through plain HTTP, intended for use by automated agents and browser tooling:

- `GET /.well-known/search` — returns a Markdown list of facilities with their public pricing, capacity, tier requirement, cancellation policy, and cancellation trade-off details. It supports an optional `q` query parameter for text-based filtering.
- `GET /llms.txt` — returns a plain-text Markdown index covering AshDesk's capabilities, assets, API surface, negotiation flow, and privacy statement.

Both routes are registered under the unscoped root `"/"` block of `AshDeskWeb.Router`, which does **not** pipe the `:api` pipeline. Consequently they bypass `AshDeskWeb.Plugs.NegotiationRateLimit` entirely and never consume per-IP budget against `POST /api/negotiations`. The JSON:API surface is mounted separately under `"/api/json"` and `"/api"`, where rate limiting applies. Only public listing attributes are ever selected or rendered; internal thresholds such as `min_acceptable_rate` and caller identifiers such as `caller_fingerprint` are never surfaced.

## Project Structure

The discovery endpoints are implemented in a single controller module and wired into the router under the unscoped `/` route table. An agentic CORS plug adds permissive preflight support for `.well-known/*` paths (and other agent static assets). Tests validate content types, headers, filtering, sorting, and the absence of private fields.

```mermaid
graph TB
    subgraph "Router (root scope)"
        R1[".well-known/search -> search"]
        R2["/llms.txt -> llms"]
    end

    subgraph "DiscoveryController"
        S["search(conn, params)"]
        NQ["normalize_query/1"]
        FQ["filter_by_query/2"]
        SF["sort_facilities/1"]
        RS["render_search/2"]
        RF["render_facility/1"]
        CL["cancellation_lines/3"]
        FA["format_amount/1"]
        FR["format_ratio/1"]
    end

    subgraph "Data Layer"
        FAC["Facility resource (Ash)"]
    end

    subgraph "Plugs"
        CORS["AgenticCors plug"]
        NRL["NegotiationRateLimit - NOT piped here"]
    end

    R1 --> S
    R2 --> LLMS["llms(conn, _params)"]
    S --> NQ
    S --> FAC
    FAC --> FQ
    FQ --> SF
    SF --> RS
    RS --> RF
    RF --> CL
    RF --> FA
    RF --> FR
    CORS -. "covers /.well-known/" .-> R1
    NRL -. "only under :api" .-> R1
```

**Diagram sources**
- [router.ex:13-50](file://lib/ash_desk_web/router.ex#L13-L50)
- [negotiation_rate_limit.ex:1-22](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L22)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [discovery_controller.ex:1-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L200)

**Section sources**
- [router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [discovery_controller.ex:1-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L200)

## Core Components

### Routes Registered Under "/"

`AshDeskWeb.Router` declares two `get` handlers inside a top-level `scope "/", AshDeskWeb do` block that has no `pipe_through`:

| Route | Handler | Purpose |
| --- | --- | --- |
| `GET /.well-known/search` | `DiscoveryController.search/2` | Facility search returning Markdown bodies |
| `GET /llms.txt` | `DiscoveryController.llms/2` | Capability and endpoint index |

A second `scope "/", AshDeskWeb do` block registers the live dashboard page (`ScheduleBoardLive`) under the same root, confirming both discovery endpoints and the UI live view share the unauthenticated root namespace. The JSON:API surface is isolated in its own scopes (`"/api/json"` and `"/api"`), each piping through `:api` — whose pipeline starts with `plug AshDeskWeb.Plugs.NegotiationRateLimit` before accepting JSON. Because the discovery routes live outside those scopes, they cannot be matched by the limiter's path comparison at all.

**Section sources**
- [router.ex:13-15](file://lib/ash_desk_web/router.ex#L13-L15)
- [router.ex:43-50](file://lib/ash_desk_web/router.ex#L43-L50)
- [router.ex:22-39](file://lib/ash_desk_web/router.ex#L22-L39)

### Controller Module Responsibilities

`DiscoveryController` exposes three documented responsibilities:

- `GET /.well-known/search` returns human- and agent-readable facility listings including public pricing and cancellation trade-offs.
- `GET /llms.txt` returns an index of AshDesk capabilities and endpoints.
- Only public listing attributes are selected and rendered, and internal pricing thresholds plus caller identifiers are never touched.

The module defines a whitelist `@public_fields` that pins exactly the columns fetched from `Facility`: `id`, `name`, `category`, `listed_hourly_rate`, `capacity`, `required_tier`, `cancellation_policy`, and `cancellation_premium`.

**Section sources**
- [discovery_controller.ex:1-30](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L30)

## Architecture Overview

The request flow for the search endpoint proceeds through normalization, selection, querying, filtering, deterministic sorting, and rendering. The CORS plug injects an `Access-Control-Allow-Origin: *` header for every response on covered paths, and returns `204` for `OPTIONS` preflights. Crucially, neither route is subject to `NegotiationRateLimit` because it only matches the exact methods and decoded segments of `POST /api/negotiations` (or `/api/json/negotiations`), and the discovery paths live in separate, unscoped router blocks.

```mermaid
sequenceDiagram
    participant Client as "Agent / Browser"
    participant Router as "AshDeskWeb.Router (root scope)"
    participant Ctrl as "DiscoveryController.search"
    participant Qry as "Ash.Query.select + read"
    participant Filter as "filter_by_query"
    participant Sort as "sort_facilities"
    participant Rend as "render_search + render_facility"
    participant CORS as "AgenticCors plug"
    participant NRL as "NegotiationRateLimit - skipped"

    Client->>Router: GET /.well-known/search?q=...
    Router-->>Ctrl: dispatch :search
    Ctrl->>Ctrl: normalize_query(Map.get(params, "q", ""))
    Ctrl->>Qry: select(@public_fields) + actor: nil
    Qry-->>Ctrl: Facility records
    Ctrl->>Filter: Enum.filter over name, category, required_tier, cancellation_policy
    Filter-->>Ctrl: filtered list
    Ctrl->>Sort: Enum.sort_by {String.downcase(name), name, id}
    Sort-->>Ctrl: ordered list
    Ctrl->>Rend: render_search(q, facilities)
    Rend-->>Ctrl: iodata body
    Ctrl->>CORS: put_resp_content_type("text/markdown")
    Ctrl->>Client: 200 + markdown body (+ access-control-allow-origin)
    Note over NRL,Router: NegotiationRateLimit not piped for this scope

    Note over CORS,Client: OPTIONS preflight -> 204 + Allow-Methods, Allow-Headers, Max-Age
```

**Diagram sources**
- [router.ex:13-50](file://lib/ash_desk_web/router.ex#L13-L50)
- [discovery_controller.ex:32-62](file://lib/ash_desk_web/controllers/discovery_controller.ex#L32-L62)
- [discovery_controller.ex:64-88](file://lib/ash_desk_web/controllers/discovery_controller.ex#L64-L88)
- [discovery_controller.ex:90-108](file://lib/ash_desk_web/controllers/discovery_controller.ex#L90-L108)
- [agentic_cors.ex:22-52](file://lib/ash_desk_web/plugs/agentic_cors.ex#L22-L52)
- [negotiation_rate_limit.ex:19-62](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L19-L62)

## Detailed Component Analysis

### Rate-Limit Scope Boundary

`NegotiationRateLimit` only acts when both conditions hold: the HTTP method equals `POST` and the decoded path segments equal `[["api", "negotiations"], ["api", "json", "negotiations"]]`. The discovery routes are `GET` requests hitting `/`.well-known/search` and `/llms.txt`, so even if they were accidentally placed under the `:api` pipeline they would still pass through untouched. Placing them under the bare root scope additionally ensures no future addition to that pipeline can affect them without an explicit opt-in.

Because these endpoints do not participate in the bucket keyed by client IP, calls to them do not increase the request count observed by `NegotiationRateLimit.hit/4` and therefore never risk causing a `429 Too many requests` on `POST /api/negotiations`.

**Section sources**
- [router.ex:13-50](file://lib/ash_desk_web/router.ex#L13-L50)
- [negotiation_rate_limit.ex:19-62](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L19-L62)

### GET /.well-known/search

#### Query Parameter Normalization (`normalize_query/1`)

| Input type | Result |
| --- | --- |
| Binary (string) value | Whitespace-trimmed string via `String.trim/1` |
| Any non-binary value (e.g. map like `[x: "y"]`) | Empty binary `""` |

Because Phoenix parses `?q[x]=y` into a nested map, `normalize_query/1` intentionally treats it as empty, making the endpoint fall back to an **unfiltered** full listing rather than erroring. Blank strings (including URLs where `q=` is present with no value) also normalize to `""`, which is the sentinel meaning "no filter".

#### Filtering Logic (`filter_by_query/2`)

When the normalized query is empty, the facilities list is returned unchanged (fast path). Otherwise the function lowercases the needle once and filters each facility by checking whether the lowered needle appears as a substring in any of four public text fields: `name`, `category`, `to_string(required_tier)`, and `to_string(cancellation_policy)`. All matches are inclusive (any field matching passes). Case-insensitive substring semantics apply uniformly across all four fields.

#### Deterministic Sort Order (`sort_facilities/1`)

Results are sorted using `Enum.sort_by` with the key tuple `{String.downcase(facility.name), facility.name, facility.id}`. This yields a predictable order: case-insensitive name ascending first, then original-case name as a tiebreaker, then numeric ID last, ensuring stable ordering even when names collide.

#### Rendering (`render_search/2` and `render_facility/1`)

`render_search/2` produces an iolist and flattens it into a binary. Its structure is:

- Title heading: `# AshDesk facility search`
- Optional blank line followed by `Query: <original q>` only when the normalized query is non-empty
- Match count line: `<N> matching facilities.`
- One `## {name}` block per facility produced by `render_facility/1`, separated by newlines.

Each facility block begins with `## {name}`, followed by a blank line and `- key: value` lines for `id`, `name`, `category`, `required tier`, `capacity`, `listed hourly rate`, `cancellation policy`, and `cancellation premium`. These keys mirror the `@public_fields` whitelist.

#### Money and Ratio Formatting

- `format_amount/1` handles `%Decimal{}` values: rounds half-up to exactly two decimal places, normalizes to a string, pads fractional digits to two, and prefixes a leading `$`. Examples include `$120.00` and `$80.00`.
- `format_ratio/1` normalizes the percentage premium through `Decimal.normalize()` and serializes it, producing values such as `0.25` without trailing zeros.

#### Cancellation Block Output (`cancellation_lines/3`)

Two clauses handle cancellation rendering based on the `cancellation_policy` atom:

- For `:flexible_24h`: the flexible hourly rate is computed as `listed_hourly_rate × (1 + cancellation_premium)` and formatted as money. The output includes `- standard non-refundable hourly rate: $X`, `- flexible 24h hourly rate: $Y`, and a `- cancellation trade-off:` summary line describing both rates and the multiplier `(1 + premium)`.
- For any other policy (notably `:non_refundable`): the output includes `- standard non-refundable hourly rate: $X`, `- flexible 24h hourly rate: not offered`, and a `- cancellation trade-off:` line stating only the standard non-refundable rate is available.

#### Empty Result Body

When zero facilities match, `render_search/2` returns exactly:

```
# AshDesk facility search

No matching facilities.
```

This literal is asserted verbatim by tests.

#### Response Headers

The handler calls `put_resp_content_type("text/markdown")` and sends a `200` with the rendered body. The agentic CORS plug additionally sets `access-control-allow-origin: *` for every response because the path begins with `/`.

**Section sources**
- [discovery_controller.ex:32-108](file://lib/ash_desk_web/controllers/discovery_controller.ex#L32-L108)
- [discovery_controller.ex:110-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L110-L200)
- [discovery_controller_test.exs:14-173](file://test/ash_desk_web/discovery_controller_test.exs#L14-L173)

### GET /llms.txt

#### Plain-Text Index Shape

The `llms/2` handler sets `Content-Type: text/plain` and returns the string produced by `llms_text/0`. Assertions confirm the following sections must be present:

| Section | Asserted Presence |
| --- | --- |
| Title `# AshDesk` | Yes |
| Discovery entries (`/.well-known/search`, `/llms.txt`) | Yes |
| Agent assets manifest (`/agent-manifest.json`) | Yes |
| Agent network (`/ash_desk.network.json`) | Yes |
| Links (`/links.json`) | Yes |
| Actions registration (`/actions.js`) | Yes |
| Universal bridge (`/universal-bridge.js`) | Yes |
| Runtime asset (`/runtime/`) | Yes |
| API surface (`/api/facilities`, `/api/bookings/:id/status`, `/api/negotiations`) | Yes |
| Negotiation flow steps (`Negotiation flow`) | Yes |
| Privacy statement (`Privacy`) | Yes |
| Determinism note | Yes |

The method body also asserts that neither `min_acceptable_rate` nor `caller_fingerprint` appear anywhere in the document.

**Section sources**
- [discovery_controller.ex:12-29](file://lib/ash_desk_web/controllers/discovery_controller.ex#L12-L29)
- [discovery_controller.ex:63-67](file://lib/ash_desk_web/controllers/discovery_controller.ex#L63-L67)
- [discovery_controller.ex:168-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L168-L200)
- [discovery_controller_test.exs:14-45](file://test/ash_desk_web/discovery_controller_test.exs#L14-L45)

### Agentic CORS Plug Behavior

The `AgenticCors` plug adds permissive cross-origin behavior for these discovery paths. It covers exact matches for `/agent-manifest.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js`; network-descriptor patterns matching `/<name>.network.json`; and any path beginning with `/.well-known/`.

For those paths:

- Every response receives `Access-Control-Allow-Origin: *`.
- `OPTIONS` preflight requests return `204 No Content` with `Access-Control-Allow-Methods: GET, HEAD, OPTIONS`, `Access-Control-Allow-Headers: Content-Type`, and `Access-Control-Max-Age: 86400`, then halt further processing.
- Other methods are left untouched.
- All other paths, including `/api/*` and `/`, are unmodified.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

## Dependency Analysis

```mermaid
flowchart TD
    A["DiscoveryController.search"] --> B["normalize_query/1"]
    A --> C["Ash.Query.select(@public_fields)"]
    C --> D["Ash.read!(actor: nil)"]
    D --> E["filter_by_query/2"]
    E --> F{"q == ''?"}
    F -->|Yes| G["return unchanged"]
    F -->|No| H["substring match over name, category, required_tier, cancellation_policy"]
    E --> I["sort_facilities/1"]
    I --> J["render_search/2"]
    J --> K["render_facility/1"]
    K --> L["cancellation_lines/3"]
    L --> M[":flexible_24h branch"]
    L --> N["default branch"]
    K --> O["format_amount/1 + format_ratio/1"]
    A --> P["put_resp_content_type('text/markdown') + send_resp(200)"]
    P --> Q["AgenticCors sets Access-Control-Allow-Origin: *"]
    P --> R["NegotiationRateLimit not piped - no per-IP bucket consumed"]
```

**Diagram sources**
- [discovery_controller.ex:32-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L32-L200)
- [agentic_cors.ex:22-52](file://lib/ash_desk_web/plugs/agentic_cors.ex#L22-L52)
- [negotiation_rate_limit.ex:19-62](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L19-L62)

**Section sources**
- [discovery_controller.ex:32-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L32-L200)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [negotiation_rate_limit.ex:1-148](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L148)

## Performance Considerations

- **Column selection limits memory**: `@public_fields` selects exactly eight columns, preventing accidental loading of hidden columns like `min_acceptable_rate`.
- **Single pass filter-and-sort**: Facilities are loaded once with `Ash.read!` and then filtered and sorted in process, avoiding extra database round trips.
- **Fast-path empty query**: When `q` normalizes to `""`, `filter_by_query/2` short-circuits without lowercasing or substring scanning.
- **Single needle lowercase**: The query needle is lowercased once per call and reused across all facilities, minimizing repeated conversions.
- **Deterministic sort uses tuples**: Sorting by a compound tuple avoids secondary comparison overhead within the underlying sorter.
- **iodata rendering**: `render_search/2` accumulates fragments as iodata and converts once, avoiding intermediate binary copies.
- **No rate-limit contention**: Because the routes live outside the `:api` scope, discovery traffic never touches the fixed-window bucket used by `POST /api/negotiations`, preserving negotiation throughput under load.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Common Request Patterns and Expected Outcomes

| Request | Expected result |
| --- | --- |
| `GET /.well-known/search` (no `q`) | Returns all facilities, `2 matching facilities.`-style count, no `Query:` line |
| `GET /.well-known/search?q=` | Same as no `q`; unfiltered listing |
| `GET /.well-known/search?q=%20%20` | Blank after trimming; unfiltered listing |
| `GET /.well-known/search?q[x]=y` | Non-string `q` falls back to unfiltered listing |
| `GET /.well-known/search?q=studio` | Case-insensitive partial match against `name`, `category`, `required_tier`, `cancellation_policy` |
| `GET /.well-known/search?q=Pro` | Matches `required_tier: pro` |
| `GET /.well-known/search?q=flexible_24h` | Matches `cancellation_policy: flexible_24h` |
| `GET /.well-known/search?q=zzzz-no-such-facility` | Exactly `No matching facilities.` sentinel body |

### Exact Sentinels and Assertions

- **Empty-result body**: exactly `# AshDesk facility search\n\nNo matching facilities.\n`
- **Content-Type for search**: `text/markdown` with `charset=utf-8`
- **Content-Type for llms**: `text/plain; charset=utf-8`
- **Preflight header**: `Access-Control-Allow-Origin: *`
- **Forbidden content in both responses**: `min_acceptable_rate` and `caller_fingerprint`

### Validation Reference

The test suite confirms all of the above behaviors: filtering across four public fields, case-insensitive partial matches, non-string `q` fallback, deterministic alphabetical ordering, money formatting to two decimals, premium ratios, cancellation premium computation, and the strict empty-result sentinel.

**Section sources**
- [discovery_controller_test.exs:14-173](file://test/ash_desk_web/discovery_controller_test.exs#L14-L173)
- [discovery_controller.ex:32-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L32-L200)
- [agentic_cors.ex:22-52](file://lib/ash_desk_web/plugs/agentic_cors.ex#L22-L52)

## Conclusion

The two discovery endpoints provide a small, deterministic, Markdown-oriented public interface for agents to enumerate facilities and locate AshDesk resources without touching authentication or private pricing data. They are registered under the unscoped root `/` block of `AshDeskWeb.Router`, deliberately outside the `:api` scope that pipes through `NegotiationRateLimit`; as a result, every call to `GET /.well-known/search` and `GET /llms.txt` bypasses per-IP rate limiting and never consumes budget against `POST /api/negotiations`. `GET /.well-known/search` offers precise, case-insensitive text filtering over four public fields, deterministic alphabetical-plus-ID ordering, well-formed monetary formatting, and accurate cancellation trade-off blocks. `GET /llms.txt` acts as a complete, assertion-backed inventory of capabilities, assets, API surface, negotiation flow steps, and privacy statements. Both live alongside the unauthenticated Live Dashboard page under the same root scope while the JSON:API remains safely isolated under `/api/json` and `/api`, and the agentic CORS plug ensures cross-origin agent usage from browsers and MCP runtimes.

[No sources needed since this section summarizes without analyzing specific files]