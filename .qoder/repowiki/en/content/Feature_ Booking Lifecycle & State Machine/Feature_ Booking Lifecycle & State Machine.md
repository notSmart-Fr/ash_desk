# Feature: Booking Lifecycle & State Machine

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [mix.exs](file://mix.exs)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
- [data_case.ex](file://test/support/data_case.ex)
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

This document explains the **Booking lifecycle** implemented with Ash Framework's `AshStateMachine` extension, how state transitions are guarded, and how concurrency safety is enforced across two independent layers (Elixir validation plus a PostgreSQL exclusion constraint). It covers the public mutations exposed via JSON:API (`create`, `PATCH :/confirm`, `PATCH :/cancel`), the scheduled `expire` transition driven by AshOban, the `TimeWindow` remote-capture helpers that inject real runtime time into guards, and the shape of the public `GET /api/bookings/:id/status` response.

The booking domain lives under `AshDesk.BookingDomain`, which groups three resources — `Facility`, `Booking`, and `NegotiationOffer` — behind a single domain object with JSON:API authorization enabled. The router wires the domain through `AshJsonApi.Router`, exposing the `/api/bookings/*` routes and the public status lookup.

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

## Project Structure

The booking feature spans four layers:

| Layer | Responsibility | Key files |
| --- | --- | --- |
| Domain | Resource definitions, actions, policies, state machine, Oban triggers | `lib/ash_desk/booking_domain/{booking,facility,time_window}.ex`, `lib/ash_desk/booking_domain.ex` |
| Web | JSON:API router, Phoenix routes | `lib/ash_desk_web/{ash_json_api_router,router}.ex` |
| Persistence | Ecto migration, Postgres extension + exclusion constraint | `priv/repo/migrations/{add_booking_domain,add_oban}.exs` |
| Tests | Lifecycle, overlap, expiration, status API assertions | `test/ash_desk/{booking_lifecycle,booking_overlap,booking_expiration}_test.exs`, `test/ash_desk_web/booking_status_api_test.exs` |

```mermaid
graph TB
    subgraph "Web Layer"
        Router["Phoenix Router"]
        ApiRouter["AshJsonApiRouter"]
    end

    subgraph "Domain Layer - AshDesk.BookingDomain"
        Booking["Booking resource<br/>state machine + actions + oban trigger"]
        Facility["Facility resource"]
        NegOffer["NegotiationOffer resource"]
        TimeWindow["TimeWindow clock helpers"]
    end

    subgraph "Persistence"
        Migration["Postgres migration<br/>bookings_no_overlap GIST exclude"]
        ObanMig["Oban migration"]
    end

    subgraph "Tests"
        TL["booking_lifecycle_test.exs"]
        TO["booking_overlap_test.exs"]
        TE["booking_expiration_test.exs"]
        TS["booking_status_api_test.exs"]
        FIX["fixtures.ex"]
    end

    Router --> ApiRouter
    ApiRouter --> Booking
    ApiRouter --> Facility
    ApiRouter --> NegOffer
    Booking --> TimeWindow
    Booking --> Migration
    Migration --> ObanMig
    TL --> Booking
    TO --> Booking
    TE --> Booking
    TS --> Booking
    TL --> FIX
    TO --> FIX
    TE --> FIX
```

**Diagram sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [add_oban.exs:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

## Core Components

### Booking resource and state machine

`Booking` is an Ash `Resource` backed by `AshPostgres.DataLayer` with three extensions: `AshStateMachine`, `AshJsonApi.Resource`, and `AshOban`. It declares its JSON:API type as `booking` with a base route of `/bookings`, a custom read action `booking_status` at `/:id/status` returning only `id`, `status`, and `expires_at`, and PATCH routes for `:confirm` and `:cancel`.

The state machine defines `status` as the state attribute, an initial default state of `pending`, and exactly four transitions:

| Transition | From | To | Guard |
| --- | --- | --- | --- |
| `:confirm` | `:pending` | `:confirmed` | `expires_at > now()` |
| `:cancel` | `:pending`, `:confirmed` | `:cancelled` | none |
| `:expire` | `:pending` | `:expired` | none (invoked only when already past expiry) |

These transitions are declared declaratively and are also consumed by `AshOban` to schedule the expiry job and by tests asserting reachable states.

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

### TimeWindow — remote capture clock

`TimeWindow.now` returns `DateTime.utc_now()` and `TimeWindow.latest_start` adds 365 days. Both are defined as **remote captures** (function references passed into Ash validations) so that the current time is evaluated at runtime rather than compile time. This guarantees that a booking created today cannot be confirmed after its offer window has closed, and that the 365-day maximum future-window check always refers to the actual clock.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Concurrency enforcement layers

Two independent layers prevent double-booking the same facility slot:

1. **Elixir-side validation** inside the `create` action enforces `start_time > now()`, `start_time ≤ now() + 365 days`, and `end_time == start_time + hours`. These run on every request before any write touches the database.
2. **PostgreSQL `EXCLUDE USING gist` constraint** `bookings_no_overlap` on `(facility_id WITH =, tsrange(start_time, end_time, '[)') WITH &&)` over a partial index restricted to `status IN ('pending', 'confirmed')`. This is the authoritative conflict gate. A half-open interval `[)` means a booking ending at T allows another starting exactly at T (adjacent bookings are allowed). When a conflict occurs, the DB raises a constraint violation whose human-readable message is mapped through `exclusion_constraint_names` to `"that time slot is already booked for this facility"`.

**Section sources**
- [booking.ex:60-125](file://lib/ash_desk/booking_domain/booking.ex#L60-L125)
- [add_booking_domain.exs:66-88](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L66-L88)
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)

### Scheduled expiry trigger

The `oban` block registers a trigger named `:expire` that:

- Runs the `:expire` action on each matching row.
- Schedules itself with cron `* * * * *` (every minute) on the `default` queue.
- Reads rows using the `:read` action.
- Uses worker read `:read`, `max_attempts 1`, and a default actor `%{admin: true}`.
- Targets the worker module `AshDesk.BookingDomain.Booking.ExpireWorker` and scheduler `AshDesk.BookingDomain.Booking.ExpireScheduler`.
- Filters rows where `status == :pending and expires_at <= now()`.

Because the expiry scan happens on a background worker rather than on the request path, creating or modifying a booking remains cheap and deterministic even under load; the database lock only sees a simple update once per minute per eligible booking.

**Section sources**
- [booking.ex:127-155](file://lib/ash_desk/booking_domain/booking.ex#L127-L155)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Architecture Overview

The request flow from a client into the booking domain crosses the Phoenix pipeline, the JSON:API router, the Ash domain authorizer, the resource action pipeline, and finally the data layer with its Postgres constraint.

```mermaid
sequenceDiagram
    participant Client as "HTTP Client"
    participant Router as "Phoenix Router /api"
    participant ApiR as "AshJsonApiRouter"
    participant Domain as "BookingDomain.authorize?"
    participant Action as "Booking.create/update"
    participant Validator as "TimeWindow guard"
    participant PG as "Postgres bookings_no_overlap"
    participant Oban as "Oban ExpireWorker"

    Client->>Router: POST /api/bookings
    Router->>ApiR: forward "/api"
    ApiR->>Domain: authorize? always
    Domain-->>ApiR: ok
    ApiR->>Action: build changeset + accept attributes
    Action->>Validator: compare(start_time, greater_than: now)
    Validator-->>Action: pass / fail
    Action->>PG: INSERT booking
    PG-->>Action: success / constraint error
    Action->>Oban: build_trigger(:expire, scheduled_at: expires_at)
    Oban-->>Client: 200 {data: booking}

    Note over Action,PG: Overlap rejected before any insert commits.
    Note over Oban,Client: Expiry runs asynchronously on '* * * * *' schedule.
```

**Diagram sources**
- [router.ex:20-40](file://lib/ash_desk_web/router.ex#L20-L40)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking.ex:157-205](file://lib/ash_desk/booking_domain/booking.ex#L157-L205)
- [add_booking_domain.exs:66-88](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L66-L88)

## Detailed Component Analysis

### State-machine diagram

The following diagram shows the canonical lifecycle declared in the resource.

```mermaid
stateDiagram-v2
    [*] --> pending
    pending --> confirmed : "confirm (expires_at > now)"
    pending --> cancelled : "cancel"
    pending --> expired : "expire (scheduled)"
    confirmed --> cancelled : "cancel"
    cancelled --> [*]
    expired --> [*]
```

**Diagram sources**
- [booking.ex:31-38](file://lib/ash_desk/booking_domain/booking.ex#L31-L38)

### Transition table

| Transition | Valid From | Valid To | Arguments accepted | Error conditions |
| --- | --- | --- | --- | --- |
| `create` | — | `:pending` | `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, `expires_at` | `start_time` in the past → `"must be in the future"`; `start_time` beyond 365 days → `"must be within the next 365 days"`; `end_time ≠ start_time + hours` → `"must equal start_time plus hours"; `hours > 720` → value `720`; slot overlap → `"that time slot is already booked for this facility"` |
| `:confirm` | `:pending` | `:confirmed` | none | `expires_at ≤ now()` → `"booking has expired"` |
| `:cancel` | `:pending`, `:confirmed` | `:cancelled` | none | none (always permitted for both source states) |
| `:expire` | `:pending` | `:expired` | none | invoked only when `status == :pending and expires_at <= now()` |

**Section sources**
- [booking.ex:157-205](file://lib/ash_desk/booking_domain/booking.ex#L157-L205)
- [booking_lifecycle_test.exs:34-75](file://test/ash_desk/booking_lifecycle_test.exs#L34-L75)

### Public mutation actions exposed through JSON:API

#### `POST /api/bookings` (`create`)

The `create` action is the primary write surface. It accepts the nine attributes listed above, runs the `TimeWindow`-backed validators, then appends a transaction-scope change that builds and inserts an AshOban trigger for `:expire` at `expires_at`. Because `changeset.accept/2` is used before the `after_action` change, a failed validator aborts the request before any trigger is enqueued.

Key guarantees enforced here:

- `start_time > now()` via `TimeWindow.now/0`.
- `start_time ≤ latest_start()` via `TimeWindow.latest_start/0` (365 days).
- `end_time == start_time + hours` checked explicitly.
- `hours` constrained to a maximum of 720 by the negotiation offer argument schema (the `create` action relies on the field-level constraints defined alongside the resource).

A successful create persists the `:pending` booking and schedules the expiry trigger.

#### `PATCH /api/bookings/:id/confirm` (`update :confirm`)

The confirm action validates `expires_at > now()` using `TimeWindow.now/0`, failing with `"booking has expired"` otherwise, and then calls `transition_state(:confirmed)`. No other fields are accepted, so callers cannot tamper with timing.

#### `PATCH /api/bookings/:id/cancel` (`update :cancel`)

The cancel action performs no guards and simply transitions to `:cancelled`. This makes it valid for both `:pending` and `:confirmed` bookings, matching the transition declaration `from: [:pending, :confirmed]`.

#### `GET /api/bookings/:id/status` (`read :booking_status`)

The `booking_status` read action selects only `:id`, `:status`, and `:expires_at`, producing the minimal public snapshot. Status values are returned as lower-case strings in the `attributes.status` field; `expires_at` is an ISO-8601 UTC datetime. A missing id returns HTTP 404 with an `errors` array.

**Section sources**
- [booking.ex:23-40](file://lib/ash_desk/booking_domain/booking.ex#L23-L40)
- [booking.ex:157-205](file://lib/ash_desk/booking_domain/booking.ex#L157-L205)
- [booking_status_api_test.exs:12-38](file://test/ash_desk_web/booking_status_api_test.exs#L12-L38)
- [booking_status_api_test.exs:40-90](file://test/ash_desk_web/booking_status_api_test.exs#L40-L90)

### Create-with-expiry-trigger sequence

The following sequence shows what happens on a successful create call, including the asynchronous expiry trigger.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Action as "Booking.create"
    participant TW as "TimeWindow.now/latest_start"
    participant PG as "Postgres bookings table"
    participant Obs as "Oban insert!"

    Client->>Action: create(params)
    Action->>TW: validate start_time bounds
    TW-->>Action: DateTime.utcnow + horizon
    Action->>Action: validate end_time == start_time + hours
    Action->>PG: INSERT INTO bookings (status='pending')
    PG-->>Action: inserted
    Action->>Obs: build_trigger(:expire, scheduled_at: expires_at)
    Obs-->>Client: {:ok, booking(%{status: :pending})}

    Note over Obs: Next '* * * * *' run scans status=:pending and expires_at<=now
```

**Diagram sources**
- [booking.ex:157-205](file://lib/ash_desk/booking_domain/booking.ex#L157-L205)
- [booking.ex:127-155](file://lib/ash_desk/booking_domain/booking.ex#L127-L155)

### Overlap detection algorithm

The half-open interval convention and the two-layer guard interact as follows.

```mermaid
flowchart TD
    Start([Create booking]) --> ValidateStart["Validate start_time in future and within 365 days"]
    ValidateStart --> StartOk{"Start valid?"}
    StartOk -->|No| ErrPast["Return 'must be in the future' / 'within next 365 days'"]
    StartOk -->|Yes| ValidateEnd["Validate end_time == start_time + hours"]
    ValidateEnd --> EndOk{"End consistent?"}
    EndOk -->|No| ErrEnd["Return 'must equal start_time plus hours'"]
    EndOk -->|Yes| InsertDB["INSERT into bookings (status=pending)"]
    InsertDB --> Exists{"Constraint violations?"}
    Exists -->|Yes| ErrOverlap["Constraint error: time slot already booked for this facility"]
    Exists -->|No| Enqueue["Enqueue expire trigger at expires_at"]
    Enqueue --> Ok(["Return pending booking"])
    ErrPast --> End([Exit])
    ErrEnd --> End
    ErrOverlap --> End
    Ok --> End
```

**Diagram sources**
- [booking.ex:157-205](file://lib/ash_desk/booking_domain/booking.ex#L157-L205)
- [booking_overlap_test.exs:26-50](file://test/ash_desk/booking_overlap_test.exs#L26-L50)

### What happens on conflict at each layer

| Layer | Condition | Behaviour |
| --- | --- | --- |
| Elixir validation | `start_time` in the past or beyond 365 days | Returns `{:error, %Ash.Error.Invalid{}}` with the message `"must be in the future"` or `"must be within the next 365 days"`; no row written |
| Elixir validation | `end_time` inconsistent with `hours` | Returns `{:error, ...}` with `"must equal start_time plus hours"` |
| Elixir validation | Duplicate slot parameters to `submit_offer` | `"An offer for these slot parameters has already been submitted by this caller."` |
| PostgreSQL constraint | Same facility, overlapping `[start_time, end_time)` range, both rows `pending` or `confirmed` | Constraint error raised during insert; test asserts message contains `"that time slot is already booked for this facility"` |
| PostgreSQL constraint | Adjacent ranges (`end == start`) | Allowed, because the interval is half-open `[)` |
| PostgreSQL constraint | Different facilities | Allowed, because `facility_id` is part of the exclusion key |
| PostgreSQL constraint | One row is `cancelled` or `expired` | Not matched by the partial-index predicate, so new bookings are allowed |

**Section sources**
- [booking_overlap_test.exs:26-143](file://test/ash_desk/booking_overlap_test.exs#L26-L143)
- [add_booking_domain.exs:66-88](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L66-L88)
- [booking.ex:108-125](file://lib/ash_desk/booking_domain/booking.ex#L108-L125)

### Scheduled expiry behaviour

The `:expire` trigger reads all rows where `status == :pending and expires_at <= now()` and transitions each one to `:expired`. Because the trigger uses `max_attempts 1` and runs on the `default` queue with a cron expression of `* * * * *`, a past-due pending booking is normally expired within about one minute of its expiry moment. The trigger is deliberately off the request path so that client latency is unaffected by scanning and updating rows.

Tests verify the full chain:

- Creating a pending booking enqueues an `ExpireWorker` job with `primary_key.id` and `max_attempts == 1`, scheduled within one second of `expires_at`.
- Performing the worker's `perform` on a past-due booking sets `status == :expired` while leaving `expires_at` unchanged.
- Only past-due pending bookings are eligible; confirmed, cancelled, and future-due pending bookings are not scheduled.

**Section sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [booking.ex:127-155](file://lib/ash_desk/booking_domain/booking.ex#L127-L155)

### Concrete usage examples

All examples below use the admin actor `%{admin: true}` provided by the fixtures helper.

**Example 1 — create a pending booking.** Call `Ash.create(Booking, params, actor: %{admin: true})` with `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, and `caller_fingerprint`. On success the booking has `status == :pending` and an `expires_at` set by the fixture. On failure the error message identifies which guard fired (past, too far, inconsistent end time, or overlap).

**Example 2 — confirm a pending booking.** Build an update changeset with `Ash.Changeset.for_update(booking, :confirm, %{}, actor: nil)` and call `Ash.update(...)`. If `expires_at > now()` the state becomes `:confirmed`. If `expires_at` has already passed the error message is `"booking has expired"` and the booking stays `:pending`.

**Example 3 — cancel a booking.** Use `for_update(..., :cancel, ...)`. This works for both `:pending` and `:confirmed` bookings; the resulting status is `:cancelled`.

**Example 4 — let a booking expire.** Either mutate directly with `for_update(..., :expire, ...)` inside a test (as done in `booking_lifecycle_test.exs`) or wait for the Oban trigger. In production, once `expires_at` passes and the scheduler runs, the worker transitions the row to `:expired`.

**Example 5 — read the public status endpoint.** GET `/api/bookings/:id/status` returns JSON with `data.type == "booking"`, `data.attributes.status` as a lower-case string, and `data.attributes.expires_at` as an ISO-8601 UTC datetime. An unknown id returns HTTP 404 with an `errors` array.

**Section sources**
- [fixtures.ex:39-57](file://test/support/fixtures.ex#L39-L57)
- [booking_lifecycle_test.exs:107-198](file://test/ash_desk/booking_lifecycle_test.exs#L107-L198)
- [booking_status_api_test.exs:12-38](file://test/ash_desk_web/booking_status_api_test.exs#L12-L38)

## Dependency Analysis

The Booking resource depends on several collaborating modules and libraries.

```mermaid
graph LR
    Router["Phoenix Router"]
    ApiRouter["AshJsonApiRouter"]
    Domain["BookingDomain"]
    Booking["Booking resource"]
    Facility["Facility resource"]
    NegOffer["NegotiationOffer resource"]
    TW["TimeWindow"]
    Repo["AshDesk.Repo"]
    PG["Postgres btree_gist + bookings_no_overlap"]
    Oban["Oban (ash_oban)"]
    Test["ExUnit + AshOban.Test"]

    Router --> ApiRouter
    ApiRouter --> Domain
    Domain --> Booking
    Domain --> Facility
    Domain --> NegOffer
    Booking --> TW
    Booking --> Repo
    Booking --> PG
    Booking --> Oban
    Test --> Booking
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-20](file://lib/ash_desk/booking_domain/booking.ex#L1-L20)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [mix.exs:60-100](file://mix.exs#L60-L100)

**Section sources**
- [mix.exs:60-100](file://mix.exs#L60-L100)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Performance Considerations

Several design choices keep the booking request path cheap:

- **Validation-only work before writes.** All time checks happen in-process and short-circuit without touching Postgres, avoiding unnecessary round-trips.
- **Single-write conflict gate.** The `btree_gist` exclusion constraint rejects overlaps at the storage engine, so there is no need for application-level SELECT-before-INSERT locking.
- **Asynchronous expiry.** Scanning for past-due bookings runs once per minute off the request path, so bursty create traffic is not slowed down by a periodic query.
- **Limited retry budget.** The expiry trigger uses `max_attempts 1`, preventing repeated re-scans from amplifying load on repeated failures.
- **Half-open intervals.** Using `[start_time, end_time)` avoids redundant containment checks on the boundary point and lets adjacent bookings coexist.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
| --- | --- | --- |
| `start_time` past → `"must be in the future"` | Client sent a timestamp earlier than `DateTime.utc_now()` | Compute `start_time` from the server clock or normalize timestamps |
| `start_time` beyond 365 days → `"must be within the next 365 days"` | Horizon exceeded `TimeWindow.latest_start/0` | Shorten the booking window; the limit is enforced by `TimeWindow.latest_start` |
| `"must equal start_time plus hours"` | `end_time` does not match `start_time + hours * 3600` seconds | Derive `end_time` from `start_time` and `hours`, or adjust `hours` |
| `"that time slot is already booked for this facility"` | `bookings_no_overlap` constraint violated on `(facility_id, tsrange)` | Choose a non-overlapping slot or wait for the existing booking to be cancelled/expired |
| Confirm fails with `"booking has expired"` | `expires_at ≤ TimeWindow.now()` | Confirm before the offer window closes, or use `cancel` instead |
| Cancel after confirm behaves unexpectedly | `:cancel` accepts both `:pending` and `:confirmed` | Cancel is intentionally unguarded; order matters only for intent, not policy |
| Expiry does not appear to run | Scheduler not running or `expires_at` still in the future | Verify Oban is active; the trigger runs on `* * * * *` and only targets `status == :pending` |
| Tests flake around time | Race between `now()` and `DateTime.add(...)` in shared setup | Use `async: false` and truncate seconds, as the tests do; prefer deterministic fixtures like `backdate_start` |

Common pitfalls documented by the test suite:

- Confirming a past-expiry booking must return an error and leave the booking as `:pending`; calling `cancel` afterwards must succeed.
- Cancelling a confirmed booking whose `start_time` has already passed is allowed.
- Admin-expiring a past-due pending booking sets `status == :expired`.
- Adjacent bookings (range end equals next start) must succeed because of the half-open interval.
- Cancelled bookings free the slot so a fresh create succeeds.

**Section sources**
- [booking_lifecycle_test.exs:34-198](file://test/ash_desk/booking_lifecycle_test.exs#L34-L198)
- [booking_overlap_test.exs:26-143](file://test/ash_desk/booking_overlap_test.exs#L26-L143)
- [booking_expiration_test.exs:20-124](file://test/ash_desk/booking_expiration_test.exs#L20-L124)
- [booking_status_api_test.exs:40-90](file://test/ash_desk_web/booking_status_api_test.exs#L40-L90)
- [data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)

## Conclusion

The Booking lifecycle is expressed declaratively through `AshStateMachine` with exactly four transitions (`pending→confirmed`, `pending→cancelled`, `confirmed→cancelled`, `pending→expired`), each guarded or scoped by clear preconditions. `TimeWindow` remote captures anchor every time-dependent decision to real runtime, making the state machine deterministic relative to the system clock. Concurrency safety is dual-layered: lightweight Elixir validation catches invalid input first, while the `btree_gist` `EXCLUDE` constraint on `(facility_id, tsrange)` provides an authoritative, index-backed rejection of overlapping active bookings. Asynchronous expiry via AshOban keeps scheduling off the request path, firing once per minute to migrate past-due pending bookings to `expired`. Together these pieces yield a robust, testable, and low-latency booking service.