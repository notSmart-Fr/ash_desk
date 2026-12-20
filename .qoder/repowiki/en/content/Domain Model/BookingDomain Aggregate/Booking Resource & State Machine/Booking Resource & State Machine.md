# Booking Resource & State Machine

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [test/ash_desk/booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [test/ash_desk_web/booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [test/support/fixtures.ex](file://test/support/fixtures.ex)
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

The `Booking` resource is the central booking entity in the `AshDesk.BookingDomain`. It represents an exclusive time slot at a facility and protects that slot with a strict lifecycle, timestamp-based validations, database-level overlap protection, and an automated expiration process. 

Its responsibilities include:

- Maintaining an explicit booking state machine: pending, confirmed, cancelled, or expired.
- Enforcing that bookings are valid only within a 365-day horizon and that the requested start time is strictly after the current time.
- Guaranteeing that `end_time` is exactly `start_time` plus the requested number of hours.
- Preventing overlapping active bookings for the same facility through a PostgreSQL exclusion constraint.
- Scheduling automatic expiration through AshOban once `expires_at` passes.
- Exposing a public JSON:API status endpoint while keeping pricing and caller-sensitive fields protected.

This document explains the resource definition, its validation chain, transitions, Oban trigger, exclusion constraint, policy surface, and the callers and UI components that depend on it.

## Project Structure

The Booking resource lives under `lib/ash_desk/booking_domain`. Related domain resources and supporting files include:

| Path | Responsibility |
|---|---|
| `lib/ash_desk/booking_domain/booking.ex` | Booking resource, lifecycle, validations, actions, policies, Postgres extensions, and Oban configuration. |
| `lib/ash_desk/booking_domain/time_window.ex` | Current time and latest-start-time helpers used by validations. |
| `lib/ash_desk/booking_domain/facility.ex` | Bookable facility referenced by bookings. |
| `lib/ash_desk/booking_domain/negotiation_offer.ex` | Deterministic negotiation outcome that can create a pending Booking for the same facility and time range. |
| `lib/ash_desk_web/live/schedule_board_live.ex` | LiveView board that reads today's bookings and shows confirm/cancel transitions. |
| `lib/ash_desk_web/ash_json_api_router.ex` | Public router that mounts JSON:API routes for the `AshDesk.BookingDomain`. |
| `priv/repo/migrations/20261219081427_add_booking_domain.exs` | Primary table schema, foreign key, extension creation, and initial exclusion constraint. |
| Tests | Lifecycle, overlap, expiration, and JSON:API tests verifying the contract described here. |

```mermaid
graph TB
    Booking["Booking Resource<br/>booking.ex"] --> TimeWindow["TimeWindow helpers<br/>time_window.ex"]
    Booking --> Facility["Facility Resource<br/>facility.ex"]
    Booking --> NegotiationOffer["Negotiation Offer Resource<br/>negotiation_offer.ex"]
    Booking --> ScheduleBoardLive["Schedule Board LiveView<br/>schedule_board_live.ex"]
    Booking --> ApiRouter["JSON:API Router<br/>ash_json_api_router.ex"]
    Booking --> Migration["Migration<br/>add_booking_domain.exs"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

## Core Components

### Booking Resource Definition

The `Booking` resource declares:

- Domain: `AshDesk.BookingDomain`.
- Data layer: `AshPostgres.DataLayer`.
- Extensions: `AshStateMachine`, `AshJsonApi.Resource`, and `AshOban`.
- Notifier: `Ash.Notifier.PubSub`.
- Authorizer: `Ash.Policy.Authorizer`.

These declarations connect the resource to state management, JSON:API generation, background job scheduling, Pub/Sub notifications, and policy evaluation.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)

### Attribute Summary

The database columns created by the booking migration provide the persistent shape of a booking. The table uses a UUID primary key, `utc_datetime_usec` for timestamps, a `bigint` for hours, `decimal` for pricing values, `text` for cancellation policy and fingerprint, and `uuid` for the facility relationship.

| Attribute | Type | Role | Notes |
|---|---|---|---|
| `id` | UUID | Primary key | Generated by `gen_random_uuid()`. |
| `facility_id` | UUID | Foreign key to `facilities.id` | Identifies the booked space. |
| `start_time` | UTC datetime microsecond | Slot start | Must be strictly after the current time. |
| `end_time` | UTC datetime microsecond | Slot end | Must equal `start_time + hours`. |
| `hours` | Bigint | Duration in whole hours | Used to validate `end_time`; the test suite asserts a 720-hour maximum. |
| `agreed_hourly_rate` | Decimal | Price per hour | Required by the schema. |
| `total_price` | Decimal | Total booking price | Required by the schema. |
| `cancellation_policy` | Text | Cancellation term | Default is `non_refundable`. |
| `caller_fingerprint` | Text | Client identity | Protected by an admin gate. |
| `expires_at` | UTC datetime microsecond | Confirmation deadline | Drives the Oban expire trigger. |
| `status` | Text | Lifecycle state | Default `pending`; managed by `AshStateMachine`. |
| `inserted_at` | UTC datetime microsecond | Creation timestamp | Added automatically. |
| `updated_at` | UTC datetime microsecond | Modification timestamp | Updated automatically. |

The `create` action explicitly accepts `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, and `expires_at`. The `update` actions `confirm` and `cancel` operate primarily on state, while `expire` is invoked by the background worker.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

### Lifecycle State Machine

The `status` attribute carries the semantic meaning of a booking’s stage:

| State | Meaning | Valid incoming transitions |
|---|---|---|
| `pending` | Initial offer has not yet been confirmed; it expires at `expires_at`. | Start state. |
| `confirmed` | The offer was accepted before `expires_at`. | From `pending` via `confirm`. |
| `cancelled` | A pending or confirmed booking was withdrawn. | From `pending` or `confirmed` via `cancel`. |
| `expired` | The pending offer passed `expires_at` without confirmation. | From `pending` via `expire`. |

The state machine starts in `:pending` and supports these transitions:

| Transition | From | To | Validation or behavior |
|---|---|---|---|
| `confirm` | `pending` | `confirmed` | Requires `expires_at > now()`, otherwise rejects with “booking has expired”. |
| `cancel` | `pending`, `confirmed` | `cancelled` | No additional guard beyond actor and policy permissions. |
| `expire` | `pending` | `expired` | Applied by the background worker when `expires_at` passes. |

```mermaid
stateDiagram-v2
    [*] --> Pending : "initial"
    Pending --> Confirmed : "confirm"
    Pending --> Cancelled : "cancel"
    Pending --> Expired : "expire"
    Confirmed --> Cancelled : "cancel"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

## Architecture Overview

```mermaid
graph TB
    Client["External Caller<br/>Agent or client"] --> JsonApi["JSON:API Router<br/>ash_json_api_router.ex"]
    JsonApi --> BookingResource["Booking Resource<br/>booking.ex"]
    Client --> LiveBoard["Schedule Board LiveView<br/>schedule_board_live.ex"]
    Negotiation["Negotiation Offer<br/>negotiation_offer.ex"] --> BookingResource
    BookingResource --> FacilityResource["Facility Resource<br/>facility.ex"]
    BookingResource --> ObanJob["Oban Worker<br/>ExpireWorker"]
    ObanJob --> BookingResource
    BookingResource --> Database["PostgreSQL<br/>bookings, facilities, negotiation_offers"]
    BookingResource --> StateMachine["AshStateMachine<br/>status"]
    BookingResource --> Policy["Policy Authorizer"]
    BookingResource --> PubSub["PubSub Notification"]
```

**Diagram sources**
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)

## Detailed Component Analysis

### Create Action Validations

The `create` action accepts the core booking fields and runs three main validations before inserting a row:

1. **Future start time.** `start_time` must be strictly greater than `TimeWindow.now/0`, which returns the current UTC time. Failure produces the message “must be in the future”.
2. **365-day horizon.** `start_time` must be less than or equal to `TimeWindow.latest_start/0`, calculated as the current time plus 365 days in seconds. Failure produces the message “must be within the next 365 days”.
3. **Hour-consistent end time.** A closure-based validation reads `start_time`, `hours`, and `end_time` from the changeset. If any required value is `nil`, or if `end_time` equals `start_time + hours * 3600` seconds, the validation succeeds. Otherwise it returns `{error, field: :end_time, message: "must equal start_time plus hours"}`.

The test suite also asserts that a `hours` value beyond 720 is rejected, indicating a broader capacity constraint evaluated during booking creation.

```mermaid
flowchart TD
    Start(["Create Booking"]) --> ValidateStart["Validate start_time > now()"]
    ValidateStart --> StartFuture{"Start time is future?"}
    StartFuture -->|No| RejectFuture["Reject: must be in the future"]
    StartFuture -->|Yes| ValidateHorizon["Validate start_time <= 365-day horizon"]
    ValidateHorizon --> HorizonOK{"Within 365 days?"}
    HorizonOK -->|No| RejectHorizon["Reject: must be within the next 365 days"]
    HorizonOK -->|Yes| ValidateEnd["Validate end_time == start_time + hours"]
    ValidateEnd --> EndMatch{"end_time matches hours?"}
    EndMatch -->|No| RejectEnd["Reject: end_time must equal start_time plus hours"]
    EndMatch -->|Yes| InsertBooking["Insert booking"]
    InsertBooking --> ScheduleTrigger["Schedule Oban expire trigger at expires_at"]
    ScheduleTrigger --> Success(["Pending booking created"])
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

After insertion, the `after_action` change builds an AshOban trigger named `:expire` with `scheduled_at: booking.expires_at` and inserts it into Oban. This means every successful booking creation enqueues automatic expiration work at the booking’s `expires_at`.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

### Confirm Update Action

The `confirm` update action guards against late confirmation:

- It validates that `expires_at > TimeWindow.now/0`.
- If the check fails, it rejects with the message “booking has expired”.
- On success, it transitions `status` to `:confirmed`.

This makes confirmation possible only while the offer is still valid, even though a previously created `pending` booking remains readable afterward.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

### Cancel Update Action

The `cancel` update action applies no extra numeric guard beyond access control. It allows both `pending` and `confirmed` bookings to move to `:cancelled`. Test evidence shows that cancellation remains available for a past-due pending booking as well.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

### Expire Update Action

The `expire` update action performs `transition_state(:expired)` and exists primarily for the Oban background worker. Its description states that it expires a pending booking whose `expires_at` has passed. Although the action does not itself assert `expires_at <= now()`, the scheduled trigger condition filters eligible records before execution, and tests verify that only past-due pending bookings are considered.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)

### Background Expiration Trigger

The `oban` block defines a single trigger:

| Configuration | Value |
|---|---|
| Trigger name | `:expire` |
| Action | `:expire` |
| Scheduler cron | `"* * * * *"` |
| Queue | `default` |
| Read action | `read` |
| Worker read action | `read` |
| Max attempts | `1` |
| Default actor | `%{admin: true}` |
| Worker module | `AshDesk.BookingDomain.Booking.ExpireWorker` |
| Scheduler module | `AshDesk.BookingDomain.Booking.ExpireScheduler` |
| Selection filter | `expr(status == :pending and expires_at <= now())` |

Each successful booking creation enqueues one `:expire` job at `expires_at`. When a job runs, it triggers the `:expire` action for that booking. Tests verify:

- Creating a pending booking enqueues exactly one job.
- Performing the job sets the booking’s status to `expired`.
- Only past-due pending bookings match the scheduler filter.
- Confirmed, cancelled, and future-pending bookings are not expired.
- Successful scheduling runs report zero failures and at least one success.

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Booking as "Booking.create"
    participant Repo as "Database"
    participant Oban as "Oban"
    participant Scheduler as "ExpireScheduler"
    participant Worker as "ExpireWorker"
    participant Status as "Booking.expire"

    Caller->>Booking: "Create booking with expires_at"
    Booking->>Repo: "Insert booking"
    Repo-->>Booking: "Inserted record"
    Booking->>Oban: "Build and insert expire trigger at expires_at"
    Note over Oban: "One job per booking"
    Oban-->>Booking: "Enqueued"
    Scheduler->>Scheduler: "Run '* * * * *'"
    Scheduler->>Status: "Select pending bookings with expires_at <= now()"
    Status->>Worker: "Invoke expire action"
    Worker->>Repo: "Update status to expired"
    Repo-->>Worker: "Success"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)

### Postgres Exclusion Constraint

The `postgres do` block enables two custom statements:

1. `btree_gist_extension`: creates and drops the `btree_gist` extension.
2. `bookings_no_overlap`: after the `bookings` table exists, adds an exclusion constraint using `gist`.

The constraint expression compares:

| Column | Operator |
|---|---|
| `facility_id` | `WITH =` |
| `tsrange(start_time, end_time, '[)')` | `WITH &&` |

The `WHERE` clause limits protection to rows where `status IN ('pending', 'confirmed')`. Because the time range is half-open `[start_time, end_time)`, adjacent bookings ending and starting at the same instant are allowed, but genuinely overlapping intervals on the same facility are rejected.

The mapped error comes from `exclusion_constraint_names`:

- Key: `:facility_id`
- Constraint: `"bookings_no_overlap"`
- Message: `"that time slot is already booked for this facility"`

Tests confirm:

- Overlapping pending bookings on the same facility fail with the mapped message.
- Adjacent bookings succeed because of the half-open range.
- Confirmed bookings continue blocking overlaps.
- Cancelled bookings free the slot.
- Overlaps across different facilities succeed.

If the `btree_gist` extension is missing, the extension statement and constraint creation will fail during migration. That is the appropriate place to diagnose the problem, since the application itself does not redefine the extension elsewhere.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [test/ash_desk/booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)

### Field Policies and Public-Read Policy

`field_policies` define which attributes are exposed by default and how sensitive data is protected:

- `private_fields :include` ensures private fields participate in field-policy evaluation.
- `field_policy :caller_fingerprint` allows access only when the actor has `admin: true`.
- `field_policy :*` allows all other attributes unless a more specific policy blocks them.

The JSON:API `booking_status` read action further restricts output to `[:id, :status, :expires_at]` through `prepare build(select: ...)`. Test coverage verifies that:

- The response contains only `id`, `type`, `attributes.status`, and `attributes.expires_at`.
- `min_acceptable_rate`, `caller_fingerprint`, and `total_price` are absent from the status response.
- Confirmed, cancelled, and expired statuses remain publicly readable.
- An unknown ID returns a 404 with an errors payload.

The general `policies` block grants unrestricted read access to the `:read` action. Therefore, `:read` is public, while field policies protect sensitive attributes and the JSON:API routing controls narrow visibility per action.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk_web/booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)

