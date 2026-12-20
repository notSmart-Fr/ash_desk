# Architecture Overview

<cite>
**Referenced Files in This Document**
- [router.ex](file://lib/ash_desk_web/router.ex)
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [application.ex](file://lib/ash_desk/application.ex)
- [repo.ex](file://lib/ash_desk/repo.ex)
- [config.exs](file://config/config.exs)
- [runtime.exs](file://config/runtime.exs)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [universal-bridge.md](file://docs/universal-bridge.md)
- [mix.exs](file://mix.exs)
- [Architecture.md](file://Architecture.md)
</cite>

## Table of Contents
1. Introduction
2. Project Structure
3. Core Components
4. Architecture Overview
5. Detailed Component Analysis
6. Dependency Analysis
7. Performance Considerations
8. Troubleshooting Guide
9. Conclusion

## Introduction

AshDesk is an Elixir and Phoenix application that combines three responsibilities:

- A real-time booking dashboard built with Phoenix LiveView.
- An Ash domain modeling facilities, bookings, negotiation offers, and their business rules.
- A deterministic asset generator and a browser-side Universal Bridge exposing read-only discovery and selected public mutations to agent runtimes.

The system deliberately separates public agent-facing capabilities from administrative and lifecycle actions. Deterministic Elixir validation, state-machine transitions, database constraints, and field policies replace runtime LLM decisions for pricing and policy enforcement. Background expiration work runs through Oban so the web layer remains responsive and stateless.

This document explains how requests flow from the Router into Ash JSON:API resources, how state changes reach LiveView consumers, and how the Generator converts domain metadata into static agentic assets consumed by agent runtimes and the Universal Bridge.

## Project Structure

The repository follows standard Phoenix conventions plus an Ash domain subtree and an agentic Web asset pipeline:

| Area | Responsibility |
|---|---|
| `lib/ash_desk_web` | Phoenix layers: Endpoint, Router, plugs, controllers, LiveView, Telemetry |
| `lib/ash_desk` | OTP Application, Repo, BookingDomain aggregate, resource modules, Mailer |
| `lib/ash_desk/agentic_web` | Asset Generator and ordered JSON encoder used only for deterministic output |
| `lib/mix/tasks` | `mix ash_agentic_web.gen`, which triggers generation or strict checks |
| `priv/static` | Served agents, manifests, network topology, bridge assets, and generated output |
| `priv/repo` | Postgres migrations and resource snapshots |
| `test` | Unit tests under `ash_desk` and integration tests under `ash_desk_web` |
| `config` | Compile-time defaults, runtime secrets, MIME behavior, and logger formatting |
| `docs` | Universal Bridge specification, architecture notes, and test evidence |

```mermaid
graph TB
    subgraph "Web Layer"
        Endpoint["Phoenix Endpoint"]
        BrowserPipeline[":browser Pipeline"]
        ApiPipeline[":api Pipeline"]
        Router["AshDeskWeb.Router"]
        Cors["AgenticCors Plug"]
        JsonApiRouter["AshJsonApiRouter"]
        LiveView["ScheduleBoardLive"]
    end

    subgraph "Agentic Asset Pipeline"
        Generator["Generator Module"]
        StaticAssets["priv/static Artifacts"]
        UniversalBridge["Universal Bridge"]
    end

    subgraph "Domain Layer"
        Domain["BookingDomain"]
        Facility["Facility Resource"]
        Booking["Booking Resource"]
        Offer["NegotiationOffer Resource"]
    end

    subgraph "Infrastructure"
        Postgres[("Postgres")]
        PubSub["Phoenix.PubSub"]
        Oban["Oban Scheduler"]
    end

    Router -->|Browser routes| BrowserPipeline
    Router -->|API routes| ApiPipeline
    Router -->|Web socket| LiveView
    ApiPipeline --> JsonApiRouter
    Endpoint --> Cors
    Endpoint --> Router
    BrowserPipeline --> LiveView
    JsonApiRouter --> Domain
    Domain --> Facility
    Domain --> Booking
    Domain --> Offer
    Facility --> Postgres
    Booking --> Postgres
    Offer --> Postgres
    Booking --> PubSub
    LiveView --> PubSub
    Booking --> Oban
    Generator --> StaticAssets
    StaticAssets --> UniversalBridge
    Cors --> StaticAssets
```

**Diagram sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [generator.ex:1-90](file://lib/ash_desk/agentic_web/generator.ex#L1-L90)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config.exs:1-145](file://config/config.exs#L1-L145)
- [Architecture.md:1-70](file://Architecture.md#L1-L70)

## Core Components

### Presentation Layer

Phoenix serves static files, optional OpenAI/Swagger UI scaffolding, API endpoints, and a LiveView schedule board.

The Endpoint configures:

- Cookie-signed session storage with `Lax` same-site policy.
- LiveView WebSocket and long-polling sockets.
- The custom `AgenticCors` plug before static serving.
- JSON parsers including AshJsonApi's parser.
- Request ID propagation and telemetry.
- `Phoenix.LiveDashboard` request logging.
- Development-only Tidewave and AI MCP dev tools.
- Bandit-backed Phoenix router as the final server plug.

The Router defines two HTTP pipelines:

- `:browser` sets HTML accept headers, session handling, forgery protection, secure headers, and root layout. It connects `/` to `ScheduleBoardLive`.
- `:api` accepts JSON and forwards API traffic to both the JSON:API router and legacy controller routes.

Public routes include `.well-known/search`, `llms.txt`, facility index data, and Swagger UI when configured.

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

### AgenticCors Pluggable Boundary

`AgenticCors` is intentionally narrow. It detects exact paths and file-name patterns for public agent assets such as manifest files, action scripts, `.well-known/` entries, and dynamic `<name>.network.json` files. For matching requests it:

1. Adds `Access-Control-Allow-Origin: *`.
2. Returns an immediate `204 No Content` response with preflight headers for `OPTIONS`.
3. Leaves all other requests untouched, including `/api/*`, `/`, and LiveView endpoints.

Because the allowlist is declarative, the default security posture stays restrictive. Admin APIs and LiveView endpoints do not receive broad CORS headers unless explicitly listed.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### Domain and Resources

`BookingDomain` is the single source of truth. It enables `AshJsonApi.Domain` and `AshAi`, authorizes by default, declares tools for public listing, and registers three resources.

`Facility` models bookable spaces. Its private seller floor attribute is marked sensitive, excluded from default selection, and protected by a field policy allowing only admin actors. Public reads remain available; an admin-specific read action is restricted by both action-level policy and prepared select scope.

`Booking` models time-bounded slots using:

- An Ash state machine with initial `:pending`, valid `confirm`, `cancel`, and `expire` transitions.
- PostgreSQL exclusion constraints over `facility_id` and `(start_time, end_time)` for active bookings.
- Client-side validations requiring future start times within 365 days and consistent `end_time = start_time + hours`.
- An Oban trigger enqueued after successful creation to expire pending bookings once `expires_at` passes.
- A specialized public status action selecting only required fields.

`NegotiationOffer` implements a deterministic arbiter rather than delegating pricing decisions to an LLM. It validates arguments, enforces caller fingerprint normalization, prevents duplicate attempts, counts probe-budget consumption atomically inside a transaction-scoped advisory lock, and computes quotes from public pricing and cancellation premium. Its outcomes avoid revealing the hidden minimum rate or internal database constraint details.

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Infrastructure Services

`Application` starts Telemetry, the Postgres Repo, Oban using `AshOban.config`, DNS cluster resolution, Phoenix PubSub named `AshDesk.PubSub`, and the Phoenix Endpoint.

`AshDesk.Repo` extends `AshPostgres.Repo`, declares installed extensions, disables unnecessary automatic transactions by default, and requires Postgres 16.0 or later.

Postgres schema includes:

- `facilities` with human-readable attributes and private pricing floor.
- `bookings` with UTC timestamps, UUID primary key, foreign key reference, and an exclusion constraint guarded by the `btree_gist` extension.
- `negotiation_offers` with caller identity, slot parameters, outcome tracking, and a unique offer-attempt constraint.

**Section sources**
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

### Agentic Asset Subsystem

The Generator introspects `BookingDomain`, its public resources, public attributes, action descriptions, and JSON:API routes. It produces:

- Manifests describing discoverable tools.
- Network topology definitions.
- Static JavaScript action bindings.
- Discovery cards and bridges.

It deliberately excludes server-only concerns such as `create`, `update`, `destroy`, `read_floor`, and server-side caller identity from public assets. The output is deterministic and byte-identical across runs, enabling CI integrity verification without runtime randomness.

The Mix task either writes these files or fails when they drift from freshly generated content.

**Section sources**
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Architecture Overview

At a high level, AshDesk is a layered system with clear boundaries:

| Layer | Primary Responsibility | Boundary Rule |
|---|---|---|
| Presentation | Router, plugs, JSON controllers, LiveView, static assets | Owns HTTP framing, routing, and presentation rendering |
| Domain | BookingDomain aggregate and resources | Owns validation, authorization, state transitions, pricing rules |
| Infrastructure | Postgres, Oban, PubSub, endpoint stack | Owns persistence, scheduling, pub/sub wiring |
| Agentic Assets | Generator, manifests, Universal Bridge | Owns deterministic artifact generation and cross-runtime registration |

```mermaid
graph LR
    Client["Agent Runtime<br/>or Browser"] --> Router["AshDeskWeb.Router"]
    Router --> Cors["AgenticCors Plug"]
    Router --> BrowserPipe[":browser"]
    Router --> ApiPipe[":api"]
    BrowserPipe --> LiveView["ScheduleBoardLive"]
    ApiPipe --> JsonApi["AshJsonApiRouter"]
    JsonApi --> Domain["BookingDomain"]
    Domain --> Policy["Field and Action Policies"]
    Domain --> State["State Machine"]
    Domain --> Validation["Elixir Validations"]
    Policy --> Postgres[("Postgres")]
    State --> Postgres
    Validation --> Postgres
    Domain --> PubSub["Phoenix.PubSub"]
    Domain --> Oban["Oban Cron Trigger"]
    LiveView --> PubSub
    Generator["Generator"] --> Manifests["Manifests and Actions.js"]
    Manifests --> Bridge["Universal Bridge"]
    Cors --> Manifests
```

**Diagram sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [generator.ex:1-90](file://lib/ash_desk/agentic_web/generator.ex#L1-L90)

## Detailed Component Analysis

### Request Flow Through Router, Pipelines, and JsonApiRouter

A public API request enters through `Endpoint`, where parsers prepare JSON input and telemetry records timing. Routing then selects either the `:api` or `:browser` pipeline.

For JSON:API calls:

1. The client sends `Content-Type: application/json` or uses a compatible path.
2. `Endpoint` adds global headers, parses JSON through AshJsonApi parser support, assigns a request ID, and delegates to `Router`.
3. The `"/api"` and `"/api/json"` scopes match the `:api` pipeline.
4. Legacy `GET /api/facilities` reaches `ApiFacilitiesController:index`.
5. Remaining `/api*` requests forward to `AshJsonApiRouter`.
6. The JsonApiRouter resolves `BookingDomain` resources, builds actions, evaluates authorizers and policies, and executes persistence operations.
7. Responses are returned with `application/vnd.api+json`.

CORS is applied early at the Endpoint for public static paths. It does not interfere with normal API responses.

```mermaid
sequenceDiagram
    participant Agent as "Agent or Browser"
    participant Endpoint as "Phoenix Endpoint"
    participant Router as "AshDeskWeb.Router"
    participant Pipeline as ":api Pipeline"
    participant JsonApi as "AshJsonApiRouter"
    participant Resource as "BookingResource"
    participant DB as "Postgres"

    Agent->>Endpoint: "JSON HTTP request"
    Endpoint->>Endpoint: "Telemetry, parser, request ID"
    Endpoint->>Router: "Dispatch"
    Router->>Pipeline: "Apply :api accepts"
    Pipeline->>JsonApi: "Forward /api*"
    JsonApi->>Resource: "Build and authorize action"
    Resource->>DB: "Read or write"
    DB-->>Resource: "Row result"
    Resource-->>JsonApi: "Validated result"
    JsonApi-->>Agent: "JSON:API response"
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

### Broadcast-to-LiveView Flow via Ash.Notifier.PubSub

`ScheduleBoardLive` subscribes to topic `"bookings:changes"` during connection. Any process writing booking state through Ash can notify this topic. When the LiveView receives `"booking_changed"`, it reloads today's facilities, active bookings, per-facility groupings, and statistics without page refresh.

Human interactions on the board submit confirm or cancel events. Each event performs a controlled update through an Ash changeset with an explicit actor, then displays either a success flash or a defensive error message when concurrent updates invalidate the requested transition.

```mermaid
sequenceDiagram
    participant Visitor as "Visitor Browser"
    participant LiveView as "ScheduleBoardLive"
    participant PubSub as "Phoenix.PubSub"
    participant Domain as "Booking Domain"
    participant DB as "Postgres"

    LiveView->>PubSub: "Subscribe to bookings:changes"
    Visitor->>LiveView: "Confirm or Cancel"
    LiveView->>Domain: "Update booking status"
    Domain->>DB: "Persist state change"
    Domain->>PubSub: "Notify bookings:changes"
    PubSub-->>LiveView: "Booking changed"
    LiveView->>Domain: "Reload today's board"
    Domain-->>LiveView: "Facilities and bookings"
    LiveView-->>Visitor: "Updated dashboard"
```

**Diagram sources**
- [schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

**Section sources**
- [schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)

### Expiration and Background Work

Expiration is modeled as an explicit state machine transition from `:pending` to `:expired`. The `create` action schedules an Oban job using the booking’s own `expires_at`. An Oban cron trigger periodically finds pending bookings whose `expires_at` has passed and applies the `expire` action through Ash.

This design keeps time-dependent logic deterministic:

- Validation ensures the request represents a future slot within one year.
- Business rule determines expiry intent through booking lifetime.
- Persistence enforces overlap constraints.
- Scheduled background work completes transitions only after the defined condition holds.

```mermaid
flowchart TD
    Start["Create Booking"] --> Validate["Validate start_time, hours, end_time"]
    Validate --> Valid{"Input Valid?"}
    Valid -->|No| Error["Return Invalid Error"]
    Valid -->|Yes| Insert["Persist Pending Booking"]
    Insert --> Schedule["Enqueue Oban Expiration Job"]
    Schedule --> Wait{"expires_at Passed?"}
    Wait -->|No| Busy["Keep Booked Interval Active"]
    Wait -->|Yes| Expire["Apply Transition to Expired"]
    Expire --> End["Release Slot for Overlap Constraint"]
```

**Diagram sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Generator, Static Assets, and Universal Bridge

The Generator derives five public tools from domain introspection:

- List facilities.
- Look up booking status.
- Submit negotiation offer.
- Confirm booking.
- Cancel booking.

Generated artifacts describe method, route path, argument schemas, effects, and irreversible warnings. They do not include hidden pricing floors, caller fingerprints, or administrative-only actions.

The Mix task enforces deterministic output. In production deployments, static assets are served directly by the Endpoint, while public discovery URLs carry `AgenticCors` headers for browser-based agent discovery. The Universal Bridge then loads the manifest, imports generated action bindings, and registers tools into supported host runtimes.

```mermaid
flowchart LR
    DomainMeta["Compiled BookingDomain Metadata"] --> Generator["Generator"]
    Generator --> Manifest["agent-manifest.json"]
    Generator --> Network["ash_desk.network.json"]
    Generator --> Actions["actions.js"]
    Generator --> Facts[".well-known/agent-facts.json"]
    Generator --> BridgeDocs["bridge/action-bridge.html"]
    Manifest --> Universal["Universal Bridge"]
    Actions --> Universal
    Network --> Universal
    Facts --> Discovery["Agent Discovery"]
    Universal --> Runtimes["Cognizant Runtime<br/>or Chrome WebMCP"]
```

**Diagram sources**
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [universal-bridge.md:1-119](file://docs/universal-bridge.md#L1-L119)

**Section sources**
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [universal-bridge.md:1-119](file://docs/universal-bridge.md#L1-L119)

### Class and Resource Relationships

```mermaid
classDiagram
    class BookingDomain {
        +jsonApiAuthorization()
        +toolListFacilities()
        +toolListBookings()
        +registerResources()
    }

    class Facility {
        +uuid id
        +string name
        +string category
        +decimal listed_hourly_rate
        +integer capacity
        +atom required_tier
        +atom cancellation_policy
        +decimal cancellation_premium
        -decimal min_acceptable_rate
        +readAction()
        +adminFloorRead()
        +createAction()
        +updateAction()
        +destroyAction()
    }

    class Booking {
        +uuid id
        +uuid facility_id
        +datetime start_time
        +datetime end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +atom cancellation_policy
        +text caller_fingerprint
        +datetime expires_at
        +text status
        +createAction()
        +statusReadAction()
        +confirmAction()
        +cancelAction()
        +expireAction()
    }

    class NegotiationOffer {
        +uuid id
        +uuid facility_id
        +datetime start_time
        +bigint hours
        +decimal max_budget
        +text caller_fingerprint
        +boolean include_flexible_cancellation
        +text outcome
        +decimal agreed_hourly_rate
        +uuid booking_id
        +boolean counts_as_probe
        +submitOfferAction()
    }

    class TimeWindow {
        +now()
        +latest_start()
    }

    BookingDomain --> Facility : "declares resource"
    BookingDomain --> Booking : "declares resource"
    BookingDomain --> NegotiationOffer : "declares resource"
    Booking --> Facility : "references by facility_id"
    NegotiationOffer --> Facility : "evaluates against facility pricing"
    Booking --> TimeWindow : "validates time windows"
    NegotiationOffer --> TimeWindow : "validates time windows"
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Dependency Analysis

External dependencies define infrastructure characteristics:

- Ash framework and extensions supply DDD-style resources, JSON:API, state machines, observability tools, and Oban integration.
- Phoenix provides routing, LiveView, Telemetry, and PubSub.
- AshPostgres maps Ecto-backed resources to Postgres tables.
- Oban manages background jobs and scheduled triggers.
- Bandit hosts the Phoenix endpoint.
- OpenApiSpex supports swagger-ui exposure.
- Logger formats timestamped messages with request context.

Runtime configuration pins:

- Oban engine to Basic, notifier to Postgres PG, queue limits, poll interval, lifeline rescue window, and pruner age.
- Postgres version to 16+.
- Default keyset pagination and transactional behavior through Ash compatibility flags.
- Production port, pool size, secret base, host, and optional IPv6 socket options.

```mermaid
graph TB
    Mix["mix.exs Dependencies"] --> Ash["ash"]
    Mix --> AshPostgres["ash_postgres"]
    Mix --> AshJsonApi["ash_json_api"]
    Mix --> AshStateMachine["ash_state_machine"]
    Mix --> AshOban["ash_oban"]
    Mix --> Phoenix["phoenix"]
    Mix --> LiveView["phoenix_live_view"]
    Mix --> Bandit["bandit"]
    Mix --> Telemetry["telemetry_metrics"]
    Mix --> OpenApiSpex["open_api_spex"]

    Application["Application Supervisor"] --> Repo["AshDesk.Repo"]
    Application --> ObanService["Oban"]
    Application --> PubSubService["Phoenix.PubSub"]
    Application --> Endpoint["Phoenix.Endpoint"]

    Config["config/runtime.exs"] --> Postgres["Postgres URL and Pool"]
    Config --> Secrets["SECRET_KEY_BASE and Host"]
```

**Diagram sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [config.exs:1-145](file://config/config.exs#L1-L145)
- [runtime.exs:1-147](file://config/runtime.exs#L1-L147)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [config.exs:1-145](file://config/config.exs#L1-L145)
- [runtime.exs:1-147](file://config/runtime.exs#L1-L147)

## Performance Considerations

AshDesk's performance model relies on four main choices:

1. **Stateless web layer.** Requests enter Bandit, pass through lightweight plugs, and reach Ash resources. No request-wide shared mutable state reduces horizontal scaling complexity.

2. **Two-tier concurrency enforcement.**
   - Elixir validations run close to application code, catching obvious violations early.
   - PostgreSQL `EXCLUDE USING gist` prevents overlapping pending or confirmed bookings even when multiple sessions arrive simultaneously.
   - Transaction-scoped advisory locks and conditional inserts keep proposal budget accounting safe under concurrency.

3. **Controlled background work.**
   - Oban uses the Basic engine, Postgres notifier, and a limited default queue.
   - Poll interval and pruner settings preserve compute budgets while still expiring stale pending bookings.
   - Time-dependent processing happens off the request path.

4. **Deterministic artifacts.**
   - The Generator computes output purely from compiled domain information.
   - CI can detect unintended drift without running services.
   - Static assets reduce server CPU and avoid runtime LLM calls for agent discovery.

Trade-offs acknowledged in the codebase include:

- The anti-probing budget protects per `(caller_fingerprint, facility_id)` but does not currently implement edge IP or session-level rate limiting.
- Field policy redaction protects private attributes, but transport-layer TLS should be provided outside the application.
- Public CORS allows any origin for discovered static assets because those resources must remain openly discoverable from arbitrary browser contexts.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Missing Database Credentials in Production

Runtime configuration raises an explicit error if `DATABASE_URL` or `SECRET_KEY_BASE` is unavailable in production. Check environment variables before deployment. If the application fails to start with missing secrets, update the deployment environment first and restart the process.

**Section sources**
- [runtime.exs:1-147](file://config/runtime.exs#L1-L147)

### Duplicate Offer Attempts

`NegotiationOffer` maintains a unique constraint over caller fingerprint, facility, start time, and hours. If an agent resubmits the same slot parameters, Ash returns an invalid-error shape instead of creating another attempt row. A generic user-facing message avoids leaking internal database identities.

Check:

- Whether caller fingerprint normalization was applied before submission.
- Whether the retry comes from a different process using the same normalized identity.
- Whether `start_time`, `hours`, and `facility_id` are unchanged between calls.

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

### Concurrent Booking Conflicts

Overlapping time slots for `:pending` and `:confirmed` bookings violate the `bookings_no_overlap` constraint. Errors surface through Ash errors rather than raw Postgres SQL, protecting clients from leaking internal table structure.

If conflicts appear unexpectedly, validate:

- That `end_time` equals `start_time + hours`.
- That the facility identity is correct.
- That an earlier booking has not already been confirmed for the same interval.
- That expired bookings have moved out of the constrained state set.

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

### Stale Agentic Assets

The Mix task fails when generated files differ from fresh output. Before changing domain metadata:

1. Run `mix compile`.
2. Generate new assets.
3. Verify the diff.
4. Commit deterministic JSON output separately from runtime changes.

If tests report stale assets, regenerate before running assertions.

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)

### Live Dashboard Not Showing Updates

The schedule board subscribes to `"bookings:changes"`. If updates do not appear:

- Verify LiveView is connected through the expected Phoenix socket.
- Ensure the publisher emits the `"booking_changed"` broadcast on the same topic.
- Confirm that the booking update succeeds and is not rejected by policy or validation.

**Section sources**
- [schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)

## Conclusion

AshDesk combines a Phoenix web layer, an Ash-driven domain, reliable Postgres constraints, scheduled background work, and a deterministic agentic asset pipeline.

The most important architectural decisions are:

- Use Ash as the domain boundary. Embed validations, policies, state machines, and authorization where they affect every code path rather than scattering them across separate services.
- Enforce concurrency twice. Validate early in Elixir and prevent overlap at the Postgres constraint layer. Treat database constraints as the last line of defense, not documentation.
- Keep pricing determinism in Elixir. Let the negotiation arbiter use facility attributes and caller budget without involving LLM reasoning in hot paths.
- Separate public from admin and lifecycle operations by naming, prepared select scopes, and field policies. Never serialize hidden floors or internal identifiers into public output.
- Offload expiry to Oban. The web layer should never wait for a timer; instead, schedule a durable transition that runs independently of request duration.
- Publish deterministic assets. Code-generated JSON and JS eliminate human drift and make CI audits easier than runtime contract testing alone.

Future improvements should continue to respect existing boundaries: strengthen edge-rate controls beside fingerprint budgets, expand audit logging for negotiation outcomes, and keep CORS scoped only to genuinely public static assets.

[No sources needed since this section summarizes without analyzing specific files]