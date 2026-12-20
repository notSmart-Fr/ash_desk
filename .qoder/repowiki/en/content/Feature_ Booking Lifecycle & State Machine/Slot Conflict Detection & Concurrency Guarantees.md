# Slot Conflict Detection & Concurrency Guarantees

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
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
10. Appendices

## Introduction

This document explains the two complementary layers that protect facility bookings from overlapping reservations. The first layer is a **database-level guarantee**: PostgreSQL rejects any new or updated booking whose time interval overlaps another active booking for the same facility. The second layer is an **Elixir application guardrail** in `Booking.create`, which validates the requested window and verifies internal consistency before any database write. Together they provide both correctness under concurrency and fast, user-friendly validation errors.

A closely related mechanism exists for negotiation offers: `NegotiationOffer.submit_offer` uses a transaction-scoped advisory lock plus a conditional `INSERT ... SELECT ... WHERE (probe_count) < 3` statement to enforce a rolling probe budget per caller and facility. That lock protects *budget accounting*, not slot intervals. It therefore coexists with the exclusion constraint without blocking the request path beyond what is necessary for correct budget counting.

## Project Structure

The relevant code spans the booking resource, the negotiation offer module, shared clock helpers, the migration that defines the index infrastructure, and dedicated overlap tests.

```mermaid
graph TB
    Client["Client or Agent Call"] --> BookingCreate["Booking create action"]
    Client --> NegotiationSubmit["NegotiationOffer submit_offer"]
    NegotiationSubmit --> NegotiationLogic["submit_offer pipeline"]
    NegotiationLogic --> Database["PostgreSQL"]
    BookingCreate --> TimeWindow["TimeWindow.now/latest_start"]
    BookingCreate --> Database
    Database --> ExclusionConstraint["bookings_no_overlap GIST exclusion"]
    NegotiationLogic --> AdvisoryLock["pg_advisory_xact_lock"]
    AdvisoryLock --> BudgetTable["negotiation_offers budget query"]
```

**Diagram sources**
- [booking.ex:109-188](file://lib/ash_desk/booking_domain/booking.ex#L109-L188)
- [negotiation_offer.ex:277-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L277-L480)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:55-89](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L55-L89)

### Relevant source locations

