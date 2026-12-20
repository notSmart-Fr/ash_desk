# Domain Model

<cite>
**Referenced Files in This Document**
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [facilities/20261219081429.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json)
- [bookings/20261219081428.json](file://priv/resource_snapshots/repo/bookings/20261219081428.json)
- [negotiation_offers/20261219081430.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json)
- [negotiation_offers/20261219093136.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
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
This document describes the data model of the BookingDomain aggregate: `Facility`, `Booking`, `NegotiationOffer`, and the runtime helper `TimeWindow`. It defines every attribute, type, default, constraint, relationship, policy, and business invariant as modeled in the Ash resources, and explains how they map onto the generated Postgres schema, snapshots, and migrations.

The domain models a bookable space (`Facility`), an optional negotiated price for a time slot (`NegotiationOffer`), and the resulting reservation (`Booking`) with a state machine (pending → confirmed/cancelled/expired). Sensitive fields are guarded by field policies, and critical invariants (slot overlap, future window, rolling probe budget) are enforced at both the application and database layers.

## Project Structure
The BookingDomain is registered as one Ash resource group, exposing JSON API routes for facilities, bookings, and negotiation offers. The four module files under `lib/ash_desk/booking_domain/` declare the resources; migrations and snapshot artifacts live under `priv/repo/`.

```mermaid
graph TB
    subgraph "Domain Registry"
        D["BookingDomain<br/>register resources"]
    end

    subgraph "Resources"
        F["Facility"]
        B["Booking"]
        N["NegotiationOffer"]
        W["TimeWindow"]
    end

    subgraph "Storage"
        PSQL["Postgres tables<br/>facilities / bookings / negotiation_offers"]
        EXT["btree_gist extension"]
    end

    subgraph "Runtime Snapshots"
        FS["facilities/20261219081429.json"]
        BS["bookings/20261219081428.json"]
        NS["negotiation_offers/*.json"]
    end

    D --> F
    D --> B
    D --> N
    F --> PSQL
    B --> PSQL
    N --> PSQL
    B -.depends on.-> W
    N -.uses now/latest_start.-> W
    PSQL -.generated from.-> FS
    PSQL -.generated from.-> BS
    PSQL -.generated from.-> NS
    PSQL -.extension.-> EXT
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [facilities/20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)
- [negotiation_offers/20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components
Four domain elements define the aggregate:

| Entity | Purpose | Key Attributes | Storage Type |
| --- | --- | --- | --- |
| Facility | Bookable space listing | name, category, listed_hourly_rate, capacity, required_tier, cancellation_policy, cancellation_premium, min_acceptable_rate, timestamps | facilities |
| Booking | Reservation for a facility slot | id, facility_id, start_time, end_time, hours, agreed_hourly_rate, total_price, cancellation_policy, caller_fingerprint, expires_at, status, timestamps | bookings |
| NegotiationOffer | Deterministic pricing arbiter attempt | facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation, outcome, agreed_hourly_rate, booking_id, counts_as_probe, timestamps | negotiation_offers |
| TimeWindow | Runtime clock helpers | now(), latest_start() | not stored |

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Architecture Overview
At a high level, a caller submits a `NegotiationOffer` through the deterministic arbiter. If successful, a `Booking` record is created in `pending` state with an expiration window. An Oban trigger later moves it to `expired`; staff may confirm or cancel. A PostgreSQL exclusion constraint prevents overlapping active slots.

```mermaid
sequenceDiagram
    participant Caller as "Caller Agent"
    participant Arbiter as "NegotiationOffer.submit_offer"
    participant DB as "Postgres"
    participant Booking as "Booking Resource"
    participant Oban as "Oban Scheduler"

    Caller->>Arbiter: submit_offer(facility_id, start_time, hours, max_budget, fingerprint, flexible?)
    Arbiter->>DB: conditional INSERT ... SELECT (conditional claim + advisory lock)
    DB-->>Arbiter: offer_id or refused
    alt offer claimed
        Arbiter->>DB: read Facility (selects hidden floor)
        Arbiter->>Arbiter: compute public quote and effective floor
        opt below floor
            Arbiter->>DB: update outcome=rejected (counts_as_probe=true)
            Arbiter-->>Caller: rejected{reason:budget_not_accepted}
        else within floor
            Arbiter->>Booking: create(booking_params)
            Booking->>DB: insert booking (+ exclusion check)
            Booking->>Oban: build_trigger(expire, scheduled_at=expires_at)
            Booking-->>Arbiter: pending booking
            Arbiter->>DB: update outcome=agreed (probe flag based on rate vs quote)
            Arbiter-->>Caller: agreed{agreed_rate,total_price,status_url,...}
        end
    else budget exhausted
        Arbiter-->>Caller: rejected{reason:offer_limit_reached}
    end
```

**Diagram sources**
- [negotiation_offer.ex:186-220](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L220)
- [negotiation_offer.ex:494-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L494-L618)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [20261219081427_add_booking_domain.exs:60-82](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L60-L82)

## Detailed Component Analysis

### Facility
A bookable space whose public listing includes pricing and cancellation terms. `min_acceptable_rate` is the seller's private floor.

Attributes:

| Attribute | Type | Default | Constraints | Visibility / Notes |
| --- | --- | --- | --- | --- |
| id | uuid_primary_key | gen_random_uuid() | - | Primary key |
| name | string | nil | allow_nil? false | Public |
| category | string | nil | allow_nil? false | Public |
| listed_hourly_rate | decimal | nil | min: 0 | Public |
| capacity | integer | nil | min: 1 | Public |
| required_tier | atom | standard | one_of: standard/pro/enterprise | Public |
| cancellation_policy | atom | non_refundable | one_of: non_refundable/flexible_24h | Public |
| cancellation_premium | decimal | 0 | min: 0 | Public |
| min_acceptable_rate | decimal | nil | min: 0 | Private, sensitive, not selected by default |
| inserted_at / updated_at | utc_datetime_usec | now() UTC | - | Timestamps |

Policies:
- `read` is always allowed.
- `read_floor` uses `access_type :strict` and requires `admin == true`; it only selects id and min_acceptable_rate.
- `create`, `update`, `destroy` require admin.

Field policies:
- `private_fields :include` enables field-level scoping.
- `min_acceptable_rate` is restricted to admin actors.
- Every other field defaults to `always()` authorized.

Relationships: none outbound; referenced by Booking and NegotiationOffer.

Database mapping: table `facilities` via `postgres do table "facilities"` and `repo AshDesk.Repo`.

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Booking
A reservation tied to a specific facility time slot. Lifecycle is governed by `AshStateMachine`.

State machine:
- Initial state: `pending`.
- `confirm`: pending → confirmed.
- `cancel`: pending or confirmed → cancelled.
- `expire`: pending → expired.

Attributes:

| Attribute | Type | Default | Constraints | Visibility / Notes |
| --- | --- | --- | --- | --- |
| id | uuid_primary_key | gen_random_uuid() | - | Primary key |
| facility_id | uuid | nil | allow_nil? false | Foreign key to facilities.id |
| start_time | utc_datetime_usec | nil | allow_nil? false | Must be > now() and ≤ now()+365 days |
| end_time | utc_datetime_usec | nil | allow_nil? false | Must equal start_time + hours; must be after start_time |
| hours | integer | nil | min: 1, max: 720 | Hours of the slot |
| agreed_hourly_rate | decimal | nil | min: 0 | Agreed hourly rate |
| total_price | decimal | nil | min: 0 | Total price for the slot |
| cancellation_policy | atom | non_refundable | one_of: non_refundable/flexible_24h | Copied from facility decision |
| caller_fingerprint | string | nil | - | Private, sensitive, not selected by default |
| expires_at | utc_datetime_usec | now()+600s | - | Expiration of the pending offer window |
| status | text | pending | State machine attribute | persisted by AshStateMachine |
| inserted_at / updated_at | utc_datetime_usec | now() UTC | - | Timestamps |

Business validations (on create):
- `start_time` must be in the future (compared against `TimeWindow.now`).
- `start_time` must be within the next 365 days (compared against `TimeWindow.latest_start`).
- `end_time` must equal `start_time + hours` seconds.
- `end_time` must be greater than `start_time`.
- Overlap: rejected by the Postgres `EXCLUDE USING gist` constraint `bookings_no_overlap` when status is `pending` or `confirmed`.

After-action hook: inserts an Oban expire trigger scheduled at `expires_at`.

Field policies:
- `caller_fingerprint` is admin-only.
- All other fields default to `always()`.

Public route: `GET /bookings/:id/status` returning id, status, expires_at.

Pub/Sub: create/update/destroy publish event `booking_changed` under prefix `bookings`.

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

### NegotiationOffer
A deterministic pricing arbiter attempt that evaluates a caller's budget against a facility's rates and floor, then records the outcome and optionally produces a Booking.

Key constants:
- Offer TTL: 600 seconds.
- Probe budget: 3 per (caller_fingerprint, facility_id) within 24 hours.

Attributes:

| Attribute | Type | Default | Constraints | Visibility / Notes |
| --- | --- | --- | --- | --- |
| id | uuid_primary_key | gen_random_uuid() | - | Primary key |
| facility_id | uuid | nil | allow_nil? false | FK to facilities.id |
| start_time | utc_datetime_usec | nil | allow_nil? false | Must be in future window |
| hours | integer | nil | min: 1 | Slot duration |
| max_budget | decimal | nil | min: 0 | Caller budget ceiling |
| caller_fingerprint | string | nil | trim?, no empty, min_length: 1, max_length: 255 | Normalized lowercase for canonical identity |
| include_flexible_cancellation | boolean | false | - | Request flexible cancellation |
| outcome | atom | rejected | one_of: agreed/rejected/conflict | Settled result |
| agreed_hourly_rate | decimal | nil | - | Rate if agreed |
| booking_id | uuid | nil | - | Resolved booking reference |
| counts_as_probe | boolean | true | - | Consumes rolling probe budget |
| inserted_at / updated_at | utc_datetime_usec | now() UTC | - | Timestamps |

Identities:
- Unique attempt constraint on `(caller_fingerprint, facility_id, start_time, hours)` — deliberately excludes `include_flexible_cancellation` so toggling it cannot probe floors.

Validation rules:
- `start_time` must be in the future and within the next 365 days.
- `hours` constrained by action argument constraints (min: 1, max: 720).
- Duplicate attempts return a generic duplicate error before checking probe budget.
- Invalid input consumes no budget.

Outcome classification (from settlement):
- **Agreed**: `agreed_hourly_rate` = public quote if budget covers it; otherwise `max_budget / hours` rounded down to cents. A booking is created; `counts_as_probe` is true only when the agreed rate is below the public quote.
- **Rejected**: budget below the effective floor (including premium multiplier). Outcome recorded; no booking.
- **Conflict**: insertion into Booking fails due to the `bookings_no_overlap` exclusion constraint. Outcome recorded as conflict with counts_as_probe true.

Rolling probe-budget guard:
- At most three probe-consuming outcomes for `(caller_fingerprint, facility_id)` within a sliding 24-hour window.
- Guarded by a single conditional `INSERT ... SELECT ... WHERE (count < 3)` plus an advisory transaction lock keyed on `fingerprint:facility_id`.
- Once spent, further calls for that pair are refused regardless of `start_time`, `hours`, or `include_flexible_cancellation`.

Advisory locking:
- Each attempt opens a transaction that acquires `pg_advisory_xact_lock(hashtextextended(...))` serialized by `(caller_fingerprint,facility_id)`, then executes the conditional claim SQL.

Error handling:
- Duplicate attempt errors (unique violation) are re-expressed as a generic duplicate message.
- Booking conflicts (exclusion violation) are detected and converted to a generic conflict message.

Sensitive/admin-only fields:
- There are no private fields explicitly marked; however, the `read` action uses `access_type :strict` and requires admin actors, meaning full rows are only readable by admins via direct access.

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

### TimeWindow
A minimal runtime module providing time-sensitive inputs so validation depends on real wall-clock time rather than compile-time values.

Functions:
- `now()` returns `DateTime.utc_now()`.
- `latest_start()` returns `now()` advanced by 365 days (in seconds).

Role in the domain:
- `Booking.create` validates `start_time` against `now()` and `latest_start()`.
- `NegotiationOffer` performs the same future-window validation.
- Both use these functions inside Ash validations, which capture them as remote closures evaluated at runtime.

Because the functions are captured into validation closures rather than their results baked in, the future-bound checks remain correct across processes and restarts.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

## Dependency Analysis
Entity relationships follow an ER-style direction from listing → attempt → booking:

```mermaid
erDiagram
  FACILITY {
    uuid id PK
    text name
    text category
    decimal listed_hourly_rate
    bigint capacity
    text required_tier
    text cancellation_policy
    decimal cancellation_premium
    decimal min_acceptable_rate
  }

  BOOKING {
    uuid id PK
    uuid facility_id FK
    utc_datetime_usec start_time
    utc_datetime_usec end_time
    bigint hours
    decimal agreed_hourly_rate
    decimal total_price
    text cancellation_policy
    text caller_fingerprint
    utc_datetime_usec expires_at
    text status
  }

  NEGOTIATION_OFFER {
    uuid id PK
    uuid facility_id FK
    utc_datetime_usec start_time
    bigint hours
    decimal max_budget
    text caller_fingerprint
    boolean include_flexible_cancellation
    text outcome
    decimal agreed_hourly_rate
    uuid booking_id FK
    boolean counts_as_probe
  }

  FACILITY ||--o{ BOOKING : "has many"
  FACILITY ||--o{ NEGOTIATION_OFFER : "referenced by"
  NEGOTIATION_OFFER ||--o| BOOKING : "optionally produces"
```

**Diagram sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:260-288](file://lib/ash_desk/booking_domain/booking.ex#L260-L288)
- [negotiation_offer.ex:340-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L340-L420)

Coupling notes:
- `Booking.belongs_to Facility` (allow_nil? false).
- `NegotiationOffer.belongs_to Facility` (allow_nil? false).
- `NegotiationOffer.booking_id` links to a Booking once settlement succeeds.
- No back-references are declared from Facility; they are navigated by joining from child entities.

## Performance Considerations
- Slot overlap rejection uses a Postgres `GiST` exclusion index, making containment checks O(log n) rather than a full scan.
- The conditional `INSERT ... SELECT` combined with an advisory transaction lock serializes concurrent attempts per (caller, facility), preventing race conditions on the rolling budget without per-row locking storms.
- The probe count lookup filters on `inserted_at >= window_start`, keeping the rolling-window predicate selective over recent rows.
- `Booking` expiration uses an Oban scheduled trigger (cron `* * * * *`) with a `where` expression narrowing to pending bookings past `expires_at`, avoiding polling the whole table.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide
Common rejection reasons and where they originate:

| Reason | Source | Meaning |
| --- | --- | --- |
| `budget_not_accepted` | NegotiationOffer settle | Budget below the effective floor (premium-adjusted when flexible) |
| `offer_limit_reached` | NegotiationOffer claim refusal | Rolling probe budget exhausted within 24 hours |
| Duplicate attempt | NegotiationOffer identity + unique index | Same (fingerprint, facility, start_time, hours) submitted again |
| Conflict / overlap | Booking creation + `bookings_no_overlap` exclusion | Active slot already taken for that facility |

Notes:
- All user-visible messages about budgets, probe limits, duplicates, and conflicts are generic and never reveal `min_acceptable_rate` or internal constraints.
- `bookings_no_overlap` applies only while status is `pending` or `confirmed`; expired/cancelled bookings are excluded from overlap checks.

Access control summary:
- Facility `read`: always. `read_floor`: admin only. `create`/`update`/`destroy`: admin only. Field `min_acceptable_rate` is field-policy protected for admin only.
- Booking `create`/`expire`/`destroy`: admin only; `read`/`booking_status`/`confirm`/`cancel`: always. Field `caller_fingerprint` is field-policy protected for admin only.
- NegotiationOffer `submit_offer`: always; `read`/`create`/`update`: admin only.

**Section sources**
- [negotiation_offer.ex:186-220](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L220)
- [negotiation_offer.ex:450-494](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L450-L494)
- [booking.ex:200-288](file://lib/ash_desk/booking_domain/booking.ex#L200-L288)
- [facility.ex:60-151](file://lib/ash_desk/booking_domain/facility.ex#L60-L151)

## Conclusion
The BookingDomain aggregate combines declarative data contracts (Ash attributes, constraints, identities, field policies, and state machines) with strong Postgres enforcement (exclusion constraints, extensions, and triggers). Time sensitivity is decoupled from compilation through the `TimeWindow` remote captures, ensuring future bounds and probe windows remain correct at runtime. The deterministic negotiation arbiter keeps all pricing decisions reproducible, auditable, and free of external dependencies such as LLMs, while the rolling probe budget protects facilities from probing their floor rates. Snapshot JSON files capture the compiled resource definitions and relate to autogenerated migrations that apply the corresponding schema changes.