# Layered Architecture and Modules

<cite>
**Referenced Files in This Document**
- [application.ex](file://lib/ash_desk/application.ex)
- [repo.ex](file://lib/ash_desk/repo.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [page_controller.ex](file://lib/ash_desk_web/controllers/page_controller.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [error_html.ex](file://lib/ash_desk_web/controllers/error_html.ex)
- [error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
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

AshDesk is an Ash-based facility booking hub whose boundary rules are expressed inside domain resources rather than HTTP handlers. The application deliberately separates concerns into three logical layers:

| Layer | Primary responsibility | Representative modules |
|---|---|---|
| Presentation | Accept requests, select routes, render pages and JSON, run LiveView sockets | `AshDeskWeb.Endpoint`, `AshDeskWeb.Router`, controllers, `ScheduleBoardLive`, HEEx templates |
| Domain | Model facilities, bookings, negotiation offers, time windows, state transitions, policies and actions | `AshDesk.BookingDomain` and its four resources |
| Infrastructure | Start the OTP tree, connect Postgres through AshPostgres, schedule Oban work, run PubSub and DNS clustering | `AshDesk.Repo`, `AshDesk.Application`, migrations |
| Generator side concern | Produce deterministic browser-facing assets from the public shape of the domain | `AshDesk.AgenticWeb.Generator` and the `mix ash_agentic_web.gen` task |

The presentation layer never contains business logic about pricing floors, overlap constraints or transition legality. Those facts live in resource fields, validations, policies, transitions and custom actions. Presenters therefore depend only on the exposed surface of each resource: its field names, public attributes, documented actions and public routes.

## Project Structure

The repository divides the runtime source tree by functional area while preserving Phoenix conventions:

```mermaid
graph TB
    subgraph "Presentation"
        EP["Endpoint<br/>phoenix endpoints"]
        RT["Router<br/>browser and api pipelines"]
        PJ["PageController<br/>home template"]
        AF["ApiFacilitiesController<br/>GET /api/facilities"]
        DC["DiscoveryController<br/>search and llms.txt"]
        SB["ScheduleBoardLive<br/>LiveView"]
        EH["ErrorHTML"]
        EJ["ErrorJSON"]
    end

    subgraph "Domain"
        BD["BookingDomain"]
        FAC["Facility"]
        BK["Booking"]
        NO["NegotiationOffer"]
        TW["TimeWindow"]
    end

    subgraph "Infrastructure"
        AP["Application supervisor"]
        RP["Repo<br/>AshPostgres"]
        MU["Migrations"]
        OB["Oban and workers"]
        PS["PubSub"]
        DN["DNS cluster"]
    end

    subgraph "Generator side concern"
        GE["AgenticWeb.Generator"]
        ST["priv/static artifacts"]
    end

    EP --> RT
    RT --> PJ
    RT --> AF
    RT --> DC
    RT --> SB
    EF["Endpoint plug chain"]
    EF --> AH["AshJsonApiRouter"]
    AH --> BD

    AJ["API pipeline"]
    AE["Browser pipeline"]

    PJ --> FAC
    AF --> FAC
    DC --> FAC
    SB --> BK
    SB --> FAC
    AH --> NO

    BD --> FAC
    BD --> BK
    BD --> NO
    BK --> TW
    NO --> FAC

    FAC --> RP
    BK --> RP
    NO --> RP
    AP --> RP
    AP --> OB
    AP --> PS
    AP --> DN
    AP --> EP
    MU --> RP

    GE --> BD
    GE --> ST
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

Phoenix boots at `AshDeskWeb.Endpoint`, which configures sessions, static files, parsers, telemetry, request identification and logging before dispatching to `AshDeskWeb.Router`. The router then selects between the `:browser` pipeline for HTML/LiveView and the `:api` pipeline for JSON endpoints. All three layers are wired together by `AshDesk.Application`.

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)

## Core Components

### Presentation components

| Module | Responsibility | Dependencies |
|---|---|---|
| `AshDeskWeb.Endpoint` | Session configuration, static serving, CORS plug, parser pipeline, route entry point | `AshDeskWeb.Router`, `AshDeskWeb.Plugs.AgenticCors`, static files under `priv/static` |
| `AshDeskWeb.Router` | `:browser` and `:api` plug stacks; routes for home page, API facilities, discovery, LiveView and OpenAPI UI | Controllers and `ScheduleBoardLive` |
| `AshDeskWeb.AshJsonApiRouter` | Routes the JSON:API scope to the registered `AshDesk.BookingDomain` | Booking domain |
| `AshDeskWeb.PageController` | Renders the home page template | `home.html.heex` |
| `AshDeskWeb.ApiFacilitiesController` | Public listing at `GET /api/facilities` | `AshDesk.BookingDomain.Facility` read action |
| `AshDeskWeb.DiscoveryController` | Markdown search and `/llms.txt` capability index | `AshDesk.BookingDomain.Facility` read action |
| `AshDeskWeb.ScheduleBoardLive` | Today's booking board, confirmation/cancellation events and broadcast refresh | `Booking`, `Facility`, `AshDesk.PubSub` |
| `AshDeskWeb.ErrorHTML` | HTML fallback error responses | Phoenix status messages |
| `AshDeskWeb.ErrorJSON` | JSON `errors.detail` fallback response | Phoenix status messages |
| `AshDeskWeb.Plugs.AgenticCors` | Adds permissive CORS headers only for agent-discovery paths | Static asset paths |

### Domain components

| Module | Responsibility | Dependencies |
|---|---|---|
| `AshDesk.BookingDomain` | Aggregates resources, enables authorization, exposes tool metadata and JSON:API routing | `Facility`, `Booking`, `NegotiationOffer` |
| `AshDesk.BookingDomain.Facility` | Bookable space model, public attributes and private floor rate policy | `AshDesk.Repo` |
| `AshDesk.BookingDomain.Booking` | Lifecycle-enforced slot with PostgreSQL exclusion constraint, expiration trigger and transitions | `TimeWindow`, `AshDesk.Repo`, PubSub notifier |
| `AshDesk.BookingDomain.NegotiationOffer` | Deterministic pricing arbiter, anti-probing budget and concurrent claim guard | `Facility`, `Booking`, `AshDesk.Repo` |
| `AshDesk.BookingDomain.TimeWindow` | Runtime clock captures used by Ash validations | None |

### Infrastructure components

| Module | Responsibility | Dependencies |
|---|---|---|
| `AshDesk.Application` | Starts telemetry, Repo, Oban, DNS cluster, PubSub and Endpoint | Mix environment configuration |
| `AshDesk.Repo` | AshPostgres data layer configured for PostgreSQL 16+ | `ash-functions` extension |
| Migrations | Generate schema, extensions, exclusion constraints and unique offer index | `AshDesk.Repo` |
| Oban triggers | Scheduled expiry runs once per minute while a booking is pending | `AshDesk.Repo` queue and worker |
| PubSub notifier | Publishes `bookings:changes` so the LiveView refreshes | Notifier registration on `Booking` |

### Generator side concern

`AshDesk.AgenticWeb.Generator` does not serve requests. It introspects the public surface of `AshDesk.BookingDomain`—resource names, public attributes, action descriptions, types and JSON:API routes—and writes byte-identical files such as `agent-manifest.json`, `actions.js`, `.well-known/agent-facts.json` and `bridge/action-bridge.html`. Because it derives output purely from introspection, regeneration is deterministic even after edits to unrelated parts of the codebase.

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facilitiy.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [repository overview](file://lib/ash_desk/repo.ex#L1-L22)
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)

## Architecture Overview

The following diagram shows how a request travels across layers and where business decisions are made.

```mermaid
sequenceDiagram
    participant Client as "Caller"
    participant EP as "Endpoint"
    participant R as "Router"
    participant P as "Presenter"
    participant D as "Resource"
    participant DB as "Postgres via Repo"

    Client->>EP: HTTP request
    EP->>R: Plug dispatch
    R->>P: Controller or LiveView handler
    P->>D: Read, update or action call with actor
    D->>D: Validate field and input
    D->>D: Check policy and transition rule
    D->>DB: Select or persist row
    DB-->>D: Row
    D-->>P: Result value
    P-->>Client: Page or JSON:API response

    Note over D,DB: Pricing, feasibility, concurrency guards and state changes belong to the resource.
```

**Diagram sources**
- [endpoint.ex:40-67](file://lib/ash_desk_web/endpoint.ex#L40-L67)
- [router.ex:10-50](file://lib/ash_desk_web/router.ex#L10-L50)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-120](file://lib/ash_desk/booking_domain/booking.ex#L1-L120)

The rationale for keeping business rules in resources is that every access path converges on them:

1. Controllers perform thin read calls such as selecting public attributes.
2. LiveView uses `Ash.get` plus `for_update` and `update` against the booking resource.
3. JSON:API mutations pass through the same `Booking.confirm` and `Booking.cancel` updates.
4. The `submit_offer` custom action is the single place where anti-probing budget, overlap checking and agreed-rate calculation happen.
5. State transitions must satisfy `transition_state(:confirmed)`, which cannot be bypassed by jumping directly to the database.
6. The generator derives public outputs solely from resource introspection, making hidden behavior visible at generation time rather than through controller inspection.

As a result, adding a new presenter, API wrapper or agentic binding requires only exposing the intended resource action—not copying validation or policy logic.

## Detailed Component Analysis

### Presentation layer

#### Endpoint and router

`AshDeskWeb.Endpoint` registers the Phoenix endpoint, LiveView WebSocket and long-poll backends, cookie-backed sessions, static file serving, the `AgenticCors` plug, JSON and multipart parsers, request ID and telemetry pluggables, and finally `AshDeskWeb.Router`. During development it also loads the MCP dev plugin and code reloading helpers.

`AshDeskWeb.Router` declares two stack-aware pipelines:

- `:browser` accepts HTML, fetches session and LiveView flash data, applies root layout, CSRF protection and browser security headers.
- `:api` accepts JSON and routes into either the public `/api/facilities` controller or `AshDeskWeb.AshJsonApiRouter`.

Public discovery routes under `/` do not require the browser pipeline, whereas the Home and LiveView routes go through `:browser`.

```mermaid
flowchart TD
    Start(["HTTP arrives"]) --> Endpoint["Endpoint plugs"]
    Endpoint --> Router{"Router scope"}
    Router -->|"/"| Browser["Browser pipeline"]
    Router -->|"/api"| Api["API pipeline"]
    Browser --> Home["PageController.home"]
    Browser --> Board["ScheduleBoardLive"]
    Api --> Facilities["ApiFacilitiesController.index"]
    Api --> JsonApi["AshJsonApiRouter"]
    JsonApi --> Domain["BookingDomain actions"]
    Home --> Template["Home HEEx template"]
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

#### Controllers and discovery endpoints

| Endpoint | Presenter | Behavior | Policy outcome |
|---|---|---|---|
| `GET /` | `PageController.home` | Renders the Home page | No domain mutation |
| `GET /api/facilities` | `ApiFacilitiesController.index` | Reads public facility attributes and returns a JSON:API document | Uses anonymous actor, so field policies hide `min_acceptable_rate` |
| `GET /.well-known/search` | `DiscoveryController.search` | Markdown listing filtered by name, category, tier and cancellation policy | Only selected public fields touch the record |
| `GET /llms.txt` | `DiscoveryController.llms` | Capability index including generated agent assets | Static string without sensitive details |

The facilities controller explicitly avoids attaching full JSON:API routing to the Facility resource because the locked policy metadata test verifies that no generic JSON:API route exists there. Instead, it invokes the same public `read` action behind the domain authorizer and filters serialization to the documented public attribute set.

The discovery controller similarly computes derived values such as the flexible-cancellation hourly rate only for display. It formats amounts with stable two-decimal rounding and reports both non-refundable and available flexible rates without revealing internal thresholds.

#### LiveView board

`ScheduleBoardLive.mount` subscribes to the `bookings:changes` PubSub topic when the socket is connected and assigns initial board data. Events flow through event handlers that call a shared transition helper. That helper fetches the booking, builds an update changeset using the resource action, validates the current state, then reloads the board. Errors produce informational flashes rather than unhandled exceptions.

The load routine calculates today's UTC day bounds, reads sorted facilities, filters today's bookings, groups them by facility and computes counts for active, pending and confirmed rows. Formatting helpers convert timestamps, monetary values, tier names and statuses into user-friendly labels.

```mermaid
flowchart TD
    Event(["Confirm or cancel event"]) --> Get["Ash.get booking by id"]
    Get --> Changeset["Build update changeset with resource action"]
    Changeset --> Valid{"State transition valid?"}
    Valid -->|Yes| Persist["Ash.update persists new status"]
    Valid -->|No| ErrorFlash["Set error flash message"]
    Persist --> Reload["load_board for fresh slice"]
    ErrorFlash --> Reload
    Reload --> Render(["Re-render ScheduleBoardLive template"])
```

**Diagram sources**
- [schedule_board_live.ex:1-120](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L120)

#### Error responders

`ErrorHTML.render` and `ErrorJSON.render` provide Phoenix defaults. The HTML version emits a plain-text status message, while the JSON version wraps it in an `errors.detail` structure. Neither module inspects domain state.

#### CORS plug

`AshDeskWeb.Plugs.AgenticCors` matches exact manifest and actions paths, any `<name>.network.json` pattern and everything under `/.well-known/`. For those paths it sets `access-control-allow-origin`, answers `OPTIONS` preflight requests with an empty `204` and halts further processing. Other paths, including all `/api/*` routes, remain unaffected by this permissive header.

**Section sources**
- [page_controller.ex:1-7](file://lib/ash_desk_web/controllers/page_controller.ex#L1-L7)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [discovery_controller.ex:1-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L201)
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)
- [error_html.ex:1-24](file://lib/ash_desk_web/controllers/error_html.ex#L1-L24)
- [error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### Domain layer

#### Resource aggregate

`AshDesk.BookingDomain` combines JSON:API support and AI tools, requires always-on authorization, and declares three top-level resources. Tool metadata describes `list_facilities` and `list_bookings`, and the aggregate enforces authorization globally.

```mermaid
classDiagram
    class BookingDomain {
        +authorize always
        +tools list_facilities
        +tools list_bookings
        +resource Facility
        +resource Booking
        +resource NegotiationOffer
    }
    class Facility {
        +string name
        +string category
        +decimal listed_hourly_rate
        +integer capacity
        +atom required_tier
        +atom cancellation_policy
        +decimal cancellation_premium
        +decimal min_acceptable_rate
        +read()
        +create()
        +update()
        +destroy()
        +read_floor()
    }
    class Booking {
        +uuid id
        +datetime start_time
        +datetime end_time
        +integer hours
        +decimal total_price
        +atom status
        +string caller_fingerprint
        +datetime expires_at
        +uuid facility_id
        +read()
        +booking_status()
        +create()
        +confirm()
        +cancel()
        +expire()
        +destroy()
    }
    class NegotiationOffer {
        +read()
        +create()
        +update()
        +submit_offer(args) map
    }
    class TimeWindow {
        +now() datetime
        +latest_start() datetime
    }

    BookingDomain o--> Facility
    BookingDomain o--> Booking
    BookingDomain o--> NegotiationOffer
    Booking --> TimeWindow : "validates timing"
    NegotiationOffer --> Facility : "reads pricing"
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

#### Facility resource

`Facility` owns the bookable-space model. Its public attributes include name, category, listed hourly rate, capacity, required tier, cancellation policy and premium. The private `min_acceptable_rate` is:

- excluded from default selection
- protected by a field policy requiring the admin actor attribute
- marked sensitive
- intentionally absent from JSON:API documents returned through controllers
- intentionally excluded by the generator from public tool definitions

Field policies cover explicit private fields plus a wildcard default allowing always-enabled visibility unless another policy narrows it. Action-level policies make ordinary reads open, restrict `read_floor` to admins and restrict create/update/destroy to admins.

#### Booking resource and lifecycle

`Booking` is the stateful heart of the booking system:

| Element | Rule |
|---|---|
| Initial state | `:pending` |
| `confirm` | Allowed only from `:pending`; rejects expired records |
| `cancel` | Allowed from `:pending` or `:confirmed` |
| `expire` | Transition triggered by an Oban job when `status == :pending` and `expires_at` has passed |
| Overlap | Rejects overlapping `:pending` or `:confirmed` slots for the same facility |
| Clock boundaries | Start must be after now and within the next 365 days |
| End-time consistency | Must equal start time plus hours |
| Persistence | `bookings` table managed by `AshDesk.Repo` |
| Notification | Publishes `bookings:changes` through the PubSub notifier |

The resource uses `compare` validators pointing to remote functions on `TimeWindow.now` and `TimeWindow.latest_start`, ensuring evaluations occur at runtime rather than compile time. A custom validate block enforces that `end_time` equals `start_time` plus the requested number of hours. `after_action` inserts the scheduled expiration trigger into Oban when a booking is created.

```mermaid
stateDiagram-v2
    [*] --> Pending : "create"
    Pending --> Confirmed : "confirm within expires_at"
    Pending --> Cancelled : "cancel"
    Pending --> Expired : "oban expire"
    Confirmed --> Cancelled : "cancel"
    Cancelled --> [*]
    Expired --> [*]
```

**Diagram sources**
- [booking.ex:60-120](file://lib/ash_desk/booking_domain/booking.ex#L60-L120)
- [booking.ex:140-190](file://lib/ash_desk/booking_domain/booking.ex#L140-L190)

#### PostgreSQL constraints

The migration creates `btree_gist`, adds the `bookings_no_overlap` exclusion constraint filtered to active states, adds normal timestamps, defines foreign keys for facilities and a unique index over `(caller_fingerprint, facility_id, start_time, hours)` for `negotiation_offers`. The resource maps these to readable constraint errors, so client-side and controller-handling code receives normalized feedback instead of raw SQL diagnostics.

#### NegotiationOffer resource

`NegotiationOffer.submit_offer` implements the deterministic arbiter contract described in its module documentation. Its high-level responsibilities are:

1. Normalize and validate arguments including trimmed, lowercased and bounded `caller_fingerprint`.
2. Determine the applicable quote from `listed_hourly_rate` and `cancellation_premium`.
3. Enforce time-window boundaries through `TimeWindow`.
4. Guard against duplicate attempts using the unique identity.
5. Claim one probe-budget slot atomically under an advisory lock and within a transaction.
6. Return an agreed rate calculated only from the caller’s budget when it covers the public quote.
7. Create or reject a booking without returning the private floor rate.
8. Release the provisional probe flag for agreed-at-or-above-quote outcomes.
9. Record a generic rejection reason when the budget does not meet the facility’s rule.

Because these rules reside in a single action, clients calling JSON:API, a LiveView workflow, a background process or an agentic tool all receive identical behavior.

#### TimeWindow module

`TimeWindow` exposes two functions returning `DateTime` values. Keeping them as separate captures lets Ash evaluate them inside validation blocks at runtime rather than capturing the Elixir evaluation time.

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

### Infrastructure layer

`AshDesk.Application` defines the startup order:

1. Telemetry
2. Repo
3. Oban configured with the domain and application environment values
4. DNS cluster query node
5. `AshDesk.PubSub`
6. `AshDeskWeb.Endpoint`

It starts the tree as `AshDesk.Supervisor` using `:one_for_one` and forwards runtime configuration changes to the Endpoint.

`AshDesk.Repo` declares the `ash_functions` extension, disables unnecessary default transactions, sets the minimum supported PostgreSQL version to 16.0.0 and provides the standard Ecto repository callback interface expected by AshPostgres.

Migrations are generated from resource snapshots and extended by hand to create the overlap exclusion, timestamp columns, foreign keys and the unique offer attempt index. Oban’s scheduling expression evaluates at execution time so pending bookings whose `expires_at` has passed can be expired reliably after deployment.

**Section sources**
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

### Agentic asset generator

`AshDesk.AgenticWeb.Generator` is a fourth, orthogonal side concern. It reads public information about `AshDesk.BookingDomain` and emits ten artifact categories:

| Artifact | Purpose |
|---|---|
| `agent-manifest.json` | Declares public tools, versions and network identity |
| `ash_desk.hocon` | HOCON description consumed by the generated web assets |
| `ash_desk.network.json` | Network name and topology metadata |
| `links.json` | Stable links published alongside static assets |
| `actions.js` | ES module registering `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking` and `cancel_booking` |
| `agent-mcp.json` | Machine-consumable MCP descriptor |
| `.well-known/nsdeploy.json` | Node-safe deployment linking |
| `.well-known/nsdeploy-agent.json` | Agent-specific deployment descriptor |
| `.well-known/agent-facts.json` | NANDA Agent Facts Card |
| `bridge/action-bridge.html` | Standalone bridge page |
| `bridge/agent-manifest.json` | Bridge-local manifest |

The generator is pure about output derivation: `files/0` takes options and returns `{relative_path, content}` pairs without writing disk. `write!/0` performs the actual write, and `check/0` compares fresh output against existing files for deterministic testing. If an introspected resource or action cannot be found, it raises a descriptive error instead of silently generating incomplete artifacts.

Only public actions are emitted. Internal administrative and lifecycle actions stay server-side.

```mermaid
flowchart TD
    Start(["Generator invocation"]) --> Introspect["Read domain, resources, attributes, actions and JSON:API routes"]
    Introspect --> Build["Build tool definitions and metadata"]
    Build --> Encode["Encode through OrderedJson"]
    Encode --> Manifest["agent-manifest.json"]
    Encode --> Hocon["ash_desk.hocon"]
    Encode --> Network["ash_desk.network.json"]
    Encode --> Links["links.json"]
    Encode --> Actions["actions.js"]
    Encode --> Mcp["agent-mcp.json"]
    Encode --> WellKnown[".well-known descriptors"]
    Encode --> Bridge["bridge assets"]
    Write(["Write!"]) --> Disk(["priv/static directory"])
    Check(["Check"]) --> Compare["Compare with disk"]
    Compare --> Same{"Identical?"}
    Same -->|Yes| Pass[":ok"]
    Same -->|No| Stale[":error stale_paths"]
```

**Diagram sources**
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

**Section sources**
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)

## Dependency Analysis

```mermaid
graph LR
    subgraph Presentation
        RC["Request Channel<br/>Endpoint and Router"]
        PC["Controllers"]
        LV["LiveView"]
    end

    subgraph Domain
        FAC["Facility resource"]
        BK["Booking resource"]
        NO["NegotiationOffer resource"]
        BD["BookingDomain"]
        TW["TimeWindow"]
    end

    subgraph Infrastructure
        RP["Repo"]
        PG["Postgres"]
    end

    subgraph Generator
        GEN["AgenticWeb.Generator"]
    end

    RC --> PC
    RC --> LV
    PC --> FAC
    LV --> BK
    LV --> FAC
    RV["Routing adapter"] --> BD
    BD --> FAC
    BD --> BK
    BD --> NO
    BK --> TW
    FAC --> RP
    BK --> RP
    NO --> FAC
    NO --> RP
    RP --> PG
    GEN --> BD
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facilitiy.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-120](file://lib/ash_desk/booking_domain/booking.ex#L1-L120)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)

### Cross-layer dependency contracts

| Relationship | Direction | Contract |
|---|---|---|
| Presentation → Domain | One-way | Call resource actions and read public attributes; do not manipulate persistence or state directly |
| Domain → Infrastructure | One-way | Use `AshDesk.Repo` exclusively; avoid Ecto shortcuts that bypass resource validations |
| Domain → Domain | Bidirectional but shallow | `NegotiationOffer` references `Facility` for pricing and `Booking` for settlement; relationships are expressed through actions rather than controller orchestration |
| Generator → Domain | Introspective | Reads resource definitions, public actions and routes without starting processes or performing mutations |
| Infrastructure → Domain | Configuration only | Oban is initialized with the registered domain and queues |
| Infrastructure → Presentation | Configuration only | Endpoint is started as a child of the application supervisor |

Two design risks are reduced by this split:

- **Logic drift**: changing a controller alone cannot alter pricing or state behavior.
- **Testing explosion**: tests focus on resource contracts through actions, fixtures and actors instead of reconstructing full request/response chains for every business scenario.

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [schedule_board_live.ex:1-120](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L120)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Performance Considerations

The implementation already favors efficient queries over heavy computation in presenters:

| Decision | Benefit |
|---|---|
| `select` includes only needed fields | Reduces column traffic and serializer payload |
| In-memory sort by lowercase name and ID in the facilities controller | Avoids collation differences and produces deterministic lists |
| PostgreSQL exclusion constraint for overlap | Prevents race conditions outside application memory |
| Conditional `INSERT ... SELECT` with advisory lock | Keeps concurrent probing within a deterministic budget |
| Remote capture function for clock validations | Defers to the server at runtime without locking the compiler |
| Per-topic PubSub broadcast for LiveView | Lets one visitor reload only their own board |
| Deterministic generator using ordered JSON | Makes asset caching and diff checks reliable |

Potential refinement opportunities without changing behavior are:

1. Add indexed predicates for recurring booking searches if calendar queries grow beyond today’s range.
2. Consider a dedicated projection for the LiveView board when facilities count increases significantly.
3. Keep generator inputs pinned through `OrderedJson` and snapshot diffs so CI can detect accidental reordering.
4. Monitor Oban queues when future mutations add more scheduled jobs.
5. Validate that the `AgenticCors` whitelist stays synchronized with newly added static asset URLs.

## Troubleshooting Guide

| Symptom | Likely cause | Where to inspect |
|---|---|---|
| Missing `min_acceptable_rate` in API output | Field policy blocks anonymous readers and `public? false` excludes it from selection | `Facility` field policies and attributes |
| Booking overlap rejected without detailed message | PostgreSQL exclusion constraint normalization hides driver internals | `Booking` custom statements and constraint-name mapping |
| Expired booking not changing state | Oban scheduler not running or missing `where` predicate | `Booking.oban` trigger, `expires_at` and scheduler queue |
| Confirmation still fails | Transition requires non-expired `expires_at` or illegal previous status | `Booking.confirm` validator and `state_machine` definition |
| Generator produces fewer actions than expected | Action is not public, lacks a description, or has no corresponding JSON:API route | `tool_definitions`, `public_action!`, `json_api_route!` |
| Static asset appears offline to cross-origin agents | Path not covered by `agentic_path?` | `AshDeskWeb.Plugs.AgenticCors` |
| LiveView board does not refresh | Socket not subscribed or wrong PubSub topic/namespace | `ScheduleBoardLive` subscription topic and `Booking` notifier settings |
| Offer returns too many repeated errors | Unique offer attempt index or anti-probing budget already reached | `negotiation_offers_unique_offer_attempt_index` and `@probe_budget` |

The shared failure pattern across these cases is intentional: business rules are enforced where they are declared, and presenters translate results into user-visible messages. Tests in the suite exercise lifecycle transitions, overlap constraints, negotion determinism and generator stability, providing concrete regression anchors for the most fragile behaviors.

**Section sources**
- [facility.ex:40-70](file://lib/ash_desk/booking_domain/facility.ex#L40-L70)
- [booking.ex:120-200](file://lib/ash_desk/booking_domain/booking.ex#L120-L200)
- [generator.ex:120-200](file://lib/ash_desk/agentic_web/generator.ex#L120-L200)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

## Conclusion

AshDesk maintains a clean separation between the way users reach the system, what the system knows about bookings and where those facts are stored. The domain layer is the authoritative owner of facilities, bookings, negotiation outcomes, time boundaries and transitions. The presentation layer composes routes, renders interfaces and serializes responses without duplicating pricing rules or state checks. The infrastructure layer owns process supervision, database connectivity and asynchronous scheduling. The generator is a disciplined observer that keeps external tool definitions consistent with the domain’s public surface.

This arrangement makes the application easier to extend because every new access method—controller, LiveView event, JSON:API route or agentic tool—consumes the same resources and receives the same validations, policies and atomic guarantees.

## Appendices

### Module index by layer

**Presentation**

`AshDeskWeb.Endpoint`, `AshDeskWeb.Router`, `AshDeskWeb.AshJsonApiRouter`, `AshDeskWeb.PageController`, `AshDeskWeb.ApiFacilitiesController`, `AshDeskWeb.DiscoveryController`, `AshDeskWeb.ErrorHTML`, `AshDeskWeb.ErrorJSON`, `AshDeskWeb.ScheduleBoardLive`, `AshDeskWeb.Plugs.AgenticCors`.

**Domain**

`AshDesk.BookingDomain`, `AshDesk.BookingDomain.Facility`, `AshDesk.BookingDomain.Booking`, `AshDesk.BookingDomain.NegotiationOffer`, `AshDesk.BookingDomain.TimeWindow`.

**Infrastructure**

`AshDesk.Repo`, `AshDesk.Application`, `priv/repo/migrations/20261219081427_add_booking_domain.exs`.

**Generator side concern**

`AshDesk.AgenticWeb.Generator` and the `mix ash_agentic_web.gen` task.

**Section sources**
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)