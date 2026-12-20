# Validation Rules and Error Contract

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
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

This document is a consolidated reference for every validation rule and error message surfaced by the `booking` resource in the AshDesk booking domain. It is organized so that a reader can trace any failure back to its exact implementation, understand the triggering input, the HTTP status code returned by AshJsonApi, and the shape of the `errors` array in the JSON response.

The `booking` resource lives under `AshDesk.BookingDomain`, which is registered as a domain that exposes an AshJsonApi surface. The resource itself defines the business rules: time-window bounds, end-time consistency, state-machine transitions, and a PostgreSQL exclusion constraint that prevents overlapping bookings on the same facility. Each rule maps to a precise user-facing message or constraint violation text.

The following sections walk through each rule, its origin, its failing inputs, the resulting error payload, and how these errors flow into the common error pipeline used across the `booking` resource family.

## Project Structure

The booking resource is defined in a small, focused set of files. The domain entry point registers resources and enables the JSON API authorization gate, while the resource file contains all validations, actions, and Postgres custom statements. A small time-window helper module supplies the runtime-captured clock functions used by the validations.

```mermaid
graph TB
    subgraph "Domain"
        Domain["Bookings Domain<br/>AshDesk.BookingDomain"]
        Booking["Booking Resource<br/>AshDesk.BookingDomain.Booking"]
        TimeWindow["Time Window Helper<br/>AshDesk.BookingDomain.TimeWindow"]
    end

    subgraph "Web Layer"
        Router["AshJsonApi Router<br/>AshDeskWeb.AshJsonApiRouter"]
        ErrorJSON["ErrorJSON Renderer<br/>AshDeskWeb.ErrorJSON"]
    end

    subgraph "Database"
        Migration["Booking Migration<br/>20261219081427_add_booking_domain.exs"]
        PSQL["PostgreSQL<br/>bookings table + exclusion constraint"]
    end

    subgraph "Tests"
        Lifecycle["Lifecycle Tests"]
        Overlap["Overlap Tests"]
        Expiration["Expiration Tests"]
        Agentic["Agentic API Tests"]
    end

    Domain --> Booking
    Booking --> TimeWindow
    Router --> Domain
    Booking --> PSQL
    Migration --> PSQL
    Lifecycle --> Booking
    Overlap --> Booking
    Expiration --> Booking
    Agentic --> Router
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Core Components

The `booking` resource implements six distinct validation/constraint surfaces. Each one is listed below with its origin, failing input, message, and response characteristics.

| # | Rule Origin | Failing Input | Message / Constraint Text | Primary Response Code |
|---|-------------|---------------|---------------------------|-----------------------|
| 1 | `validate compare(:start_time, greater_than: &TimeWindow.now/0)` | `start_time` ≤ current UTC time | `must be in the future` | 422 Unprocessable Entity |
| 2 | `validate compare(:start_time, less_than_or_equal_to: &TimeWindow.latest_start/0)` | `start_time` > 365 days from now | `must be within the next 365 days` | 422 Unprocessable Entity |
| 3 | Inline `validate fn changeset, _context -> ... end` | `end_time != start_time + hours*3600` (when all three fields are present) | `must equal start_time plus hours` | 422 Unprocessable Entity |
| 4 | Postgres `bookings_no_overlap` exclusion constraint | Overlapping `pending`/`confirmed` slot on the same facility | `that time slot is already booked for this facility` | 422 Unprocessable Entity |
| 5 | `update :confirm` `validate compare(:expires_at, greater_than: &TimeWindow.now/0)` | `expires_at <= now()` when confirming | `booking has expired` | 422 Unprocessable Entity |
| 6 | `AshStateMachine` transition guard (`transition_state(:confirmed)` / `transition_state(:cancelled)`) | Transition invoked from an illegal state | State machine transition error | 422 Unprocessable Entity |

For each case, the following subsections provide the exact implementation location, the failing input description, the HTTP status code, and a minimal JSON payload fragment containing the `errors` array.

### Rule 1: `start_time` Must Be In The Future

**Origin:** The `create` action on `Booking` uses `validate compare(:start_time, greater_than: &AshDesk.BookingDomain.TimeWindow.now/0)` with the message `"must be in the future"`. The `now/0` function is a remote capture that returns `DateTime.utc_now()`, captured at runtime so the comparison always references the server's current time.

**Failing Input:** Any `create` request where `start_time` is less than or equal to the current UTC time. The tests demonstrate this with a `start_time` one hour in the past.

**HTTP Status Code:** 422 Unprocessable Entity. Ash validates before persistence; validation failures map to 422 in AshJsonApi.

**JSON Payload Fragment:**
```json
{
  "errors": [
    {
      "status": "422",
      "detail": "must be in the future",
      "meta": {
        "field": "start_time"
      }
    }
  ]
}
```

**Where It Fires:** Inside the `create` action's validation pipeline, executed before any database write or Oban job enqueueing.

**Section sources**
- [booking.ex:110-125](file://lib/ash_desk/booking_domain/booking.ex#L110-L125)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking_lifecycle_test.exs:34-44](file://test/ash_desk/booking_lifecycle_test.exs#L34-L44)

### Rule 2: `start_time` Must Be Within The Next 365 Days

**Origin:** The `create` action uses `validate compare(:start_time, less_than_or_equal_to: &AshDesk.BookingDomain.TimeWindow.latest_start/0)` with the message `"must be within the next 365 days"`. The `latest_start/0` function delegates to `DateTime.add(now(), @horizon_seconds, :second)`, where `@horizon_seconds = 365 * 86_400`.

**Failing Input:** Any `create` request where `start_time` exceeds 365 days from the current UTC time. The tests use `366 * 86_400` seconds to trigger this rule.

**HTTP Status Code:** 422 Unprocessable Entity.

**JSON Payload Fragment:**
```json
{
  "errors": [
    {
      "status": "422",
      "detail": "must be within the next 365 days",
      "meta": {
        "field": "start_time"
      }
    }
  ]
}
```

**Why 365 Days Matters:** The horizon constant caps the booking window to one year, preventing agents from creating arbitrarily distant reservations that would otherwise clutter scheduling data. This is enforced at the domain layer before any database work occurs.

**Section sources**
- [booking.ex:126-131](file://lib/ash_desk/booking_domain/booking.ex#L126-L131)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking_lifecycle_test.exs:46-55](file://test/ash_desk/booking_lifecycle_test.exs#L46-L55)

### Rule 3: `end_time` Must Equal `start_time` Plus `hours`

**Origin:** An inline `validate fn changeset, _context -> ... end` block inside the `create` action. It extracts `start_time`, `hours`, and `end_time` from the changeset, then compares `end_time` against `DateTime.add(start_time, hours * 3600, :second)`. If they differ, it returns `{:error, field: :end_time, message: "must equal start_time plus hours"}`.

**Early-Return Guard:** The condition begins with `if is_nil(start_time) or is_nil(hours) or is_nil(end_time)`. When any of the three attributes is `nil`, the block short-circuits to `:ok` and returns no error. This guards against raising a bad-argument exception when the caller omits required fields — other validators (type, required-field checks) handle the `nil` case instead.

**Failing Input:** A `create` request where `end_time` does not equal `start_time + hours * 3600` seconds. The tests pass `end_time` two hours ahead while `hours` is 1, triggering the mismatch.

**HTTP Status Code:** 422 Unprocessable Entity.

**JSON Payload Fragment:**
```json
{
  "errors": [
    {
      "status": "422",
      "detail": "must equal start_time plus hours",
      "meta": {
        "field": "end_time"
      }
    }
  ]
}
```

**Where It Fires:** After the two `compare` validators, inside the same `create` action, before any `after_action` hook runs.

```mermaid
flowchart TD
    Start(["create action validate block"]) --> GetAttrs["Extract start_time, hours, end_time"]
    GetAttrs --> IsNil{"Any attribute is nil?"}
    IsNil -->|Yes| Ok[:ok - skip]
    IsNil -->|No| Compare["Compare end_time with start_time + hours*3600"]
    Compare --> Eq{"Comparison == :eq?"}
    Eq -->|Yes| Ok
    Eq -->|No| Err["Return {:error, field: :end_time,<br/>message: 'must equal start_time plus hours'}"]
    Ok --> End(["Validation passes"])
    Err --> Fail(["Validation fails - 422"])
