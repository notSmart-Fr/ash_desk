# Slot Overlap & Concurrency Guarantees

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [20261219081428.json](file://priv/resource_snapshots/repo/bookings/20261219081428.json)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [application.ex](file://lib/ash_desk/application.ex)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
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

This document explains how the Ash `Booking` resource protects facility time slots from concurrent overbooking. The primary guarantee lives in Postgres: a `GIST` exclusion constraint named `bookings_no_overlap` rejects any new or existing `(facility_id, tsrange(start_time, end_time))` pair whose ranges overlap while the booking is `pending` or `confirmed`. Elixir-side validation provides earlier defense and clearer user-facing messages before the request reaches the database.

Two complementary mechanisms are documented together because they define a complete slot-protection story:

- Storage-level conflict protection through the Postgres exclusion constraint and the `btree_gist` extension.
- Scheduler-driven expiration through the `oban` block on the resource.

A third layer shows how status changes broadcast `Ash.Notifier.PubSub` events so live dashboards like `ScheduleBoardLive` refresh without polling.

## Project Structure

The relevant code follows a small, purpose-built layout:

| Purpose | Primary File |
|---|---|
| Booking resource, schema, actions, Exclusion constraint, Oban trigger | `lib/ash_desk/booking_domain/booking.ex` |
| Time-window constants used by validations | `lib/ash_desk/booking_domain/time_window.ex` |
| Conflict-detection helper used by negotiation flows | `lib/ash_desk/booking_domain/negotiation_offer.ex` |
| Generated migration for the booking domain tables and constraint | `priv/repo/migrations/20261219081427_add_booking_domain.exs` |
| Declarative snapshot describing the bookings table state | `priv/resource_snapshots/repo/bookings/20261219081428.json` |
| Live dashboard subscribed to PubSub broadcasts | `lib/ash_desk_web/live/schedule_board_live.ex` |
| Phoenix PubSub process definition | `lib/ash_desk/application.ex` |
| Concurrency tests | `test/ash_desk/booking_overlap_test.exs` |
| Expiration scheduler tests | `test/ash_desk/booking_expiration_test.exs` |

```mermaid
graph TB
    Client["External client"]
    BookingResource["AshDesk.BookingDomain.Booking<br/>resource"]
    TimeWindow["TimeWindow<br/>now / latest_start"]
    PostgreSQL["PostgreSQL<br/>bookings table<br/>bookings_no_overlap"]
    ObanWorker["ExpireWorker"]
    ExpireScheduler["ExpireScheduler"]
    PubSub["Phoenix.PubSub<br/>AshDesk.PubSub"]
    ScheduleBoardLive["ScheduleBoardLive"]

    Client --> BookingResource
    BookingResource --> TimeWindow
    BookingResource --> PostgreSQL
    BookingResource --> PubSub
    BookingResource --> ObanWorker
    ObanWorker --> ExpireScheduler
    ObanWorker --> PostgreSQL
    ScheduleBoardLive --> PubSub
    ScheduleBoardLive --> PostgreSQL
```

**Diagram sources**
- [booking.ex:1-30](file://lib/ash_desk/booking_domain/booking.ex#L1-L30)
- [booking.ex:51-86](file://lib/ash_desk/booking_domain/booking.ex#L51-L86)
- [booking.ex:88-146](file://lib/ash_desk/booking_domain/booking.ex#L88-L146)
- [booking.ex:206-240](file://lib/ash_desk/booking_domain/booking.ex#L206-L240)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)

**Section sources**
- [booking.ex:1-30](file://lib/ash_desk/booking_domain/booking.ex#L1-L30)
- [20261219081427_add_booking_domain.exs:1-40](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L40)
- [20261219081428.json:1-60](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L60)

## Core Components

The concurrency guarantees come from four collaborating parts:

1. **Bookings table** declares `start_time`, `end_time`, `hours`, `status`, `expires_at`, and `facility_id`.
2. **`tsrange(start_time, end_time, '[)')`** models each booking as a half-open range excluding the exact upper bound.
3. **Exclusion constraint `bookings_no_overlap`** prevents overlapping half-open ranges when `status` is `pending` or `confirmed`.
4. **Elixir validation layer** rejects invalid windows early and formats friendly errors.

The generated schema snapshot confirms that:

- `status` defaults to `"pending"`.
- `facility_id` has a foreign key reference to `facilities.id` with name `bookings_facility_id_fkey`.
- Two custom statements exist: `btree_gist_extension` and `bookings_no_overlap`.

```mermaid
classDiagram
    class Booking {
        +uuid id
        +utc_datetime_usec start_time
        +utc_datetime_usec end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +text cancellation_policy
        +string caller_fingerprint
        +utc_datetime_usec expires_at
        +text status
        +uuid facility_id
        +create(params)
        +confirm()
        +cancel()
        +expire()
    }

    class Facility {
        +uuid id
    }

    class TimeWindow {
        +DateTime now()
        +DateTime latest_start()
    }

    class CustomStatements {
        +statement btree_gist_extension
        +statement bookings_no_overlap
    }

    class ObanTrigger {
        +action expire
        +scheduler_cron "* * * * *"
        +queue :default
        +where pending and expires_at <= now
        +worker_module_name ExpireWorker
        +scheduler_module_name ExpireScheduler
    }

    Booking --* "belongs_to 1" Facility : facility_id
    Booking --> TimeWindow : uses now and latest_start
    Booking --> CustomStatements : generates GIST constraint
    Booking --> ObanTrigger : schedules expire job
```

**Diagram sources**
- [booking.ex:1-30](file://lib/ash_desk/booking_domain/booking.ex#L1-L30)
- [booking.ex:40-146](file://lib/ash_desk/booking_domain/booking.ex#L40-L146)
- [booking.ex:206-240](file://lib/ash_desk/booking_domain/booking.ex#L206-L240)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081428.json:1-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L217)

**Section sources**
- [booking.ex:32-86](file://lib/ash_desk/booking_domain/booking.ex#L32-L86)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:13-45](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L13-L45)
- [20261219081428.json:180-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L180-L217)

## Architecture Overview

The protection stack works bottom-up:

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Ash as "Ash create action"
    participant Validator as "start_time / end_time / hours validators"
    participant Repo as "AshPostgres.DataLayer"
    participant Database as "PostgreSQL bookings_no_overlap"
    participant Namer as "exclusion_constraint_names mapping"
    participant Observer as "PubSub broadcaster"

    Client->>Ash: Create booking
    Ash->>Validator: Validate start_time > now
    Validator-->>Ash: Either accept or reject
    Ash->>Validator: Validate start_time <= latest_start
    Validator-->>Ash: Either accept or reject
    Ash->>Validator: Validate end_time equals start_time plus hours
    Validator-->>Ash: Either accept or reject
    Ash->>Repo: Persist booking
    Repo->>Database: Insert row with status pending
    Database-->>Repo: Success or Postgrex exclusion_violation
    Repo-->>Namer: Map constraint violation to friendly message
    Namer-->>Ash: Return booking_conflict error
    Ash-->>Observer: Broadcast booking_changed
    Observer-->>Client: Live board re-fetches schedule
```

The most important property is that the Postgres constraint is authoritative. If any process bypasses Elixir validation, the database still rejects an illegal overlap among active bookings. The Elixir side improves responsiveness, diagnostics, and scheduling setup, but cannot replace the storage constraint.

**Diagram sources**
- [booking.ex:90-146](file://lib/ash_desk/booking_domain/booking.ex#L90-L146)
- [booking.ex:51-86](file://lib/ash_desk/booking_domain/booking.ex#L51-L86)
- [booking.ex:148-199](file://lib/ash_desk/booking_domain/booking.ex#L148-L199)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [schedule_board_live.ex:15-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L15-L40)

## Detailed Component Analysis

### Postgres Range Semantics and `bookings_no_overlap`

The exclusion constraint compares two expressions:

| Column or expression | Role |
|---|---|
| `facility_id WITH =` | Only rows sharing the same facility participate in the overlap check. |
| `tsrange(start_time, end_time, '[)') WITH &&` | Compare the half-open timestamp range with the range overlap operator. |
| `WHERE (status IN ('pending', 'confirmed'))` | Exclude already finalized or expired rows from overlap checks. |

#### Half-Open semantics

`'[)'` means the lower bound is inclusive and the upper bound is exclusive. A booking occupying `10:00–11:00` therefore owns every instant at or after `10:00` up to, but not including, exactly `11:00`. An adjacent booking beginning at `11:00` does not intersect the first range, so the overlap test succeeds and the second booking is allowed.

This is significant because real-world scheduling normally permits back-to-back sessions. Without an exclusive upper bound, the later booking would be rejected even though no instant is double-booked.

The behavior is exercised directly by test assertions:

- An overlapping booking for the same facility fails with the friendly booking-conflict message.
- A booking whose `start_time` exactly equals another booking’s `end_time` succeeds.
- A `confirmed` booking participates in the constraint just like a `pending` booking.
- A `cancelled` booking no longer participates, freeing the slot.
- A different facility’s same window is unaffected.

#### Why only `pending` and `confirmed` participate

Only active bookings can cause overbooking. Once a booking becomes `cancelled`, it should no longer reserve capacity. Once it becomes `expired`, it is also non-reserving. Adding a finalization transition such as `confirmed → cancelled` removes the row from the exclusion index, which avoids expensive index-wide scans during normal reads and keeps the index focused on rows that actually block other clients.

#### Equivalent where clause and batch behavior

The `oban` trigger defines a `where` condition matching pending bookings whose `expires_at` is not greater than the current server time. Conceptually, that becomes a filtered selection of rows satisfying both conditions. When many such rows exist at once, the trigger evaluates the predicate, schedules one job per eligible booking using its primary key, and runs those jobs under the worker defined by `worker_module_name`. Because the trigger uses the read action and passes each booking’s primary key, the worker performs targeted lookups rather than scanning the entire table for every cron tick.

```mermaid
flowchart TD
    Start(["Oban scheduler tick"]) --> Select["Select pending bookings<br/>whose expires_at <= now"]
    Select --> HasRows{"Any eligible rows?"}
    HasRows -->|"No"| End(["Exit without work"])
    HasRows -->|"Yes"| Batch["Build one expire job per booking<br/>using primary key"]
    Batch --> Queue["Insert into default queue"]
    Queue --> Worker["ExpireWorker performs booking_expire"]
    Worker --> Transition["Transition pending to expired"]
    Transition --> Broadcast["Broadcast booking_changed"]
    Broadcast --> End
```

**Diagram sources**
- [booking.ex:88-146](file://lib/ash_desk/booking_domain/booking.ex#L88-L146)

**Section sources**
- [booking.ex:40-86](file://lib/ash_desk/booking_domain/booking.ex#L40-L86)
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)

### Custom Statements and Generated Worker Names

The `postgres.custom_statements` block creates two deployable units:

| Name | Execution order | Up statement | Down statement | Generated worker role |
|---|---|---|---|---|
| `btree_gist_extension` | Before resources needing the extension | `CREATE EXTENSION IF NOT EXISTS btree_gist` | `DROP EXTENSION IF EXISTS btree_gist CASCADE` | Provides GiST operators such as `&&` and the `btree_gist` range support |
| `bookings_no_overlap` | After the `bookings` table exists | Adds `EXCLUDE USING gist` constraint | Drops the constraint if it exists | Owns lifecycle of the `bookings_no_overlap` constraint |

The `after_tables ["bookings"]` declaration matters because the constraint references columns on `bookings`. Running the statement afterward guarantees the table exists. The generated migration includes the same statements inline: the extension is created explicitly, and the constraint is added immediately after the `bookings` table. Its rollback removes the constraint before removing dependencies and finally dropping the table.

Because the extension drop uses `CASCADE`, dropping it also removes objects depending on it. This makes rollbacks simpler but means applications must never create extensions beyond what migrations explicitly declare.

The snapshot confirms these names and directions. It lists `btree_gist_extension` with no `after_tables` dependency and `bookings_no_overlap` with `after_tables` set to `bookings`.

**Section sources**
- [booking.ex:40-86](file://lib/ash_desk/booking_domain/booking.ex#L40-L86)
- [20261219081427_add_booking_domain.exs:38-52](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L38-L52)
- [20261219081427_add_booking_domain.exs:126-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L126-L159)
- [20261219081428.json:184-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L184-L217)

### Friendly Error Mapping via `exclusion_constraint_names`

When Postgres detects an overlap, it raises an exclusion violation carrying the constraint name. The `exclusion_constraint_names` mapping connects this database fact to a localized human-readable message.

| Key element | Meaning |
|---|---|
| `{:facility_id, "bookings_no_overlap", ...}` | Identifies the failing dimension and the exact constraint involved. |
| Message value | `"that time slot is already booked for this facility"` |

This mapping is consumed by Ash so callers receive clear business language instead of a raw database exception. The negotiation offer helper reinforces the same idea by treating a `Postgrex.Error` with code `exclusion_violation` as a booking conflict and checking for `constraint_type == :exclusion` or a constraint string containing `bookings_no_overlap`.

```mermaid
flowchart TD
    Insert["Attempt insert or update"] --> DBCheck["Postgres evaluates exclusion index"]
    DBCheck --> Conflicts{"Range overlaps<br/>another pending or confirmed booking?"}
    Conflicts -->|"No"| Success["Row inserted"]
    Conflicts -->|"Yes"| Violation["Raise exclusion_violation<br/>with constraint name bookings_no_overlap"]
    Violation --> Mapper["Match exclusion_constraint_names entry"]
    Mapper --> Message["Return friendly booking conflict message"]
```

**Diagram sources**
- [booking.ex:68-86](file://lib/ash_desk/booking_domain/booking.ex#L68-L86)
- [negotiation_offer.ex:490-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L490-L505)

**Section sources**
- [booking.ex:68-86](file://lib/ash_desk/booking_domain/booking.ex#L68-L86)
- [negotiation_offer.ex:490-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L490-L505)

### Defense-in-Depth Between Elixir Validation and the Constraint

Elixir validation and the Postgres constraint do not duplicate each other mechanically; they protect different failure surfaces.

| Layer | Responsibility | Failure example |
|---|---|---|
| Elixir validation | Enforce future bounds, horizon size, numeric domain rules, and arithmetic between `start_time`, `end_time`, and `hours` | `start_time` is in the past, exceeds 365 days, or `end_time ≠ start_time + hours` |
| Postgres exclusion constraint | Prevent physically impossible simultaneous reservations | Two processes concurrently claim the same facility interval |
| State machine transitions | Restrict legal status flows | Attempting invalid transitions like `confirmed → pending` |
| Policies | Restrict who can call specific actions | Non-admin users creating or expiring bookings |

The `start_time` validator requires the time to be strictly greater than the current UTC time. Another validator requires it to be at or before `latest_start`, computed from `now()` plus 365 days. A custom changeset then verifies that `end_time` equals `start_time` plus `hours` expressed in seconds. Finally, the global attribute-level validator enforces `end_time > start_time`.

These checks run before persistence whenever requests enter through standard Ash change paths. However, external integrations, direct SQL, or data repairs can bypass them. The exclusion constraint ensures such rows never form legal overlapping windows for active statuses.

#### Scenario: `end_time` does not match `start_time + hours`

A request specifying `start_time` of `10:00` and `hours` of `2` must provide `end_time` of `12:00`. Any other value causes Elixir to return an `end_time` error stating that the field must equal `start_time` plus `hours`. The request never reaches the database, so the exclusion index is untouched and no stale index entry forms.

**Section sources**
- [booking.ex:90-146](file://lib/ash_desk/booking_domain/booking.ex#L90-L146)
- [booking.ex:206-240](file://lib/ash_desk/booking_domain/booking.ex#L206-L240)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Expiration Oban Block

The `oban` configuration defines how pending bookings self-expire after `expires_at`.

| Setting | Value or purpose |
|---|---|
| Trigger name | `expire` |
| Bound action | `action :expire` |
| Scheduler frequency | `scheduler_cron "* * * * *"` — every minute |
| Queue | `:default` |
| Read strategy | `read_action :read` supplies the select |
| Worker read strategy | `worker_read_action :read` supplies the worker’s fetch |
| Reliability | `max_attempts 1`, so an expired booking is not retried indefinitely |
| Actor context | `default_actor %{admin: true}` |
| Worker module | `worker_module_name AshDesk.BookingDomain.Booking.ExpireWorker` |
| Scheduler module | `scheduler_module_name AshDesk.BookingDomain.Booking.ExpireScheduler` |
| Eligibility predicate | `where expr(status == :pending and expires_at <= now())` |

On creation, an `after_action` builds a trigger for `:expire` scheduled at `booking.expires_at` and inserts it. The expiration action itself simply transitions the booking to `expired`. Because that transition removes the row from the exclusion index, expiration also frees the slot indirectly through the status filter rather than deleting the row.

The expiration tests verify three important behaviors:

- Creation enqueues the `ExpireWorker` job at `expires_at`.
- Performing the job transitions a past-due `pending` booking to `expired`.
- Multiple bookings are handled selectively: only the past-due pending row is selected, while future pending, confirmed, and cancelled bookings remain unchanged.

```mermaid
stateDiagram-v2
    [*] --> Pending : "Create sets expires_at and enqueue expire trigger"
    Pending --> Confirmed : "Confirm before expires_at"
    Pending --> Cancelled : "Cancel releases slot from exclusion index"
    Pending --> Expired : "ExpiresAt passes and ExpireWorker runs"
    Confirmed --> Cancelled : "Cancel releases slot from exclusion index"
    Cancelled --> [*]
    Expired --> [*]
```

**Diagram sources**
- [booking.ex:32-40](file://lib/ash_desk/booking_domain/booking.ex#L32-L40)
- [booking.ex:88-146](file://lib/ash_desk/booking_domain/booking.ex#L88-L146)

**Section sources**
- [booking.ex:88-146](file://lib/ash_desk/booking_domain/booking.ex#L88-L146)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

### Foreign Key and Status Default

The migration creates the `bookings` table without defining `facility_id` as a foreign key initially. A subsequent `alter` adds `facility_id` as a UUID referencing `facilities.id` with the constraint name `bookings_facility_id_fkey`. The snapshot records the same relationship metadata, including destination schema `public` and destination attribute `id`.

The `status` column is declared `null: false` with default `"pending"`. This matters because the exclusion constraint's visibility filter includes `pending`. Every newly created booking therefore begins participating as a protective reservation immediately, unless it is converted to `confirmed` or `cancelled`.

```mermaid
erDiagram
  BOOKINGS {
    uuid id PK
    datetime_utc_usec start_time
    datetime_utc_usec end_time
    bigint hours
    decimal agreed_hourly_rate
    decimal total_price
    text cancellation_policy
    string caller_fingerprint
    datetime_utc_usec expires_at
    text status
    datetime_utc_usec inserted_at
    datetime_utc_usec updated_at
  }

  FACILITIES {
    uuid id PK
  }

  BOOKINGS ||--|| FACILITIES : "facility_id references id"
```

**Diagram sources**
- [20261219081427_add_booking_domain.exs:13-45](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L13-L45)
- [20261219081427_add_booking_domain.exs:46-52](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L46-L52)
- [20261219081428.json:1-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L217)

**Section sources**
- [20261219081427_add_booking_domain.exs:13-52](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L13-L52)
- [20261219081428.json:1-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L217)

### Scenario: Two Concurrent Clients Request the Same Window

When two clients simultaneously request the same facility and overlapping window, both arrive before either transaction commits:

1. Both clients pass Elixir validation.
2. The first client acquires the underlying table lock needed to evaluate the exclusion index.
3. Postgres finds no conflicting row and inserts the first booking successfully.
4. The second client evaluates the same exclusion index and finds the first row in the `pending` or `confirmed` state.
5. Postgres raises `exclusion_violation`.
6. Ash maps it to `"that time slot is already booked for this facility"`.
7. Only one booking remains for the facility within the window.

The overlap test asserts exactly this single-winner outcome and confirms that the database contains one booking after the failed attempt.

**Section sources**
- [booking_overlap_test.exs:20-47](file://test/ash_desk/booking_overlap_test.exs#L20-L47)
- [booking.ex:68-86](file://lib/ash_desk/booking_domain/booking.ex#L68-L86)

### Scenario: Booking Outside the 365-Day Horizon

A request whose `start_time` is more than 365 days ahead fails in Elixir before reaching Postgres. The `latest_start` constant is `365 × 86_400` seconds, and the validate block rejects anything exceeding it with a message indicating the request must be within the next 365 days. No Postgres index or row is affected.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:90-105](file://lib/ash_desk/booking_domain/booking.ex#L90-L105)

### Scenario: Newly Dropped Database Missing `btree_gist`

If the application starts against a fresh database where the extension is absent, the following occurs:

1. The migration attempts to create the extension.
2. It then creates the `bookings` table.
3. It adds the `bookings_no_overlap` constraint.
4. A successful deployment leaves the extension present.
5. On rollback, `bookings_no_overlap` is dropped first, then the extension is dropped with `CASCADE`.

If code executes outside the normal migration flow, Postgres returns an error mentioning the missing GiST range operator. Correct deployment restores the extension automatically because the explicit `CREATE EXTENSION IF NOT EXISTS btree_gist` runs before the constraint.

**Section sources**
- [20261219081427_add_booking_domain.exs:38-52](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L38-L52)
- [20261219081427_add_booking_domain.exs:126-147](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L126-L147)
- [booking.ex:51-56](file://lib/ash_desk/booking_domain/booking.ex#L51-L56)

### Monitoring Through `Ash.Notifier.PubSub`

The resource opts into `Ash.Notifier.PubSub` and publishes events for create, update, and destroy actions on topic prefix `bookings` with event name `booking_changed`. The Phoenix endpoint registers `AshDesk.PubSub`, and `ScheduleBoardLive` subscribes to that PubSub instance.

When any mutation affects a booking, the broadcaster emits `booking_changed`. The LiveView receives the broadcast, discards unrelated messages, and reloads today’s facilities and their bookings. The template then renders current counts for facilities, active bookings, pending bookings, and confirmed bookings.

This design makes concurrency results visible without polling. Even if a client misses the immediate HTTP response, reconnecting or refreshing subscribes again and displays accurate data.

```mermaid
sequenceDiagram
    participant Resource as "Booking resource"
    participant Notifier as "Ash.Notifier.PubSub"
    participant Endpoint as "AshDeskWeb.Endpoint"
    participant LiveView as "ScheduleBoardLive"

    Resource->>Notifier: Emit booking_changed
    Notifier->>Endpoint: Route broadcast message
    Endpoint-->>LiveView: Deliver socket broadcast
    LiveView->>LiveView: Reload facilities and bookings
    LiveView-->>LiveView: Re-render board statistics
```

**Diagram sources**
- [booking.ex:206-240](file://lib/ash_desk/booking_domain/booking.ex#L206-L240)
- [schedule_board_live.ex:15-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L15-L40)
- [application.ex:20-25](file://lib/ash_desk/application.ex#L20-L25)

**Section sources**
- [booking.ex:206-240](file://lib/ash_desk/booking_domain/booking.ex#L206-L240)
- [schedule_board_live.ex:15-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L15-L40)
- [application.ex:20-25](file://lib/ash_desk/application.ex#L20-L25)

## Dependency Analysis

The following diagram highlights how the protection stack depends on shared primitives.

```mermuroid
graph LR
    TimeWindow["TimeWindow"]
    BookingResource["Booking Resource"]
    PolicyAuthorizer["Policy Authorizer"]
    StateMachine["AshStateMachine"]
    JsonApi["AshJsonApi.Resource"]
    ObanExtension["AshOban"]
    PubSubNotifier["Ash.Notifier.PubSub"]
    PostgresDataLayer["AshPostgres.DataLayer"]
    PostgresDB["PostgreSQL"]
    LiveBoard["ScheduleBoardLive"]

    BookingResource --> TimeWindow
    BookingResource --> PolicyAuthorizer
    BookingResource --> StateMachine
    BookingResource --> JsonApi
    BookingResource --> ObanExtension
    BookingResource --> PubSubNotifier
    BookingResource --> PostgresDataLayer
    PostgresDataLayer --> PostgresDB
    LiveBoard --> PubSubNotifier
    LiveBoard --> PostgresDB
```

**Diagram sources**
- [booking.ex:1-30](file://lib/ash_desk/booking_domain/booking.ex#L1-L30)
- [booking.ex:206-240](file://lib/ash_desk/booking_domain/booking.ex#L206-L240)
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)

Key coupling observations:

- The exclusion constraint has no Elixir dependency, making it robust against process crashes, restarts, or application logic errors.
- The Elixir validation depends only on `TimeWindow.now` and `TimeWindow.latest_start`, which keeps validation pure and fast.
- The Oban block depends on `read_action :read` twice: once for scheduling reads and once for worker reads. This reduces ambiguity about which query selects eligible bookings.
- `ScheduleBoardLive` depends only on the PubSub event name and the booking attributes it consumes.

## Performance Considerations

- **Index cardinality**: Because the constraint filters on `status IN ('pending', 'confirmed')`, only currently reserving rows appear in the exclusion index. Finalized or expired bookings do not consume index space or block new inserts.
- **Adjacent efficiency**: The half-open `[)` range allows dense back-to-back scheduling without creating artificial intersection.
- **Cron granularity**: `"* * * * *"` triggers once per minute. Each run evaluates only rows meeting the eligibility predicate.
- **Single attempt**: `max_attempts 1` prevents retry storms on malformed or already-deadlined bookings.
- **Primary-key routing**: The trigger builds per-row jobs, keeping worker reads targeted rather than full-table scans.
- **Live refresh cost**: `ScheduleBoardLive` re-reads today’s bookings on every broadcast. High-frequency mutations may increase reads, but the board intentionally serves a bounded daily window rather than the whole table.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

| Symptom | Likely cause | Resolution approach |
|---|---|---|
| `"that time slot is already booked for this facility"` | Postgres `exclusion_violation` detected overlap among active bookings | Inspect `facility_id`, `start_time`, `end_time`, and `status`; adjust timing or confirm the previous reservation was released |
| `"must be in the future"` | `start_time` is less than or equal to the current UTC time | Adjust the requested time forward |
| `"must be within the next 365 days"` | `start_time` exceeds `now() + 365 days` | Move the booking closer to the deployment horizon |
| `"end_time must equal start_time plus hours"` | Numeric mismatch between `start_time`, `hours`, and `end_time` | Recalculate `end_time` as `start_time + hours` |
| GiST range operator error | Migration did not install `btree_gist` | Run the migration sequence so the extension is created before the constraint |
| Live board never updates | Subscriber did not connect or event name changed | Confirm `connected?` wiring, `AshDeskWeb.Endpoint.subscribe`, and the `booking_changed` event name |
| Expired bookkeeping appears stuck | Scheduler did not run or `expires_at` was mis-set | Verify cron scheduling, the `pending` filter, and `expires_at` values in the database |
| Duplicate constraints during rollback | Constraint name mismatch or unclean state | Drop only `bookings_no_overlap` before rolling back dependent operations |

For conflicts specifically raised by `NegotiationOffer`, use the `booking_conflict_error?` helper. It recognizes a `Postgrex.Error` with code `:exclusion_violation`, a `:unique` or `:exclusion` constraint type, or a constraint string containing `bookings_no_overlap`. That keeps higher-level negotiation logic consistent with the low-level Postgres behavior.

**Section sources**
- [booking_overlap_test.exs:20-47](file://test/ash_desk/booking_overlap_test.exs#L20-L47)
- [booking.ex:90-146](file://lib/ash_desk/booking_domain/booking.ex#L90-L146)
- [negotiation_offer.ex:490-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L490-L505)
- [schedule_board_live.ex:15-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L15-L40)

## Conclusion

Slot protection in this system is layered deliberately:

1. Elixir validation catches invalid requests quickly and returns actionable messages.
2. The Postgres `bookings_no_overlap` exclusion constraint authoritatively prevents overlapping reservations for `pending` and `confirmed` bookings.
3. Half-open range semantics allow seamless back-to-back sessions without spurious overlap failures.
4. The `bookings_no_overlap` filter excludes canceled and expired rows, keeping indexes small and meaningful.
5. Custom statements ensure the required GiST extension exists before the constraint is created and removed cleanly on rollback.
6. The `exclusion_constraint_names` mapping turns database exceptions into readable booking-conflict messages.
7. The Oban expiry trigger converts overdue pending reservations into `expired`, preserving data while releasing index pressure.
8. PubSub broadcasts make concurrency outcomes observable in real time without polling.

Together, these pieces make a booking safe even when clients disagree about availability, while keeping user experience and observability intact.

[No sources needed since this section summarizes without analyzing specific files]