### JSON:API Routes

The `json_api` block registers:

| Method | Route | Action | Behavior |
|---|---|---|---|
| GET | `/api/bookings/:id/status` | `booking_status` | Returns `id`, `status`, and `expires_at`. |
| PATCH | `/api/bookings/:id/confirm` | `confirm` | Confirms a non-expired pending booking. |
| PATCH | `/api/bookings/:id/cancel` | `cancel` | Cancels a pending or confirmed booking. |

The base route is `/bookings`.

#### Status Lookup

Request:

```http
GET /api/bookings/:id/status
```

Response body structure:

| Field | Type | Meaning |
|---|---|---|
| `data.id` | string | Booking UUID. |
| `data.type` | string | Always `booking`. |
| `data.attributes.status` | string | `pending`, `confirmed`, `cancelled`, or `expired`. |
| `data.attributes.expires_at` | ISO datetime string | Confirmation deadline. |

#### Confirmation Request

```http
PATCH /api/bookings/:id/confirm
```

A successful response reflects a transition to `confirmed`. Requests after `expires_at` produce an error containing “booking has expired”.

#### Cancellation Request

```http
PATCH /api/bookings/:id/cancel
```

A successful response reflects a transition to `cancelled`.

All routes are mounted by `AshJsonApi.Router` for `AshDesk.BookingDomain`.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [test/ash_desk_web/booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)

