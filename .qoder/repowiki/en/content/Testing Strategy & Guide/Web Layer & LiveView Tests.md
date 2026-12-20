# Web Layer & LiveView Tests

<cite>
**Referenced Files in This Document**
- [agentic_actions_test.exs](file://test/ash_desk_web/agentic_actions_test.exs)
- [agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
- [agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
- [schedule_board_live_test.exs](file://test/ash_desk_web/live/schedule_board_live_test.exs)
- [universal_bridge_test.exs](file://test/ash_desk_web/universal_bridge_test.exs)
- [conn_case.ex](file://test/support/conn_case.ex)
- [data_case.ex](file://test/support/data_case.ex)
- [fixtures.ex](file://test/support/fixtures.ex)
- [agentic_actions_harness.mjs](file://test/support/agentic_actions_harness.mjs)
- [test.exs](file://config/test.exs)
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

This document describes the web-layer test suite for `ash_desk`, located under `test/ash_desk_web/`. The suite is split into two families of tests:

- **HTTP-level specs** that exercise Phoenix controllers and static assets via `Phoenix.ConnTest` (for example `GET /api/bookings/:id/status` and discovery endpoints).
- **LiveView specs** that mount LiveViews, trigger PHX events (`confirm`, `cancel`), and assert on real-time PubSub rebroadcasting across concurrent browser sessions.

A shared connection helper (`test/support/conn_case.ex`) centralizes the Endpoint wiring, verified routes, Conn builders, headers, and cookies helpers that every spec reuses. A second shared layer (`test/support/fixtures.ex` and `test/support/data_case.ex`) provides fixture factories and the SQL sandbox owner. Two Node harnesses (`agentic_actions_harness.mjs` and `universal_bridge_harness.mjs`) are spawned from Erlang to run the JavaScript action registry against the shipped browser runtime.

The overall intent of the suite is to guarantee that generated static artifacts (`agent-manifest.json`, `ash_desk.hocon`, `links.json`, etc.) stay byte-deterministic and match what the runtime expects, that the JSON:API surfaces only public fields, that CORS is strictly scoped to agentic discovery endpoints, and that LiveView state transitions propagate bidirectionally.

[No sources needed since this section summarizes without analyzing specific files]

## Project Structure

The web test tree mirrors the production web module layout. HTTP specs sit directly under `test/ash_desk_web/`, while LiveView specs go under `test/ash_desk_web/live/`. Test support code lives under `test/support/`.

```mermaid
graph TB
    subgraph "test/ash_desk_web"
        Actions["agentic_actions_test.exs"]
        Api["agentic_api_test.exs"]
        Assets["agentic_assets_test.exs"]
        Generator["agentic_generator_test.exs"]
        BookingStatus["booking_status_api_test.exs"]
        Discovery["discovery_controller_test.exs"]
        Universal["universal_bridge_test.exs"]
        subgraph "live"
            ScheduleBoard["schedule_board_live_test.exs"]
        end
    end

    subgraph "test/support"
        ConnCase["conn_case.ex"]
        DataCase["data_case.ex"]
        Fixtures["fixtures.ex"]
        HarnessA["agentic_actions_harness.mjs"]
        HarnessU["universal_bridge_harness.mjs"]
    end

    subgraph "config"
        TestConf["config/test.exs"]
    end

    Actions --> ConnCase
    Api --> ConnCase
    Assets --> ConnCase
    Generator -.-> ConnCase
    BookingStatus --> ConnCase
    Discovery --> ConnCase
    Universal --> ConnCase
    ScheduleBoard --> ConnCase
    ConnCase --> DataCase
    ConnCase --> Fixtures
    Actions --> HarnessA
    Universal --> HarnessU
    Fixtures --> TestConf
```

**Diagram sources**
- [conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)
- [test.exs:1-62](file://config/test.exs#L1-L62)

Key structural observations:

- Every HTTP/LiveView spec calls `use AshDeskWeb.ConnCase, async: false`, which disables true parallelism so the SQL Sandbox and the single test endpoint are not contended by multiple processes.
- All database-backed tests depend on `AshDesk.Fixtures` for record creation.
- Node-driven tests additionally `Path.expand("../..", __DIR__)` to locate their harness script relative to `priv/static` or `test/support`.

**Section sources**
- [conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)
- [test.exs:1-62](file://config/test.exs#L1-L62)

## Core Components

### ConnCase — shared connection builder

`AshDeskWeb.ConnCase` is the entry point for every web spec. It combines three concerns:

| Concern | Implementation detail | Consumed by |
|---|---|---|
| Endpoint wiring | Binds `@endpoint = AshDeskWeb.Endpoint` inside the `using` macro | all web specs |
| Verified routes | Calls `use AshDeskWeb, :verified_routes` so `~p"/..."` paths compile | `schedule_board_live_test.exs`, asset specs |
| Conn conveniences | `import Plug.Conn`, `Phoenix.ConnTest`, `AshDeskWeb.ConnCase` | all web specs |

The `setup` callback starts the Ecto SQL Sandbox as an owned process and yields `{:ok, conn: Phoenix.ConnTest.build_conn()}` to each test. Note that `ConnCase` itself delegates sandbox ownership to `AshDesk.DataCase.setup_sandbox(tags)`, which opens a shared owner when the `async` tag is false — exactly the mode every spec uses.

Cookies are available through the standard `Plug.Conn`/`Phoenix.ConnTest` DSL (`put_resp_cookie/4`, `delete_resp_cookie/2`) once a spec imports `Plug.Conn`. There are no cookie-specific helpers in `ConnCase` beyond the standard library ones.

Headers are set with `put_req_header/3` and read back with `get_resp_header/2`; both appear throughout the spec suite (content-type checks, CORS validation). The `ConnCase` module deliberately does not hard-code any acceptance header, leaving `application/vnd.api+json` configuration to individual specs or the `json_api_post`/`json_api_patch` helpers defined inline in `agentic_api_test.exs`.

**Section sources**
- [conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)

### Fixtures — deterministic record factories

`AshDesk.Fixtures` provides:

- `admin_actor/0` returning `%{admin: true}` used as the actor for all writes.
- `facility_fixture(attrs \\ %{})` merging defaults (name with `System.unique_integer([:positive])`, category `Studio`, listed_hourly_rate `$100.00`, capacity 8, required_tier `standard`, non_refundable policy, cancellation_premium `0`, min_acceptable_rate `70.00`).
- `booking_fixture(facility, attrs \\ %{})` computing `start_time`, `end_time` from `hours`, defaulting agreed rate to `$90.00` and appending a unique `caller_fingerprint`.
- `offer_attempts_for(caller_fingerprint)` and `bookings_for_facility(facility)` for cross-test assertions.

Because the fixture names contain `System.unique_integer/1`, fixtures are safe across repeated runs but must be compared by ID rather than name.

**Section sources**
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

## Architecture Overview

The test suite sits outside the application runtime, driving it through either the HTTP stack or a direct in-process invocation of the generator.

```mermaid
graph TB
    subgraph "Test Process (ExUnit)"
        Specs["Web Specs"]
        Helpers["conn_case / fixtures / data_case"]
        NodeHarness["Node Harness (MJS)"]
    end

    subgraph "Phoenix Application"
        Endpoint["AshDeskWeb.Endpoint<br/>port 4002, server:false"]
        Router["Router + plugs"]
        Static["Static Asset Server"]
        Controllers["Controllers"]
        JsonApi["JsonApi Routes<br/>/api/*"]
        Live["ScheduleBoardLive"]
        Repo["Ecto Repo (Sandbox)"]
    end

    Specs --> Helpers
    Specs --> Endpoint
    Specs --> NodeHarness
    NodeHarness --> Static
    Endpoint --> Router
    Router --> Controllers
    Router --> JsonApi
    Router --> Static
    Router --> Live
    Controllers --> Repo
    JsonApi --> Repo
    Live --> Repo
```

**Diagram sources**
- [conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [test.exs:1-62](file://config/test.exs#L1-L62)
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)

The `config/test.exs` file is significant for correctness: it sets `server: false` for the Endpoint (so tests never spawn the app), pins `http.port` to `4002`, configures the Repo with `Ecto.Adapters.SQL.Sandbox`, and enables `plug_init_mode: :runtime` plus Phoenix LiveView expensive runtime checks. The `Oban.testing: :manual` setting ensures background jobs do not execute asynchronously.

**Section sources**
- [test.exs:1-62](file://config/test.exs#L1-L62)

## Detailed Component Analysis

### agentic_actions_test.exs — Node harness round-trip

This spec validates the shipped `priv/static/actions.js` and its runtime bundle in a real Node environment, because some guards (registration, schema validation, caller field name) can only be exercised at runtime.

Workflow:

```mermaid
sequenceDiagram
    participant Test as "agentic_actions_test"
    participant OS as "System.cmd node"
    participant Harness as "agentic_actions_harness.mjs"
    participant Runtime as "priv/static/runtime/actions.js"
    participant Site as "priv/static/actions.js"

    Test->>OS: System.cmd("node", harness, cd: project_root)
    OS-->>Test: {output, status}
    Test->>Test: assert File.exists?(harness)
    Test->>Test: assert status == 0
    Test->>Test: assert output =~ "HARNESS_OK"
    Note over Harness,Runtime: Harness imports runtime and site, stubs fetch/localStorage, registers actions, validates schemas, runs them, prints HARNESS_OK
```

**Diagram sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [agentic_actions_harness.mjs:1-200](file://test/support/agentic_actions_harness.mjs#L1-L200)

Key behaviors asserted:

- `assert File.exists?(@harness)` fails loudly if the harness was removed.
- `System.cmd(..., stderr_to_stdout: true)` captures Node stderr into `output`, so a crashed `require` surface in the harness also becomes a readable failure.
- On non-zero exit, `flunk("Node harness failed (exit #{status}):\\n#{output}")` dumps both the exit code and the captured stdout/stderr.
- Finally the harness must print the literal token `HARNESS_OK`.

Failure modes worth knowing: missing `node` binary raises an `ErlangError`; the `try/rescue` block catches it and converts it into a human-readable `flunk`.

**Section sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [agentic_actions_harness.mjs:1-200](file://test/support/agentic_actions_harness.mjs#L1-L200)

### agentic_api_test.exs — JSON:API negotiation and booking mutations

This spec covers `/api/facilities`, `/api/negotiations`, and the PATCH booking mutation routes. It defines two private helpers:

| Helper | Shape | Purpose |
|---|---|---|
| `json_api_post(conn, path, payload)` | adds `Content-Type: application/vnd.api+json` + `Accept`, then `post(path, Jason.encode!(payload))` | negotiates offers |
| `json_api_patch(conn, path, booking_id)` | same headers + `PATCH` with empty `{data: %{type: "booking", id: booking_id, attributes: %{}}}` body | confirm/cancel |
| `future_start()` | `DateTime.utc_now() |> add(2 days) |> truncate(:second) |> to_iso8601()` | valid future window |
| `past_start()` | same but `-2 days` | intentionally invalid past window |

Request/response contracts asserted:

| Endpoint | Request shape | Expected response | Status |
|---|---|---|---|
| `GET /api/facilities` | No body | `{"data": [...]}` list; `type: "facility"` entries | `200` |
| `POST /api/negotiations` | `{data: %{facility_id, start_time, hours, max_budget, include_flexible_cancellation, caller_fingerprint}}` | `{"status": "agreed", "agreed_rate", "agreed_rate_unit", "hours", "total_price", "cancellation_policy", "expires_at", "booking_id", "status_url"}` | `201` |
| `POST /api/negotiations` (budget rejected) | Same, low `max_budget` | `{"status": "rejected", "reason": "budget_not_accepted", "message"}` | `201` |
| `POST /api/negotiations` (invalid input) | Past `start_time` | `{"errors": [...]}` | `400` or `422` |
| `PATCH /api/bookings/:id/confirm` | Empty JSON:API doc | `{"data": %{id, type: "booking", attributes: %{status: "confirmed"}}}` | `200` |
| `PATCH /api/bookings/:id/cancel` | Empty JSON:API doc | `{"data": %{attributes: %{status: "cancelled"}}}` | `200` |
| `PATCH /api/bookings/:id/confirm` (expired offer) | Expired `expires_at` | `{"errors": [...]}` | `400`, `409`, or `422` |

Notable assertion techniques:

- Pattern-matching nested maps returned by JsonApi controllers, e.g. `assert %{\"data\" => data} = body` followed by `entry[\"attributes\"][...]` reads.
- For agreement responses, verifying `body["status_url"] == "/api/bookings/#{body["booking_id"]}/status"`.
- Post-assertion database checks with `Ash.get!(Booking, booking.id, actor: admin_actor())` confirming persisted state matches the envelope.
- Redaction asserts on the *encoded* JSON string (`raw = Jason.encode!(body); refute raw =~ ...`) rather than the decoded map, catching any key that could leak via a different serializer.

**Section sources**
- [agentic_api_test.exs:1-250](file://test/ash_desk_web/agentic_api_test.exs#L1-L250)

### agentic_assets_test.exs — static manifest and network metadata

This spec verifies five categories of behavior:

1. **Assets are served**: iterates `/agent-manifest.json`, `/ash_desk.network.json`, `/links.json`, `/actions.js`, `/runtime/actions.js`, `/bridge/action-bridge.html`, `/bridge/agent-manifest.json` and asserts `conn.status == 200`.
2. **CORS policy**: asserts `access-control-allow-origin == ["*"]` on discovery and agentic asset paths, and asserts the header is *absent* on API responses and site root. Preflight `OPTIONS` requests return `204` with `access-control-allow-methods`, `access-control-allow-headers`, and `access-control-max-age`.
3. **`agent-manifest.json` semantics**: asserts brand, `networks`, `llm_router`, `allowed_peers`, `peer_policy`, `agent_mcp` object (protocol, network, front_man, `available: false`, reason), linking protocol/imports/link_updates, exports, and deployment flags.
4. **Actions registry contract**: asserts `actions.version == 1`, `actions.module == "./actions.js"`, `actions.bridge == "./bridge/action-bridge.html"`, and that `actions.agentTools` sorted equals `agent_tool_names()`. Tool metadata method/path/effect/irreversible must match the JSON:API routes.
5. **`actions.js` registration parity**: reads `priv/static/actions.js` source, regex-scans registered tool names (`/^ {4}name: "([a-z_]+)",$/m`) and compares against the manifest's `agentTools` list.

The spec also includes a recursive `static_files(dir)` helper that walks the `priv/static` directory tree and returns absolute paths — useful for scanning the whole asset tree.

**Section sources**
- [agentic_assets_test.exs:1-364](file://test/ash_desk_web/agentic_assets_test.exs#L1-L364)

### agentic_generator_test.exs — generator determinism and byte stability

This spec is the canonical source of truth for the *generator being tested*. It asserts that `AshDesk.AgenticWeb.Generator` is pure and deterministic.

Assertions grouped by topic:

| Category | Assertion |
|---|---|
| Determinism | `Generator.files(root: @project_root)` called twice returns identical maps |
| File count and uniqueness | `length(first) == 11` and `Enum.map(first, &elem(&1, 0)) == Enum.uniq(...)` |
| Content guarantees | Every value is a binary, lines use LF only (`refute content =~ "\\r"`), and files end with `\n` |
| Disk parity | `on_disk == content` for each generated relative path |
| Check function | `Generator.check(root: @project_root) == :ok` and `!= :ok` for a non-existent root |
| HOCON reference | Generated `ash_desk.hocon` contains the comment header and embeds the generated network JSON |
| JSON parseability | All outputs in `@json_outputs` decode to a map |
| Private identifier leakage | Forbidden regex `/min_acceptable_rate\|caller_fingerprint/i` matches nothing; also checks `universal-bridge.js` |
| Reference build conformance | Spawns `build_network.mjs --check` against the generated HOCON and manifest; requires exit `0` and `OK:` in output, rejects `WARN` |
| Tool derivation | `Generator.tool_definitions()` returns `[search_facilities, booking_status, submit_offer, confirm_booking, cancel_booking]` with descriptions sourced from `Ash.Resource.Info.public_actions(resource)` |
| Route method/path mapping | Compares generated method and `/api` + route against `AshJsonApi.Resource.Info.routes(resource, @domain)` |
| Input schema contract | `submit_offer.input_schema.properties` keys equal public argument names excluding `caller_fingerprint`; `required == ["facility_id","start_time","hours","max_budget"]`; `additionalProperties == false`; numeric bounds validated |

```mermaid
flowchart TD
    Start(["Generator test"]) --> GenFiles["Generator.files(root: @project_root)"]
    GenFiles --> First["first = first call"]
    First --> Second["second = second call"]
    Second --> Equal{"first == second?"}
    Equal -->|No| FailA["FAIL: generator is not deterministic"]
    Equal -->|Yes| Count["Assert length == 11 and unique paths"]
    Count --> LineEndings["Assert LF-only and trailing newline"]
    LineEndings --> Disk{"on_disk == content?"}
    Disk -->|No| FailB["FAIL: on-disk artifact stale"]
    Disk -->|Yes| Check["Generator.check(root: project_root) == :ok"]
    Check --> Parse["All JSON outputs parse to map"]
    Parse --> Leak{"Forbidden regex matches?"}
    Leak -->|Yes| FailC["FAIL: private identifiers leaked"]
    Leak -->|No| NodeCheck["Run build_network.mjs --check"]
    NodeCheck --> NodeOk{"exit == 0 and output contains 'OK:'?"}
    NodeOk -->|No| FailD["FAIL: reference build mismatch"]
    NodeOk --> Tools["Verify tool definitions derive from Ash domain + routes"]
    Tools --> End(["PASS"])
```

**Diagram sources**
- [agentic_generator_test.exs:1-400](file://test/ash_desk_web/agentic_generator_test.exs#L1-L400)

**Section sources**
- [agentic_generator_test.exs:1-400](file://test/ash_desk_web/agentic_generator_test.exs#L1-L400)

### booking_status_api_test.exs — read-only status endpoint

This spec targets the publicly readable endpoint `GET /api/bookings/:id/status`.

Contracts asserted:

- Response body is a JSON:API envelope with `data.id`, `data.type == "booking"`, and `data.attributes` containing exactly `["expires_at", "status"]`.
- `attributes.status` reflects transitions: `pending` → `confirmed` → `cancelled`.
- `attributes.expires_at` is a valid ISO-8601 datetime whose comparison against the loaded booking's `expires_at` is `:eq`.
- Unknown booking IDs return `404` with `{"errors": [...]}`.
- The `status_url` returned by `NegotiationOffer.submit_offer` resolves to the created booking and echoes back the same `expires_at`.

Redaction assertions inspect the inspected representation of the envelope rather than the raw bytes, asserting absence of `min_acceptable_rate`, `caller_fingerprint`, and `total_price`.

```mermaid
sequenceDiagram
    participant Spec as "BookingStatusApiTest"
    participant Fixtures as "booking_fixture"
    participant Repo as "Ecto Repo"
    participant Endpoint as "Phoenix Endpoint"

    Spec->>Fixtures: booking_fixture(facility)
    Fixtures->>Repo: Ash.create(Booking, ...)
    Repo-->>Spec: booking
    Spec->>Endpoint: GET "/api/bookings/#{booking.id}/status"
    Endpoint->>Repo: load booking
    Repo-->>Endpoint: Booking
    Endpoint-->>Spec: {"data": {...}}
    Spec->>Spec: assert status transitions and redaction
```

**Diagram sources**
- [booking_status_api_test.exs:1-102](file://test/ash_desk_web/booking_status_api_test.exs#L1-L102)

**Section sources**
- [booking_status_api_test.exs:1-102](file://test/ash_desk_web/booking_status_api_test.exs#L1-L102)

### discovery_controller_test.exs — Markdown discovery and `.well-known` facts

This spec covers `GET /llms.txt` and `GET /.well-known/search` (the prompter-style facility index), plus the well-known fact documents.

For `/llms.txt`:

- Asserts `200` and `content-type: text/plain; charset=utf-8`.
- Asserts presence of headings and links such as `# AshDesk`, `/.well-known/search`, `/agent-manifest.json`, `/ash_desk.network.json`, `/links.json`, `/actions.js`, `/runtime/`, `/api/facilities`, `/api/bookings/:id/status`, `/api/negotiations`, and the strings `Negotiation flow`, `Privacy`, `deterministic`.
- Refutes `min_acceptable_rate`, `caller_fingerprint`.

For `GET /.well-known/search`:

- Asserts `text/markdown; charset=utf-8` content type and CORS `access-control-allow-origin == ["*"]`.
- Asserts the summary line `2 matching facilities.` and deterministic ascending name ordering using `:binary.match/3`.
- Asserts rendered per-facility details including IDs, `category: Studio`, `required tier: standard`, `capacity: 8`, `listed hourly rate: $120.00`, cancellation policy strings, and both standard and flexible pricing rows (noting `"not offered"` when flexibility is not sold).
- Case-insensitive filtering over `q`: blank `q`, whitespace-only `%20%20`, and array-form parameter (`q[x]=y`) all fall back to an unfiltered listing. Query strings like `STUDIO` and `Pro` narrow results. An unmatched query yields `No matching facilities.`.
- Reading with `actor: nil` confirms the hidden `min_acceptable_rate` column is never materialized.

**Section sources**
- [discovery_controller_test.exs:1-173](file://test/ash_desk_web/discovery_controller_test.exs#L1-L173)

### schedule_board_live_test.exs — LiveView mounting, events, and PubSub

This spec exercises the schedule board at `/` and is the most complex LiveView spec.

Setup helper:

- `upcoming_start()` advances `DateTime.utc_now()` by 5 seconds and truncates to seconds, producing a bookable slot within the fixture time-window.

Four test groups:

| Group | What it verifies |
|---|---|
| Rendering | Mounting `/` renders facility name, category, tier, capacity, listed rate, policy, premium surcharge, formatted booking time range, and total price; asserts both confirm and cancel buttons exist |
| Empty state | A facility with no bookings today shows `"No bookings today"` |
| Expiry gating | A booking whose `expires_at` has passed hides the confirm button while keeping cancel |
| Real-time rebroadcast | Two mounted views exchange confirm/cancel events across a PubSub channel; external expirations also broadcast |

Event handling details:

- `view_a |> element("#booking-#{booking.id} button[phx-click='confirm']") |> render_click()` triggers the confirm event.
- The spec then asserts both the flash message `"Booking confirmed."` and the live card text `"Confirmed"`.
- It follows up by cancelling from view B, asserting `"Booking cancelled."` on B and `"Cancelled"` on both views.
- After each transition it asserts the persisted `Booking.status` via `Ash.get!(Booking, booking.id, actor: admin_actor())`.

External mutation broadcast:

- A booking created *outside* either LiveView appears in both boards.
- Calling `Ash.Changeset.for_update(:expire, %{}, actor: admin_actor()) |> Ash.update(actor: admin_actor())` produces `"Expired"` on both views, proving the expiration event flows through the same broadcast path.

The `refute html =~ ...` redaction assertions ensure caller fingerprints and the hidden floor never leak into the HEEx output.

```mermaid
stateDiagram-v2
    [*] --> Pending : "mount and render"
    Pending --> Confirmed : "render_click(confirm)"
    Pending --> Cancelled : "render_click(cancel)"
    Pending --> Expired : "external expire mutation"
    Confirmed --> Cancelled : "render_click(cancel)"
    Cancelled --> Pending : "reopen (not asserted)"
    Expired --> [*] : "final"
```

**Diagram sources**
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

**Section sources**
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

### universal_bridge_test.exs — bridge script contract and discovery assets

This spec validates that `universal-bridge.js` and the Weekend 3 discovery assets serve with the correct CORS policy and MIME types, then drives the Node harness that registers site actions into stub Cognizant and WebMCP hosts.

Groups:

- **CORS and preflight**: iterates `/universal-bridge.js`, `/agent-mcp.json`, `/.well-known/agent-facts.json`, `/.well-known/nsdeploy.json`, `/.well-known/nsdeploy-agent.json`; asserts `200`, CORS `["*"]`, and `OPTIONS` yielding `204` with `allow-methods`, `allow-headers`.
- **MIME contracts**: all static JSON endpoints return `application/json` and must NOT use `application/vnd.api+json`; `/universal-bridge.js` returns a `javascript` content type; `MIME.from_path/1` and `MIME.type/1` behave consistently; `/api/facilities` uses `application/vnd.api+json`.
- **Node harness**: asserts harness file existence, invokes it via `System.cmd`, and asserts the literal token `UNIVERSAL_BRIDGE_OK` in the output.

**Section sources**
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)

## Dependency Analysis

The dependency graph below shows how the test modules compose one another.

```mermaid
graph LR
    ConnCase["conn_case.ex"]
    DataCase["data_case.ex"]
    Fixtures["fixtures.ex"]
    AgenticActions["agentic_actions_test.exs"]
    AgenticApi["agentic_api_test.exs"]
    AgenticAssets["agentic_assets_test.exs"]
    AgenticGen["agentic_generator_test.exs"]
    BookingStatus["booking_status_api_test.exs"]
    Discovery["discovery_controller_test.exs"]
    ScheduleBoard["schedule_board_live_test.exs"]
    UniversalBridge["universal_bridge_test.exs"]

    ConnCase --> AgenticActions
    ConnCase --> AgenticApi
    ConnCase --> AgenticAssets
    ConnCase --> AgenticGen
    ConnCase --> BookingStatus
    ConnCase --> Discovery
    ConnCase --> ScheduleBoard
    ConnCase --> UniversalBridge
    Fixtures --> AgenticApi
    Fixtures --> AgenticAssets
    Fixtures --> BookingStatus
    Fixtures --> Discovery
    Fixtures --> ScheduleBoard
    DataCase --> ConnCase
```

**Diagram sources**
- [conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

Coupling notes:

- `ConnCase` depends on `DataCase` for sandbox ownership, forming a two-level base class.
- Only `agentic_api_test.exs` and `agentic_assets_test.exs` import `AshDesk.Fixtures` directly in addition to the common base — others rely on `ConnCase`-provided Conn helpers.
- `agentic_generator_test.exs` does not use `ConnCase` at all; it depends purely on the compiled `AshDesk.AgenticWeb.Generator` and `OrderedJson` modules.
- Two specs reach into `priv/static` directly via `Path.join(@static_dir, ...)` for diff-based assertions (`agentic_assets_test.exs`, `agentic_generator_test.exs`).

**Section sources**
- [conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [agentic_generator_test.exs:1-400](file://test/ash_desk_web/agentic_generator_test.exs#L1-L400)

## Performance Considerations

The suite opts for safety over raw speed:

- Every spec declares `async: false`. Because the SQL Sandbox is configured with `shared: not tags[:async]`, running concurrently would fail ownership acquisition and stall the suite. Disabling `async` avoids deadlocks between test processes sharing the `ash_desk_test` database.
- `config/test.exs` sets `Oban.testing: :manual` so Oban workers do not poll or execute delayed jobs during tests, avoiding flaky time-dependent side effects.
- `Logger.level: :warning` suppresses normal log traffic.
- `plug_init_mode: :runtime` initializes plugs at request time, trading startup cost for fewer hot-reload stalls during iterative development.
- `enable_expensive_runtime_checks: true` turns on LiveView invariants; keep this enabled because it catches mismatches between HEEx templates and LiveView modules at runtime.
- `sort_verified_routes_query_params: true` stabilizes URL comparisons, which matters for tests asserting `status_url` and verified route expansion.
- The Node harnesses are the slowest tests because they spawn a subprocess, load the full runtime bundle, and perform multiple fetch-like calls. Keep `async: false` for those specs too — though there is no shared DB state, the harness mutates global `globalThis.fetch` and `localStorage` stubs.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Common failure: stale generator artifacts

**Symptom:** `agentic_generator_test.exs` reports `"ash_desk-network.json on disk differs from fresh generator output"`.

**Cause:** The test reads the freshly generated byte stream and compares it to the checked-in files under `priv/static`. If a manual edit or a previous run regenerated one file but not another, the diff will fail.

**Resolution:** Regenerate everything in one call so the filesystem and memory agree. Do not hand-edit any of the eight files listed in `@json_outputs`. Confirm `Generator.check(root: @project_root) == :ok` independently before re-running.

### Common failure: Node missing or harness crashes

**Symptoms:** `agentic_actions_test.exs` raises an `ErlangError`; `universal_bridge_test.exs` fails inside `System.cmd`.

**Cause:** `node` is not on the `PATH`, or the harness could not import `priv/static/actions.js` / `priv/static/runtime/actions.js`.

**Resolution:** Verify `node --version`. Ensure `priv/static/actions.js` and `priv/static/runtime/actions.js` exist. The test already wraps the command in `try/rescue` and prints `Exception.message(error)` inside the `flunk` payload, so inspect that output first.

### Common failure: tests failing only under parallelization

**Symptom:** Random timeout, `Ecto.Adapters.SQL.Sandbox` ownership errors, or duplicated-record errors when running without `async: false`.

**Cause:** Without `async: false`, Ecto's `SQL.Sandbox.start_owner!` with `shared: false` acquires exclusive ownership per process; multiple processes racing against one Repo leads to contention.

**Resolution:** Add `async: false` to the new `use ExUnit.Case` declaration, mirroring every existing spec in this suite. Never rely on process isolation for records created by `AshDesk.Fixtures`.

### Common failure: CORS assertions flapping

**Symptom:** `assert get_resp_header(conn, "access-control-allow-origin") == ["*"]` fails on a path that should be allowed.

**Cause:** The plug that injects `Access-Control-Allow-Origin` likely does not match the exact prefix being requested (root-level `<name>.network.json` files are covered; nested paths such as `/nested/other.network.json` are explicitly excluded in the spec).

**Resolution:** Confirm the requested path matches a root-level `<name>.network.json`, a known asset listed in the spec, or a `/.well-known/*` path. Preflight tests must send `access-control-request-method` via `put_req_header/3` and call `options/2`.

### Common failure: JSON:API redaction leaking secrets

**Symptom:** `refute raw =~ "min_acceptable_rate"` or `refute raw =~ "caller_fingerprint"` fails after changing a controller or schema.

**Cause:** A newly exposed attribute or argument entered the JSON:API serialization pipeline.

**Resolution:** Audit the resource's `public_attributes` and the JSON:API adapter's field exclusions. Re-run the full suite because `agentic_api_test.exs` encodes every negotiation envelope and asserts on the raw JSON string.

**Section sources**
- [agentic_generator_test.exs:1-400](file://test/ash_desk_web/agentic_generator_test.exs#L1-L400)
- [agentic_api_test.exs:1-250](file://test/ash_desk_web/agentic_api_test.exs#L1-L250)
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)

## Conclusion

The web-layer test suite is organized around a single shared connection base (`ConnCase` → `DataCase` → `Fixtures`) and two Node harnesses that bridge into the shipped browser runtime. Each spec family owns one clear contract:

- `agentic_actions_test.exs` — actions.js register, validate, and guard.
- `agentic_api_test.exs` — JSON:API negotiation, mutation, and error envelopes.
- `agentic_assets_test.exs` — static manifests, CORS, and MIME.
- `agentic_generator_test.exs` — determinism, byte stability, reference-build conformance, and public-field extraction.
- `booking_status_api_test.exs` — read-only status, transitions, and `status_url` resolution.
- `discovery_controller_test.exs` — Markdown discovery and `.well-known` search/filtering.
- `schedule_board_live_test.exs` — LiveView rendering, event handling, and PubSub rebroadcast.
- `universal_bridge_test.exs` — bridge script and discovery asset contracts.

Across all specs, three assertion idioms dominate: status-code equality (`conn.status == 200`), pattern-matching on nested JSON:API maps, and cross-process verification of `Ash.Notifier.PubSub`-driven state changes. Following these patterns keeps the suite resilient to serializer drift and preserves the security invariant that private identifiers never reach generated static assets or browser-rendered pages.