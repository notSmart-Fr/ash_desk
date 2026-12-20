# Lifecycle Routes (`confirm`, `cancel`)

<cite>
**Referenced Files in This Document**   
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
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
This document describes the two custom JSON:API lifecycle routes exposed for bookings:

- `PATCH /api/json/bookings/:id/confirm`
- `PATCH /api/json/bookings/:id/cancel`

Both routes are registered through the resource-level JSON:API configuration, but their business behavior is defined by Ash resources. The confirm route enforces a runtime-expiry check and then transitions a pending booking to confirmed. The cancel route invokes a state transition that succeeds from either pending or confirmed. Both transitions are published through `Ash.Notifier.PubSub`, which allows other subscribers such as the Live schedule board to refresh automatically.

## Project Structure
The routing chain relevant to these routes is short:

| Layer | File | Responsibility |
|---|---|---|
| JSON:API router | `ash_json_api_router.ex` | Registers `AshDesk.BookingDomain` under `/api` with an OpenAPI mount point. |
| Resource declaration | `booking.ex` | Declares `json_api.routes`, both custom `patch` actions, validations, transitions, and notifiers. |
| Time helpers | `time_window.ex` | Supplies `now/0` and `latest_start/0` evaluated at runtime. |
| Live board | `schedule_board_live.ex` | Subscribes to booking changes and re-mounts after broadcast events. |
| Behavior evidence | `booking_lifecycle_test.exs`, `booking_expiration_test.exs`, `booking_status_api_test.exs` | Demonstrates the expected error messages, status transitions, and endpoint output. |

```mermaid
graph TB
    Client["HTTP client"] --> Router["AshJsonApiRouter<br/>domains: BookingDomain"]
    Router --> Confirm["Update :confirm<br/>route: /bookings/:id/confirm"]
    Router --> Cancel["Update :cancel<br/>route: /bookings/:id/cancel"]
    Confirm --> Validate["compare(expires_at) against TimeWindow.now/0"]
    Validate --> StateConfirm{"Transition from :pending?"}
    StateConfirm -->|Yes| StoreConfirmed["Write status = confirmed"]
    StateConfirm -->|No| TransitionError["AshStateMachine policy error"]
    Cancel --> StateCancel{"Transition from :pending or :confirmed?"}
    StateCancel -->|Yes| StoreCancelled["Write status = cancelled"]
    StateCancel -->|No| TransitionError
    StoreConfirmed --> PubSub["Ash.Notifier.PubSub"]
    StoreCancelled --> PubSub
    PubSub --> Board["ScheduleBoardLive<br/>subscribe: bookings:changes"]
```