| Concern | Primary location | Supporting locations |
|---|---|---|
| Booking resource schema and actions | [booking.ex](file://lib/ash_desk/booking_domain/booking.ex) | Time window helpers in [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex) |
| Postgres extension and exclusion constraint | [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs) | Custom statements in [booking.ex](file://lib/ash_desk/booking_domain/booking.ex) |
| Negotiation offer budget probe flow | [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex) | Unique offer attempt identity in [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex) |
| Overlap test scenarios | [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs) | Fixtures are imported through the test helper setup |
| Budget, conflict, duplicate, and agreement scenarios | [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs) | Booking assertions after settlement in [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs) |

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)

## Core Components

### Booking domain resource

The `Booking` resource models a reservation on a specific facility and enforces its lifecycle through `pending`, `confirmed`, `cancelled`, and `expired` states. Its documentation explicitly records that overlapping pending or confirmed bookings for the same facility are rejected by the PostgreSQL exclusion constraint.

Two responsibilities matter here:

1. **PostgreSQL protection** is declared as a custom statement. It creates the `btree_gist` extension when needed and adds `bookings_no_overlap`.
2. **Application validation** runs inside the `create` action before persistence.

| Responsibility | Implementation point | Purpose |
|---|---|---|
| Active-range overlap protection | `postres` block and custom statement in [booking.ex](file://lib/ash_desk/booking_domain/booking.ex) | Enforce slot exclusivity at storage level |
| Future window enforcement | `validate compare(:start_time, greater_than: now)` | Reject past bookings early |
| Horizon limit | `validate compare(:start_time, less_than_or_equal_to: latest_start)` | Limit planning horizon to one year |
| End-time consistency | Custom validate function comparing `end_time` to `start_time + hours` | Catch malformed requests before the write |
| Expiration scheduling | `after_action` using `AshOban.build_trigger` | Expire outstanding pending bookings |
| Uniqueness error message | `exclusion_constraint_names` mapping | Produce a readable domain message |

#### Postgres exclusion contract

The constraint matches rows only while their status is `pending` or `confirmed`. The range index compares two composite elements:

- `facility_id WITH =`
- `tsrange(start_time, end_time, '[)') WITH &&`

The `'[)'` notation makes the interval half-open: the start boundary is included, but the end boundary is excluded. The `&&` operator selects ranges that overlap. Consequently, the constraint also blocks an insertion whose existing row’s timestamp equals the proposed start time, because the shared endpoint is contained in the existing range.

The constraint is removed during migration rollback by dropping it explicitly.

#### Elixir-side pre-write validations

`Booking.create` performs three checks before reaching the data layer:

1. **Start time must be in the future.** It uses `TimeWindow.now`, which is `DateTime.utc_now()` captured through a remote function so Ash can evaluate it at runtime.
2. **Start time must be within the next 365 days.** This uses `TimeWindow.latest_start`.
3. **End time must equal start time plus `hours`.** The validator retrieves `start_time`, `hours`, and `end_time` from the changeset and accepts the insert only if either boundary argument is nil or `end_time` exactly equals `start_time + hours * 3600` seconds.

These checks exist because validation failures are cheap, return immediately, and produce clear field-specific messages. They prevent obviously invalid writes from consuming a database round trip, but they do **not** replace the exclusion constraint. A concurrent insert cannot be fully ruled out by client-visible state; only the database can answer the question correctly.

```mermaid
flowchart TD
    Start(["Booking.create receives changeset"]) --> FutureCheck{"start_time > now()"}
    FutureCheck -->|No| FutureError["Domain error: must be in the future"]
    FutureCheck -->|Yes| HorizonCheck{"start_time <= latest_start"}
    HorizonCheck -->|No| HorizonError["Domain error: must be within the next 365 days"]
    HorizonCheck -->|Yes| ConsistencyCheck{"end_time equals start_time plus hours"}
    ConsistencyCheck -->|No| ConsistencyError["Domain error: end_time must equal start_time plus hours"]
    ConsistencyCheck -->|Yes| DatabaseWrite["Insert into PostgreSQL"]
    DatabaseWrite --> ConstraintPass{"bookings_no_overlap passes"}
    ConstraintPass -->|Yes| Success["Booking persisted"]
    ConstraintPass -->|No| DatabaseConflict["Uniqueness/conflict exception from exclusion constraint"]
```

**Diagram sources**
- [booking.ex:109-188](file://lib/ash_desk/booking_domain/booking.ex#L109-L188)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Negotiation offer and advisory locking

`NegotiationOffer.submit_offer` is the deterministic entry point for budget-based slot negotiation. Before creating a booking, it:

1. Normalizes `caller_fingerprint` by trimming and lowercasing it.
2. Looks up the facility and returns a query-not-found error when absent.
3. Checks for an identical previous attempt for the same caller, facility, start time, and hours.
4. Claims one probe attempt atomically.
5. Settles the offer and attempts to create the booking.

The atomic claim is implemented in `claim_attempt`. Inside a single transaction, it calls `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))` with the composite key `fingerprint:facility_id`. Only one transaction per key proceeds at a time. After acquiring the lock, it executes a single conditional `INSERT ... SELECT ... WHERE (probe count) < 3`, returning the inserted row id only when enough probe budget remains.

The `settle` callback later creates the actual booking through `Ash.create(Booking, ...)`. If that write fails due to `bookings_no_overlap`, `settle` recognizes the exclusion violation through `booking_conflict_error?`, records a `:conflict` outcome for the budget counter, and returns the generic conflict error rather than the raw database detail.

The distinction between mechanisms is important:

| Mechanism | Protects | Enforcement point | Cost |
|---|---|---|---|
| `bookings_no_overlap` exclusion | Facility-slot occupancy | PostgreSQL GIST exclusion constraint | One check per booking write |
| Advisory lock + conditional INSERT | Probe budget per `(caller_fingerprint, facility_id)` | Transaction-scoped advisory lock + single-row conditional insert | Lock per caller-facility pair during claim and settle |
| Unique offer attempt identity | Anti-probing duplicate parameter reuse | Unique index checked before budget lookup | Read or unique-violation exception |

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Offer as "NegotiationOffer.submit_offer"
    participant OfferLogic as "perform_submit_offer / claim_attempt"
    participant PG as "PostgreSQL"
    participant BookingResource as "Booking.create"

    Caller->>Offer: Submit offer parameters
    Offer->>OfferLogic: Normalize fingerprint and dispatch
    OfferLogic->>PG: Advisory xact lock(fingerprint:facility_id)
    OfferLogic->>PG: Conditional INSERT WHERE probe_count < 3
    PG-->>OfferLogic: Claimed row id or empty result
    OfferLogic->>OfferLogic: Settle offer and compute pricing
    OfferLogic->>BookingResource: Ash.create with booking params
    BookingResource->>PG: Insert subject to bookings_no_overlap
    alt Slot available
        PG-->>BookingResource: Persisted booking
        BookingResource-->>OfferLogic: Booking created
        OfferLogic-->>Caller: Agreed response
    else Slot occupied
        PG-->>BookingResource: Exclusion violation
        BookingResource-->>OfferLogic: Validation error
        OfferLogic->>OfferLogic: Record conflict outcome
        OfferLogic-->>Caller: Generic slot-conflict error
    end
```

**Diagram sources**
- [negotiation_offer.ex:277-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L277-L480)
- [negotiation_offer.ex:501-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L501-L618)
- [booking.ex:109-188](file://lib/ash_desk/booking_domain/booking.ex#L109-L188)

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

## Architecture Overview

Concurrency safety is layered. The Elixir application provides early feedback, while PostgreSQL supplies the authoritative decision. Negotiation probing sits alongside both because it answers a different question: how many budget-relevant attempts this caller may make against a facility, not whether a given time slot is free.

```mermaid
classDiagram
    class Booking {
        +uuid id
        +utc_datetime start_time
        +utc_datetime end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +text cancellation_policy
        +text caller_fingerprint
        +utc_datetime expires_at
        +text status
        +uuid facility_id
        +create(changeset)
        +confirm(changeset)
        +cancel(changeset)
    }

    class NegotiationOffer {
        +uuid id
        +utc_datetime start_time
        +integer hours
        +decimal max_budget
        +text caller_fingerprint
        +boolean include_flexible_cancellation
        +text outcome
        +decimal agreed_hourly_rate
        +uuid booking_id
        +submit_offer(params)
        +claim_attempt(args)
        +settle(offer, facility, args)
    }

    class TimeWindow {
        +now()
        +latest_start()
    }

    class PostgresDatabase {
        +table bookings
        +table facilities
        +table negotiation_offers
        +constraint bookings_no_overlap
        +index unique_offer_attempt_index
    }

    NegotiationOffer --> TimeWindow : "validates start window"
    NegotiationOffer --> Booking : "creates final booking"
    Booking --> PostgresDatabase : "subject to exclusion constraint"
    NegotiationOffer --> PostgresDatabase : "claims probe attempt"
```

**Diagram sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Detailed Component Analysis

### PostgreSQL exclusion constraint behavior

The constraint is built with two keys. The equality comparison on `facility_id` ensures overlap detection is scoped to one facility. The `tsrange` range uses the half-open `'[)'` range bound, so `[start_time, end_time)` is tested with `&&`.

Because `&&` detects range overlap, two bookings cannot occupy the same effective interval. The most notable edge case is that a booking ending at `T` still blocks a new booking starting at `T`. The test suite confirms adjacent-but-not-overlapping acceptance by constructing an existing booking whose `end_time` equals the new booking’s `start_time`; those boundaries do not create an interval overlap, so PostgreSQL permits the write.

The `WHERE (status IN ('pending', 'confirmed'))` clause means that once a booking is cancelled or expired, the slot becomes eligible for reuse. The test suite asserts this behavior directly: a cancelled booking can be replaced by a fresh pending booking covering the same range.

| Scenario | Expected database behavior | Rationale |
|---|---|---|
| Same facility with overlapping half-open ranges | Rejects insert | `&&` on the tsrange detects overlap |
| Same facility where new start equals existing end | Accepts insert | Half-open boundary means endpoints do not collide |
| Same facility where new end equals existing start | Rejects insert | Existing range contains the shared start boundary |
| Same facility after cancellation | Accepts insert | Excluded status drops the row from the exclusion predicate |
| Different facilities with overlapping times | Accepts insert | Exclusion is keyed on `facility_id` |
| Confirmed booking blocking pending booking | Rejects insert | Confirmed is included in the `WHERE` clause |

**Section sources**
- [20261219081427_add_booking_domain.exs:55-89](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L55-L89)
- [booking.ex:65-92](file://lib/ash_desk/booking_domain/booking.ex#L65-L92)
- [booking_overlap_test.exs:15-143](file://test/ash_desk/booking_overlap_test.exs#L15-L143)

### Elixir validation layer inside Booking.create

Three validations run in the following order:

1. `start_time > TimeWindow.now()`
2. `start_time <= TimeWindow.latest_start()`
3. Consistency check: `end_time == start_time + hours * 3600 seconds`

The third check is intentionally loose about nil arguments, which lets other Ash transformations or defaults participate, but still requires the calculated relationship to hold when all three attributes are present. This avoids silently creating a booking whose stored end time disagrees with its duration.

Early validation matters for user experience and operational cost:

- A past or too-distant start time does not reach the database.
- An inconsistent end time produces a field-level error on `end_time`.
- Only a genuine concurrent slot conflict reaches the exclusion constraint.

**Section sources**
- [booking.ex:109-188](file://lib/ash_desk/booking_domain/booking.ex#L109-L188)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Overlap test scenarios

`test/ash_desk/booking_overlap_test.exs` is written with `async: false`, because it asserts the integrity of real rows in the database across multiple writes.

| Test scenario | What it proves | Expected outcome |
|---|---|---|
| Overlapping pending booking rejection | Active slots are exclusive | `{:error, error}` whose message includes `"that time slot is already booked for this facility"` and the row count stays at 1 |
| Adjacent booking acceptance | Half-open ranges allow back-to-back slots | Successful creation and row count becomes 2 |
| Confirmed booking blocks pending booking | Confirmed entries remain protected | Conflict error and no extra booking |
| Cancelled booking frees slot | Status predicate excludes cancelled rows | New pending booking succeeds |
| Overlap only matters per facility | Scoping to `facility_id` | Second facility’s overlapping slot succeeds |

The failure assertion uses `Exception.message(error) =~ "...", meaning the error object raised by Ash carries the human-readable message configured by `exclusion_constraint_names`.

**Section sources**
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)

### Negotiation offer: why the advisory lock addresses a different concern

The advisory lock protects **budget accounting**, not slot availability:

- **Slot conflict** is answered by `bookings_no_overlap`.
- **Probe budget** is answered by the conditional `INSERT ... SELECT ... WHERE (probe_count_for_caller_and_facility_in_window) < 3`.

Without serialization, two concurrent claims could both observe a probe count below three and both succeed. The `pg_advisory_xact_lock` serializes that observation for each `(caller_fingerprint, facility_id)` pair. Because it is acquired inside a transaction via `pg_advisory_xact_lock`, the lock is held for the whole claim-and-settle operation, ensuring the outcome record and booking write stay consistent.

Importantly, the lock is keyed on `fingerprint:facility_id`, not on the facility-slot interval. Two callers requesting the same slot can still proceed through budget checking concurrently. The eventual booking write then resolves slot availability through the exclusion constraint. Both mechanisms are therefore safe and non-blocking relative to unrelated callers.

```mermaid
stateDiagram-v2
    [*] --> Submitted
    Submitted --> DuplicateChecked : normalize fingerprint and read facility
    DuplicateChecked --> DuplicateFound : existing same parameters
    DuplicateChecked --> BudgetClaimed : no previous attempt
    DuplicateFound --> Refused : duplicate-attempt error
    BudgetClaimed --> BudgetRefused : probe count >= 3
    BudgetClaimed --> Settling : budget remaining
    SettlementRefusing --> Refused : refusal returned directly
    SettlementRefusing --> ConflictOutcome : booking collision detected
    SettlementSuccess --> Agreement : booking created
    BudgetRefused --> Refused
    Settling --> BookingFailure : non-exclusion DB error
    BookingFailure --> Error : original error bubbles up
    ConflictOutcome --> Conflict : generic conflict message
    Agreement --> [*]
    Refused --> [*]
    Error --> [*]
```

**Diagram sources**
- [negotiation_offer.ex:277-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L277-L480)
- [negotiation_offer.ex:501-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L501-L618)

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

### How conflicts surface back to the client

There are two distinct origins for a conflict-like failure:

| Origin | Trigger | Client-facing result |
|---|---|---|
| Elixir validation | Past start time, too-far start time, or inconsistent `end_time` | `Ash.Error.Invalid` with a precise field message |
| Postgres exclusion constraint | Overlapping active booking for the same facility | Uniqueness/conflict exception surfaced through Ash and converted to the configured constraint message |
| Negotiation duplicate attempt | Identical `(caller_fingerprint, facility_id, start_time, hours)` | `Ash.Error.Invalid` carrying `"An offer for these slot parameters has already been submitted by this caller."` |
| Negotiation budget exhaustion | Probe count already at three in the 24-hour window | `{:ok, %{status: :rejected, reason: "offer_limit_reached", message: "Too many offer attempts for this facility. Try again later."}}` |
| Negotiation slot conflict | Booking write fails under `bookings_no_overlap` | `{:error, %Ash.Error.Invalid{...}}` carrying `"That time slot is already booked for this facility."` |

The negotiation layer deliberately converts the raw exclusion violation into a clean generic message. The `booking_conflict_error?` helper inspects nested `InvalidAttribute` structures for the `:exclusion` constraint type or the literal `bookings_no_overlap` constraint name. The uniqueness check for a duplicate attempt is handled separately so that repeated parameter probes are reported before the budget check applies.

**Section sources**
- [negotiation_offer.ex:277-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L277-L480)
- [negotiation_offer.ex:501-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L501-L618)
- [booking_overlap_test.exs:25-83](file://test/ash_desk/booking_overlap_test.exs#L25-L83)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)

## Dependency Analysis

```mermaid
graph LR
    BookingModule["Booking module"] --> TimeWindowModule["TimeWindow module"]
    BookingModule --> PostgresConstraint["bookings_no_overlap constraint"]
    NegotiationModule["NegotiationOffer module"] --> TimeWindowModule
    NegotiationModule --> AdvisoryLock["pg_advisory_xact_lock"]
    NegotiationModule --> BudgetQuery["conditional INSERT ... SELECT"]
    NegotiationModule --> BookingModule
    NegotiationModule --> FacilityLookup["Facility read"]
    PostgresConstraint --> BookingsTable["bookings table"]
    BudgetQuery --> NegotiationTable["negotiation_offers table"]
```

**Diagram sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

### Coupling notes

- The booking resource depends only on `TimeWindow` for clock-dependent validation.
- The negotiation module depends on the booking resource for final settlement, but slot availability is resolved implicitly by the database constraint.
- Neither module imports the other directly at runtime except through `Ash.create`; the slot conflict is detected as an error return from booking creation rather than a direct method call.
- The migration owns physical schema ownership, including the GIST extension and the exclusion constraint.
- The negotiation resource owns a separate unique index protecting against duplicate proposal parameters.

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Performance Considerations

The design deliberately separates concerns so that neither subsystem blocks the other unnecessarily:

- **Fast-path validation.** Simple comparisons over the incoming changeset avoid unnecessary database access for clearly invalid inputs.
- **Index-scoped conflict detection.** The exclusion constraint operates over a `btree_gist` index on `facility_id` and the time range, so overlap checking is O(log n) with respect to nearby active rows for the affected facility.
- **Budget locking scope.** Advisory locking is confined to the `claim_attempt` transaction around the probe claim and budget check. Budget contention affects parallel submissions from the same caller against the same facility, not unrelated callers.
- **Settlement path.** The booking write occurs after budget clearance. If it fails due to a slot conflict, the negotiation layer records a `:conflict` outcome so subsequent budget queries remain accurate while avoiding double counting.
- **Test determinism.** Overlap tests disable async mode because they mutate shared tables. Tests should continue to follow this pattern whenever they rely on ordered writes and exact row counts.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Diagnosing a booking conflict

When a client receives `"that time slot is already booked for this facility"`, treat the source according to the following decision tree.

```mermaid
flowchart TD
    Start(["Client reports booking conflict"]) --> LayerQuestion{"Did the request go through submit_offer?"}
    LayerQuestion -->|No| BookingPath["Request reached Booking.create directly"]
    LayerQuestion -->|Yes| NegotiationPath["Request reached NegotiationOffer.submit_offer"]
    BookingPath --> ValidationCheck{"Message mentions future, horizon, or end_time?"}
    ValidationCheck -->|Yes| ApplicationValidation["Fix input before database write"]
    ValidationCheck -->|No| DatabaseConflict["Bookings exclusion rejected insert"]
    NegotiationPath --> DuplicateOrBudget{"Is the error about a duplicate proposal?"}
    DuplicateOrBudget -->|Yes| DuplicateFix["Different start_time, hours, or caller fingerprint"]
    DuplicateOrBudget -->|No| BudgetFix{"Is reason offer_limit_reached?"}
    BudgetFix -->|Yes| BudgetWait["Wait until the 24-hour probe window rolls forward"]
    BudgetFix -->|No| SlotConflict["Booking.create failed under bookings_no_overlap"]
    SlotConflict --> DatabaseConflict
```

**Diagram sources**
- [negotiation_offer.ex:277-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L277-L480)
- [negotiation_offer.ex:501-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L501-L618)
- [booking_overlap_test.exs:25-83](file://test/ash_desk/booking_overlap_test.exs#L25-L83)

### Practical diagnostics

| Symptom | Likely origin | Suggested investigation |
|---|---|---|
| `"must be in the future"` | `Booking.create` start-time validation | Ensure `start_time` is parsed into UTC and is strictly greater than the current server time |
| `"must be within the next 365 days"` | `Booking.create` horizon validation | Request must not exceed `TimeWindow.latest_start()` |
| `"must equal start_time plus hours"` | `Booking.create` consistency validation | Adjust `end_time` or `hours` so the equation holds |
| `"That time slot is already booked for this facility"` | Postgres exclusion constraint | Compare `facility_id`, `start_time`, and `end_time` against existing pending or confirmed bookings |
| `"An offer for these slot parameters has already been submitted..."` | Unique offer attempt identity or uniqueness violation conversion | Change `start_time`, `hours`, or `caller_fingerprint` |
| `"offer_limit_reached"` | Rolling 24-hour probe budget | Retrying the same fingerprint and facility will fail until the window rolls past earlier probe-consuming outcomes |
| Raw `exclusion_violation` exposed to caller | Exception escaping normalization | Confirm negotiation settlement uses `booking_conflict_error?` and returns the generic conflict message |

**Section sources**
- [booking.ex:109-188](file://lib/ash_desk/booking_domain/booking.ex#L109-L188)
- [negotiation_offer.ex:277-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L277-L480)
- [negotiation_offer.ex:501-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L501-L618)
- [booking_overlap_test.exs:25-143](file://test/ash_desk/booking_overlap_test.exs#L25-L143)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)

## Conclusion

Slot conflict safety relies on a deliberate separation of responsibilities. The Elixir layer in `Booking.create` delivers immediate, field-level feedback for invalid windows and inconsistent durations. PostgreSQL’s `bookings_no_overlap` constraint provides the final authority on active facility-slot exclusivity, including correct handling of half-open range boundaries and status-based inclusion.

The advisory-lock flow in `NegotiationOffer.submit_offer` solves a distinct problem: preventing a caller from consuming more than three probe-consuming outcomes per facility within a 24-hour window. It does not guard slot intervals, so it safely coexists with the exclusion constraint. The negotiation layer even reuses the conflict-detection helper to translate a raw database exclusion violation into a stable, generic domain error.

For maintenance, keep these rules in mind:

- Never depend solely on application validation for concurrency guarantees.
- Keep the `end_time` and `hours` consistency check aligned with any business rule that treats duration and end time as equivalent representations.
- Preserve the half-open range semantics when modifying the range definition.
- Treat the advisory lock as a budget-integrity mechanism rather than a slot scheduler.
- Keep test isolation synchronous when asserting exact row counts or ordering effects.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Appendix A: Constraint and index summary

| Object | Type | Scope | Effect |
|---|---|---|---|
| `bookings_no_overlap` | `EXCLUDE USING gist` | `facility_id =` and `tsrange(start_time, end_time, '[)') &&` | Blocks overlapping active bookings per facility |
| `bookings_facility_id_fkey` | Foreign key | `facilities.id` | Enforces referential integrity |
| `unique_offer_attempt_index` | Unique index | `caller_fingerprint`, `facility_id`, `start_time`, `hours` | Prevents identical proposal parameters from being recorded twice |

**Section sources**
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [booking.ex:65-92](file://lib/ash_desk/booking_domain/booking.ex#L65-L92)
- [negotiation_offer.ex:335-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L335-L345)

### Appendix B: Recommended local reproduction steps

To reproduce the documented behavior without changing live state:

1. Create a facility fixture.
2. Choose a start time one day ahead and truncate to seconds, as the test suite does.
3. Create a baseline booking.
4. Attempt an overlapping booking for the same facility and assert the conflict message and unchanged row count.
5. Attempt an adjacent booking whose `start_time` equals the baseline `end_time` and assert success.
6. Confirm the baseline booking, then verify the conflict persists.
7. Cancel the baseline booking and verify the slot can be reused.
8. Repeat the overlap attempt for a second facility and assert success.

The negotiated-offer side can be exercised by submitting two identical proposals with the same fingerprint, facility, start time, and hours to confirm the duplicate attempt error, and by exhausting the probe budget to confirm the `offer_limit_reached` rejection.

**Section sources**
- [booking_overlap_test.exs:15-143](file://test/ash_desk/booking_overlap_test.exs#L15-L143)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)