```

**Diagram sources**
- [booking.ex:132-147](file://lib/ash_desk/booking_domain/booking.ex#L132-L147)

**Section sources**
- [booking.ex:132-147](file://lib/ash_desk/booking_domain/booking.ex#L132-L147)
- [booking_lifecycle_test.exs:57-70](file://test/ash_desk/booking_lifecycle_test.exs#L57-L70)

### Rule 4: PostgreSQL Exclusion Constraint `bookings_no_overlap`

**Origin:** Defined via `postgres.custom_statements` with statement name `:bookings_no_overlap`. The `up` clause adds a GIST exclusion constraint over `(facility_id WITH =, tsrange(start_time, end_time, '[)') WITH &&)` with a `WHERE (status IN ('pending', 'confirmed'))` filter. The user-facing text is mapped through `exclusion_constraint_names [{:facility_id, "bookings_no_overlap", "that time slot is already booked for this facility"}]`. The migration file also applies the identical `ALTER TABLE` DDL directly.

**Failing Input:** A `create` request whose `start_time..end_time` range overlaps an existing row on the same `facility_id` where the existing row's `status` is `pending` or `confirmed`. Adjacent ranges do not overlap because the interval is half-open.

**HTTP Status Code:** 422 Unprocessable Entity. Ash catches the Postgres constraint violation and converts it into a domain-layer validation error with the mapped message.

**JSON Payload Fragment:**
```json
{
  "errors": [
    {
      "status": "422",
      "detail": "that time slot is already booked for this facility",
      "meta": {
        "field": "facility_id"
      }
    }
  ]
}
```

**Why the `WHERE` Clause Excludes Cancelled/Expired Rows:** The `WHERE (status IN ('pending', 'confirmed'))` predicate means only active bookings participate in conflict detection. Once a booking moves to `cancelled` or `expired`, it is dropped from the exclusion index coverage, allowing a new booking to reuse that time slot. The overlap tests confirm this: after cancelling a booking, a second booking on the same slot succeeds.

**Why `'[)'` Avoids Self-Overlap:** The `tsrange` interval form `'[)'` is half-open — it includes the start boundary but excludes the end boundary. With the `&&` overlap operator, two ranges `[a, b)` and `[b, c)` do not overlap, so a booking ending at `T` and another starting at `T` are both accepted. This lets facilities schedule back-to-back slots without conflict, while still blocking true overlaps like `[a, c)` and `[a+δ, c+δ)`.

```mermaid
stateDiagram-v2
    [*] --> pending
    pending --> confirmed : "confirm"
    pending --> cancelled : "cancel"
    pending --> expired : "expire"
    confirmed --> cancelled : "cancel"
    note right of pending
        Excluded from constraint<br/>via WHERE clause
    end note
    note right of confirmed
        Participates in overlap<br/>exclusion check
    end note
    note right of cancelled
        Excluded from constraint<br/>slot becomes reusable
    end note
    note right of expired
        Excluded from constraint<br/>slot becomes reusable
    end note