**Diagram sources**
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking.ex:22-34](file://lib/ash_desk/booking_domain/booking.ex#L22-L34)
- [booking.ex:110-136](file://lib/ash_desk/booking_domain/booking.ex#L110-L136)
- [schedule_board_live.ex:24-34](file://lib/ash_desk_web/live/schedule_board_live.ex#L24-L34)

**Section sources**
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking.ex:1-58](file://lib/ash_desk/booking_domain/booking.ex#L1-L58)

## Core Components
The relevant pieces live in one resource plus a small time module:

- The `Booking` resource declares `extensions: [AshStateMachine, AshJsonApi.Resource, AshOban]` and `notifiers: [Ash.Notifier.PubSub]`.
- Its `json_api.routes` section sets the base path `/bookings` and registers `get :booking_status`, `patch :confirm`, and `patch :cancel`.
- The state machine defines three transitions: `:confirm` (pending → confirmed), `:cancel` (pending or confirmed → cancelled), and `:expire` (pending → expired).
- The `update :confirm` action validates that `expires_at` is strictly greater than `TimeWindow.now/0` and returns `message "booking has expired"` on failure before applying `transition_state(:confirmed)`.
- The `update :cancel` action unconditionally applies `transition_state(:cancelled)`.
- `TimeWindow.now/0` returns current UTC time, and `TimeWindow.latest_start/0` adds the horizon constant `@horizon_seconds = 365 * 86_400` seconds to it.

**Section sources**
- [booking.ex:1-58](file://lib/ash_desk/booking_domain/booking.ex#L1-L58)
- [booking.ex:110-143](file://lib/ash_desk/booking_domain/booking.ex#L110-L143)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Architecture Overview
Both endpoints enter through AshJSON API, execute the declared update action, run validations, invoke the transition helper, persist the new status, and publish the change via PubSub.

```mermaid
sequenceDiagram
    participant Client as "HTTP client"
    participant Router as "AshJsonApiRouter"
    participant Action as "Booking update action"
    participant Validation as "compare validation"
    participant Machine as "AshStateMachine"
    participant Repo as "PostgreSQL"
    participant Bus as "Ash.Notifier.PubSub"
    participant Board as "ScheduleBoardLive"

    Client->>Router: PATCH /api/bookings/:id/confirm
    Router->>Action: Dispatch :confirm
    Action->>Validation: compare(expires_at > TimeWindow.now/0)
    Validation-->>Action: ok or error "booking has expired"
    Action->>Machine: transition_state(:confirmed)
    Machine-->>Repo: Update status when allowed
    Repo-->>Bus: Publish booking_changed event
    Bus->>Board: Broadcast over topic bookings:changes
    Board->>Board: load_board() and re-mount
    Board-->>Client: Refreshed schedule view
```

**Diagram sources**
- [booking.ex:110-136](file://lib/ash_desk/booking_domain/booking.ex#L110-L136)
- [schedule_board_live.ex:24-34](file://lib/ash_desk_web/live/schedule_board_live.ex#L24-L34)

## Detailed Component Analysis

### Confirm route
The confirm route maps to `patch :confirm, route: "/:id/confirm"`. Its definition contains two important parts:

1. A validation using `compare(:expires_at, greater_than: &TimeWindow.now/0)` with message `"booking has expired"`.
2. A change calling `transition_state(:confirmed)`.

The time comparison uses a remote function capture, so `TimeWindow.now/0` runs at validation time rather than during parameter parsing. The effective rule is that `expires_at` must be strictly greater than the server’s current UTC time. When this fails, the action does not reach the state transition.

After the validation passes, `transition_state(:confirmed)` consults the state machine. The `:confirm` transition is declared only from `:pending` to `:confirmed`. Consequently, attempting confirmation while the booking already has status `cancelled` or `expired` is rejected by the state machine as a transition policy/validation error rather than silently succeeding.

#### Confirm request flow

```mermaid
flowchart TD
    Start(["PATCH /bookings/:id/confirm"]) --> Load["Load booking by id"]
    Load --> CheckExpiry{"expires_at > TimeWindow.now/0 ?"}
    CheckExpiry -->|No| Expired["Return 422:<br/>booking has expired"]
    CheckExpiry -->|Yes| CheckState{"Current status is :pending?"}
    CheckState -->|No| PolicyError["AshStateMachine transition error<br/>status is not :pending"]
    CheckState -->|Yes| Apply["Apply transition_state(:confirmed)"]
    Apply --> Persist["Persist updated status"]
    Persist --> Publish["Publish PubSub event"]
    Publish --> Done(["Success response"])
```

**Diagram sources**
- [booking.ex:110-127](file://lib/ash_desk/booking_domain/booking.ex#L110-L127)

The following table summarizes how different inputs are handled according to the resource implementation and tests:

| Input scenario | Validation result | State machine result | Expected outcome |
|---|---|---|---|
| Pending booking before expiry | Pass | Allowed | Status becomes `confirmed` |
| Pending booking whose `expires_at <= now()` | Fail | Not reached | Response includes `booking has expired`; status remains unchanged |
| Confirmed or cancelled booking | N/A | Rejects because `from` is not `:pending` | Transition policy/validation error; no silent success |
| Expired booking | Fail or reaches rejection depending on exact timing | Rejected when already non-pending | Error returned instead of successful confirmation |

**Section sources**
- [booking.ex:22-34](file://lib/ash_desk/booking_domain/booking.ex#L22-L34)
- [booking.ex:110-127](file://lib/ash_desk/booking_domain/booking.ex#L110-L127)
- [booking_lifecycle_test.exs:130-170](file://test/ash_desk/booking_lifecycle_test.exs#L130-L170)

### Cancel route
The cancel route maps to `patch :cancel, route: "/:id/cancel"`. It is defined as `update :cancel` containing only `change transition_state(:cancelled)`. There is no independent expiry validation in this action.

Its behavior depends entirely on the declared transition:

- `transition :cancel, from: [:pending, :confirmed], to :cancelled` permits cancellation from pending or confirmed.
- If the current status is `expired`, the transition is not allowed, and AshStateMachine rejects it.

Because the action does not perform its own checks beyond the transition helper, a caller cannot assume that every status accepts cancellation. The safest expectation is that cancellation succeeds only from `:pending` or `:confirmed`.

#### Cancel decision logic

```mermaid
flowchart TD
    Start(["PATCH /bookings/:id/cancel"]) --> Load["Load booking by id"]
    Load --> Transition["Invoke transition_state(:cancelled)"]
    Transition --> Allowed{"Status is :pending or :confirmed?"}
    Allowed -->|Yes| Persist["Persist status = cancelled"]
    Persist --> Publish["Publish PubSub event"]
    Publish --> Success(["200-like success response"])
    Allowed -->|No| PolicyError["AshStateMachine transition rejection"]
    PolicyError --> Fail(["Policy/error response"])
```

**Diagram sources**
- [booking.ex:129-132](file://lib/ash_desk/booking_domain/booking.ex#L129-L132)

**Section sources**
- [booking.ex:129-132](file://lib/ash_desk/booking_domain/booking.ex#L129-L132)
- [booking_lifecycle_test.exs:88-108](file://test/ash_desk/booking_lifecycle_test.exs#L88-L108)

### Interaction with `TimeWindow.now/0` and `TimeWindow.latest_start/0`
`TimeWindow` is intentionally small and explicit:

- `now/0` returns `DateTime.utc_now()`.
- `latest_start/0` adds `@horizon_seconds`, where `@horizon_seconds = 365 * 86_400`, to the current time.
- The module documentation states these are kept as remote captures so Ash validations can evaluate them at runtime.

Because the confirm route captures `&TimeWindow.now/0` inside a `compare` validation, the wall-clock comparison occurs during validation execution. It is not captured at request-parse time or compiled time. The same approach is used by booking creation for `start_time`: it must be in the future and within the next 365 days. Tests assert those creation windows as well as the confirmation window, including that confirmation fails when `expires_at` is in the past and that cancellation remains available afterward.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:84-108](file://lib/ash_desk/booking_domain/booking.ex#L84-L108)
- [booking_lifecycle_test.exs:26-55](file://test/ash_desk/booking_lifecycle_test.exs#L26-L55)
- [booking_lifecycle_test.exs:130-170](file://test/ash_desk/booking_lifecycle_test.exs#L130-L170)

### Public status endpoint related to lifecycle
Although not one of the two lifecycle routes documented here, the `GET /api/bookings/:id/status` route exists specifically so clients can observe `id`, `status`, and `expires_at`. Tests verify:

- It returns exactly `expires_at` and `status`.
- It reflects confirmed, cancelled, and expired statuses after transitions.
- It returns a JSON errors body for unknown identifiers.

This endpoint complements the lifecycle routes by allowing clients to poll or refresh visible lifecycle data.

**Section sources**
- [booking.ex:22-34](file://lib/ash_desk/booking_domain/booking.ex#L22-L34)
- [booking.ex:86-92](file://lib/ash_desk/booking_domain/booking.ex#L86-L92)
- [booking_status_api_test.exs:13-39](file://test/ash_desk_web/booking_status_api_test.exs#L13-L39)
- [booking_status_api_test.exs:41-81](file://test/ash_desk_web/booking_status_api_test.exs#L41-L81)

## Dependency Analysis
The runtime dependencies form a narrow chain:

| Dependency | Role | Location |
|---|---|---|
| `AshJsonApi.Router` | Discovers `:confirm` and `:cancel` routes for `BookingDomain` | `ash_json_api_router.ex` |
| `update :confirm` | Runs expiry validation and confirms | `booking.ex` |
| `update :cancel` | Cancels when the transition allows it | `booking.ex` |
| `AshStateMachine` | Validates permitted transitions | `booking.ex` |
| `TimeWindow.now/0` | Runtime UTC clock used in validations | `time_window.ex` |
| `Ash.Notifier.PubSub` | Publishes resource changes | `booking.ex` |
| `ScheduleBoardLive` | Subscribes and re-mounts on changes | `schedule_board_live.ex` |
| Booking tests | Assert error messages and transitions | `booking_lifecycle_test.exs`, `booking_expiration_test.exs` |

```mermaid
graph LR
    Confirm["update :confirm"] --> Compare["compare validation"]
    Confirm --> MachineConfirm["AshStateMachine :confirm"]
    Cancel["update :cancel"] --> MachineCancel["AshStateMachine :cancel"]
    Compare --> Window["TimeWindow.now/0"]
    MachineConfirm --> Persist["Repository"]
    MachineCancel --> Persist
    Persist --> Notifier["Ash.Notifier.PubSub"]
    Notifier --> Board["ScheduleBoardLive"]
```

**Diagram sources**
- [booking.ex:22-34](file://lib/ash_desk/booking_domain/booking.ex#L22-L34)
- [booking.ex:110-136](file://lib/ash_desk/booking_domain/booking.ex#L110-L136)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [schedule_board_live.ex:24-34](file://lib/ash_desk_web/live/schedule_board_live.ex#L24-L34)

## Performance Considerations
The most performance-sensitive part of this workflow is the runtime clock evaluation inside each confirm attempt. Because `TimeWindow.now/0` performs a system time lookup during validation, each PATCH request performs one additional call to obtain the current UTC time. This is inexpensive compared with database round trips, but callers should avoid excessive retry loops without backoff.

State-machine rejection also short-circuits unnecessary persistence work: an invalid transition produces a policy/validation error before any persistent write intended to succeed. The confirm validation similarly rejects early when the offer has expired, preventing wasted transition attempts.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Common confirm errors
| Symptom | Likely cause | Where to look |
|---|---|---|
| Response includes `booking has expired` | `expires_at <= TimeWindow.now/0` at execution time | `update :confirm` validation |
| State change did not occur even though payload looks valid | Current status was not `:pending` | `transition :confirm` rule |
| Confirmation appears immediate despite near-boundary `expires_at` | Clock drift between client and server; comparison uses server wall clock | `TimeWindow.now/0` usage |

### Common cancel errors
| Symptom | Likely cause | Where to look |
|---|---|---|
| Cancellation fails for an `expired` booking | The `:cancel` transition only allows `:pending` and `:confirmed` | `transition :cancel` rule |
| Cancellation succeeds unexpectedly on unrelated statuses | Verify actual current status before calling; read through the status endpoint | Status test expectations |

### How to reproduce and observe lifecycle behavior
Use direct HTTP calls equivalent to these patterns. Replace placeholders with real values and adjust timestamps accordingly.

1. **Confirm a pending booking before its expiry**
   - Call `PATCH /api/bookings/{id}/confirm`.
   - Expected behavior: validation passes and `status` becomes `confirmed`.
   - Reference: [booking_lifecycle_test.exs:168-170](file://test/ash_desk/booking_lifecycle_test.exs#L168-L170)

2. **Cancel a confirmed booking**
   - First confirm the booking.
   - Then call `PATCH /api/bookings/{id}/cancel`.
   - Expected behavior: `status` becomes `cancelled`.
   - Reference: [booking_lifecycle_test.exs:88-108](file://test/ash_desk/booking_lifecycle_test.exs#L88-L108)

3. **Attempt to confirm an already-cancelled booking**
   - Set the booking to `cancelled` first.
   - Call `PATCH /api/bookings/{id}/confirm`.
   - Expected behavior: AshStateMachine rejects because `:confirm` only allows `from: :pending`. No silent success occurs.
   - Reference: [booking.ex:40-47](file://lib/ash_desk/booking_domain/booking.ex#L40-L47)

4. **Confirm an expired booking**
   - Create or prepare a booking whose `expires_at` is in the past relative to server time.
   - Call `PATCH /api/bookings/{id}/confirm`.
   - Expected error message: `booking has expired`.
   - Status must remain `pending`.
   - Reference: [booking_lifecycle_test.exs:141-161](file://test/ash_desk/booking_lifecycle_test.exs#L141-L161)

### Observing the broadcast that refreshes the board
The resource declares `notifiers: [Ash.Notifier.PubSub]`. After a successful transition, the Live schedule board receives `handle_info` for the booking change and calls `load_board(socket)`, which reloads facilities, active bookings, per-fility counts, and summary statistics.

**Section sources**
- [booking.ex:12-22](file://lib/ash_desk/booking_domain/booking.ex#L12-L22)
- [schedule_board_live.ex:24-52](file://lib/ash_desk_web/live/schedule_board_live.ex#L24-L52)
- [booking_lifecycle_test.exs:130-170](file://test/ash_desk/booking_lifecycle_test.exs#L130-L170)

## Conclusion
The two custom lifecycle routes expose a compact but carefully guarded state machine:

- `PATCH /api/bookings/:id/confirm` enforces a runtime expiration guard and applies `transition_state(:confirmed)` only for eligible pending bookings. Attempting confirmation on an already-cancelled or expired booking raises a state-machine policy/validation error instead of silently changing anything.
- `PATCH /api/bookings/:id/cancel` delegates all legality checks to `transition_state(:cancelled)`, which succeeds only from `:pending` or `:confirmed`.
- Time windows come from `TimeWindow.now/0` and `TimeWindow.latest_start/0`, which are remote captures evaluated at execution time against the server clock.
- `Ash.Notifier.PubSub` delivers state changes to observers such as the Live schedule board, ensuring that external UIs react without requiring the client to re-issue the same mutation.

Clients should treat the confirm endpoint’s `booking has expired` message and the state-machine transition errors as authoritative signals rather than assumptions based solely on input payloads. The tests provide concrete evidence for each expected condition and error pathway.