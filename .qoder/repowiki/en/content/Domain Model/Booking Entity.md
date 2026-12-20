# Booking Entity

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [config.exs](file://config/config.exs)
- [runtime.exs](file://config/runtime.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
</cite>

## Table of Contents

1. [Introduction](#introduction)
2. [Project Structure](#project-structure)
3. [Core Data Model](#core-data-model)
4. [State Machine and Lifecycle](#state-machine-and-lifecycle)
5. [Create-Time Validations and Consistency Rules](#create-time-validations-and-consistency-rules)
6. [Storage, Overlap Protection, and Oban Integration](#storage-overlap-protection-and-oban-integration)
7. [Public API Surface](#public-api-surface)
8. [Lifecycle Events and Live Board Updates](#lifecycle-events-and-live-board-updates)
9. [Sample Records](#sample-records)
10. [Data-Lifecycle Narrative](#data-lifecycle-narrative)
11. [Troubleshooting Guide](#troubleshooting-guide)
12. [Conclusion](#conclusion)

## Introduction

The `Booking` entity models a future booking of a single facility time slot. It is an Ash resource backed by a PostgreSQL table with three cooperating protections:

- Attribute-level validations enforced by the data layer during create operations.
- A composite equality range exclusion constraint that prevents two overlapping active bookings for the same facility.
- An automatic expiration path that converts still-pending bookings into expired bookings after their `expires_at` deadline passes.

The domain is registered under `AshDesk.BookingDomain`, together with facilities and negotiation offers. The booking state machine provides four terminal values: pending, confirmed, cancelled, and expired. Time-sensitive guards use runtime clock helpers rather than compile-time constants, so validation stays consistent even when server time or test time changes.

This document focuses on the data model, constraints, default values, business meaning of attributes, allowed transitions, consistency rules, time-window dependencies, and operational troubleshooting sources.

## Project Structure

The booking domain lives in `lib/ash_desk/booking_domain`. The core definition is in `booking.ex`, its clock helper is in `time_window.ex`, and its parent `Facility` reference is modeled separately but enforced at the database level through a foreign key.

```mermaid
graph TB
    Domain["AshDesk.BookingDomain"]
    Facility["BookingDomain.Facility"]
    Booking["BookingDomain.Booking"]
    TimeWindow["BookingDomain.TimeWindow"]
    Repo["AshDesk.Repo"]
    Migration["AddBookingDomain migration"]
    ScheduleBoard["ScheduleBoardLive"]
    ObanConfig["Oban configuration"]

    Domain --> Facility
    Domain --> Booking
    Booking --> TimeWindow
    Booking --> Repo
    Migration --> Booking
    Migration --> Facility
    Repo --> ObanConfig
    ScheduleBoard --> Booking
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-60](file://lib/ash_desk/booking_domain/booking.ex#L1-L60)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [schedule_board_live.ex:1-60](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L60)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-60](file://lib/ash_desk/booking_domain/booking.ex#L1-L60)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Core Data Model

### Logical Model

| Attribute | Type | Nullable | Default | Business Meaning |
|---|---|---|---|---|
| `id` | UUID primary key | Not null | Generated through `gen_random_uuid()` | Stable unique identifier for the booking row. |
| `facility_id` | UUID foreign key to `facilities.id` | Not null | None | Identifies the bookable space; shared with facilities in the same domain. |
| `start_time` | UTC datetime microsecond | Not null | None | Start of the booked half-open interval. Must be strictly later than current server time at creation. |
| `end_time` | UTC datetime microsecond | Not null | None | Exclusive end of the booked interval; must equal `start_time` plus `hours` seconds. |
| `hours` | BigInt | Not null | None | Duration used to compute `end_time`; used by overlap checks and display formatting. |
| `agreed_hourly_rate` | Decimal | Not null | None | Hourly rate agreed between caller and seller. |
| `total_price` | Decimal | Not null | None | Aggregated price for the full duration. |
| `cancellation_policy` | Text | Not null | `"non_refundable"` | Cancellation terms for this booking. |
| `caller_fingerprint` | Text | Nullable | None | Non-private identifier associated with the requester. |
| `expires_at` | UTC datetime microsecond | Not null | None | Deadline after which a pending booking may be expired. |
| `status` | Text | Not null | `"pending"` | State machine value controlling transitions and overlap eligibility. |
| `inserted_at` | UTC datetime microsecond | Not null | Current UTC time at insert | Row creation timestamp. |
| `updated_at` | UTC datetime microsecond | Not null | Current UTC time at update | Last mutation timestamp. |

The migration enforces all non-null columns directly at the database boundary. `bookings_no_overlap` only constrains rows whose `status` is `pending` or `confirmed`, so `cancelled` and `expired` rows do not block new reservations.

### Key Relationships

| Relationship | Target | Cardinality | Enforced By |
|---|---|---|---|
| `facility_id` → `facilities.id` | Bookable facility | Many-to-one | Foreign key constraint defined in the booking domain migration. |
| `status` | Pending, confirmed, cancelled, expired | One attribute controlled by the state machine | Ash state machine plus explicit guard validations. |

**Section sources**
- [add_booking_domain.exs:14-54](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L14-L54)
- [booking.ex:120-165](file://lib/ash_desk/booking_domain/booking.ex#L120-L165)

## State Machine and Lifecycle

### States and Transitions

The booking starts in `pending`. Only one booking can own an active half-open interval per facility because that interval is excluded from other active intervals at the database layer.

```mermaid
stateDiagram-v2
    [*] --> Pending
    Pending --> Confirmed : confirm<br/>must not be past expires_at
    Pending --> Cancelled : cancel
    Pending --> Expired : expire<br/>expires_at has passed
    Confirmed --> Cancelled : cancel
    Cancelled : final
    Expired : final
```

**Diagram sources**
- [booking.ex:40-50](file://lib/ash_desk/booking_domain/booking.ex#L40-L50)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

### Transition Guards and Semantics

| Action | From States | To State | Guard Condition | Failure Behavior |
|---|---:|---:|---|---|
| `confirm` | `:pending` | `:confirmed` | `expires_at` must be strictly greater than current time | Rejects with a “booking has expired” error and leaves status unchanged. |
| `cancel` | `:pending`, `:confirmed` | `:cancelled` | No additional server-side check beyond transition authorization | Immediately marks the booking cancelled; frees the slot for overlap detection. |
| `expire` | `:pending` | `:expired` | No explicit guard inside the action; selection is restricted to past-due pending rows by the Oban trigger expression | Converts stale pending offers into expired records without allowing further confirmation. |

Tests verify that confirming an already-expired pending booking fails while cancellation remains available afterward. The system does not allow returning from `cancelled` or `expired` to any earlier state.

**Section sources**
- [booking.ex:40-50](file://lib/ash_desk/booking_domain/booking.ex#L40-L50)
- [booking.ex:168-189](file://lib/ash_desk/booking_domain/booking.ex#L168-L189)
- [booking_lifecycle_test.exs:110-165](file://test/ash_desk/booking_lifecycle_test.exs#L110-L165)
- [booking_expiration_test.exs:90-120](file://test/ash_desk/booking_expiration_test.exs#L90-L120)

## Create-Time Validations and Consistency Rules

### Future Window Bounds

At create time, `start_time` must satisfy two bounds evaluated against the live server clock:

1. It must be strictly greater than `TimeWindow.now()`.
2. It must be less than or equal to `TimeWindow.latest_start()`.

`latest_start()` returns the current UTC time plus 365 days. Tests reject a start time one day past 365 days and accept valid near-future slots. Because these functions return `DateTime.utc_now()`, the bounds reflect actual execution time instead of a captured compile-time value.

### Hours and End-Time Consistency

A custom validator requires that `end_time` equal `start_time` plus `hours` seconds. If any of `start_time`, `hours`, or `end_time` is missing, or if `DateTime.compare(end_time, ...)` is not equal, validation fails with a field-scoped error for `end_time`.

This invariant exists because the exclusion constraint uses `tsrange(start_time, end_time, '[)')`. Keeping `end_time` derived from `start_time` and `hours` prevents inconsistent range endpoints from escaping into storage.

### Overlap Detection

The constraint compares `facility_id` for equality and intersects ranges using a half-open interval notation. Its `WHERE` clause limits coverage to `pending` and `confirmed` rows. As a result:

- Two overlapping active bookings for the same facility are rejected by the database.
- Adjacent bookings sharing the same exact boundary are allowed because the range is half-open.
- Different facilities may hold overlapping intervals independently.
- Cancelled and expired bookings no longer participate in overlap checking.

**Section sources**
- [booking.ex:120-165](file://lib/ash_desk/booking_domain/booking.ex#L120-L165)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking_lifecycle_test.exs:40-95](file://test/ash_desk/booking_lifecycle_test.exs#L40-L95)
- [booking_overlap_test.exs:20-95](file://test/ash_desk/booking_overlap_test.exs#L20-L95)

## Storage, Overlap Protection, and Oban Integration

### Database Schema Overview

| Layer | Responsibility |
|---|---|
| Ecto migration | Creates `bookings`, adds the facility foreign key, enables `btree_gist`, and defines `bookings_no_overlap`. |
| AshPostgres resource | Declares repo, type mapping, exclusion constraint name, and human-readable overlap error text. |
| Ash state machine | Declares the `status` attribute as the stateful column and the three transitions. |
| AshOban trigger | Schedules expiry work for pending rows whose `expires_at` has passed. |
| Phoenix PubSub | Enables LiveView subscription and board re-renders. |

```mermaid
flowchart TD
    Request["Create booking request"] --> Validate["Validate start_time against now()<br/>and latest_start()"]
    Validate --> Bounds{"Within permitted window?"}
    Bounds -->|No| Reject["Reject creation"]
    Bounds -->|Yes| Consistent{"end_time equals<br/>start_time plus hours?"}
    Consistent -->|No| Reject
    Consistent -->|Yes| Constraint["Apply PostgreSQL exclusion constraint"]
    Constraint --> Active{"Status is pending or confirmed<br/>and same facility slot overlaps?"}
    Active -->|Yes| Reject
    Active -->|No| Persist["Insert booking as pending"]
    Persist --> Trigger["Insert expire job scheduled at expires_at"]
    Trigger --> Complete(["Return persisted booking"])
```

**Diagram sources**
- [booking.ex:120-165](file://lib/ash_desk/booking_domain/booking.ex#L120-L165)
- [add_booking_domain.exs:45-54](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L45-L54)

### Exclusion Constraint Details

The PostgreSQL `EXCLUDE USING gist` constraint combines:

- Equality on `facility_id`.
- Range intersection on `tsrange(start_time, end_time, '[)')`.
- Coverage limited to active statuses.

The corresponding exclusion constraint metadata maps violation reporting back to the caller-facing message: the existing slot cannot be rebooked for the same facility. Test coverage demonstrates rejection, adjacent acceptance, confirmed-row blocking, post-cancel availability, and cross-facility allowance.

### Oban Expiry Trigger

The resource declares an Oban trigger named `expire`:

- Scheduled every minute.
- Executed on the default queue.
- Limited to one attempt.
- Restricted to pending rows where `status == :pending` and `expires_at <= now()`.
- Executes the `Booking.expire` action through a worker module configured by the trigger.

Test coverage confirms that creating a pending booking inserts one expiry job, that performing the job moves the past-due record to `expired`, and that a scheduler run affects only eligible records.

### Configuration Dependencies

Oban is configured through `config :ash_desk, Oban`. Important settings include the engine, notifier, queues, poll interval, lifeline timeout, pruner maximum age, repository association, and cron tab source. The application configures `ash_oban pro?` explicitly, routes repositories through `ash_desk.ecto_repos`, and includes `AshDesk.BookingDomain` in `ash_domains`.

`AddOban` migration invokes standard Oban schema setup, while `AddBookingDomain` installs `btree_gist` and the booking exclusion constraint.

**Section sources**
- [booking.ex:66-89](file://lib/ash_desk/booking_domain/booking.ex#L66-L89)
- [add_booking_domain.exs:34-54](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L34-L54)
- [add_booking_domain.exs:82-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L82-L159)
- [config.exs:11-21](file://config/config.exs#L11-L21)
- [config.exs:99-108](file://config/config.exs#L99-L108)
- [add_oban.exs:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)
- [booking_expiration_test.exs:30-90](file://test/ash_desk/booking_expiration_test.exs#L30-L90)

## Public API Surface

The booking resource exposes JSON:API types and three convenience routes beneath `/bookings`:

| Route | Method | Description |
|---|---|---|
| `/bookings` | Read | Primary read action with optional pagination. |
| `/bookings/:id/status` | Read | Public status lookup returning `id`, `status`, and `expires_at`. |
| `/bookings/:id/confirm` | Patch | Confirm a non-expired pending booking. |
| `/bookings/:id/cancel` | Patch | Cancel a pending or confirmed booking. |

Field policies protect `caller_fingerprint` behind an admin actor requirement. All other fields fall back to an always-allowed policy for actions covered by that generic policy. The `read` action also applies globally across the domain.

**Section sources**
- [booking.ex:25-39](file://lib/ash_desk/booking_domain/booking.ex#L25-L39)
- [booking.ex:91-118](file://lib/ash_desk/booking_domain/booking.ex#L91-L118)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Lifecycle Events and Live Board Updates

The booking resource registers `Ash.Notifier.PubSub` as a notifier. The Live schedule board subscribes to a dedicated booking change topic and reloads board state whenever it receives a broadcast.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Api as "Booking JsonApi"
    participant Resource as "Booking Resource"
    participant PubSub as "Ash.Notifier.PubSub"
    participant Live as "ScheduleBoardLive"

    Client->>Api: Confirm or cancel request
    Api->>Resource: Update via update action
    Resource->>Resource: Apply state transition
    Resource->>PubSub: Broadcast booking change event
    PubSub-->>Live: Socket broadcast received
    Live->>Live: Reload bookings and facilities
    Live-->>Client: New schedule state rendered
```

**Diagram sources**
- [booking.ex:18-20](file://lib/ash_desk/booking_domain/booking.ex#L18-L20)
- [schedule_board_live.ex:14-45](file://lib/ash_desk_web/live/schedule_board_live.ex#L14-L45)

The board loads today’s UTC facility and booking list, groups bookings by facility, counts active bookings per facility, computes summary statistics, and derives a `confirmable?` property based on `pending` status plus a future `expires_at`. When a confirm or cancel event arrives, the LiveView reloads data rather than relying solely on client-managed mutation.

**Section sources**
- [booking.ex:18-20](file://lib/ash_desk/booking_domain/booking.ex#L18-L20)
- [schedule_board_live.ex:1-120](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L120)
- [schedule_board_live.ex:120-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L120-L200)

## Sample Records

The fixtures define canonical defaults and provide predictable parameter merging for tests. They demonstrate typical pending records with a one-hour duration, USD-formatted decimal rates, and automatically generated identifiers.

### Typical Pending Record

| Field | Example Value | Notes |
|---|---|---|
| `id` | UUID value | Generated at insertion. |
| `facility_id` | UUID pointing to a facility | Required by the foreign key. |
| `start_time` | One hour ahead of current UTC time | Acceptable within the permitted future window. |
| `end_time` | `start_time + 3600 seconds` | Satisfies the hours consistency rule. |
| `hours` | `1` | Integer hours stored as bigint. |
| `agreed_hourly_rate` | `90.00` | Decimal currency amount. |
| `total_price` | `90.00` | Decimal currency amount. |
| `cancellation_policy` | `"non_refundable"` | Matches the column default. |
| `caller_fingerprint` | Unique test fingerprint string | Present even though nullable. |
| `expires_at` | Created by fixture defaults | Used by Oban and confirm expiry. |
| `status` | `"pending"` | Initial state. |
| `inserted_at` | Insert timestamp | Populated by default. |
| `updated_at` | Insert timestamp | Updated by default. |

### State Examples

| State | Creation Path | Additional Requirement |
|---|---|---|
| `pending` | `create` succeeds once bounds, consistency, and overlap pass. | Requires valid `expires_at` and future `start_time`. |
| `confirmed` | `create` followed by successful `confirm`. | `expires_at` must still be in the future at confirmation time. |
| `cancelled` | `create` followed by `cancel`, or direct cancellation path for pending/confirmed. | No extra validity check; only transition authorization applies. |
| `expired` | `create` followed by expiry trigger/job or explicit expire action. | Eligible rows must be `pending` and have `expires_at` in the past. |

**Section sources**
- [fixtures.ex:30-70](file://test/support/fixtures.ex#L30-L70)
- [booking_lifecycle_test.exs:16-45](file://test/ash_desk/booking_lifecycle_test.exs#L16-L45)
- [booking_expiration_test.exs:20-45](file://test/ash_desk/booking_expiration_test.exs#L20-L45)

## Data-Lifecycle Narrative

1. **Offer accepted.** A negotiation outcome results in acceptance, and callers supply facility, time range, rate, and cancellation terms.
2. **Booking created.** `start_time` is validated against the current clock window and `end_time` is validated against `start_time + hours`. The database then rejects any overlapping active reservation for the same facility.
3. **Initial state.** The record begins as `pending`. An expiry trigger job is scheduled at `expires_at`.
4. **Confirmation window.** While `expires_at` has not passed, the owner may confirm the pending booking. Confirmation moves the row to `confirmed` and continues to participate in overlap detection.
5. **Cancellation option.** At any point from pending or confirmed, cancellation transitions the row to `cancelled`, releasing the slot for reuse.
6. **Expiration path.** Once `expires_at` passes, the Oban trigger selects only pending rows with `expires_at <= now()` and executes the expire action. This guarantees deterministic cleanup without leaving perpetual pending offers.

**Section sources**
- [booking.ex:120-189](file://lib/ash_desk/booking_domain/booking.ex#L120-L189)
- [booking_expiration_test.exs:16-124](file://test/ash_desk/booking_expiration_test.exs#L16-L124)

## Troubleshooting Guide

### Overlapping Bookings Are Rejected

If two requests arrive for overlapping minutes on the same facility, the second write fails through the `bookings_no_overlap` constraint rather than through application logic alone. Common causes:

- Same facility and partially overlapping `start_time` / `end_time` range.
- Attempting to book during an active `confirmed` slot.
- Submitting nearly identical time windows from multiple agents rapidly.
- Missing facility scoping, which makes the constraint irrelevant because it compares `facility_id`.

Resolution: choose an adjacent or disjoint interval, wait until the active booking reaches `cancelled`, `expired`, or another status outside the constraint's filter, or reschedule across facilities.

### Booking Appears Expired But Still Shows as Pending

When the database row retains `status = pending` after `expires_at`, the likely causes are Oban-related rather than model-related. Verify:

- Oban migrations have run.
- The `default` queue is configured and running.
- Cron scheduling is enabled so the trigger evaluates every minute.
- `expires_at` is genuinely in the past relative to the server process evaluating `now()`.
- The row’s `status` is exactly `pending`; expired, confirmed, and cancelled rows are intentionally excluded from trigger eligibility.
- The trigger worker and scheduler module names match the resource declaration.

The expiration test exercises both immediate job performance and periodic scheduler evaluation, making it useful for validating timing behavior.

### Expiry Jobs Never Fire

Confirm the Oban configuration:

- Engine and notifier are present.
- Repository is correctly associated with the booking domain.
- Poll interval and lifeline settings suit deployment frequency.
- Queue limit allows at least one concurrent default-queue entry.
- Pruning is not removing jobs too aggressively before execution.
- Production deployments still apply the `AddOban` migration and retain cron definitions.

### Confirm Fails With “Booking Has Expired”

The confirm action compares `expires_at` to the live `now()` value at call time. A failed confirm does not mutate state; tests assert that the original `pending` status remains intact. Retrying immediately is not sufficient unless time has moved forward, which usually means the offer was legitimately expired.

### Time-Sensitive Validation Is Not Working

Because `TimeWindow.now()` and `TimeWindow.latest_start()` return `DateTime.utc_now()`, validation boundaries depend on real server time rather than captured constants. Ensure:

- The server clock reflects UTC.
- Test suites do not assume fixed epoch-based times without adjusting `start_time`.
- Backdated tests that modify `start_time` directly via SQL do not bypass the create-time `start_time` comparison.

**Section sources**
- [booking.ex:40-89](file://lib/ash_desk/booking_domain/booking.ex#L40-L89)
- [booking_overlap_test.exs:20-143](file://test/ash_desk/booking_overlap_test.exs#L20-L143)
- [booking_expiration_test.exs:16-124](file://test/ash_desk/booking_expiration_test.exs#L16-L124)
- [config.exs:11-21](file://config/config.exs#L11-L21)
- [add_oban.exs:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)

## Conclusion

The `Booking` entity combines declarative validation, a state-driven lifecycle, a restrictive overlap database constraint, and a scheduled expiration mechanism. Its attributes model an immutable half-open time interval guarded by equality on `facility_id`. The state machine enforces sensible ordering: pending first, optionally confirmed, optionally cancelled, and eventually expired if confirmation never arrives. Runtime clock functions keep time-bound decisions correct across development, testing, and production without hardcoding timestamps. Together with Oban and Live PubSub, the model supports both durable storage consistency and a responsive Live schedule board.

[No sources needed since this section summarizes without analyzing specific files]