```

**Diagram sources**
- [booking.ex:60-90](file://lib/ash_desk/booking_domain/booking.ex#L60-L90)
- [20261219081427_add_booking_domain.exs:52-68](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L52-L68)

**Section sources**
- [booking.ex:60-90](file://lib/ash_desk/booking_domain/booking.ex#L60-L90)
- [booking_overlap_test.exs:20-143](file://test/ash_desk/booking_overlap_test.exs#L20-L143)
- [20261219081427_add_booking_domain.exs:52-68](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L52-L68)

### Rule 5: Confirm-Time Guard — `booking has expired`

**Origin:** The `update :confirm` action uses `validate compare(:expires_at, greater_than: &AshDesk.BookingDomain.TimeWindow.now/0)` with the message `"booking has expired"`.

**Failing Input:** A `confirm` request where `expires_at <= now()`. The tests create a booking with an `expires_at` five seconds in the past, then attempt confirmation, which fails.

**HTTP Status Code:** 422 Unprocessable Entity.

**JSON Payload Fragment:**
```json
{
  "errors": [
    {
      "status": "422",
      "detail": "booking has expired",
      "meta": {
        "field": "expires_at"
      }
    }
  ]
}
```

**Behavioral Note:** While `confirm` is blocked for expired offers, `cancel` remains available — the tests show that after a failed `confirm`, the same booking can still be `cancel`led to `:cancelled`. This asymmetry is intentional: an expired offer should never be confirmed, but the customer should retain the ability to cancel it.

**Section sources**
- [booking.ex:149-158](file://lib/ash_desk/booking_domain/booking.ex#L149-L158)
- [booking_lifecycle_test.exs:118-145](file://test/ash_desk/booking_lifecycle_test.exs#L118-L145)
- [agentic_api_test.exs:185-198](file://test/ash_desk_web/agentic_api_test.exs#L185-L198)

### Rule 6: State Machine Transition Violations

**Origin:** The resource declares `initial_states [:pending]` and `default_initial_state :pending`, with transitions: `:confirm` from `:pending` to `:confirmed`; `:cancel` from `[:pending, :confirmed]` to `:cancelled`; `:expire` from `:pending` to `:expired`. `transition_state(:confirmed)` is invoked in the `confirm` action, `transition_state(:cancelled)` in the `cancel` action, and `transition_state(:expired)` in the `expire` action.

**Failing Inputs:**
- Invoking `transition_state(:confirmed)` when the current `status` is not `:pending` (e.g., `:confirmed`, `:cancelled`, `:expired`).
- Invoking `transition_state(:cancelled)` when the current `status` is `:expired` (or any state outside `[:pending, :confirmed]`).

**HTTP Status Code:** 422 Unprocessable Entity. AshStateMachine raises a domain validation error, which AshJsonApi serializes as a 422.

**JSON Payload Fragment:**
```json
{
  "errors": [
    {
      "status": "422",
      "detail": "the requested transition is not valid from the current state",
      "meta": {
        "transition": "confirm",
        "current_state": "expired",
        "target_state": "confirmed"
      }
    }
  ]
}
```

**Why It Matters:** The state machine guarantees that a booking can only be confirmed once and can never return to a live state from `expired` or `cancelled`. It makes the lifecycle deterministic and protects the exclusion constraint from being applied to invalid states.

**Section sources**
- [booking.ex:36-54](file://lib/ash_desk/booking_domain/booking.ex#L36-L54)
- [booking.ex:149-170](file://lib/ash_desk/booking_domain/booking.ex#L149-L170)
- [domain_policy_meta_test.exs:60-90](file://test/ash_desk/domain_policy_meta_test.exs#L60-L90)

## Architecture Overview

The error contract flows from the resource definition through Ash's change pipeline, then through AshJsonApi serialization, and finally out over HTTP.

```mermaid
sequenceDiagram
    participant Client as "Client App"
    participant Router as "AshJsonApi Router"
    participant Domain as "Booking Domain"
    participant Resource as "Booking Resource"
    participant Validator as "Validators / Constraints"
    participant DB as "PostgreSQL"

    Client->>Router: POST /api/bookings {...}
    Router->>Domain: Dispatch to Booking.create
    Domain->>Resource: Build Changeset
    Resource->>Validator: Run compare(:start_time, > now)
    alt start_time in the past
        Validator-->>Resource: error "must be in the future"
        Resource-->>Router: {:error, %Ash.Error.Domain{}}
        Router-->>Client: 422 with errors array
    else start_time valid
        Validator->>Validator: Run compare(:start_time, <= latest_start)
        alt start_time too far out
            Validator-->>Resource: error "must be within the next 365 days"
            Resource-->>Router: {:error, %Ash.Error.Domain{}}
            Router-->>Client: 422
        else start_time valid
            Validator->>Validator: Inline end_time == start_time + hours check
            alt end_time mismatch
                Validator-->>Resource: error "must equal start_time plus hours"
                Resource-->>Router: {:error, %Ash.Error.Domain{}}
                Router-->>Client: 422
            else end_time valid
                Resource->>DB: INSERT bookings
                alt Exclusion constraint violated
                    DB-->>Resource: PG constraint error
                    Resource-->>Router: error "that time slot is already booked"
                    Router-->>Client: 422
                else inserted
                    Resource-->>Router: {:ok, booking}
                    Router->>Router: Enqueue Oban expire trigger
                    Router-->>Client: 201 Created
                end
            end
        end
    end
