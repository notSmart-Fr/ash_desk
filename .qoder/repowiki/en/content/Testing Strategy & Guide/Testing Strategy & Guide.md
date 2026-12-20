# Testing Strategy & Guide

<cite>
**Referenced Files in This Document**
- [mix.exs](file://mix.exs)
- [test/test_helper.exs](file://test/test_helper.exs)
- [test/support/data_case.ex](file://test/support/data_case.ex)
- [test/support/conn_case.ex](file://test/support/conn_case.ex)
- [test/support/fixtures.ex](file://test/support/fixtures.ex)
- [test/support/agentic_actions_harness.mjs](file://test/support/agentic_actions_harness.mjs)
- [test/support/universal_bridge_harness.mjs](file://test/support/universal_bridge_harness.mjs)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [test/ash_desk/booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [test/ash_desk/domain_policy_meta_test.exs](file://test/ash_desk/domain_policy_meta_test.exs)
- [test/ash_desk/negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
- [test/ash_desk_web/agentic_actions_test.exs](file://test/ash_desk_web/agentic_actions_test.exs)
- [test/ash_desk_web/agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [test/ash_desk_web/agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
- [test/ash_desk_web/agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
- [test/ash_desk_web/booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [test/ash_desk_web/discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
- [test/ash_desk_web/universal_bridge_test.exs](file://test/ash_desk_web/universal_bridge_test.exs)
- [test/ash_desk_web/live/schedule_board_live_test.exs](file://test/ash_desk_web/live/schedule_board_live_test.exs)
- [test/ash_desk_web/controllers/page_controller_test.exs](file://test/ash_desk_web/controllers/page_controller_test.exs)
- [test/ash_desk_web/controllers/error_json_test.exs](file://test/ash_desk_web/controllers/error_json_test.exs)
- [test/ash_desk_web/controllers/error_html_test.exs](file://test/ash_desk_web/controllers/error_html_test.exs)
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
10. [Appendices](#appendices)

## Introduction

AshDesk is a Phoenix + Ash Framework booking domain with a generated agentic action layer, a universal JavaScript bridge, and static discovery assets. The test suite validates all three layers:

- **Domain specs** under `test/ash_desk/` verify lifecycle transitions, PostgreSQL exclusion-constraint overlap detection, expiration timing through Oban workers, domain policy metadata, and negotiation offer arithmetic.
- **Web specs** under `test/ash_desk_web/` validate agentic actions, JSON:API endpoints, static asset generation, CORS/preflight responses, LiveView real-time updates, and the Node-based bridge harnesses.
- A **shared support layer** (`test/support/*.ex`) provides Ecto sandbox setup, conn building, and deterministic record factories.
- Two **JavaScript harnesses** (`test/support/*.mjs`) drive Node-level assertions against generated browser assets.

This guide explains how the suite is organized, what each spec covers, how to run it, and how to write reliable new tests.

## Project Structure

The test tree mirrors the production layout and adds two special subdirectories: `support` for shared fixtures and harness configuration, and the Node MJS harnesses that are invoked from Elixir via `System.cmd("node", ...)`.

```mermaid
graph TB
    subgraph "ExUnit Suite"
        T["test/test_helper.exs"]
        subgraph "Domain Specs"
            S1["booking_lifecycle_test.exs"]
            S2["booking_overlap_test.exs"]
            S3["booking_expiration_test.exs"]
            S4["domain_policy_meta_test.exs"]
            S5["negotiation_offer_test.exs"]
        end
        subgraph "Web Specs"
            W1["agentic_actions_test.exs"]
            W2["agentic_api_test.exs"]
            W3["agentic_assets_test.exs"]
            W4["agentic_generator_test.exs"]
            W5["booking_status_api_test.exs"]
            W6["discovery_controller_test.exs"]
            W7["universal_bridge_test.exs"]
            W8["live/schedule_board_live_test.exs"]
            W9["controllers/*.exs"]
        end
        subgraph "Shared Support"
            X1["support/conn_case.ex"]
            X2["support/data_case.ex"]
            X3["support/fixtures.ex"]
            X4["support/agentic_actions_harness.mjs"]
            X5["support/universal_bridge_harness.mjs"]
        end
    end
    subgraph "Generated Assets"
        A1["priv/static/actions.js"]
        A2["priv/static/universal-bridge.js"]
        A3["priv/static/agent-manifest.json"]
        A4["priv/static/runtime/actions.js"]
    end
    T --> X1
    T --> X2
    X1 --> X3
    X2 --> X3
    W1 --> X4
    W7 --> X5
    W3 --> A3
    W4 --> A3
    W1 --> A1
    W7 --> A2
    A2 --> A1
```

**Diagram sources**
- [test/test_helper.exs:1-2](file://test/test_helper.exs#L1-L2)
- [test/support/conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [test/support/data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)
- [test/support/fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

Key structural notes:

- `mix.exs` compiles `test/support` alongside `lib` in the `test` environment, making `AshDesk.ConnCase`, `AshDesk.DataCase`, and `AshDesk.Fixtures` available as regular modules.
- `test/test_helper.exs` starts ExUnit and sets `AshDesk.Repo` into SQL sandbox **manual** mode; every data-backed spec then calls `setup_sandbox` itself.
- Every file using the database uses `use AshDesk.DataCase, async: false`, because the Postgres exclusion constraint requires exclusive access per facility slot.

**Section sources**
- [mix.exs:30-35](file://mix.exs#L30-L35)
- [test/test_helper.exs:1-2](file://test/test_helper.exs#L1-L2)

## Core Components

### Shared Support Layer

Three Erlang/Elixir modules form the base of every spec.

| Module | Role | Key Behaviors |
| --- | --- | --- |
| `test/support/conn_case.ex` | HTTP connection case | Sets `@endpoint` to `AshDeskWeb.Endpoint`, imports `Plug.Conn`, `Phoenix.ConnTest`, enables verified routes, and builds an empty `conn` in `setup`. |
| `test/support/data_case.ex` | Data-layer case | Enables `Ecto.Adapters.SQL.Sandbox.start_owner!/stop_owner!`, exposes `errors_on/1` changeset helper, and aliases `AshDesk.Repo`. |
| `test/support/fixtures.ex` | Deterministic record builders | Creates facilities, bookings, and offers through `Ash.create` with a hardcoded `%{admin: true}` actor; includes query helpers `offer_attempts_for/1` and `bookings_for_facility/1`. |

#### ConnCase and DataCase Sandbox Flow

```mermaid
flowchart TD
    Start(["ExUnit start"]) --> Manual["Sandbox mode :manual"]
    Manual --> UseCase{"Spec uses<br/>DataCase / ConnCase?"}
    UseCase -->|DataCase| Setup1["setup_sandbox(tags)"]
    UseCase -->|ConnCase| Setup2["setup_sandbox(tags)<br/>+ build_conn()"]
    Setup1 --> Owner["start_owner!(shared: not tags[:async])"]
    Setup2 --> Owner
    Owner --> Run["Run spec body"]
    Run --> Exit["on_exit stop_owner(pid)"]
```

**Diagram sources**
- [test/support/data_case.ex:36-45](file://test/support/data_case.ex#L36-L45)
- [test/support/conn_case.ex:30-37](file://test/support/conn_case.ex#L30-L37)
- [test/test_helper.exs:1-2](file://test/test_helper.exs#L1-L2)

#### Fixtures Details

`FacilityFixture` generates unique facility names via `System.unique_integer([:positive])`, applies defaults such as `"100.00"` listed rate, capacity 8, `required_tier: :standard`, `non_refundable` policy, and `min_acceptable_rate: "70.00"`. `BookingFixture` computes `end_time = start_time + hours * 3600`, assigns a default `expires_at` one hour in the future relative to its own `start_time`, and seeds a unique `caller_fingerprint`. Both return the persisted struct so callers can chain status updates.

```mermaid
classDiagram
    class Fixtures {
        +admin_actor() map
        +facility_fixture(attrs) Facility
        +booking_fixture(facility, attrs) Booking
        +offer_attempts_for(caller_fingerprint) list
        +bookings_for_facility(facility) list
    }
    class Booking {
        +id
        +facility_id
        +start_time
        +end_time
        +hours
        +agreed_hourly_rate
        +total_price
        +cancellation_policy
        +caller_fingerprint
        +status
    }
    class Facility {
        +id
        +name
        +category
        +listed_hourly_rate
        +capacity
        +required_tier
        +cancellation_policy
        +cancellation_premium
        +min_acceptable_rate
    }
    Fixtures --> Facility : "creates"
    Fixtures --> Booking : "creates"
```

**Diagram sources**
- [test/support/fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

**Section sources**
- [test/support/conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)
- [test/support/data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)
- [test/support/fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

## Architecture Overview

The suite spans two runtime boundaries. Elixir-side specs exercise the full web stack (Endpoint → Router → Plugs → Controllers/LiveViews → Domain), while two Node harnesses run outside BEAM and import the compiled browser artifacts directly.

```mermaid
graph LR
    subgraph "BEAM Test Process"
        EXU["ExUnit"]
        CC["ConnCase"]
        DC["DataCase"]
        FIX["Fixtures"]
        DOMAIN["BookingDomain<br/>Policy/StateMachine"]
        WEB["Controllers<br/>Plugs<br/>LiveView"]
    end
    subgraph "Node Child Process"
        H1["agentic_actions_harness.mjs"]
        H2["universal_bridge_harness.mjs"]
    end
    subgraph "Browser Artifacts"
        JS1["priv/static/actions.js"]
        JS2["priv/static/universal-bridge.js"]
        MAN["priv/static/agent-manifest.json"]
        RUNTIME["priv/static/runtime/actions.js"]
    end
    EXU --> CC
    EXU --> DC
    DC --> FIX
    CC --> WEB
    CC --> DOMAIN
    EXU --> H1
    EXU --> H2
    H1 --> JS1
    H1 --> RUNTIME
    H1 --> MAN
    H2 --> JS2
    JS2 --> JS1
    H2 --> MAN
```

**Diagram sources**
- [test/ash_desk_web/agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [test/ash_desk_web/universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)
- [test/support/agentic_actions_harness.mjs:1-80](file://test/support/agentic_actions_harness.mjs#L1-L80)
- [test/support/universal_bridge_harness.mjs:1-60](file://test/support/universal_bridge_harness.mjs#L1-L60)

**Section sources**
- [test/ash_desk_web/agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [test/ash_desk_web/universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)

## Detailed Component Analysis

### Domain Specs (`test/ash_desk/`)

| Test File | Feature Validated | Core Assertions |
| --- | --- | --- |
| `booking_lifecycle_test.exs` | Booking creation bounds, `end_time` consistency, confirm expiry guard | Past `start_time` rejected, >365 days rejected, `end_time != start_time + hours` rejected, near-future slot accepted, `hours > 720` rejected, expire cancels past-due pending, confirmed past-due cancel works, confirm blocked when `expires_at` passed, cancel still available on expired-pending |
| `booking_overlap_test.exs` | Postgres `bookings_no_overlap` exclusion constraint | Overlapping pending rejected with "already booked", adjacent half-open range allowed, confirmed blocks overlap, cancelled frees slot, different facilities allowed overlap |
| `booking_expiration_test.exs` | AshOban expiry trigger scheduling and execution | Job enqueued at `expires_at`, `max_attempts == 1`, `scheduled_at` within ±1s of `expires_at`, past-due job transitions to `expired`, only past-due pending eligible, scheduler run succeeds exactly once for due rows |
| `domain_policy_meta_test.exs` | Policy authorizer coverage, admin-only denials, sensitive attributes | Exactly 3 resources exposed, every resource has a non-bypass policy, every non-public action requires admin, allowlisted public actions work for anonymous actors, hidden fields are `select_by_default? == false`, `sensitive?`, and guarded by admin field policy |
| `negotiation_offer_test.exs` | Deterministic arbiter decisions for `submit_offer` | Agreements at listed rate and budget-derived rates between floor and quote, flexible cancellation premium applied, fallback to non-refundable, probe counting semantics, rejection messages, duplicate-sensitivity, conflict message for overlapping slots |

#### Lifecycle State Machine Transitions

```mermaid
stateDiagram-v2
    [*] --> Pending : "create (near-future slot)"
    Pending --> Confirmed : "confirm before expires_at"
    Pending --> Expired : "expire after start_time"
    Pending --> Cancelled : "cancel"
    Confirmed --> Cancelled : "cancel"
    Expired --> [*] : "terminal"
    Cancelled --> [*] : "terminal"
```

**Diagram sources**
- [test/ash_desk/booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)
- [test/ash_desk/booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)

#### Time-Slicing Overlap Decision Flow

```mermaid
flowchart TD
    Start(["Create Booking"]) --> ValidateSlot["Validate start_time bounds<br/>future, ≤365 days, ≤720h, end_time=+hours"]
    ValidateSlot --> SlotOK{"Slot valid?"}
    SlotOK -->|No| RejectAttr["Return attribute errors"]
    SlotOK -->|Yes| Exclusion["Evaluate exclusion<br/>constraint bookings_no_overlap"]
    Exclusion --> Conflict{"Active slot exists?"}
    Conflict -->|Yes| RejectConstraint["Raise 'already booked' error"]
    Conflict -->|No| Persist["INSERT row"]
    Persist --> Enqueue["Schedule Oban expire trigger"]
    Enqueue --> Done(["Pending booking"])
```

**Diagram sources**
- [test/ash_desk/booking_overlap_test.exs:20-100](file://test/ash_desk/booking_overlap_test.exs#L20-L100)
- [test/ash_desk/booking_expiration_test.exs:20-50](file://test/ash_desk/booking_expiration_test.exs#L20-L50)

#### Expiration Eligibility Logic

```mermaid
flowchart TD
    Entry(["Scheduler runs"]) --> ReadJobs["Read enqueued expire jobs"]
    ReadJobs --> CheckPast{"Booking start_time<br/>is in the past?"}
    CheckPast -->|No| Skip["Leave pending"]
    CheckPast -->|Yes| CheckState{"Status is pending?"}
    CheckState -->|No| Skip
    CheckState -->|Yes| Transition["SET status=expired,<br/>persist expires_at"]
    Skip --> Done(["No change"])
    Transition --> Done
```

**Diagram sources**
- [test/ash_desk/booking_expiration_test.exs:52-120](file://test/ash_desk/booking_expiration_test.exs#L52-L120)

**Section sources**
- [test/ash_desk/booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)
- [test/ash_desk/booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [test/ash_desk/booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [test/ash_desk/domain_policy_meta_test.exs:1-200](file://test/ash_desk/domain_policy_meta_test.exs#L1-L200)
- [test/ash_desk/negotiation_offer_test.exs:1-150](file://test/ash_desk/negotiation_offer_test.exs#L1-L150)

### Web Specs (`test/ash_desk_web/`)

| Test File | Feature Validated | Core Assertions |
| --- | --- | --- |
| `agentic_actions_test.exs` | `actions.js` registration, payload shape, read-before-write guards | Invokes Node harness, asserts `HARNESS_OK` output, catches missing Node binary |
| `agentic_api_test.exs` | JSON:API routes for facilities, negotiations, confirm/cancel | Public fields only, no min acceptable rate leak, agreed response creates pending booking, low-budget rejections without leaking floor, clean 4xx on bad input, confirm/cancel state transitions |
| `agentic_assets_test.exs` | Static agentic asset serving, CORS scope, manifest/network parity | All discovery paths return 200, preflight 204 with exact headers, API responses never get CORS, agent-manifest metadata matches generated network and tool definitions |
| `agentic_generator_test.exs` | Generator determinism and purity | Two `Generator.files` runs identical, byte-stable LF line endings, newline termination, on-disk diff match, forbidden identifiers absent, reference `build_network.mjs --check` passes |
| `booking_status_api_test.exs` | Public booking status endpoint | Only `id`, `status`, `expires_at`; reflects confirmed/cancelled/expired; 404 for unknown id; `status_url` resolves to created booking |
| `discovery_controller_test.exs` | `.well-known/search` and `/llms.txt` Markdown indexes | Plain text content type, canonical link set, deterministic name ordering, case-insensitive filtering, no private fields leaked, public-only select |
| `universal_bridge_test.exs` | Bridge CORS/content types and Node harness | Discovery paths return `*` origin, OPTIONS returns 204 with method/header allowances, static JSON uses `application/json`, API keeps `vnd.api+json`, harness asserts `UNIVERSAL_BRIDGE_OK` |
| `schedule_board_live_test.exs` | LiveView rendering and PubSub broadcasts | Facilities rendered with pricing/policy, today's bookings shown, empty state renders, confirm button hidden for past-due, two mounted views agree, confirm/cancel/expire broadcast across both |
| `controllers/page_controller_test.exs` | Root route renders board | Page HTML contains schedule board, facility name, booking card id, no caller fingerprint |
| `controllers/error_html_test.exs` | Error view rendering | 404/500 HTML strings render correctly |
| `controllers/error_json_test.exs` | Error JSON rendering | 404/500 detail keys render correctly |

#### Agentic Actions Test Invocation Flow

```mermaid
sequenceDiagram
    participant Test as "agentic_actions_test.exs"
    participant System as "System.cmd"
    participant Node as "agentic_actions_harness.mjs"
    participant Runtime as "runtime/actions.js"
    participant Site as "priv/static/actions.js"
    Test->>System: node <harness>, cd=<project_root>
    System->>Node: spawn child process
    Node->>Runtime: import browser ActionRegistry
    Node->>Site: registerActions(registry)
    Site->>Runtime: schema registry.register(...)
    Node->>Runtime: catalog(scope)
    Node->>Node: checkSchema(entry.inputSchema)
    Node->>Node: assert HARNESS_OK printed
    Node-->>System: exit(0) if all ok
    System-->>Test: output string + status code
    Test->>Test: flunk if status != 0 or output missing HARNESS_OK
```

**Diagram sources**
- [test/ash_desk_web/agentic_actions_test.exs:18-34](file://test/ash_desk_web/agentic_actions_test.exs#L18-L34)
- [test/support/agentic_actions_harness.mjs:60-200](file://test/support/agentic_actions_harness.mjs#L60-L200)

#### Universal Bridge Test Invocation Flow

```mermaid
sequenceDiagram
    participant Test as "universal_bridge_test.exs"
    participant System as "System.cmd"
    participant Node as "universal_bridge_harness.mjs"
    participant Bridge as "priv/static/universal-bridge.js"
    participant Actions as "priv/static/actions.js"
    participant Registry as "stub Cognizant registry"
    Test->>System: node <harness>, cd=<project_root>
    System->>Node: spawn child process
    Node->>Bridge: import registerUniversalBridge
    Node->>Registry: register(definition)
    Bridge->>Actions: resolve moduleUrl relative to manifest
    Node->>Bridge: initUniversalBridge({...})
    Bridge->>Registry: modelContext.registerTool(tool)
    Node->>Actions: execute({q}) on search_facilities
    Node->>Actions: fetch "GET /api/facilities"
    Node->>Node: assert UNIVERSAL_BRIDGE_OK
    Node-->>System: exit(0) if all ok
    System-->>Test: output string + status code
    Test->>Test: flunk if status != 0 or output missing UNIVERSAL_BRIDGE_OK
```

**Diagram sources**
- [test/ash_desk_web/universal_bridge_test.exs:45-90](file://test/ash_desk_web/universal_bridge_test.exs#L45-L90)
- [test/support/universal_bridge_harness.mjs:60-200](file://test/support/universal_bridge_harness.mjs#L60-L200)

#### LiveView Real-Time Update Sequence

```mermaid
sequenceDiagram
    participant ClientA as "LiveView A"
    participant ClientB as "LiveView B"
    participant Endpoint as "Phoenix.Endpoint"
    participant Board as "ScheduleBoardLive"
    participant Repo as "AshDesk.Repo"

    ClientA->>Endpoint: live mount "/"
    ClientB->>Endpoint: live mount "/"
    Endpoint->>Board: mount + subscribe_to_bookings
    Board->>Repo: load facilities + today's bookings
    Repo-->>Board: records
    Board-->>ClientA: render "schedule board"
    Board-->>ClientB: render "schedule board"

    Note over Board,Repo: External mutation
    Repo->>Board: pubsub event booking_updated
    Board->>Repo: reload today's bookings
    Repo-->>Board: updated record
    Board-->>ClientA: broadcast changed card
    Board-->>ClientB: broadcast changed card
```

**Diagram sources**
- [test/ash_desk_web/live/schedule_board_live_test.exs:100-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L100-L201)

**Section sources**
- [test/ash_desk_web/agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [test/ash_desk_web/agentic_api_test.exs:1-200](file://test/ash_desk_web/agentic_api_test.exs#L1-L200)
- [test/ash_desk_web/agentic_assets_test.exs:1-180](file://test/ash_desk_web/agentic_assets_test.exs#L1-L180)
- [test/ash_desk_web/agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)
- [test/ash_desk_web/booking_status_api_test.exs:1-102](file://test/ash_desk_web/booking_status_api_test.exs#L1-L102)
- [test/ash_desk_web/discovery_controller_test.exs:1-173](file://test/ash_desk_web/discovery_controller_test.exs#L1-L173)
- [test/ash_desk_web/universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)
- [test/ash_desk_web/live/schedule_board_live_test.exs:1-200](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L200)
- [test/ash_desk_web/controllers/page_controller_test.exs:1-28](file://test/ash_desk_web/controllers/page_controller_test.exs#L1-L28)
- [test/ash_desk_web/controllers/error_html_test.exs:1-14](file://test/ash_desk_web/controllers/error_html_test.exs#L1-L14)
- [test/ash_desk_web/controllers/error_json_test.exs:1-12](file://test/ash_desk_web/controllers/error_json_test.exs#L1-L12)

## Dependency Analysis

The test suite depends on the generator producing stable assets, the compiler running `assets.build` via the `setup` alias, and Node being available for the two harness-driven tests.

```mermaid
graph TB
    MIX["mix.exs aliases"]
    TEST["ExUnit suite"]
    GEN["AgenticWeb.Generator"]
    STATIC["priv/static/*"]
    NODE["Node.js runtime"]
    DB[("PostgreSQL")]
    OBS["Oban Scheduler"]

    MIX --> TEST
    MIX --> GEN
    GEN --> STATIC
    TEST --> GEN
    TEST --> STATIC
    TEST --> NODE
    TEST --> DB
    TEST --> OBS
    OBS --> DB
```

**Diagram sources**
- [mix.exs:100-135](file://mix.exs#L100-L135)
- [test/ash_desk_web/agentic_generator_test.exs:20-80](file://test/ash_desk_web/agentic_generator_test.exs#L20-L80)
- [test/ash_desk/booking_expiration_test.exs:1-20](file://test/ash_desk/booking_expiration_test.exs#L1-L20)

**Section sources**
- [mix.exs:100-135](file://mix.exs#L100-L135)
- [test/ash_desk_web/agentic_generator_test.exs:1-80](file://test/ash_desk_web/agentic_generator_test.exs#L1-L80)

## Performance Considerations

- Every data-backed spec opts out of parallelization (`async: false`). This is intentional: the `bookings_no_overlap` Postgres exclusion constraint and the Oban worker require exclusive row-level access per facility slot. Running them concurrently would cause spurious constraint collisions unrelated to the assertion under test.
- The Oban expiry tests use `AshOban.Test.schedule_and_run_triggers/2` with a supplied `with_scheduled` datetime rather than wall-clock waiting, which makes them deterministic and fast.
- Generator tests perform file reads and JSON decoding; they should be grouped under `setup_all` where possible to avoid repeated filesystem access across many cases — the generator test already does this via `setup_all`.
- The Node harnesses spawn a fresh `node` process per spec; failures surface through the captured `output` string rather than raw stack traces, so inspecting `output` is essential during debugging.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Common Pitfalls and Fixes

| Symptom | Likely Cause | Resolution |
| --- | --- | --- |
| Tests pass locally but fail in CI under parallel execution | Shared Oban state or facility-slot collision | Ensure any new data-backed spec declares `async: false`; move shared counters to the spec PID, never global atoms |
| `assert DateTime.compare(a, b) == :eq` fails intermittently | Timestamp truncated vs un-truncated comparison | Always call `DateTime.truncate(:second)` on both sides; prefer `abs(DateTime.diff(...)) <= 1` for scheduling drift |
| Stale generated assets between tests | Old `assets/build` cache picked up | Re-run `mix assets.build` (via `mix test` alias) before reruns; the generator test diffs against `on_disk` content |
| Harness tests print failure lines but no stack trace | Node exited non-zero; Elixir swallowed the error | Read the captured `output` variable in the failure message and run the harness manually: `node test/support/agentic_actions_harness.mjs` |
| Missing Node error | Node not installed or not on PATH | The harness explicitly checks `File.exists?(@harness)` and catches the ErlangError raised by `System.cmd`, reporting it via `flunk` |
| Random-looking `caller_fingerprint` value appears in assertions | Using `System.unique_integer` in an assertion instead of reading the stored value | Compare against a recorded ID or expect the pattern, never assert the exact integer |
| Policy test misses a newly added action | `@public_actions` list not updated | Add the `{Resource, :action_name}` tuple and assert the covering policy with `admin_requiring_policy?` |

### Stabilizing Non-Deterministic Expectations

- **Timestamps**: Never compare bare `DateTime` values across process boundaries. Truncate to seconds first, and use `DateTime.diff/3` inside a tolerance band. See the expiration tolerance checks in the lifecycle and expiration tests.
- **UUIDs and integers**: Use `System.unique_integer([:positive])` only as a *seed* for display strings (e.g. facility name); always compare IDs and structured fields rather than stringified random values.
- **Decimal comparisons**: Use `Decimal.equal?/2` from Elixir's `Decimal` library; do not compare floats or encoded numbers directly.
- **JSON order**: `Enum.sort/1` before comparing maps, lists of names, or `Map.keys`, so insertion order differences do not break equality.

### Guidelines for Writing New Tests

#### Domain Mutations

1. Create the fixture first via `facility_fixture(...)` and `booking_fixture(...)`.
2. Call the domain action under test with the `%{admin: true}` actor returned by `admin_actor()`.
3. Assert the *persisted* result via `Ash.get!/3` so you read from the transactional snapshot, not the local struct.
4. For denial paths, assert `{:error, %Ash.Error.Forbidden{}}` specifically; this distinguishes authorization failures from validation failures.
5. Use `bookings_for_facility(facility) == []` as a side-effect assertion to prove nothing was created when validation failed.

#### Asserting Policy Denials

- Keep `@public_actions` exhaustive: every `{Resource, :action_name}` pair that must stay callable by anonymous clients belongs there.
- Verify `Ash.can?({resource, :action}, nil)` returns true for public entries and `Ash.can?({resource, :action}, %{admin: true})` for covered ones.
- Add at least one explicit deny assertion using a real domain mutation (`update/destroy/create`) so the policy check actually goes through the authorizer.

#### Mocking Time with `TimeWindow`

Where the domain reads "now" (such as `expires_at` gating or scheduling windows), prefer passing an explicit start window computed with `DateTime.add(DateTime.utc_now(), N, :second)` plus `DateTime.truncate(:second)` rather than relying on the current clock. This makes the test reproducible and removes dependence on wall-clock resolution. The existing tests follow this pattern for start times, `expires_at`, and backdating offsets.

#### Stabilizing Random-Looking Assertions

- Record the `caller_fingerprint` seed you constructed and assert it round-trips through the stored booking, or skip the exact-value comparison entirely.
- When checking message bodies, assert the *message key* exists and is non-empty, not the full text, when free-form human-readable prose may evolve.
- Wrap JSON payloads in `Jason.encode!/1` before doing substring checks to ensure the final serialized form is asserted.

**Section sources**
- [test/ash_desk/booking_lifecycle_test.exs:130-198](file://test/ash_desk/booking_lifecycle_test.exs#L130-L198)
- [test/ash_desk/booking_expiration_test.exs:20-40](file://test/ash_desk/booking_expiration_test.exs#L20-L40)
- [test/ash_desk/domain_policy_meta_test.exs:30-160](file://test/ash_desk/domain_policy_meta_test.exs#L30-L160)
- [test/ash_desk_web/agentic_actions_test.exs:18-34](file://test/ash_desk_web/agentic_actions_test.exs#L18-L34)
- [test/ash_desk_web/agentic_generator_test.exs:20-45](file://test/ash_desk_web/agentic_generator_test.exs#L20-L45)

## Conclusion

The AshDesk test suite is intentionally shallow in hierarchy but deep in verification: five domain specs cover the booking lifecycle, overlap constraints, expiration scheduling, policy completeness, and negotiation arithmetic; eleven web specs cover the HTTP surface, static assets, generator determinism, and two Node-driven harness contracts. The shared `data_case`, `conn_case`, and `fixtures` modules keep every spec declarative, transactionally isolated, and free of ad-hoc database scaffolding. Keeping data-backed specs non-parallel avoids collision races on the Postgres exclusion constraint, and the `--check` reference contract around `build_network.mjs` keeps generated assets in sync with source-of-truth definitions.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Test-Running Commands

| Goal | Command |
| --- | --- |
| Run the full suite (includes `ash.setup --quiet` via the `test` alias) | `mix test` |
| Run a single spec file | `mix test test/ash_desk/booking_lifecycle_test.exs` |
| Run a single test line | `mix test test/ash_desk/booking_lifecycle_test.exs:42` |
| Filter by tag | `mix test --only tag:name` |
| Limit reported failures | `mix test --max-failures N` |
| Run just the domain specs | `mix test test/ash_desk` |
| Run just the web specs | `mix test test/ash_desk_web` |
| Run Node actions harness separately | `node test/support/agentic_actions_harness.mjs` (from repository root) |
| Run Node bridge harness separately | `node test/support/universal_bridge_harness.mjs` (from repository root) |
| Build assets before tests | `mix assets.build` (automatically invoked by `mix test`) |
| Regenerate assets and re-run | `mix test --trace` to see which harness printed output |

### Assertion Summary Table

| Area | Assertions Covered |
| --- | --- |
| State machine transitions | `pending → confirmed`, `pending → expired`, `confirmed → cancelled`, `pending → cancelled`, expiry guard rejects stale confirm but permits cancel |
| Postgres exclusion constraints | Overlap rejected for same facility regardless of `pending` or `confirmed`; adjacent half-open range allowed; cancelled slot freed |
| Expiration timing | Oban job enqueued at `expires_at` within ±1s, `max_attempts == 1`, scheduler schedules only past-due pending rows |
| CORS preflight responses | OPTIONS returns 204 with `access-control-allow-origin: *`, methods `GET, HEAD, OPTIONS`, header `Content-Type`, max-age 86400 |
| Generator determinism | Consecutive `Generator.files` calls return identical maps; byte-equal against on-disk files; LF line endings; newline terminated |
| Asset drift under `--check` | Reference `build_network.mjs --check` reports no warnings and confirms up-to-date files |
| Private field leaks | `min_acceptable_rate` and `caller_fingerprint` absent from JSON, Markdown, HEEx templates, and JSON:API bodies across every entry point |
| LiveView real-time | Two mounted views agree after external mutation; confirm/cancel/expire broadcast across both processes |

[No sources needed since this table aggregates previously sourced assertions]