### Relationship to Facility

`facility_id` is a non-null UUID column referencing `facilities.id` through the `bookings_facility_id_fkey` foreign key. This means:

- A booking cannot exist without a valid facility.
- The overlap constraint compares `facility_id`, so collisions are scoped to one facility.
- Facilities determine capacity, rates, tier requirements, and cancellation terms used by higher-layer domain logic.

```mermaid
erDiagram
  FACILITY {
    uuid id PK
  }
  BOOKING {
    uuid id PK
    text status
    datetime start_time
    datetime end_time
    bigint hours
    decimal agreed_hourly_rate
    decimal total_price
    text cancellation_policy
    text caller_fingerprint
    datetime expires_at
    uuid facility_id FK
    datetime inserted_at
    datetime updated_at
  }
  FACILITY ||--o{ BOOKING : "bookings.facility_id references"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

### Reference by NegotiationOffer Outcomes

`NegotiationOffer.submit_offer/6` can result in an `:agreed` outcome that creates a pending Booking for the same facility and time range. The negotiation module depends on `Booking` directly and treats `caller_fingerprint`, `facility_id`, `start_time`, and `hours` as important coordination fields. The `negotiation_offers` table includes `booking_id`, and the migration creates a unique index on `(caller_fingerprint, facility_id, start_time, hours)` to prevent duplicate probing attempts for identical slot parameters.

The negotiation layer therefore participates in the same temporal and facility scoping rules as direct Booking creation. Any slot conflict returned to a caller is expressed through negotiation-specific messages rather than raw database constraint details.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

### Reference by the LiveView Board

`AshDeskWeb.ScheduleBoardLive` subscribes to PubSub and reloads when a booking change event arrives. It:

- Reads all facilities.
- Reads bookings overlapping the current UTC day.
- Sorts by `start_time` then `end_time`.
- Computes `confirmable?` as `status == :pending and expires_at > now()`.
- Groups bookings by `facility_id`.
- Counts active, pending, and confirmed bookings.

This makes the board a real-time consumer of the lifecycle defined by `Booking`. It does not directly call `confirm` or `cancel` internally; those events bubble through UI event handlers that invoke `for_update(:confirm, ...)` and `for_update(:cancel, ...)`.

**Section sources**
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)

## Dependency Analysis

```mermaid
graph LR
    TimeWindow["TimeWindow.now / latest_start"] --> Create["Booking.create"]
    Create --> State["AshStateMachine status"]
    Create --> Oban["Oban :expire trigger"]
    Oban --> Expire["Booking.expire"]
    Confirm["Booking.confirm"] --> State
    Cancel["Booking.cancel"] --> State
    ExpiryFilter["status == pending<br/>and expires_at <= now()"] --> Oban
    Constraint["bookings_no_overlap<br/>btree_gist"] --> Create
    Negotiation["NegotiationOffer.submit_offer"] --> Create
    Board["ScheduleBoardLive"] --> Create
    Board --> Confirm
    Board --> Cancel
    API["AshJsonApiRouter"] --> Create
    API --> Confirm
    API --> Cancel
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)

