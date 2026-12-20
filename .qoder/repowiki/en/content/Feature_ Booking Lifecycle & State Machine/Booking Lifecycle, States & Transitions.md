# Booking Lifecycle, States & Transitions

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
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

## Introduction

This document explains the **Booking lifecycle state machine** implemented with Ash's `AshStateMachine` extension. A booking represents a reserved time slot at a facility and progresses through well-defined states: `pending`, `confirmed`, `cancelled`, and `expired`. The state machine is the single source of truth for which mutations are legal — it prevents illegal transitions such as confirming an expired booking or cancelling an already-expired one.

The state machine, its guard validations, and its runtime-time evaluation (`TimeWindow.now/0`) are all defined declaratively in the resource module, while JSON:API routes and LiveView event handlers expose these transitions to both external agents and human visitors over HTTP/WebSockets. Background jobs managed by `AshOban` automatically expire pending bookings once their `expires_at` deadline passes.

This guide covers every state, every valid transition with its guard conditions, Elixir-side validation logic, JSON:API call examples, integration with LiveView and PubSub, and failure modes.

## Project Structure

The booking state machine lives under the Ash domain layer and is wired into the web stack through several layers:

```mermaid
graph TB
    subgraph "Web Layer"
        Router["Router (Phoenix)<br/>/api/json"]
        JsonApiRouter["AshJsonApiRouter<br/>mounts domain"]
        LiveView["ScheduleBoardLive<br/>handle_event confirm/cancel"]
    end

    subgraph "Domain Layer"
        Domain["BookingDomain<br/>domain + resources"]
        Resource["Booking Resource<br/>AshStateMachine"]
        TimeWindow["TimeWindow<br/>now / latest_start"]
        Facility["Facility Resource"]
    end

    subgraph "Persistence & Scheduling"
        Postgres["Postgres<br/>Exclusion constraint"]
        Oban["AshOban<br/>expire trigger"]
        ExpireWorker["ExpireWorker"]
    end

    subgraph "PubSub"
        Topic["bookings:changes<br/>booking_changed"]
    end

    Router --> JsonApiRouter
    Router --> LiveView
    JsonApiRouter --> Domain
    LiveView --> Resource
    Resource --> Domain
    Resource --> TimeWindow
    Resource --> Postgres
    Resource --> Oban
    Oban --> ExpireWorker
    Domain --> Topic
    ExpireWorker --> Topic
```

**Diagram sources**
- [router.ex:22-35](file://lib/ash_desk_web/router.ex#L22-L35)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-20](file://lib/ash_desk/booking_domain/booking.ex#L1-L20)
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)

**Section sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components

### Booking Resource (`AshDesk.BookingDomain.Booking`)

The `Booking` resource declares the entire lifecycle using `state_machine`, defines its actions, applies field policies, and configures PostgreSQL constraints plus `AshOban` expiration triggers.

Key aspects:
- **States**: `:pending` (default), `:confirmed`, `:cancelled`, `:expired`
- **Initial state**: `:pending`
- **Transitions**: `confirm`, `cancel`, `expire`
- **Actions**: `read`, `create`, `booking_status`, `confirm`, `cancel`, `expire`, `destroy`
- **Expiry via Oban**: a scheduled trigger fires when `status == :pending and expires_at <= now()`