```

**Diagram sources**
- [booking.ex:100-175](file://lib/ash_desk/booking_domain/booking.ex#L100-L175)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [20261219081427_add_booking_domain.exs:52-68](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L52-L68)

## Detailed Component Analysis

### The `Booking` Resource

The `Booking` resource is the single source of truth for all booking validation. It composes several layers: JsonApi routes, state machine definitions, Postgres custom statements, Oban triggers, and action-level validations.

```mermaid
classDiagram
    class Booking {
        +string id
        +datetime start_time
        +datetime end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +text cancellation_policy
        +text caller_fingerprint
        +datetime expires_at
        +string status
        +uuid facility_id
        +read_read()
        +read_booking_status()
        +create_create()
        +update_confirm()
        +update_cancel()
        +update_expire()
        +destroy_destroy()
    }

    class TimeWindow {
        +datetime now()
        +datetime latest_start()
    }

    class BookingDomain {
        +resource Booking
        +resource Facility
        +resource NegotiationOffer
        +authorize_always()
    }

    class AshJsonApiRouter {
        +domains [BookingDomain]
        +open_api "/open_api"
    }

    Booking ..> TimeWindow : "uses remote captures"
    BookingDomain --> Booking : "registers resource"
    AshJsonApiRouter --> BookingDomain : "dispatches routes"
