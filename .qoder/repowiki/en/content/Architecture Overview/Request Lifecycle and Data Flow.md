# Request Lifecycle and Data Flow

<cite>
**Referenced Files in This Document**
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [schedule_board_live_test.exs](file://test/ash_desk_web/live/schedule_board_live_test.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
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

AshDesk is a Phoenix + Ash Framework booking application that exposes two distinct client interfaces for the same resource model:

- A browser-based LiveView schedule board at `/`, which renders facilities and today's bookings with real-time updates.
- A JSON API surface under `/api` and `/api/json`, driven by `AshJsonApi.Router`.

The request lifecycle starts at the Phoenix `Endpoint`, passes through the `AgenticCors` plug, routes to either the browser pipeline or the JSON API routers, and finally executes Ash resource actions against Postgres. Write operations additionally transition resources through an Ash state machine, emit PubSub events, and (for bookings) schedule expiration via Oban.

This document traces each principal HTTP path:

- Offer submission through `NegotiationOffer.submit_offer`.
- Booking creation through `Booking.create`.
- Booking status lookup through `GET /api/bookings/:id/status`.
- LiveView board loading and subscription.
- Write-back-to-live re-rendering.
- Asynchronous background expiration.

## Project Structure

The application follows a layered structure:

| Layer | Responsibility | Representative files |
|---|---|---|
| Edge and routing | Connection handling, CORS, routing decisions | [endpoint.ex](file://lib/ash_desk_web/endpoint.ex), [router.ex](file://lib/ash_desk_web/router.ex) |
| CORS enforcement | Permissive cross-origin headers only for agent discovery assets | [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex) |
| JSON API gateway | Bridges `AshJsonApi` into `AshDesk.BookingDomain` | [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex) |
| Public controller fallback | Legacy listing endpoint with explicit public field selection | [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex) |
| Domain resources | Facilities, bookings, negotiation offers, time-window helpers | [facility.ex](file://lib/ash_desk/booking_domain/facility.ex), [booking.ex](file://lib/ash_desk/booking_domain/booking.ex), [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex), [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex) |
| Browser interface | Live scheduling board and its view helpers | [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex) |
| Persistence | Ecto migrations, resource snapshots, seeds | [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs), [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs) |

```mermaid
graph TB
    Client["HTTP Client<br/>Browser or Agent"]
    Endpoint["Phoenix Endpoint<br/>Session, Parsers, Router mount"]
    Cors["AgenticCors Plug<br/>Asset-only OPTIONS preflight"]
    Router["AshDeskWeb.Router<br/>:browser and :api pipelines"]
    ApiController["ApiFacilitiesController<br/>GET /api/facilities"]
    ApiRouter["AshJsonApiRouter<br/>Binds BookingDomain"]
    OfferAction["NegotiationOffer submit_offer"]
    BookingResource["Booking Resource<br/>create, confirm, cancel, expire"]
    FacilityResource["Facility Resource<br/>read and admin-only floor access"]
    BoardLive["ScheduleBoardLive<br/>PubSub reloads board"]
    Postgres[("Postgres")]

    Client --> Endpoint
    Endpoint --> Cors
    Cors --> Router
    Router --> ApiController
    Router --> ApiRouter
    Router --> BoardLive
    ApiRouter --> OfferAction
    ApiRouter --> BookingResource
    BoardLive --> FacilityResource
    BoardLive --> BookingResource
    OfferAction --> FacilityResource
    OfferAction --> BookingResource
    OfferAction --> Postgres
    BookingResource --> Postgres
    FacilityResource --> Postgres
    ApiRouter --> Postgres
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

## Core Components

### Phoenix Entry Pipeline

The `Endpoint` configures cookies, LiveSocket connectivity, static asset serving, parser plugins, session handling, and finally mounts `AshDeskWeb.Router`. It accepts URL-encoded, multipart, JSON, and JSON:API bodies. The last stage before returning from the plug stack is the router module itself.

The router defines three meaningful route families:

| Route scope | Pipeline | Handler | Notes |
|---|---|---|---|
| `/api/json/*` | `:api` | `OpenApiSpex.Plug.SwaggerUI` and `AshJsonApiRouter` | Swagger proxy plus full domain router |
| `/api/*` | `:api` | `ApiFacilitiesController.index` and `AshJsonApiRouter` | Public facility listing and resource router |
| `/` | `:browser` | `ScheduleBoardLive` | Root board page with LiveSocket connectivity |

The `:browser` pipeline fetches sessions, flash data, root layout, CSRF protection, and secure headers. The `:api` pipeline restricts accepted media type to JSON.

### AgenticCors Plug

`AgenticCors` applies permissive CORS headers only to agent-discovery asset paths:

| Path category | Covered pattern | Behavior |
|---|---|---|
| Exact manifest and bridge assets | `/agent-manifest.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js` | Adds allowed-origin header and answers `OPTIONS` with a 204 |
| Agent network manifests | Any `/<name>.network.json` | Same preflight behavior |
| Well-known documents | Any path beginning with `/.well-known/` | Same preflight behavior |

For these paths, the plug adds `access-control-allow-origin: *`, writes preflight response headers when the method is `OPTIONS`, responds with 204, and halts. For all other requests, including `/api/*` and `/`, the connection is passed through unchanged.

This design intentionally does not grant permissive cross-origin behavior to API endpoints. Agent code must use standard API semantics for `/api/*`.

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### JSON API Gateway

`AshDeskWeb.AshJsonApiRouter` binds the complete `AshDesk.BookingDomain` domain to the JSON API surface, including its resources, actions, routes, authorizers, and serializers. No separate resource-level router configuration is required at this layer; binding the domain is sufficient.

The public facility listing is kept out of the `AshJsonApi` binding so that locked policy tests can assert that the Facility resource has no default routes. Instead, `ApiFacilitiesController.index` reads the same `Facility.read` action with the anonymous actor and serializes only explicitly approved public fields.

**Section sources**
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

## Architecture Overview

The dominant request flow is:

```mermaid
flowchart TD
    Start["Client Request"]
    Endpoint["Endpoint plug stack"]
    Cors{"Path is agent<br/>discovery asset?"}
    Static["Plug.Static and middleware"]
    Pipelines{"/api" or<br/>"/" route?}
    BrowserPipeline[":browser pipeline"]
    ApiPipeline[":api pipeline"]
    CorsHeaders["AgenticCors adds headers"]
    Preflight["OPTIONS returns 204"]
    FacilitiesController["ApiFacilitiesController.index"]
    JsonApiRouter["AshJsonApiRouter"]
    ResourceAction["Ash Resource Action"]
    Postgres["Postgres Read or Write"]
    BoardMount["ScheduleBoardLive.mount"]
    Boards["Load facilities and bookings"]

    Start --> Endpoint
    Endpoint --> Static
    Static --> Cors
    Cors --> CorsHeaders
    CorsHeaders --> Pipelines
    Pipelines -->|"/"| BrowserPipeline
    Pipelines -->|"/api"| ApiPipeline
    BrowserPipeline --> BoardMount
    BoardMount --> Boards
    ApiPipeline --> FacilitiesController
    ApiPipeline --> JsonApiRouter
    JsonApiRouter --> ResourceAction
    ResourceAction --> Postgres
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)

The write path extends beyond the normal HTTP read chain by triggering resource transitions, optional exclusion constraint validation, optional Oban job scheduling, and PubSub broadcast.

```mermaid
flowchart TD
    Mutation["Write Action<br/>submit_offer or create"]
    Validate["Argument and range validation"]
    LoadResource["Load Facility or Existing Record"]
    LockOrConstraint["Advisory lock,<br/>probe claim row, or PG exclusion"]
    StateChange{"Valid and Available?"}
    Transition["Update offer outcome<br/>or Transition booking status"]
    Persist["Postgres Commit"]
    Notify["Ash.Notifier.PubSub Broadcast"]
    Oban["Oban Expiry Job"]
    BoardReRender["ScheduleBoardLive Re-renders Cards"]

    Mutation --> Validate
    Validate --> LoadResource
    LoadResource --> LockOrConstraint
    LockOrConstraint --> StateChange
    StateChange -->|No| ErrorResponse["Generic Error Response"]
    StateChange -->|Yes| Transition
    Transition --> Persist
    Persist --> Notify
    Notify --> Oban
    Notify --> BoardReRender
```

**Diagram sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)

## Detailed Component Analysis

### Offer Submission Through NegotiationOffer.submit_offer

#### Sequence Description

1. The client submits a POST to `POST /api/json/negotiations` or `POST /api/negotiations`, depending on the chosen router prefix.
2. `Endpoint` parses the request body.
3. `AgenticCors` leaves the request alone because `/api/*` is not an agent asset path.
4. The `:api` pipeline validates JSON acceptance.
5. `AshJsonApiRouter` forwards the call to the `negotiation_offer` resource.
6. The `submit_offer` action input is built and validated.
7. `perform_submit_offer` normalizes the caller fingerprint.
8. The facility is loaded with only pricing-related columns.
9. Duplicate slot attempts are checked by caller, facility, start time, and hours.
10. A transactional advisory lock on `fingerprint:facility_id` claims one probe slot atomically.
11. A conditional `INSERT ... SELECT` rejects additional probes while more than three remain in the rolling 24-hour window.
12. If the claim fails, the function returns `{:ok, %{status: :rejected, reason: "offer_limit_reached"}}`.
13. If another attempt matches the unique identity, it returns the duplicate-attempt error.
14. Otherwise, `settle/4` computes cancellation policy, public quote, hidden floor, and agreed rate.
15. If the budget is below the effective hidden floor, the attempt is recorded as rejected and the generic rejection message is returned.
16. Otherwise, a pending Booking is created.
17. On conflict with an overlapping active booking, the attempt is recorded as `conflict` and a generic conflict error is returned.
18. On success, the negotiation offer records `agreed`, includes the booking ID, sets `counts_as_probe` based on whether the agreed rate is below the public quote, and returns the agreement details plus `status_url`.

```mermaid
sequenceDiagram
    participant Client as "Agent or Client"
    participant Endpoint as "Phoenix Endpoint"
    participant Router as "Router and Pipelines"
    participant ApiRouter as "AshJsonApiRouter"
    participant Offer as "NegotiationOffer"
    participant Facility as "Facility"
    participant DB as "Postgres"
    participant Booking as "Booking"

    Client->>Endpoint: "POST negotations"
    Endpoint->>Router: "Route and parse request"
    Router->>ApiRouter: "Forward to domain router"
    ApiRouter->>Offer: "submit_offer(input)"
    Offer->>Offer: "Normalize fingerprint"
    Offer->>Facility: "Read pricing columns"
    Facility->>DB: "SELECT facilities"
    DB-->>Facility: "Facility record"
    Facility-->>Offer: "Facility value"
    Offer->>Offer: "Check duplicate slot attempt"
    Offer->>DB: "Advisory lock and conditional INSERT"
    DB-->>Offer: "Claimed row or refused"
    Offer->>DB: "Create Booking if budget valid"
    DB-->>Offer: "Booking row"
    Offer-->>ApiRouter: "Agreement or rejection"
    ApiRouter-->>Client: "JSON:API document"
```

**Diagram sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

#### Parameter Table: Offer Submission Arguments

| Argument | Type | Required | Constraint | Purpose |
|---|---|---|---|---|
| `facility_id` | UUID | Yes | Not nullable | Identifies the target bookable space |
| `start_time` | UTC datetime microsecond | Yes | Future and within 365 days | Defines the requested slot |
| `hours` | Integer | Yes | At least 1 | Requested slot length in hours |
| `max_budget` | Decimal | Yes | Nonnegative | Maximum amount the caller will pay |
| `caller_fingerprint` | String | Yes | Trimmed, nonblank, up to 255 characters | Canonical caller identity |
| `include_flexible_cancellation` | Boolean | Yes | Defaults to false | Requests flexible cancellation when supported |

#### Output Contracts

| Outcome | Returned shape | Key behavior |
|---|---|---|
| Agreement | `{ok, %{status: :agreed, ...}}` | Creates pending Booking, records agreed offer outcome, returns `status_url` |
| Budget rejected | `{ok, %{status: :rejected, reason: "budget_not_accepted", message}}` | Records rejected attempt, does not expose hidden floor |
| Probe limit reached | `{ok, %{status: :rejected, reason: "offer_limit_reached", message}}` | Does not consume probe budget further |
| Duplicate slot attempt | `{error, %Ash.Error.Invalid{...}}` | Detected before probe check; identical parameters reuse original error behavior |
| Slot conflict | `{error, %Ash.Error.Invalid{...}}` | Created after failed booking insert; returns generic conflict message |

#### Algorithm Flowchart

```mermaid
flowchart TD
    Input["Submit Offer Arguments"]
    Validate["Validate fingerprint,<br/>time window, and hours"]
    Normalize["Trim and lowercase fingerprint"]
    FetchFacility["Fetch Facility pricing rows"]
    Duplicate{"Existing identical<br/>slot attempt?"}
    Claim{"Advisory lock<br/>claims probe slot"}
    Limit{"Probe count below<br/>rolling limit?"}
    Policy{"Flexible cancellation<br/>supported?"}
    Floor{"Budget covers<br/>effective hidden floor?"}
    AgreeRate["Compute agreed hourly rate"]
    CreateBooking["Create Pending Booking"]
    Conflict{"Overlap constraint?"}
    RecordOutcome["Record Offer Outcome"]
    Respond["Return Agreement or Generic Error"]

    Input --> Validate
    Validate --> Normalize
    Normalize --> FetchFacility
    FetchFacility --> Duplicate
    Duplicate -->|Yes| DuplicateError["Duplicate Attempt Error"]
    Duplicate -->|No| Claim
    Claim --> Limit
    Limit -->|No| ProbeLimit["Probe Limit Rejection"]
    Limit -->|Yes| Policy
    Policy --> Floor
    Floor -->|No| RecordRejected["Record Rejected"]
    Floor -->|Yes| AgreeRate
    AgreeRate --> CreateBooking
    CreateBooking --> Conflict
    Conflict -->|Yes| RecordConflict["Record Conflict"]
    Conflict -->|No| RecordAgreed["Record Agreed"]
    RecordRejected --> Respond
    RecordConflict --> Respond
    RecordAgreed --> Respond
    DuplicateError --> Respond
    ProbeLimit --> Respond
```

**Diagram sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [negotiation_offer_test.exs:1-901](file://test/ash_desk/negotiation_offer_test.exs#L1-L901)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Booking Creation Through Booking.create

#### Sequence Description

1. An agent or administrator creates a booking directly through the API using the `Booking.create` action.
2. Ash validates that `start_time` is within the current time window and less than or equal to 365 days in the future.
3. A custom validator enforces that `end_time` equals `start_time + hours`.
4. The reservation persists through the `bookings` table.
5. Postgres evaluates `bookings_no_overlap` for `pending` and `confirmed` statuses.
6. On successful creation, an `after_action` builds an Oban expiry trigger for `expires_at`.
7. The server inserts the expiry job with one scheduled attempt.
8. The booking is stored with status `pending`.

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Endpoint as "Endpoint"
    participant Router as ":api pipeline"
    participant ApiRouter as "AshJsonApiRouter"
    participant Booking as "Booking.create"
    participant DB as "Postgres"
    participant Oban as "Oban"

    Caller->>Endpoint: "POST Booking.create"
    Endpoint->>Router: "Parse JSON body"
    Router->>ApiRouter: "Dispatch create action"
    ApiRouter->>Booking: "Build changeset"
    Booking->>Booking: "Validate time window and end_time"
    Booking->>DB: "Insert booking row"
    DB->>DB: "Evaluate bookings_no_overlap"
    DB-->>Booking: "Persisted booking"
    Booking->>Oban: "Insert expire trigger at expires_at"
    Oban-->>Booking: "Scheduled job"
    Booking-->>Caller: "JSON:API response"
```

**Diagram sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

#### Booking Creation Parameters

| Field | Required | Validation rule | Result when invalid |
|---|---|---|---|
| `facility_id` | Yes | Must identify a known facility | Failure through foreign key constraint |
| `start_time` | Yes | Greater than now; at most 365 days ahead | “must be in the future” or “must be within the next 365 days” |
| `end_time` | Yes | Must equal `start_time + hours` seconds | “must equal start_time plus hours” |
| `hours` | Yes | At least 1 | Numeric range violation |
| `agreed_hourly_rate` | Yes | Decimal field | Persistence failure |
| `total_price` | Yes | Decimal field | Persistence failure |
| `cancellation_policy` | Yes | Text column with default | Persistence failure |
| `caller_fingerprint` | No | Free text | Stored without public exposure |
| `expires_at` | Yes | DateTime used by Oban trigger | Expiry job scheduled at wrong time |

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)

### Booking Status Lookup

The public booking status lookup uses the `Booking.booking_status` read action, which selects only `id`, `status`, and `expires_at`. The test suite asserts that no private attributes such as `min_acceptable_rate`, `caller_fingerprint`, or `total_price` appear in the response. The endpoint also confirms that cancelled and expired bookings remain readable.

| Property | Value |
|---|---|
| Route | `GET /api/bookings/:id/status` |
| Resource | `Booking` |
| Action | `booking_status` |
| Selected attributes | `id`, `status`, `expires_at` |
| Unknown ID result | 404 JSON error body |
| Agreed offer `status_url` | Resolves to created booking's public status document |

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [booking_status_api_test.exs:1-102](file://test/ash_desk_web/booking_status_api_test.exs#L1-L102)

### LiveView Mount and Load-Board Flow

When the browser loads `/`, `ScheduleBoardLive.mount` subscribes to the booking change topic when the socket is connected. It then runs `load_board/1`, which:

1. Computes the current UTC day boundary.
2. Reads all facilities sorted by name.
3. Reads all bookings that intersect the current UTC day.
4. Sorts them by `start_time` and `end_time`.
5. Marks each booking as confirmable only when its status is `pending` and `expires_at` is still later than now.
6. Groups bookings by `facility_id`.
7. Builds boards containing facility metadata, matching bookings, and active counts.
8. Computes overall statistics.
9. Assigns day, boards, and stats to the socket.

```mermaid
sequenceDiagram
    participant Browser as "Browser"
    participant Socket as "Phoenix LiveView Socket"
    participant Live as "ScheduleBoardLive"
    participant Facility as "Facility"
    participant Booking as "Booking"
    participant DB as "Postgres"
    participant View as "HEEX Template"

    Browser->>Socket: "GET /"
    Socket->>Live: "mount"
    Live->>Live: "Subscribe to bookings:changes"
    Live->>Facility: "Read facilities"
    Facility->>DB: "Query facilities"
    DB-->>Facility: "Facilities"
    Live->>Booking: "Read today's bookings"
    Booking->>DB: "Query booking intervals"
    DB-->>Booking: "Bookings"
    Live->>Live: "Group and compute stats"
    Live-->>View: "Assign sockets data"
    View-->>Browser: "HTML board"
```

**Diagram sources**
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

#### LiveView Public Data Contract

| Assigned key | Computed from | Includes |
|---|---|---|
| `:day` | Current UTC midnight | Date used for today's interval |
| `:boards` | Facility and booking lists | Facility, bookings, active count per facility |
| `:stats` | Aggregated board data | Facilities count, active, pending, confirmed counts |

The board deliberately hides `caller_fingerprint` from rendered output even though it may be present on the struct. The LiveView filter does not strip the attribute from every struct; the template should avoid selecting it. Test assertions verify that fingerprints are absent from the rendered markup.

**Section sources**
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

### Write-Back-to-User Interface Flow

A mutation triggers an update through Ash. In this implementation:

1. The LiveView action calls `transition/3`.
2. The action loads the booking with the anonymous actor.
3. It builds an update changeset for `confirm` or `cancel`.
4. `Ash.update` runs validation and state-transition logic.
5. The resulting change emits through `Ash.Notifier.PubSub`.
6. Every mounted `ScheduleBoardLive` subscribed to `"bookings:changes"` receives a broadcast event.
7. `handle_info` re-runs `load_board/1` and returns the updated socket.
8. LiveView diff-and-push updates cards on the client.

```mermaid
sequenceDiagram
    participant User as "Board Visitor"
    participant LiveA as "ScheduleBoardLive A"
    participant LiveB as "ScheduleBoardLive B"
    participant Ash as "Ash Update"
    participant DB as "Postgres"
    participant PubSub as "Phoenix/Ash PubSub"

    User->>LiveA: "Click confirm or cancel"
    LiveA->>Ash: "Transition booking"
    Ash->>DB: "Apply update"
    DB-->>Ash: "Updated row"
    Ash-->>LiveA: "Updated booking"
    Ash-->>PubSub: "Broadcast booking_changed"
    PubSub-->>LiveB: "Broadcast delivery"
    LiveB->>LiveB: "Reload facility and booking board"
    LiveA->>LiveA: "Reload and flash message"
    LiveA-->>User: "Updated card"
    LiveB-->>User: "Updated card"
```

**Diagram sources**
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

**Section sources**
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

### Asynchronous Background Expiration

Booking expiration is driven by `AshOban`. The `Booking` resource defines an `expire` trigger that:

- Runs the `Booking.ExpireWorker`.
- Schedules using cron `* * * * *`.
- Uses `Booking.read` as the worker read action.
- Selects pending bookings where `expires_at <= now()`.
- Transitions them to `expired`.

When a booking is created, the `after_action` in `Booking.create` inserts an expiry job scheduled at the booking’s `expires_at`. One job per booking is guaranteed with `max_attempts 1` and a fixed actor. Tests verify that only past-due pending bookings are eligible, and that confirmed, cancelled, and future pending bookings are ignored.

```mermaid
stateDiagram-v2
    [*] --> Pending
    Pending --> Confirmed : "confirm before expires_at"
    Pending --> Cancelled : "cancel"
    Pending --> Expired : "expires_at passes"
    Confirmed --> Cancelled : "cancel"
    Expired --> [*]
```

**Diagram sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Dependency Analysis

### Resource Dependencies

```mermaid
classDiagram
    class Facility {
        +uuid id
        +string name
        +string category
        +decimal listed_hourly_rate
        +integer capacity
        +atom required_tier
        +atom cancellation_policy
        +decimal cancellation_premium
        +decimal min_acceptable_rate
        +read()
        +admin_floor_read()
    }

    class Booking {
        +uuid id
        +uuid facility_id
        +utc_datetime_usec start_time
        +utc_datetime_usec end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +text cancellation_policy
        +text caller_fingerprint
        +utc_datetime_usec expires_at
        +text status
        +create()
        +booking_status()
        +confirm()
        +cancel()
        +expire()
    }

    class NegotiationOffer {
        +uuid id
        +uuid facility_id
        +utc_datetime_usec start_time
        +bigint hours
        +decimal max_budget
        +string caller_fingerprint
        +boolean include_flexible_cancellation
        +atom outcome
        +decimal agreed_hourly_rate
        +uuid booking_id
        +boolean counts_as_probe
        +submit_offer()
    }

    NegotiationOffer --> Facility : "loads pricing"
    NegotiationOffer --> Booking : "creates pending booking"
    Booking --> Facility : "foreign key and overlap constraint"
```

**Diagram sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

### Module-Level Dependency Summary

| Module | Depends on | Primary purpose |
|---|---|---|
| `AshDeskWeb.Endpoint` | Phoenix plugs, `AshDeskWeb.Router`, `Plug.*`, parsers | Request entry and connection lifecycle |
| `AshDeskWeb.Router` | Pipelines, controllers, LiveView, `AshJsonApiRouter` | Routing decision |
| `AshDeskWeb.Plugs.AgenticCors` | `Plug.Conn` | Asset-only CORS preflight |
| `AshDeskWeb.AshJsonApiRouter` | `AshJsonApi.Router`, `AshDesk.BookingDomain` | Bind resource APIs |
| `AshDeskWeb.ApiFacilitiesController` | `Facility`, JSON encoder | Public facility listing |
| `AshDesk.BookingDomain.NegotiationOffer` | `Facility`, `Booking`, `Repo`, Postgres SQL | Deterministic offer arbiter |
| `AshDesk.BookingDomain.Booking` | Postgres state machine, AshOban, PubSub | Booking persistence and lifecycle |
| `AshDesk.BookingDomain.Facility` | Postgres, policy authorizer | Listing metadata |
| `AshDesk.Web.ScheduleBoardLive` | `Facility`, `Booking`, PubSub, Calendar helpers | Real-time UI loading and transitions |

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)

## Performance Considerations

### Read Paths

- **Facility listing.** `ApiFacilitiesController.index` selects only public columns and sorts in Erlang. Because the query selects `:id` plus explicit public fields, it avoids loading `min_acceptable_rate`. Sorting happens after the database load, which is acceptable for typical listing sizes but could become costly if facilities grow substantially.
- **Board load.** The live board performs two indexed reads: one unfiltered facility index and one filtering booking intervals against the current UTC day. Grouping and counting happen in-process. For large volumes of historical data, the day-boundary filter is important and should remain; broader date ranges would increase both memory and CPU cost during every re-render.
- **Status lookup.** The `booking_status` read uses `select([:id, :status, :expires_at])`, minimizing transport and serialization payload.

### Write Paths

- **Advisory lock + single conditional INSERT.** The probe-limit guarantee depends on `pg_advisory_xact_lock` holding a transaction-scoped lock around a single `INSERT ... SELECT` statement. This keeps concurrent submissions for the same caller and facility serialized enough that the counter stays correct even when test tasks share a sandbox connection.
- **Unique identity + exclusion constraint.** Two independent constraints defend different failure modes: `negotiation_offers_unique_offer_attempt_index` prevents duplicate parameter submissions, while `bookings_no_overlap` prevents concurrent overlapping slots. Both fail fast at the database level.
- **Oban expiry job.** Each booking schedules exactly one expiry job. Cron scanning every minute picks only pending bookings past `expires_at`. This is efficient because the scheduler filters early and the job carries a single primary key.

### Concurrency Characteristics

| Concurrency risk | Defense | Cost |
|---|---|---|
| Simultaneous probing | Advisory transaction lock and conditional row claim | Serializes same caller/facility submissions |
| Hidden-floor probing | Generic conflict and rejection messages plus probe cap | Reduces attacker throughput to three counted outcomes |
| Double booking for same slot | PostgreSQL exclusion constraint | Database enforced atomicity |
| Duplicate argument submission | Unique identity + fallback detection | Early uniqueness rejection |
| Concurrent LiveView transitions | PubSub broadcast + Ash update validation | Last writer wins with safe retry on conflicts |

## Troubleshooting Guide

### Overlapping Bookings Rejected by the PostgreSQL Constraint

Symptom: a new booking fails with a constraint error mentioning an overlap.

Root causes:

1. Another `pending` or `confirmed` booking occupies the same facility and partially overlaps the requested interval.
2. A previously created booking remained active and was not cancelled or expired.
3. Half-open ranges share exact boundaries: a booking ending at time T does not block a booking starting at T, but any earlier start or later end blocks the adjacent slot.

Resolution steps:

- Inspect existing bookings for the same `facility_id`.
- Check whether the requested interval intersects `start_time` .. `end_time` with the half-open rule.
- Confirm whether the conflicting booking is still `pending` or `confirmed`.
- Cancel or expire the blocking booking before reserving the slot.

The test suite verifies rejection of overlapping bookings, allowance of adjacent half-open bookings, persistence of blocking for confirmed bookings, freeing after cancellation, and independence across facilities.

**Section sources**
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

### Probe-Limit Rejections

Symptom: the offer response is rejected with `offer_limit_reached`.

Cause:

- More than three probe-consuming outcomes occurred for the same `(caller_fingerprint, facility_id)` pair within 24 hours.
- The three consumed outcomes are `rejected`, `conflict`, and `agreed` when the agreed hourly rate is below the applicable public quote.
- Agreed rates at or above the public quote do not consume probe budget.
- Invalid input and already-duplicate slot attempts do not consume probe budget.

Resolution steps:

- Wait until the 24-hour rolling window clears.
- Use a different caller fingerprint only after considering whether this is permitted by higher-level business controls.
- Increase the offered budget so the agreed rate meets the public quote, since at-or-above-quote agreements do not count toward the probe budget.
- Remember that `submit_offer` intentionally returns a generic probe limit message without exposing the underlying limit number.

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [negotiation_offer_test.exs:1-901](file://test/ash_desk/negotiation_offer_test.exs#L1-L901)

### Duplicate Slot Attempts

Symptom: the same `facility_id`, `start_time`, and `hours` from the same canonical fingerprint produces a duplicate-attempt error.

Cause:

- `NegotiationOffer` enforces `unique_offer_attempt` over `caller_fingerprint`, `facility_id`, `start_time`, and `hours`.
- `include_flexible_cancellation` is intentionally excluded from the identity so that toggling the policy cannot be used to probe silently.
- The duplicate check runs before the probe-budget check.

Resolution: treat repeated submission as an idempotent repeat rather than a fresh attempt.

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

### Booking Creation Validation Failures

Symptom: `Booking.create` returns a validation error.

Common cases:

| Validation | Failure signal |
|---|---|
| Past `start_time` | “must be in the future” |
| More than 365 days ahead | “must be within the next 365 days” |
| `end_time` inconsistent with `hours` | “must equal start_time plus hours” |
| Hours beyond maximum | Numeric range error |
| Overlap with active slot | “that time slot is already booked for this facility” |

Resolution: recalculate `end_time` to match `start_time + hours`, move the slot within the allowed time window, and resolve overlapping bookings first.

**Section sources**
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

### LiveView Stale Board

Symptom: a booking changed in another tab but one board did not reflect the new status immediately.

Likely causes:

1. The LiveView was not connected when mounted. Subscription occurs only when `connected?(socket)` is true.
2. A transition failed inside `transition/3`. Errors return a flash message and reload the board with the previous persisted state.
3. The mutation was executed outside the Phoenix process tree and the PubSub subscriber did not receive the event promptly due to infrastructure lag.

Resolution:

- Verify LiveSocket connectivity.
- Check flash messages for “That booking could not be updated.”
- Reload the page to force a fresh `load_board` run.
- Ensure the server is running and `ScheduleBoardLive.mount` subscribes to `bookings:changes`.

**Section sources**
- [schedule_board_live.ex:1-250](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L250)
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

### Background Expiration Not Triggering

Symptom: a past-due pending booking remains `pending`.

Checks:

1. Confirm that `expires_at` is actually in the past.
2. Confirm the booking status is `pending`; `expire` only targets pending bookings.
3. Verify that Oban workers are running.
4. Confirm the trigger is associated with `AshDesk.BookingDomain.Booking.ExpireWorker` and uses `max_attempts 1`.
5. Review the scheduled query condition `status == :pending and expires_at <= now()`.

Resolution: inspect scheduled jobs for the booking and run the trigger again once infrastructure is healthy.

**Section sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

## Conclusion

AshDesk’s request lifecycle cleanly separates web plumbing from domain business rules:

- The Phoenix `Endpoint` and `Router` provide deterministic connection handling and pipeline separation between browser and API traffic.
- `AgenticCors` restricts permissive CORS behavior to agent-discovery assets only.
- `AshJsonApiRouter` delegates request resolution to `AshDesk.BookingDomain`, keeping API routing and resource policies close together.
- `NegotiationOffer.submit_offer` implements a deterministic, database-backed arbiter with a protected minimum rate, probe budget, duplicate prevention, advisory locking, conditional claim rows, and a consistent offer outcome contract.
- `Booking` manages a small but well-constrained lifecycle, uses Postgres exclusion constraints for slot integrity, schedules asynchronous expiry through Oban, and notifies subscribers via PubSub.
- `ScheduleBoardLive` provides a user-facing read and mutation channel: it loads the day’s facilities and bookings, groups results by facility, and re-renders in response to mutation broadcasts.

The strongest integrity guarantees come from Postgres: unique offer identities, exclusion overlap constraints, and timed expiry. The weakest coupling points to watch are external Oban execution timing and LiveSocket connectivity requirements for real-time updates.