**Section sources**
- [booking.ex:1-20](file://lib/ash_desk/booking_domain/booking.ex#L1-L20)
- [booking.ex:22-29](file://lib/ash_desk/booking_domain/booking.ex#L22-L29)
- [booking.ex:31-37](file://lib/ash_desk/booking_domain/booking.ex#L31-L37)

### TimeWindow Helper (`AshDesk.BookingDomain.TimeWindow`)

The `TimeWindow` module provides two clock functions used as *remote captures* so that Ash validations evaluate them at real runtime rather than compile time:

- `now/0` — returns the current UTC datetime (`DateTime.utc_now()`)
- `latest_start/0` — returns the current time plus 365 days in seconds

Because these are module function references passed into Ash validators, they are invoked lazily at runtime during each request, guaranteeing correct expiry behavior across processes and timezones.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Booking Domain (`AshDesk.BookingDomain`)

The domain aggregates the resources and enables JSON:API and AI tool discovery:

- Enables `authorize? true` on the JSON:API configuration
- Exposes tools `list_facilities` and `list_bookings`
- Registers resources: `Facility`, `Booking`, `NegotiationOffer`
- Authorizes everything by default (`authorize :always`)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Architecture Overview

The following diagram shows the high-level request flows for the three write paths (create, confirm, cancel) and the automatic expiration path:

```mermaid
sequenceDiagram
    participant Client as "Client / Agent"
    participant Router as "Phoenix Router"
    participant JsonApi as "AshJsonApiRouter"
    participant Domain as "BookingDomain"
    participant Resource as "Booking Resource"
    participant DB as "Postgres"
    participant Oban as "Oban Scheduler"
    participant Worker as "ExpireWorker"
    participant PubSub as "PubSub"
    participant LiveView as "ScheduleBoardLive"

    Client->>Router: POST /api/json/bookings
    Router->>JsonApi: forward to json API router
    JsonApi->>Domain: dispatch :create action
    Domain->>Resource: validate + create changeset
    Resource->>DB: insert row (status=pending)
    DB-->>Resource: inserted id
    Resource->>Oban: build_trigger(:expire, scheduled_at=expires_at)
    Resource-->>Domain: {:ok, booking}
    Domain-->>JsonApi: resource payload
    JsonApi-->>Client: 201 created

    Note over Client,LiveView: Confirm flow
    Client->>Router: PATCH /api/json/bookings/:id/confirm
    Router->>JsonApi: forward
    JsonApi->>Resource: update :confirm
    Resource->>Resource: guard TimeWindow.now/0 < expires_at
    alt before expiry
        Resource->>DB: update status=confirmed
        DB-->>Resource: ok
        Resource-->>Client: 200 confirmed
        Resource->>PubSub: broadcast booking_changed
        PubSub-->>LiveView: handle_info booking_changed
        LiveView->>LiveView: load_board() re-renders
    else after expiry
        Resource-->>Client: 422 {errors: ["booking has expired"]}
    end

    Note over Client,LiveView: Cancel flow
    Client->>Router: PATCH /api/json/bookings/:id/cancel
    Router->>JsonApi: forward
    JsonApi->>Resource: update :cancel
    Resource->>DB: update status=cancelled
    DB-->>Resource: ok
    Resource-->>Client: 200 cancelled
    Resource->>PubSub: broadcast booking_changed

    Note over Client,Worker: Expiration flow
    Oban->>Worker: perform job (:expire)
    Worker->>Resource: update :expire
    Resource->>DB: update status=expired
    Resource->>PubSub: broadcast booking_changed
    PubSub-->>LiveView: handle_info booking_changed
```

**Diagram sources**
- [booking.ex:125-180](file://lib/ash_desk/booking_domain/booking.ex#L125-L180)
- [booking.ex:181-200](file://lib/ash_desk/booking_domain/booking.ex#L181-L200)
- [schedule_board_live.ex:52-75](file://lib/ash_desk_web/live/schedule_board_live.ex#L52-L75)
- [router.ex:22-35](file://lib/ash_desk_web/router.ex#L22-L35)

## Detailed Component Analysis

### State Machine Definition

The `AshStateMachine` DSL in the `Booking` resource defines:

- `state_attribute :status` — the persisted attribute tracking the current state
- `initial_states [:pending]` and `default_initial_state :pending` — all new bookings start pending
- Three transitions:
  - `confirm`: `:pending` → `:confirmed`
  - `cancel`: `[:pending, :confirmed]` → `:cancelled`
  - `expire`: `:pending` → `:expired`

This definition alone guarantees that no other state transitions are possible — illegal transitions are rejected by the framework before any business logic runs.

**Section sources**
- [booking.ex:31-37](file://lib/ash_desk/booking_domain/booking.ex#L31-L37)

### Transition Details

#### Transition 1: Pending → Confirmed (`PATCH /api/json/bookings/:id/confirm`)

**Guard / Validation:** The `update :confirm` action validates that `expires_at` is greater than `TimeWindow.now/0`. If the booking has expired, the error message is `"booking has expired"`.

**Side Effect:** When validation passes, `change transition_state(:confirmed)` is applied, transitioning the record to `:confirmed`.

**Preconditions:**
- Current state must be `:pending` (enforced by the state machine)
- `expires_at` must be in the future (validated by the guard)

**Failure Modes:**
- Attempting to confirm an already-expired pending booking → 422 with `{ errors: ["booking has expired"] }`
- Attempting to confirm a non-pending booking (e.g., already confirmed or cancelled) → state machine rejects the transition

**Test evidence:** The lifecycle test asserts that confirming a past-due booking yields an error and leaves the status as `:pending`, while a not-yet-expired booking transitions to `:confirmed`.

**Section sources**
- [booking.ex:141-151](file://lib/ash_desk/booking_domain/booking.ex#L141-L151)
- [booking_lifecycle_test.exs:140-183](file://test/ash_desk/booking_lifecycle_test.exs#L140-L183)

#### Transition 2: Pending → Cancelled (`PATCH /api/json/bookings/:id/cancel`)

**Guard / Validation:** No additional guard — the `update :cancel` action only applies `change transition_state(:cancelled)`.

**Side Effect:** Records transitioned to `:cancelled`. No pub-sub side effect is added beyond what Ash handles for state changes.

**Preconditions:**
- Current state must be `:pending` or `:confirmed` (declared in the state machine transition `from: [:pending, :confirmed]`)

**Failure Modes:**
- Cancelling a non-pending/non-confirmed booking (e.g., an already `:cancelled` or `:expired` booking) → state machine rejects the transition
- Cancelling an expired booking is not allowed because the state machine does not permit `:expired` → `:cancelled`; attempting it yields a transition-error

**Test evidence:** The lifecycle test confirms a confirmed booking can still be cancelled even after `start_time` has passed.

**Section sources**
- [booking.ex:35-35](file://lib/ash_desk/booking_domain/booking.ex#L35-L35)
- [booking.ex:152-156](file://lib/ash_desk/booking_domain/booking.ex#L152-L156)
- [booking_lifecycle_test.exs:104-120](file://test/ash_desk/booking_lifecycle_test.exs#L104-L120)

#### Transition 3: Confirmed → Cancelled (Post-Confirmation Cancellation)

This is covered by the same `update :cancel` action. Because the transition is declared `from: [:pending, :confirmed]`, a booking in `:confirmed` can be cancelled to reach `:cancelled`. There is no guard restricting this path — cancellation is always permitted once a booking exists in a terminal-ish but reversible state.

**Section sources**
- [booking.ex:35-35](file://lib/ash_desk/booking_domain/booking.ex#L35-L35)

#### Transition 4: Pending → Expired (Scheduled)

**Guard / Validation:** The `update :expire` action simply applies `change transition_state(:expired)`. Eligibility is enforced upstream by the `AshOban` trigger configuration:

- Trigger `where` expression: `status == :pending and expires_at <= now()`
- Cron schedule: `* * * * *` (every minute)
- `max_attempts 1`

**Side Effect:** Record transitions from `:pending` to `:expired`. The `after_action` hook on `create` enqueues the expiring job at `scheduled_at = expires_at`, so even if the cron does not fire, the per-record job ensures eventual consistency.

**Preconditions:**
- Current state must be `:pending`
- `expires_at` must be in the past (enforced by the trigger's `where` clause)

**Failure Modes:**
- Attempting to expire a non-pending booking (e.g., `:confirmed` or `:cancelled`) → trigger filters it out
- Re-expiring an already `:expired` booking → no-op (trigger condition fails)

**Test evidence:** The expiration test verifies that only past-due pending bookings are eligible, and that running the scheduler expires exactly those, leaving others untouched.

**Section sources**
- [booking.ex:97-111](file://lib/ash_desk/booking_domain/booking.ex#L97-L111)
- [booking.ex:157-161](file://lib/ash_desk/booking_domain/booking.ex#L157-L161)
- [booking_expiration_test.exs:33-124](file://test/ash_desk/booking_expiration_test.exs#L33-L124)

### JSON:API Action Definitions and Routes

The `json_api` block in the `Booking` resource declares:

- `base "/bookings"`
- `get :booking_status, route: "/:id/status", default_fields: [:id, :status, :expires_at]`
- `patch :confirm, route: "/:id/confirm"`
- `patch :cancel, route: "/:id/cancel"`

These are mounted under `/api/json` by the global `AshJsonApiRouter` (which wires `domains: [AshDesk.BookingDomain]`), and the Phoenix `Router` forwards `"/api/json/"` to it.

| Request | Endpoint | Method | Purpose |
| --- | --- | --- | --- |
| Create booking | `/api/json/bookings` | `POST` | Create a `:pending` booking; enqueues the expire trigger |
| Confirm booking | `/api/json/bookings/:id/confirm` | `PATCH` | Transition `:pending` → `:confirmed` (before expiry) |
| Cancel booking | `/api/json/bookings/:id/cancel` | `PATCH` | Transition `:pending` or `:confirmed` → `:cancelled` |
| Check status | `/api/json/bookings/:id/status` | `GET` | Read-only `id`, `status`, `expires_at` |

**Section sources**
- [booking.ex:22-29](file://lib/ash_desk/booking_domain/booking.ex#L22-L29)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [router.ex:22-35](file://lib/ash_desk_web/router.ex#L22-L35)

### LiveView Integration (`ScheduleBoardLive`)

The LiveView subscribes to the `bookings:changes` PubSub topic and renders a schedule board. It exposes two event handlers:

- `handle_event("confirm", %{...}, socket)` — calls the internal `transition/4` helper
- `handle_event("cancel", %{...}, socket)` — calls the internal `transition/4` helper

The private `transition/4` helper performs an `Ash.get` to load the booking, then builds a `for_update` changeset for the requested action and calls `Ash.update`. On success it flashes an info message and reloads the board; on failure it flashes an error indicating the booking may have changed concurrently.

The `load_board/1` helper computes a `confirmable?` flag per booking: `status == :pending and DateTime.compare(expires_at, now) == :gt`. This is used to render confirm buttons only for booking slots that are still within the confirmation window.

On receiving a `booking_changed` broadcast, `handle_info/2` reloads the board without a page refresh.

**Section sources**
- [schedule_board_live.ex:19-22](file://lib/ash_desk_web/live/schedule_board_live.ex#L19-L22)
- [schedule_board_live.ex:42-44](file://lib/ash_desk_web/live/schedule_board_live.ex#L42-L44)
- [schedule_board_live.ex:46-51](file://lib/ash_desk_web/live/schedule_board_live.ex#L46-L51)
- [schedule_board_live.ex:53-75](file://lib/ash_desk_web/live/schedule_board_live.ex#L53-L75)
- [schedule_board_live.ex:77-96](file://lib/ash_desk_web/live/schedule_board_live.ex#L77-L96)

### TimeWindow as a Remote Capture

`TimeWindow.now/0` is called inside the `update :confirm` validator:

```elixir
validate compare(:expires_at,
           greater_than: &AshDesk.BookingDomain.TimeWindow.now/0) do
  message "booking has expired"
end
```

Because `TimeWindow.now/0` is a *function reference* (`&TimeWindow.now/0`), Ash stores the reference, not the evaluated value. Each request invokes `now/0` fresh, returning `DateTime.utc_now()`. This design avoids stale compile-time timestamps driving expiration logic and ensures correctness across long-running servers and distributed nodes.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:141-151](file://lib/ash_desk/booking_domain/booking.ex#L141-L151)

### PostgreSQL Constraints and Overlap Prevention

The resource configures a custom statement adding a Gist exclusion constraint named `bookings_no_overlap`:

- Excludes overlapping `(facility_id, tsrange(start_time, end_time, '[)'))` where `status IN ('pending', 'confirmed')`

This means concurrent attempts to book the same facility in overlapping time windows fail atomically at the database level, with a friendly error mapped via `exclusion_constraint_names`.

**Section sources**
- [booking.ex:39-69](file://lib/ash_desk/booking_domain/booking.ex#L39-L69)

### State Transition Diagram

```mermaid
stateDiagram-v2
    [*] --> pending : "create (accepts future slot)"
    pending --> confirmed : "confirm\n(expires_at > TimeWindow.now())"
    pending --> cancelled : "cancel"
    pending --> expired : "expire (oban trigger,\nexpires_at <= now())"
    confirmed --> cancelled : "cancel"
```

**Diagram sources**
- [booking.ex:31-37](file://lib/ash_desk/booking_domain/booking.ex#L31-L37)
- [booking.ex:141-161](file://lib/ash_desk/booking_domain/booking.ex#L141-L161)

### JSON:API Call Examples

Below are representative call shapes derived from the route definitions and tests. The actual payloads are validated against the `accept` lists in the `create` action.

**Create a booking**

- Method: `POST`
- Path: `/api/json/bookings`
- Body fields (accepted): `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, `expires_at`
- Returns: 201 created with the booking resource (`type: "booking"`, attributes including `status: "pending"`)
- Side effect: enqueues an Oban expire job at `expires_at`

**Confirm a pending booking**

- Method: `PATCH`
- Path: `/api/json/bookings/:id/confirm`
- Body: `{}`
- Returns: 200 with `status: "confirmed"`
- Error payload on expiry: 422 `{ errors: ["booking has expired"] }`

**Cancel a booking**

- Method: `PATCH`
- Path: `/api/json/bookings/:id/cancel`
- Body: `{}`
- Returns: 200 with `status: "cancelled"`
- Error payload on illegal state: 422 with a state-machine transition error

**Read booking status**

- Method: `GET`
- Path: `/api/json/bookings/:id/status`
- Returns: 200 with `{ data: { id, type: "booking", attributes: { status, expires_at } } }`
- Error on unknown id: 404 with `{ errors: [...] }`

These behaviors are verified by the booking status API tests and the lifecycle/expiration tests.

**Section sources**
- [booking.ex:22-29](file://lib/ash_desk/booking_domain/booking.ex#L22-L29)
- [booking.ex:88-124](file://lib/ash_desk/booking_domain/booking.ex#L88-L124)
- [booking_status_api_test.exs:15-102](file://test/ash_desk_web/booking_status_api_test.exs#L15-L102)

### Concurrency and PubSub Broadcasting

When a booking is updated through Ash (including state transitions), the `Booking` resource declares `notifiers: [Ash.Notifier.PubSub]`. Consumers subscribe to the topic `bookings:changes` (as seen in the LiveView `mount/3`). Any mutation broadcasts `booking_changed`, triggering a re-render of the live board.

The `ScheduleBoardLive` mount subscribes to this topic via `Endpoint.subscribe(@topic)` only when `connected?(socket)` is true, ensuring WebSocket connections stay synchronized without extra polling.

**Section sources**
- [booking.ex:20-21](file://lib/ash_desk/booking_domain/booking.ex#L20-L21)
- [schedule_board_live.ex:19-30](file://lib/ash_desk_web/live/schedule_board_live.ex#L19-L30)

## Dependency Analysis

```mermaid
graph LR
    Router["Phoenix Router<br/>router.ex"]
    JsonApiRouter["AshJsonApiRouter<br/>ash_json_api_router.ex"]
    Domain["BookingDomain<br/>booking_domain.ex"]
    Booking["Booking Resource<br/>booking.ex"]
    Facility["Facility Resource<br/>facility.ex"]
    TimeWindow["TimeWindow<br/>time_window.ex"]
    LiveView["ScheduleBoardLive<br/>schedule_board_live.ex"]
    Postgres["Postgres DB"]
    Oban["AshOban Triggers"]
    PubSub["Ash PubSub Notifier"]

    Router --> JsonApiRouter
    JsonApiRouter --> Domain
    Domain --> Booking
    Domain --> Facility
    Booking --> TimeWindow
    Booking --> Postgres
    Booking --> Oban
    Booking --> PubSub
    LiveView --> Booking
```

**Diagram sources**
- [router.ex:22-35](file://lib/ash_desk_web/router.ex#L22-L35)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-21](file://lib/ash_desk/booking_domain/booking.ex#L1-L21)
- [schedule_board_live.ex:1-25](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L25)

### Coupling and Cohesion Observations

- **Low coupling between web and domain**: The LiveView interacts with the domain only through `Ash.get` / `Ash.Changeset.for_update` / `Ash.update`, keeping the state machine rules centralized in `Booking`.
- **Single source of truth**: All valid transitions are declared in the state machine DSL; application code cannot bypass them.
- **Clock abstraction**: `TimeWindow` isolates time-sensitive logic behind pure functions, making tests trivial (as seen in `booking_lifecycle_test.exs` and `booking_expiration_test.exs`).
- **Database-level safety**: PostgreSQL exclusion constraints prevent overlap independently of application-level checks.
- **Async decoupling**: Oban handles expiration asynchronously, avoiding synchronous blocking on create/update.

**Section sources**
- [booking.ex:31-161](file://lib/ash_desk/booking_domain/booking.ex#L31-L161)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [schedule_board_live.ex:53-75](file://lib/ash_desk_web/live/schedule_board_live.ex#L53-L75)

## Performance Considerations

- **Lazy time evaluation**: Using `TimeWindow.now/0` as a remote capture avoids computing the current time at compile time and ensures every validation sees the true runtime clock, preventing drift-based false negatives.
- **Gist exclusion constraints**: Offloading overlap detection to Postgres reduces application-level contention and serializes conflicting writes at the storage engine.
- **Scheduled expiration**: `AshOban` triggers run on a minute cadence and enqueue a per-record job at `expires_at`, ensuring reliable expiration even if the scheduler loop is briefly delayed. `max_attempts 1` keeps error retries minimal for a best-effort expiration.
- **Read-only status endpoint**: `booking_status` selects only `id`, `status`, `expires_at`, reducing serialization cost for polling agents.
- **LiveView efficient updates**: The board loads only today's facility bookings and groups them by facility client-side, minimizing payload size on every broadcast.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Common Failure Scenarios

| Scenario | Symptom | Root Cause | Resolution |
| --- | --- | --- | --- |
| Confirming an expired booking | 422 `{ errors: ["booking has expired"] }` | Guard `expires_at > TimeWindow.now()` failed | Use `PATCH :/cancel` instead; booking remains `:pending` |
| Cancelling a non-pending/non-confirmed booking | Transition error (state machine rejection) | State machine `from:` list excludes other states | Ensure booking is `:pending` or `:confirmed` first |
| Illegal state transition | 422 transition error from state machine | Transition not declared in `state_machine` | Only declared transitions are valid |
| Overlapping booking attempt | Database-level constraint violation | PostgreSQL `bookings_no_overlap` constraint violated | Choose a non-overlapping time slot |
| End time mismatch on create | `{ field: :end_time, message: "must equal start_time plus hours" }` | Custom validator rejects mismatch | Ensure `end_time = start_time + hours` |
| Start time in the past | 422 `"must be in the future"` | Compare against `TimeWindow.now()` | Use a future start time |
| Start time beyond 365 days | 422 `"must be within the next 365 days"` | Compare against `TimeWindow.latest_start()` | Schedule within 365 days |

### Debugging Tips

- **Inspect the booking status** via `GET /api/json/bookings/:id/status` to see the live `status` and `expires_at`.
- **Verify the expire trigger** was enqueued by checking that an `ExpireWorker` job is present with `primary_key` containing the booking id (see `booking_expiration_test.exs`).
- **Check PubSub** messages: any state change should publish `booking_changed`; if the board does not update, verify the LiveView subscribed topic matches `bookings:changes`.

**Section sources**
- [booking_lifecycle_test.exs:28-60](file://test/ash_desk/booking_lifecycle_test.exs#L28-L60)
- [booking_lifecycle_test.exs:140-183](file://test/ash_desk/booking_lifecycle_test.exs#L140-L183)
- [booking_expiration_test.exs:22-31](file://test/ash_desk/booking_expiration_test.exs#L22-L31)
- [booking_status_api_test.exs:15-40](file://test/ash_desk_web/booking_status_api_test.exs#L15-L40)

## Conclusion

The Booking state machine in `AshDesk` provides a robust, declarative, and database-backed lifecycle:

- **Four states** (`pending`, `confirmed`, `cancelled`, `expired`) with transitions constrained by `AshStateMachine`.
- **Runtime-driven guards**: `TimeWindow.now/0` is captured as a function reference so validation always uses real system time.
- **JSON:API surface**: `POST /api/json/bookings`, `PATCH /api/json/bookings/:id/confirm`, `PATCH /api/json/bookings/:id/cancel`, and `GET /api/json/bookings/:id/status` provide a clean external contract.
- **Validation and guard failures** return structured 422 error payloads that clients can inspect.
- **Integration points**: LiveView event handlers invoke transitions safely, and Ash PubSub broadcasts `booking_changed` so consumers observe lifecycle changes without polling.
- **Background expiration** via `AshOban` guarantees that pending bookings eventually become `:expired`, releasing facilities back into inventory.

Together these pieces ensure that the booking lifecycle is consistent, observable, and resilient against race conditions and time-drift pitfalls.

[No sources needed since this section summarizes without analyzing specific files]