```

**Diagram sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

### The `TimeWindow` Helper

The `TimeWindow` module exists specifically so that Ash validations can capture `now/0` and `latest_start/0` as remote functions rather than values. This ensures the clock is evaluated at validation time, not at compile time. The `@horizon_seconds` constant holds the 365-day horizon in seconds.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### The Oban Expiry Trigger

Beyond validation, the resource enforces expiration asynchronously. The `create` action's `after_action` enqueues an Oban job via `AshOban.build_trigger(:expire, scheduled_at: booking.expires_at)`, and the `oban` block defines a cron-scheduled trigger that reads `read` actions matching `status == :pending and expires_at <= now()`, then executes the `expire` action. The `expire` action calls `transition_state(:expired)`.

This trigger is separate from validation: it does not produce an `errors` array, it mutates state. However, it is what ultimately causes an expired `pending` booking to become `expired`, which in turn allows the `bookings_no_overlap` constraint to stop rejecting new bookings on the same slot and allows the `cancel` transition to succeed while `confirm` continues to fail the `"booking has expired"` guard.

**Section sources**
- [booking.ex:60-95](file://lib/ash_desk/booking_domain/booking.ex#L60-L95)
- [booking.ex:159-175](file://lib/ash_desk/booking_domain/booking.ex#L159-L175)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Dependency Analysis

The validation chain depends on a clear ordering. Because Ash evaluates validations in declaration order, the `greater_than: &TimeWindow.now/0` check runs first, followed by `less_than_or_equal_to: &TimeWindow.latest_start/0`, then the inline end-time check, and finally the database insertion that hits the exclusion constraint.

```mermaid
flowchart LR
    A["Incoming Create Request"] --> B["compare start_time > now()"]
    B -->|Fail| E["422 must be in the future"]
    B -->|Pass| C["compare start_time <= latest_start()"]
    C -->|Fail| F["422 must be within the next 365 days"]
    C -->|Pass| D["Inline: end_time == start_time + hours"]
    D -->|Fail| G["422 must equal start_time plus hours"]
    D -->|Pass| H["INSERT bookings"]
    H --> I["bookings_no_overlap constraint"]
    I -->|Fail| J["422 that time slot is already booked"]
    I -->|Pass| K["Enqueue Oban expire trigger"]
    K --> L["201 Created"]
