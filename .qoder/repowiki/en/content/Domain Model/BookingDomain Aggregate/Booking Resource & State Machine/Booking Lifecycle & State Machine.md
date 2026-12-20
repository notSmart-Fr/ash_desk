# Booking Lifecycle & State Machine

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [repo.ex](file://lib/ash_desk/repo.ex)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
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
This document explains the booking lifecycle and state machine at the heart of the AshDesk booking domain. The `Booking` resource is an Ash Resource that composes the `AshStateMachine`, `AshJsonApi.Resource`, and `AshOban` extensions, and enforces its lifecycle with policies and notifiers. Every transition between statuses (`pending`, `confirmed`, `cancelled`, `expired`) is explicit, and time-based validation relies on runtime clock helpers from `TimeWindow`. You will also learn how bookings are created, confirmed, cancelled, expired, destroyed, read, and how they relate to `Facility` and `NegotiationOffer`, and are rendered on the live schedule board.

## Project Structure
The booking domain lives under `lib/ash_desk/booking_domain/`:
- `booking.ex` — the central resource: schema, state machine, actions, policies, pub/sub, attributes, relationships, and PostgreSQL extension/constraints.
- `facility.ex` — the bookable space referenced by bookings.
- `negotiation_offer.ex` — the deterministic arbiter whose outcomes may reference a created booking.
- `time_window.ex` — small clock helpers reused by validations across the domain.
- `booking_domain.ex` — the `Ash.Domain` aggregator that wires resources and JSON API authorization defaults.

At the web layer, `ScheduleBoardLive` reads today's bookings and subscribes to PubSub for real-time updates.

```mermaid
graph TB
  subgraph "Booking Domain (Ash.Domain)"
    D["AshDesk.BookingDomain"]
    B["Booking (resource)"]
    F["Facility (resource)"]
    NO["NegotiationOffer (resource)"]
  end

  subgraph "Data Layer"
    DB[(PostgreSQL)]
    OB["Oban Scheduler / Worker"]
  end

  subgraph "Web Layer"
    SB["ScheduleBoardLive (Phoenix LiveView)"]
    API["Ash JSON API routes"]
  end

  D --> B
  D --> F
  D --> NO
  B -- "belongs_to facility_id" --> F
  NO -- "outcome references booking_id" --> B
  API --> B
  API --> F
  API --> NO
  SB --> B
  OB --> B
  DB --> OB
```

**Diagram sources**
- [booking.ex:1-80](file://lib/ash_desk/booking_domain/booking.ex#L1-L80)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [schedule_board_live.ex:1-80](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L80)

**Section sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components
- `AshDesk.BookingDomain.Booking` — resource that defines status attribute, initial states, transitions, validations, actions, policies, relationships, and Oban triggers.
- `AshDesk.BookingDomain.TimeWindow` — runtime clock helpers (`now` and `latest_start`) used by validation constraints.
- `AshDesk.BookingDomain.Facility` — bookable spaces that bookings belong to.
- `AshDesk.BookingDomain.NegotiationOffer` — negotiation arbiter whose agreed outcomes can create or link bookings.
- `ScheduleBoardLive` — renders today's bookings and re-renders on PubSub change events.

Key responsibility mapping:
| Component | Responsibility |
| --- | --- |
| `Booking` | Defines schema, state machine, validations, CRUD actions, field policies, policies, relationships, PubSub, and Oban trigger wiring |
| `TimeWindow` | Provides deterministic `now()` and `latest_start()` so validations remain evaluable by Ash at runtime |
| `Facility` | Declares bookable entities; includes private field policy guards |
| `NegotiationOffer` | Evaluates offers deterministically; may produce bookings via the booking flow |
| `ScheduleBoardLive` | Reads and renders today's bookings and reacts to `booking_changed` broadcasts |

**Section sources**
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)

## Architecture Overview
The booking system uses Ash to compose behavior. `Booking`'s `use Ash.Resource` declaration activates three extensions plus a notifier and authorizer:

- Extensions: `AshStateMachine`, `AshJsonApi.Resource`, `AshOban`
- Notifier: `Ash.Notifier.PubSub`
- Authorizer: `Ash.Policy.Authorizer`

JSON API routes under `/bookings` expose:
- Primary `read` (keyset pagination)
- `GET /:id/status` for public status lookup
- `PATCH /:id/confirm` and `PATCH /:id/cancel`

A background Oban job scans every minute for pending bookings past their `expires_at`, then calls the `expire` action through Ash, guarded by the `where` condition. Field-level and action-level policies gate access; admin-only fields like `caller_fingerprint` are restricted.

```mermaid
sequenceDiagram
    participant Client as "Client / Test"
    participant API as "Ash JSON API"
    participant Res as "Booking Resource"
    participant TM as "TimeWindow"
    participant PG as "PostgreSQL"
    participant OB as "Oban"

    Client->>API: POST /api/json/bookings
    API->>Res: create action
    Res->>TM: now() and latest_start()
    TM-->>Res: DateTime values
    Res->>PG: validate range + write row
    PG-->>Res: persisted booking
    Res->>OB: build_trigger(:expire, scheduled_at: expires_at) |> insert!()
    OB-->>API: queued background job
    API-->>Client: {id, status: :pending, ...}
```

**Diagram sources**
- [booking.ex:1-80](file://lib/ash_desk/booking_domain/booking.ex#L1-L80)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [booking.ex:1-130](file://lib/ash_desk/booking_domain/booking.ex#L1-L130)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Detailed Component Analysis

### Booking Resource Composition
`use Ash.Resource` composes the resource with:
- Domain binding to `AshDesk.BookingDomain`
- Data layer `AshPostgres.DataLayer`
- Extensions `[AshStateMachine, AshJsonApi.Resource, AshOban]`
- Notifier `[Ash.Notifier.PubSub]`
- Authorizer `[Ash.Policy.Authorizer]`

This combination gives us:
- A full state machine driven by actions
- Exposed JSON API endpoints
- Background scheduling via Oban triggers
- PubSub broadcasting for client-side updates
- Policy-based authorization at both field and action levels

**Section sources**
- [booking.ex:1-45](file://lib/ash_desk/booking_domain/booking.ex#L1-L45)

### State Machine Definition and Semantic States
The `state_machine` block defines:
- `status` as the state attribute
- Initial states `[ :pending ]`
- Default initial state `:pending`
- Transitions:
  - `confirm` from `:pending` to `:confirmed`
  - `cancel` from `[:pending, :confirmed]` to `:cancelled`
  - `expire` from `:pending` to `:expired`

Semantic meaning of each state:
- `:pending` — a tentative reservation held until it either confirms before expiry or expires. Only this state can confirm or expire. It participates in the overlap exclusion constraint.
- `:confirmed` — a finalized slot. Still cannot be confirmed again, but can be cancelled. Participates in the overlap exclusion constraint.
- `:cancelled` — revoked by the caller. No longer holds a slot.
- `:expired` — the hold lapsed without confirmation because `expires_at` passed. The slot becomes available again.

```mermaid
stateDiagram-v2
    [*] --> pending : "create -> default :pending"
    pending --> confirmed : "confirm"
    pending --> cancelled : "cancel"
    pending --> expired : "expire"
    confirmed --> cancelled : "cancel"
```

**Diagram sources**
- [booking.ex:45-60](file://lib/ash_desk/booking_domain/booking.ex#L45-L60)

**Section sources**
- [booking.ex:45-60](file://lib/ash_desk/booking_domain/booking.ex#L45-L60)
- [schedule_board_live.ex:140-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L140-L200)

### TimeWindow Helpers and Closure-Based Validation
`TimeWindow` exposes two helpers used as runtime closures in Ash validations:
- `now/0` returns `DateTime.utc_now()`
- `latest_start/0` adds 365 days worth of seconds to `now()`

These closures allow Ash to evaluate the current wall-clock safely inside validations. They are reused by `Booking.create` and `NegotiationOffer.submit_offer`.

```mermaid
flowchart TD
    Start(["Validation context"]) --> Now["Call TimeWindow.now/0"]
    Now --> Later["Call TimeWindow.latest_start/0"]
    Later --> End(["Return DateTime values"])
```

**Diagram sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)

### Create Action: Accepted Attributes and Validations
The `create :create` action accepts:
`facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, `expires_at`.

Validations triggered during `create`:
1. `start_time > TimeWindow.now/0` → message "must be in the future".
2. `start_time <= TimeWindow.latest_start/0` → message "must be within the next 365 days".
3. Closure constraint checking `end_time == start_time + hours * 3600 seconds`; on mismatch raises `{error, field: :end_time, message: "must equal start_time plus hours"}`.
4. Attribute-level constraints defined under `attributes do`:
   - `hours` must be `min: 1, max: 720`
   - `agreed_hourly_rate` and `total_price` must be `min: 0`
   - `cancellation_policy` must be one of `:non_refundable` or `:flexible_24h`
   - `expires_at` defaults to 600 seconds in the future when absent
5. A global `validations do` guard ensures `end_time > start_time` with message "must be after start_time".

After successful persistence, an `after_action` builds and inserts an Oban expire trigger using `AshOban.build_trigger(:expire, scheduled_at: booking.expires_at) |> Oban.insert!()`, returning the saved booking.

```mermaid
flowchart TD
    S(["Create request"]) --> Accept["Accept attributes list"]
    Accept --> V1{"start_time > now?"}
    V1 -->|No| E1["Error: must be in the future"]
    V1 -->|Yes| V2{"start_time <= latest_start?"}
    V2 -->|No| E2["Error: must be within the next 365 days"]
    V2 -->|Yes| V3{"end_time == start_time + hours*3600?"}
    V3 -->|No| E3["Error: must equal start_time plus hours"]
    V3 -->|Yes| Persist["Persist row"]
    Persist --> Trigger["Insert Oban expire trigger"]
    Trigger --> Ok(["Return booking"])
    E1 --> Fail(["Return error"])
    E2 --> Fail
    E3 --> Fail
```

**Diagram sources**
- [booking.ex:120-175](file://lib/ash_desk/booking_domain/booking.ex#L120-L175)

**Section sources**
- [booking.ex:120-175](file://lib/ash_desk/booking_domain/booking.ex#L120-L175)
- [booking.ex:240-288](file://lib/ash_desk/booking_domain/booking.ex#L240-L288)

### Update Actions: confirm, cancel, expire
Three update actions drive state transitions:

- `update :confirm`:
  - Validates `expires_at > TimeWindow.now/0` with message "booking has expired".
  - Calls `transition_state(:confirmed)` through AshStateMachine.
- `update :cancel`:
  - Calls `transition_state(:cancelled)` (allowed from both `:pending` and `:confirmed`).
- `update :expire`:
  - Calls `transition_state(:expired)` (allowed only from `:pending`).

All are guarded by action policies: `confirm` and `cancel` are open (`authorize_if always()`), whereas `expire` is admin-only alongside `create` and `destroy`.

```mermaid
flowchart TD
    C(["update :confirm"]) --> G{"expires_at > now?"}
    G -->|No| CE["Error: booking has expired"]
    G -->|Yes| CS["transition_state(:confirmed)"]
    K(["update :cancel"]) --> CK["transition_state(:cancelled)"]
    X(["update :expire"]) --> XS["transition_state(:expired)"]
```

**Diagram sources**
- [booking.ex:160-195](file://lib/ash_desk/booking_domain/booking.ex#L160-L195)

**Section sources**
- [booking.ex:160-195](file://lib/ash_desk/booking_domain/booking.ex#L160-L195)
- [booking.lifecycle.test:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)

### Read Actions and Destroy
Read actions:
- `read` primary action: enabled with keyset pagination (`keyset?: true, required?: false, paginate_by_default?: false`).
- `booking_status`: selects only `:id, :status, :expires_at` and describes itself as the public status lookup; exposed at `/:id/status`.

Destroy:
- `destroy :destroy` is primary and permitted only for admins.

Both `read` and `booking_status` are publicly readable (`authorize_if always()`); `confirm` and `cancel` are also open per-action policies.

**Section sources**
- [booking.ex:90-200](file://lib/ash_desk/booking_domain/booking.ex#L90-L200)

### Field Policies, Private Fields, and Public Policies
- `field_policies` uses `private_fields :include`, so non-public fields such as `caller_fingerprint` are included in field-policy checks.
- `caller_fingerprint` is protected: `authorize_if actor_attribute_equals(:admin, true)` restricts access to admin actors.
- Catch-all `field_policy :*` uses `authorize_if always()`, allowing other fields to pass.
- Under `policies do`, there is a catch-all entry for `:*` which permits reading for any actor.

Field-level visibility is complemented by attribute declarations where applicable (`public? true/false`, `select_by_default?`, `sensitive?`).

**Section sources**
- [booking.ex:100-120](file://lib/ash_desk/booking_domain/booking.ex#L100-L120)
- [booking.ex:230-288](file://lib/ash_desk/booking_domain/booking.ex#L230-L288)

### Relationship with Facility and References from NegotiationOffer
- `Booking` declares `belongs_to :facility, AshDesk.BookingDomain.Facility`. The underlying PostgreSQL table name is `bookings` and the foreign key is named `bookings_facility_id_fkey` (per the project structure referencing the booking snapshot).
- The `NegotiationOffer` outcome path links to a booking via the `booking_id` column accepted by its `create` and `update` actions, and the `submit_offer/6` contract documents that an agreed offer creates a `:pending` booking for the slot. Thus, `NegotiationOffer` outcomes may reference a created booking row.

```mermaid
erDiagram
  FACILITY {
    uuid id PK
  }
  BOOKING {
    uuid id PK
    datetime utc start_time
    datetime utc end_time
    integer hours
    decimal agreed_hourly_rate
    decimal total_price
    atom cancellation_policy
    string caller_fingerprint
    datetime utc expires_at
    uuid facility_id FK
    enum status
  }
  NEGOTIATION_OFFER {
    uuid id PK
    uuid facility_id FK
    datetime utc start_time
    integer hours
    decimal max_budget
    string caller_fingerprint
    boolean include_flexible_cancellation
    string outcome
    decimal agreed_hourly_rate
    uuid booking_id FK
    boolean counts_as_probe
  }

  FACILITY ||--o{ BOOKING : "has many bookings"
  BOOKING ||--o{ NEGOTIATION_OFFER : "referred by booked slots"
```

**Diagram sources**
- [booking.ex:270-288](file://lib/ash_desk/booking_domain/booking.ex#L270-L288)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)

**Section sources**
- [booking.ex:270-288](file://lib/ash_desk/booking_domain/booking.ex#L270-L288)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)

### Oban Expire Trigger
The `oban do triggers do` block defines a `:expire` trigger:
- `action :expire`
- Scheduler cron `"* * * * *"` (every minute)
- Queue `:default`
- `read_action :read` and `worker_read_action :read`
- `max_attempts 1`
- `default_actor %{admin: true}`
- Custom worker and scheduler modules bound to `ExpireWorker` and `ExpireScheduler`
- `where expr(status == :pending and expires_at <= now())` — only runs for pending bookings whose deadline has passed.

In `create`, each new booking registers a background trigger via `AshOban.build_trigger(:expire, scheduled_at: booking.expires_at) |> Oban.insert!()`. Because the trigger only fires when `status == :pending`, it cannot move a non-pending booking into `:expired`.

**Section sources**
- [booking.ex:85-100](file://lib/ash_desk/booking_domain/booking.ex#L85-L100)
- [booking.ex:170-175](file://lib/ash_desk/booking_domain/booking.ex#L170-L175)

### Live Schedule Board Rendering
`ScheduleBoardLive` mounts and subscribes to the topic `"bookings:changes"` (from the `pub_sub` prefix `"bookings"` with event `"booking_changed"`). On mount it loads facilities and bookings falling within the current UTC day, computes statistics, and maps a `confirmable?` flag based on `status == :pending and expires_at > now`. Broadcasts refresh the board; user-driven confirm/cancel events go through `Ash.get` and `for_update(action, %{}, actor: nil)` before updating.

**Section sources**
- [schedule_board_live.ex:1-120](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L120)
- [booking.ex:195-215](file://lib/ash_desk/booking_domain/booking.ex#L195-L215)

### Practical Examples
Creating, confirming, cancelling, observing, and observing expiration follows these flows:

1. **Create a pending booking**
   - Call the `create` action with the accepted attributes (e.g., `facility_id`, `start_time`, `end_time = start_time + hours*3600`, `hours`, `agreed_hourly_rate`, `total_price`, optional `cancellation_policy` and `caller_fingerprint`). Missing `expires_at` defaults to 600 seconds ahead.
   - Result: a row with `status = :pending` and an Oban expire trigger queued.
2. **Confirm before expiry**
   - Call `update :confirm` on the booking. If `expires_at > now()`, transition moves to `:confirmed`.
3. **Cancel**
   - Call `update :cancel`. Allowed from both `:pending` and `:confirmed`, moving to `:cancelled`.
4. **Observe status**
   - Call `GET /api/json/bookings/:id/status` which returns only `:id`, `:status`, and `:expires_at`.
5. **Observe automatic expiration**
   - When the scheduled run passes the `expires_at` boundary for a pending booking, the Oban job applies `update :expire`, transitioning the booking to `:expired`.
6. **Real-time rendering**
   - `ScheduleBoardLive` picks up `booking_changed` broadcasts and reloads the day's bookings, showing updated status badges and counts.

**Section sources**
- [booking.ex:120-200](file://lib/ash_desk/booking_domain/booking.ex#L120-L200)
- [schedule_board_live.ex:1-120](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L120)
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)

## Dependency Analysis
`Booking` depends on several internal and external components:

- `AshDesk.BookingDomain` — domain aggregator defining resources and default authorization mode.
- `TimeWindow` — shared clock helpers reused across `Booking` and `NegotiationOffer` validations.
- `Facility` — related via `belongs_to` and referenced by `NegotiationOffer` inputs.
- `NegotiationOffer` — may produce bookings upon agreement.
- `Ash.Desk.Repo` — Postgres data layer configured with minimum PG version and extension list.
- Oban (scheduled via `AshOban`) — executes the expire trigger.
- Phoenix Endpoint (PubSub) — broadcasts booking changes.

```mermaid
graph LR
  Booking["Booking"]
  TimeWindow["TimeWindow"]
  Facility["Facility"]
  NegOff["NegotiationOffer"]
  Domain["BookingDomain"]
  Repo["AshDesk.Repo"]
  Oban["Oban"]
  PubSub["Endpoint PubSub"]

  Booking --> TimeWindow
  Booking --> Facility
  NegOff --> Booking
  Domain --> Booking
  Domain --> Facility
  Domain --> NegOff
  Booking --> Repo
  Booking --> Oban
  Booking --> PubSub
```

**Diagram sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [booking_ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

## Performance Considerations
- Keyset pagination on `read` avoids deep-offset scans across large result sets.
- The PostgreSQL exclusion constraint `bookings_no_overlap` uses a GIST index with `EXCLUDE USING gist` and a functional range expression over `facility_id` and `tsrange(start_time, end_time, '[)')` restricted to `(status IN ('pending', 'confirmed'))`. This is indexed at the database level for O(log N) overlap checks.
- Requiring the `btree_gist` extension keeps GiST operations performant.
- The `publish_all` PubSub broadcasting emits lightweight messages; subscribers refresh the board instead of holding long-lived queries.
- The Oban expire trigger runs once per minute with `max_attempts 1` and targets a filtered subset (`status == :pending and expires_at <= now()`), minimizing unnecessary work.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide
Common issues and how to diagnose them:

- **Slot overlaps**
  - Cause: inserting overlapping `:pending` or `:confirmed` bookings for the same facility.
  - Enforcement: the `bookings_no_overlap` exclusion constraint with `tsrange(start_time, end_time, '[)')` under `WHERE (status IN ('pending', 'confirmed'))`.
  - Resolution: adjust `start_time`/`end_time`/`hours` so ranges do not intersect. See the dedicated slot overlap testing for evidence.

- **Expired-confirm rejections**
  - Symptom: calling `update :confirm` returns an error whose message contains "booking has expired".
  - Cause: `validate compare(:expires_at, greater_than: &TimeWindow.now/0)` fails.
  - Fix: confirm before `expires_at`, or create a new booking with a later `expires_at`.

- **Mismatched `end_time` vs `hours`**
  - Symptom: creation fails with the exact field message "must equal start_time plus hours".
  - Cause: closure constraint that requires `end_time == start_time + hours * 3600`.
  - Fix: set `end_time` to match `start_time` advanced by `hours * 3600` seconds.

- **Background expire trigger cannot move a non-pending booking**
  - Symptom: a `:confirmed` or `:cancelled` booking remains unchanged even after `expires_at`.
  - Cause: the trigger's `where` clause filters to `status == :pending`.
  - Explanation: only pending bookings become expired; confirmed or already cancelled rows are excluded from the expire trigger and must be explicitly managed if business rules require otherwise.

**Section sources**
- [booking_ex:60-100](file://lib/ash_desk/booking_domain/booking.ex#L60-L100)
- [booking_ex:120-175](file://lib/ash_desk/booking_domain/booking.ex#L120-L175)
- [booking_ex:160-200](file://lib/ash_desk/booking_domain/booking.ex#L160-L200)
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)

## Conclusion
The `Booking` resource implements a strict, auditable lifecycle through `AshStateMachine`, validated against deterministic clock helpers from `TimeWindow`, enforced at the database through an exclusion constraint, and driven in the background by an Oban expire trigger. Actions are precisely typed, field-level and action-level policies provide least-privilege control, and PubSub ties the backend to a live, interactive schedule board. Understanding these pieces lets you create, confirm, cancel, observe, and reliably reason about the finality of each booking state.

[No sources needed since this section summarizes without analyzing specific files]