Key relationships:

| Consumer | Depends On | Reason |
|---|---|---|
| `Booking.create` | `TimeWindow` | Current time and 365-day horizon. |
| `Booking.create` | `AshOban` | Enqueues the expire trigger. |
| `Bookings.expire` | `AshStateMachine` | Applies the final state transition. |
| Postgres | `btree_gist` | Enables exclusion constraint. |
| `NegotiationOffer` | `Booking` | Creates a pending booking on agreement. |
| `ScheduleBoardLive` | `Booking.read` | Renders today’s schedule. |
| `AshJsonApiRouter` | `Booking` actions | Exposes status, confirm, cancel. |

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)

## Performance Considerations

The most important performance characteristics are database-enforced and runtime-scoped:

- The PostgreSQL exclusion constraint prevents overlap checks from becoming application-level N+N comparisons.
- The `WHERE (status IN ('pending', 'confirmed'))` clause narrows overlap detection to active rows.
- `TimeWindow` uses UTC `DateTime` arithmetic, which avoids timezone conversion overhead at each validation call.
- The Oban scheduler runs every minute and selects only matching pending, overdue rows.
- The JSON:API status action projects only three columns, minimizing payload size.
- The LiveView board filters by the current UTC day and sorts by booking start and end times.

For high-volume scenarios, consider:

- Verifying that Postgres indexes support the `facility_id` equality and `status` filter patterns.
- Monitoring Oban queue depth under heavy booking creation load.
- Keeping projections focused; the `booking_status` action already avoids returning pricing and fingerprint fields.
- Avoiding unnecessary refreshes on the LiveView board, since it reacts to PubSub broadcasts rather than polling.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Slot Overlap Rejected

**Symptom:** A new booking fails with the message “that time slot is already booked for this facility”.

**Cause:** The `bookings_no_overlap` constraint detected overlapping `tsrange(start_time, end_time, '[)')` for the same `facility_id` on a pending or confirmed booking.

**Resolution steps:**

1. Verify the proposed slot does not truly overlap existing `pending` or `confirmed` ranges.
2. Remember that the half-open range allows a new booking to start exactly when another ends.
3. Confirm that conflicting records are not `cancelled` or `expired`, since those rows are excluded by the constraint’s `WHERE` clause.
4. If constraints appear inconsistent, run migrations so the extension and constraint exist.

**Section sources**
- [test/ash_desk/booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

### Confirmation Rejected Because the Booking Has Expired

**Symptom:** Confirming a pending booking fails with “booking has expired”.

**Cause:** The `confirm` action requires `expires_at > now()`.

**Resolution steps:**

1. Check `expires_at` versus the current UTC time.
2. If the offer should have remained open, inspect the creation path and why `expires_at` was set earlier.
3. Use `cancel` instead when the opportunity has closed.
4. Remember that cancellation remains permitted even after expiration.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

### Mismatched end_time vs hours

**Symptom:** Creation fails with an error containing “must equal start_time plus hours”.

**Cause:** The closure-based validation computed `start_time + hours * 3600` seconds and compared it to `end_time`.

**Resolution steps:**

1. Recompute `end_time` as `start_time + hours * 3600`.
2. Ensure precision is consistent with microsecond timestamps.
3. Review whether `hours` changed after initial parameter construction.
4. Keep in mind that the test suite treats 721 hours as invalid, so respect the 720-hour ceiling implied by the failing assertion.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)