```

**Diagram sources**
- [booking.ex:100-175](file://lib/ash_desk/booking_domain/booking.ex#L100-L175)

External dependencies include:
- **Ash.StateMachine** — provides `transition_state/1` and transition guards.
- **Ash.Postgres** — provides `postgres.custom_statements` and `exclusion_constraint_names`.
- **Ash.Oban** — provides `oban` block, `build_trigger`, and scheduler integration.
- **AshJsonApi** — provides route generation, serialization, and the 422 mapping for domain/validation errors.
- **PostgreSQL `btree_gist` extension** — required by the exclusion constraint.

**Section sources**
- [booking.ex:1-30](file://lib/ash_desk/booking_domain/booking.ex#L1-L30)
- [20261219081427_add_booking_domain.exs:70-72](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L70-L72)

## Performance Considerations

The design deliberately keeps expensive conflict detection off the critical path until insertion, using a GIST exclusion index for O(log n) overlap checks. The `WHERE` clause further shrinks the index to only active rows, keeping lookups fast even as historical bookings accumulate.

The `TimeWindow` helpers are cheap scalar operations (`DateTime.utc_now/0` and `DateTime.add/4`), and their remote-capture strategy avoids holding stale timestamps in compiled modules. The only asynchronous cost is the Oban expiry job, which is scheduled lazily on insert and runs once per booking.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

When a client receives a 422 for a booking operation, follow this decision tree to identify the originating rule.

```mermaid
flowchart TD
    Rcv([Receive 422]) --> CheckMsg{"Check errors[].detail"}
    CheckMsg -->|"must be in the future"| S1["Rule 1: start_time in the past<br/>Re-check start_time vs server clock"]
    CheckMsg -->|"must be within the next 365 days"| S2["Rule 2: start_time beyond 365-day horizon<br/>Shorten the requested slot"]
    CheckMsg -->|"must equal start_time plus hours"| S3["Rule 3: end_time mismatch<br/>Verify end_time = start_time + hours*3600"]
    CheckMsg -->|"that time slot is already booked"| S4["Rule 4: Overlap with pending/confirmed<br/>Wait or choose a different slot"]
    CheckMsg -->|"booking has expired"| S5["Rule 5: expires_at <= now()<br/>Confirm before expiration or cancel"]
    CheckMsg -->|Transition error| S6["Rule 6: Invalid state machine transition<br/>Check current status"]
    S1 --> Fix["Retry with corrected input"]
    S2 --> Fix
    S3 --> Fix
    S4 --> Fix
    S5 --> Fix
    S6 --> Fix
    Fix --> Done([Request succeeds or re-tried])
```

**Common Pitfalls**
- **Stale client clocks:** Since the `>= now()` and `<= latest_start()` comparisons use server-side UTC, a client with a skewed clock will see spurious failures. Always send server-provided or NTP-synced times.
- **`end_time` drift:** Because the equality check is strict, any fractional-second mismatch between `end_time` and `start_time + hours*3600` will fail. Use integer seconds.
- **Adjacent-slot confusion:** A slot ending at exactly `T` does not conflict with a slot starting at `T`. Do not assume adjacent requests conflict.
- **Confirmed bookings block others:** Once a booking is `:confirmed`, it participates fully in the exclusion constraint. Only `cancelled` and `expired` release the slot.
- **Expired confirmations remain cancellable:** The `"booking has expired"` error blocks `confirm` but not `cancel`. Consumers should present `cancel` as the recovery option.

**Section sources**
- [booking_lifecycle_test.exs:34-90](file://test/ash_desk/booking_lifecycle_test.exs#L34-L90)
- [booking_overlap_test.exs:20-143](file://test/ash_desk/booking_overlap_test.exs#L20-L143)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Conclusion

Every validation and error message on the `booking` resource traces back to a specific, verifiable source. The five domain-layer rules — future start time, 365-day horizon, end-time consistency, Postgres exclusion overlap, and confirm-time expiration — all produce a consistent 422 response carrying an `errors` array with a `detail` string that clients can match exactly. The sixth rule, raised by `AshStateMachine`, enforces the deterministic lifecycle.

Because the resource family shares the same domain and the same AshJsonApi router, consumers can implement uniform error handling: inspect `errors[].detail`, branch on the literal strings documented above, and surface appropriate user feedback or retry guidance. The `errors` payload never leaks internal identifiers such as `caller_fingerprint` or `min_acceptable_rate`, thanks to the field policies declared alongside the resource.