### Missing btree_gist Extension

**Symptom:** Migration or constraint creation fails during schema synchronization.

**Cause:** The exclusion constraint uses `EXCLUDE USING gist` and requires the `btree_gist` Postgres extension.

**Resolution steps:**

1. Apply migrations so the extension is created.
2. If rollbacks occurred, ensure the rollback path restores clean state.
3. Do not rely on an external database setup script to recreate the extension independently; the booking domain defines both the up and down statements.
4. After restoring the extension, re-run migration synchronization.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)

### Expired Trigger Behavior Is Not Visible

**Symptom:** A pending booking does not become `expired`.

**Resolution steps:**

1. Confirm that the booking’s `status` is `pending`.
2. Confirm that `expires_at` is in the past.
3. Confirm that an Oban worker process is running, because the scheduler only selects jobs for a live worker environment.
4. Inspect queued jobs for `AshDesk.BookingDomain.Booking.ExpireWorker`.
5. Inspect scheduler results for the `:expire` trigger.
6. Verify that `max_attempts` is `1` and that the job selection expression matches only pending, overdue bookings.
7. Use the expiration test helpers to reproduce whether the job would schedule and run successfully.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)

## Conclusion

The `Booking` resource combines application-level validations, a declarative state machine, a database-enforced overlap constraint, and an automated expiration pipeline. Together, these pieces ensure that:

- Only future slots within a 365-day horizon can be booked.
- `end_time` remains mathematically consistent with `hours`.
- Active bookings cannot overlap for the same facility.
- Pending offers expire automatically after `expires_at`.
- Confirmation is rejected after expiry, while cancellation remains available.
- The JSON:API exposes only safe fields for public consumption.
- The negotiation flow and LiveView board share a consistent view of bookings.

When problems arise, the failure paths point clearly to timing windows, end-time consistency, database constraints, extension availability, or background worker readiness. Treating each symptom area separately usually isolates the cause quickly, because the resource’s constraints are explicit and well tested.