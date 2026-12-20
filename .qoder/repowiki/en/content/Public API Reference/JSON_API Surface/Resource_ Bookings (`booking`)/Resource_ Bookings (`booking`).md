# Resource: Bookings (`booking`)

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [application.ex](file://lib/ash_desk/application.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Project Structure](#project-structure)
3. [Core Components](#core-components)
4. [Architecture Overview](#architecture-overview)
5. [Endpoint Reference](#endpoint-reference)
6. [Request Validation and Error Payloads](#request-validation-and-error-payloads)
7. [State Machine Transitions](#state-machine-transitions)
8. [Expiration Trigger](#expiration-trigger)
9. [Query Parameters and Pagination](#query-parameters-and-pagination)
10. [Performance Considerations](#performance-considerations)
11. [Troubleshooting Guide](#troubleshooting-guide)
12. [Conclusion](#conclusion)

## Introduction
The `booking` JSON:API resource models a facility time slot reservation through the Ash `Booking` resource under the `AshDesk.BookingDomain`. It exposes standard CRUD operations, public status inspection, confirmation, cancellation, and deletion endpoints. Booking integrity is enforced by three layers:

- Application-level validation for future scheduling windows, hour-to-time consistency, and overlap safety.
- A Postgres exclusion constraint that rejects concurrent overlapping requests for the same facility.
- An Ash state machine controlling permitted transitions between `pending`, `confirmed`, `cancelled`, and `expired`.

The routing layer forwards `/api/json/` to the AshJsonApi router, which generates standard routes for `read`, `create`, `update`, and `destroy` actions alongside custom route mappings for booking status, confirm, and cancel.

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [router.ex:18-37](file://lib/ash_desk_web/router.ex#L18-L37)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Project Structure
The `booking` resource belongs to the booking domain. The relevant parts of the implementation are concentrated in the domain definition, resource model, runtime clock helper, web routing, application supervisor, migration, and tests.

```mermaid
graph TB
    Router["Phoenix Router<br/>scope /api/json"] --> JsonApiRouter["AshJsonApi Router"]
    JsonApiRouter --> Domain["Booking Domain"]
    Domain --> BookingResource["Booking Resource"]
    BookingResource --> Postgres["Postgres bookings table"]
    BookingResource --> Oban["Oban Scheduler"]
    Oban --> ExpiryJob["Expire trigger job"]
    TimeWindow["TimeWindow.now<br/>TimeWindow.latest_start"] --> BookingResource

    subgraph "Web Layer"
        Router
        JsonApiRouter
    end

    subgraph "Domain Layer"
        Domain
        BookingResource
        TimeWindow
    end

    subgraph "Data and Scheduling"
        Postgres
        Oban
        ExpiryJob
    end
```

**Diagram sources**
- [router.ex:18-37](file://lib/ash_desk_web/router.ex#L18-L37)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-40](file://lib/ash_desk/booking_domain/booking.ex#L1-L40)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [application.ex:10-29](file://lib/ash_desk/application.ex#L10-L29)

**Section sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-40](file://lib/ash_desk/booking_domain/booking.ex#L1-L40)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)

## Core Components
The `Booking` resource declares:

| Area | Purpose |
|---|---|
| Domain and extensions | Registers `Booking` as an AshJsonApi resource and enables state machine, Oban expiry, and policy authorizer behavior. |
| JSON:API type | Publishes `type "booking"` and registers `/bookings` as the base route. |
| Custom routes | Adds public status lookup, confirm, and cancel paths. |
| State machine | Defines initial `pending` state and allowed transitions. |
| PostgreSQL configuration | Declares the `bookings_no_overlap` exclusion constraint, maps its error message, and requires the `btree_gist` extension. |
| Actions | Implements read, create, update variants, expire, destroy, and policy authorization. |
| Field policies | Restricts `caller_fingerprint` access to admin actors. |

Key fields accepted into `create :create` include `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, and `expires_at`. Their database types originate from the booking domain migration.

**Section sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Architecture Overview
A client request enters Phoenix under `/api/json/`, reaches the AshJsonApi router, and is dispatched to an action on the `Booking` resource. Successful mutations pass through field validation, state transition checks, and finally Postgres persistence. After creation, the handler enqueues an asynchronous expiration trigger. Read actions may apply keyset pagination.

```mermaid
sequenceDiagram
    participant Client as "HTTP Client"
    participant Router as "Phoenix Router"
    participant JsonApiRouter as "AshJsonApi Router"
    participant Action as "Booking Action"
    participant Validator as "Validation and Transition Guards"
    participant Database as "PostgreSQL"
    participant Oban as "Oban Worker Registry"

    Client->>Router: "HTTP request to /api/json/bookings..."
    Router->>JsonApiRouter: "Forward within /api/json scope"
    JsonApiRouter->>Action: "Route to read/create/update/destroy or custom route"
    Action->>Validator: "Validate attributes and apply constraints"
    Validator-->>Action: "Success or validation error"
    Action->>Database: "Insert or update row"
    Database-->>Action: "Persisted resource"
    alt "Successful create"
        Action->>Oban: "Insert scheduled expirer with expires_at"
        Oban-->>Action: "Return immediately"
    else "Confirmed or expired after window"
        Action->>Database: "Transition state under exclusion constraint"
    end
    Action-->>Client: "JSON:API data or error payload"
```

**Diagram sources**
- [router.ex:18-37](file://lib/ash_desk_web/router.ex#L18-L37)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking.ex:65-200](file://lib/ash_desk/booking_domain/booking.ex#L65-L200)
- [application.ex:16-22](file://lib/ash_desk/application.ex#L16-L22)

## Endpoint Reference

### Base path
All booking routes use the JSON:API base path `/api/json`. The resource routes are registered under `/api/json/bookings` because the resource defines `base "/bookings"` inside its `json_api.routes` block. Standard CRUD methods come from actions; custom methods come from explicit route declarations.

### Standard CRUD endpoints

| HTTP method | URL pattern | Path parameter | Accepted body or query | Primary purpose | Success shape |
|---|---|---|---|---|---|
| `GET` | `/api/json/bookings` | None | Read keys such as `keyset`, `page_after`, `required`, and read-selectable attributes. | List pending or otherwise readable bookings, optionally paginated by keyset. | JSON:API response containing `data` array of booking resources plus pagination metadata when applicable. |
| `POST` | `/api/json/bookings` | None | Create attributes defined by `create :create`. | Reserve a facility time slot. | JSON:API response with nested `data.type` `"booking"` and persisted attributes including `id`, `status`, `facility_id`, time-range attributes, price attributes, optional fingerprint, and `expires_at`. |
| `PATCH` | `/api/json/bookings/:id` | `id` UUID | Fields permitted by the update keyset. In practice, this request targets the generic update action; confirm and cancel should use their dedicated routes. | Generic field updates where permitted by field policies and action configuration. | JSON:API response with updated booking data if changes succeed. |
| `DELETE` | `/api/json/bookings/:id` | `id` UUID | None. | Remove a booking record. | JSON:API deletion response acknowledging removal. |

#### `GET /api/json/bookings`
- **Path parameters:** none.
- **Query parameters:** Provided by the `read :read` keyset configuration.
  - `keyset?: true` enables keyset pagination support.
  - `required?: false` makes required flags non-blocking when not explicitly supplied.
  - `paginate_by_default?: false` means pagination metadata is not forced unless requested through the standard read query protocol.
- **Body:** Not applicable.
- **Success response:** A JSON:API document whose top-level object contains a `data` collection of booking resource objects. Each object has `id`, `type`, `attributes`, and any relationship data published by the `read` action.

#### `POST /api/json/bookings`
- **Path parameters:** none.
- **Accepted JSON body fields:**

| Field | Type | Required notes | Constraints |
|---|---|---|---|
| `facility_id` | UUID | Required by domain usage and database foreign key | Must reference an existing facility. |
| `start_time` | UTC datetime microsecond | Required | Must be strictly greater than current UTC time. Must be at most 365 days ahead of current UTC time. |
| `end_time` | UTC datetime microsecond | Required | Must equal `start_time` plus `hours`. |
| `hours` | Integer | Required | Validated as an integer; tests assert rejection beyond the maximum value and enforce acceptance only for consistent values. |
| `agreed_hourly_rate` | Decimal | Required by database schema | Stores negotiated hourly rate. |
| `total_price` | Decimal | Required by database schema | Stores computed booking total. |
| `cancellation_policy` | Enum-like text | Defaults to non-refundable policy in schema | Policy label applied to the booking. |
| `caller_fingerprint` | String | Optional attribute accepted | Protected by a policy that allows writing primarily through administrative context; callers should avoid depending on arbitrary visibility without proper authentication. |
| `expires_at` | UTC datetime microsecond | Required by schema | Used to enqueue the asynchronous expire trigger after successful creation. |

- **Success response:** JSON:API `data` object representing the created `booking`.
- **Failure responses:** See [Request Validation and Error Payloads](#request-validation-and-error-payloads) and [Request Validation and Error Payloads](#request-validation-and-error-payloads).

#### `PATCH /api/json/bookings/:id`
- **Path parameters:** `id` as UUID.
- **Body:** Attributes permitted by the update action's accept configuration. The resource does not declare a separate generic `update` action accepting arbitrary writable attributes; instead, business mutations use the dedicated `confirm` and `cancel` routes described below. A generic PATCH against the resource ID may not represent intended mutation surface unless an explicit update keyset accepts additional writable fields.
- **Intended use:** Prefer the explicit routes:
  - `PATCH /api/json/bookings/:id/confirm`
  - `PATCH /api/json/bookings/:id/cancel`
- **Success response:** Updated booking representation when changes succeed.

#### `DELETE /api/json/bookings/:id`
- **Path parameters:** `id` as UUID.
- **Body:** None.
- **Purpose:** Delete a booking record via the `destroy :destroy` primary action.
- **Success response:** Deletion acknowledgment following JSON:API conventions.

### Custom routes declared by the resource

| HTTP method | URL pattern | Path parameter | Behavior |
|---|---|---|---|
| `GET` | `/api/json/bookings/:id/status` | `id` UUID | Public status lookup returning `id`, `status`, and `expires_at`. |
| `PATCH` | `/api/json/bookings/:id/confirm` | `id` UUID | Confirm a pending booking only while `expires_at` is still in the future. |
| `PATCH` | `/api/json/bookings/:id/cancel` | `id` UUID | Cancel a pending or confirmed booking. |
| `DELETE` | `/api/json/bookings/:id` | `id` UUID | Same as the standard destroy endpoint. |

#### `GET /api/json/bookings/:id/status`
This route is declared with `get :booking_status` and restricts projection to `[:id, :status, :expires_at]`. It exists specifically to expose public booking availability information without returning sensitive or operationally unnecessary fields such as pricing, fingerprints, or internal timestamps.

- **Path parameter:** `id` as UUID.
- **Body:** None.
- **Success response:** JSON:API `data` object of type `booking` containing exactly `id`, `status`, and `expires_at` under `attributes`.
- **Failure response:** A 404 JSON:API error document when no matching booking exists.

#### `PATCH /api/json/bookings/:id/confirm`
- **Path parameter:** `id` as UUID.
- **Body:** Empty body is sufficient; confirmation is an action-style mutation rather than field assignment.
- **Precondition:** `expires_at` must be strictly greater than the current UTC time evaluated at runtime.
- **Transition guard:** The underlying update applies `transition_state(:confirmed)`, which only succeeds when the current state is `pending`.
- **Success response:** Booking with `status` changed to `confirmed`, along with all read-public attributes exposed by the default read projection.
- **Failure response:** A validation failure if `expires_at` has passed, or a state-transition failure if the booking is not currently `pending`.

#### `PATCH /api/json/bookings/:id/cancel`
- **Path parameter:** `id` as UUID.
- **Body:** Empty body is sufficient.
- **Precondition:** There is no explicit expiration check in this action; cancellation is available from two valid starting states.
- **Transition guard:** Applies `transition_state(:cancelled)` from either `pending` or `confirmed`.
- **Success response:** Booking with `status` changed to `cancelled`.
- **Invalid state:** If the current state is neither `pending` nor `confirmed`, the state machine prevents the transition.
- **Note about expired rows:** The test suite demonstrates that cancellation can still change a confirmed booking to `cancelled` even when its original `start_time` is in the past, confirming that the cancellation path accepts both historical confirmed bookings and pending bookings.

#### `DELETE /api/json/bookings/:id`
This route is identical in effect to the standard destroy endpoint because it matches the same path segment used by the action's `base "/bookings"` mapping.

### Read variants published by the JSON:API extension
AshJsonApi automatically publishes read-related query forms based on the actions defined in the resource:

- The `read :read` action provides list and filter behavior, including supported keyset pagination parameters.
- The `read :booking_status` action provides the public status variant exposed as `/api/json/bookings/:id/status`.
- Resources registered in the domain through `resource AshDesk.BookingDomain.Booking` become reachable through the JsonApi domain registration.

```mermaid
flowchart TD
    Request["Incoming Request"] --> RouteCheck{"Which URL?"}
    RouteCheck -->|"/api/json/bookings"| StandardRead["Standard GET list"]
    RouteCheck -->|"/api/json/bookings/:id/status"| StatusRead["Public status read"]
    RouteCheck -->|"/api/json/bookings"| StandardCreate["Standard POST create"]
    RouteCheck -->|"/api/json/bookings/:id/confirm"| ConfirmRoute["PATCH confirm"]
    RouteCheck -->|"/api/json/bookings/:id/cancel"| CancelRoute["PATCH cancel"]
    RouteCheck -->|"/api/json/bookings/:id"| DestroyRoute["DELETE destroy"]

    StatusRead --> StatusResponse["Return id, status, expires_at"]
    ConfirmRoute --> ConfirmGuard{"expires_at > now()"}
    ConfirmGuard -->|No| ExpiredError["Return expiration error"]
    ConfirmGuard -->|Yes| ConfirmTransition["Transition pending to confirmed"]
    CancelRoute --> CancelTransition["Transition pending or confirmed to cancelled"]
```

**Diagram sources**
- [booking.ex:12-26](file://lib/ash_desk/booking_domain/booking.ex#L12-L26)
- [booking.ex:126-184](file://lib/ash_desk/booking_domain/booking.ex#L126-L184)

**Section sources**
- [booking.ex:12-26](file://lib/ash_desk/booking_domain/booking.ex#L12-L26)
- [booking.ex:126-200](file://lib/ash_desk/booking_domain/booking.ex#L126-L200)
- [booking_status_api_test.exs:1-102](file://test/ash_desk_web/booking_status_api_test.exs#L1-L102)

## Request Validation and Error Payloads

### Creation validations
Creation validates these conditions before persistence:

1. `start_time` must be strictly greater than current UTC time. Failure message: `must be in the future`.
2. `start_time` must be less than or equal to `TimeWindow.latest_start/0`, meaning it cannot be further than 365 days ahead. Failure message: `must be within the next 365 days`.
3. `end_time` must equal `start_time` plus `hours * 3600` seconds. Failure message: `must equal start_time plus hours`.
4. Postgres insertion rejects overlapping time ranges for active bookings, producing: `that time slot is already booked for this facility`.
5. Attribute-level integer bounds include rejection above the implemented maximum of 720.

The `TimeWindow` helpers are remote function captures evaluated at runtime, so the limits are computed per request rather than frozen at compile time.

| Condition | Failure message | Where enforced |
|---|---|---|
| `start_time` in the past | `must be in the future` | Create validation |
| `start_time` more than 365 days ahead | `must be within the next 365 days` | Create validation |
| `end_time` inconsistent with `hours` | `must equal start_time plus hours` | Create validation |
| Overlap for same facility while `pending` or `confirmed` | `that time slot is already booked for this facility` | Postgres exclusion constraint |
| Hours exceeds maximum bound | Message includes maximum value `720` | Attribute validation |

### Confirmation validation
The `PATCH /confirm` action applies an explicit expiration check before attempting the state transition. If `expires_at` is not greater than the current UTC time, the request fails with:

- `booking has expired`

Even after this failure, the booking remains unchanged. Cancellation remains available for an expired pending booking because cancellation does not share this expiration precondition.

### Generic validation errors
Any other validation failure, including missing required attributes, invalid UUID `facility_id`, malformed timestamps, negative or unsupported numeric range values, or policy-based field restrictions, returns a JSON:API error document describing the individual failing attributes.

```mermaid
flowchart TD
    Start(["POST /api/json/bookings"]) --> FutureCheck{"start_time > now()?"}
    FutureCheck -->|No| FutureError["Return must be in the future"]
    FutureCheck -->|Yes| HorizonCheck{"start_time <= latest_start()?"}
    HorizonCheck -->|No| HorizonError["Return must be within the next 365 days"]
    HorizonCheck -->|Yes| ConsistencyCheck{"end_time == start_time + hours?"}
    ConsistencyCheck -->|No| ConsistencyError["Return must equal start_time plus hours"]
    ConsistencyCheck -->|Yes| Insert["Insert into Postgres"]
    Insert --> OverlapCheck{"Exclusion constraint violated?"}
    OverlapCheck -->|Yes| OverlapError["Return that time slot is already booked for this facility"]
    OverlapCheck -->|No| Enqueue["Schedule expire trigger"]
    Enqueue --> Success(["Return created booking"])
```

**Diagram sources**
- [booking.ex:136-169](file://lib/ash_desk/booking_domain/booking.ex#L136-L169)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [booking.ex:136-169](file://lib/ash_desk/booking_domain/booking.ex#L136-L169)
- [booking_lifecycle_test.exs:33-102](file://test/ash_desk/booking_lifecycle_test.exs#L33-L102)
- [booking_overlap_test.exs:25-69](file://test/ash_desk/booking_overlap_test.exs#L25-L69)

## State Machine Transitions

The resource declares the following lifecycle:

```mermaid
stateDiagram-v2
    [*] --> pending
    pending --> confirmed : "confirm"
    pending --> cancelled : "cancel"
    pending --> expired : "expire"
    confirmed --> cancelled : "cancel"
```

**Diagram sources**
- [booking.ex:28-40](file://lib/ash_desk/booking_domain/booking.ex#L28-L40)

### Confirmed transition
`PATCH /api/json/bookings/:id/confirm` performs `transition_state(:confirmed)`. Only `pending` may become `confirmed`. Attempts from `confirmed`, `cancelled`, or `expired` fail the transition. Before the transition occurs, the request also verifies that `expires_at` has not yet passed.

### Cancelled transition
`PATCH /api/json/bookings/:id/cancel` performs `transition_state(:cancelled)`. Both `pending` and `confirmed` can reach `cancelled`. Attempts from `expired` are prevented by the state machine.

### Expired transition
The `:expire` action performs `transition_state(:expired)` from `pending`. Although this action is part of the action set, there is no dedicated client route for it; the expiration trigger internally invokes the corresponding `:expire` action through the Oban integration.

```mermaid
sequenceDiagram
    participant Client as "Caller"
    participant Router as "JSON:API Route"
    participant Update as "Confirm Update"
    participant Guard as "Expires-at Guard"
    participant Machine as "State Machine"
    participant DB as "PostgreSQL"

    Client->>Router: "PATCH /api/json/bookings/:id/confirm"
    Router->>Update: "Dispatch update :confirm"
    Update->>Guard: "Compare expires_at with now()"
    alt "expires_at already past"
        Guard-->>Client: "Return booking has expired"
    else "expires_at still valid"
        Guard->>Machine: "transition_state(:confirmed)"
        alt "Current state is pending"
            Machine->>DB: "Persist confirmed"
            DB-->>Client: "Return confirmed booking"
        else "Invalid starting state"
            Machine-->>Client: "Return state transition error"
        end
    end
```

**Diagram sources**
- [booking.ex:171-177](file://lib/ash_desk/booking_domain/booking.ex#L171-L177)
- [booking.ex:28-40](file://lib/ash_desk/booking_domain/booking.ex#L28-L40)

**Section sources**
- [booking_expiration_test.exs:25-124](file://test/ash_desk/booking_expiration_test.exs#L25-L124)
- [booking_lifecycle_test.exs:104-155](file://test/ash_desk/booking_lifecycle_test.exs#L104-L155)

## Expiration Trigger
After a successful booking creation, the `after_action` change builds and inserts an Oban job:

- Action name: `:expire`.
- Scheduled time: the booking’s `expires_at` timestamp.
- Worker module: `AshDesk.BookingDomain.Booking.ExpireWorker`.
- Scheduler cron: `* * * * *`, meaning the scheduler evaluates every minute.
- Attempt count: one.
- Default actor: administrative context.
- Trigger condition: pending bookings whose `expires_at` is less than or equal to `now()` at evaluation time.

Importantly, the request handler returns immediately after `Oban.insert!()`. The actual expiration work runs outside the client request thread. The scheduler selects only eligible pending bookings per run, so unrelated statuses are not affected.

```mermaid
flowchart TD
    Create(["POST /api/json/bookings success"]) --> Build["Build Oban expire trigger"]
    Build --> Insert["Oban.insert!(scheduled_at: expires_at)"]
    Insert --> Return(["Return created booking to caller"])
    Cron["Scheduler '* * * * *'"] --> Select["Select pending bookings where expires_at <= now()"]
    Select --> Job["Run ExpireWorker once per job"]
    Job --> Transition["Transition pending to expired"]
```

**Diagram sources**
- [booking.ex:163-169](file://lib/ash_desk/booking_domain/booking.ex#L163-L169)
- [booking.ex:90-105](file://lib/ash_desk/booking_domain/booking.ex#L90-L105)
- [application.ex:16-22](file://lib/ash_desk/application.ex#L16-L22)

**Section sources**
- [booking_expiration_test.exs:25-124](file://test/ash_desk/booking_expiration_test.exs#L25-L124)

## Query Parameters and Pagination
The `read :read` action configures:

| Parameter | Value | Effect |
|---|---|---|
| `keyset?` | `true` | Enables keyset-style cursor pagination. |
| `required?` | `false` | Does not force required pagination flags when absent. |
| `paginate_by_default?` | `false` | Pagination metadata is not applied automatically unless read arguments request it. |

Use the standard read query form to supply keyset pagination arguments together with attribute filtering. Because `paginate_by_default?` is disabled, large result sets should always request paging explicitly.

### Recommended approach
- For high-cardinality listings, send page cursors or equivalent keyset arguments.
- Keep batch sizes reasonable, since the resource does not paginate by default.
- Use `GET /api/json/bookings/:id/status` when only availability state is needed.
- Do not assume large lists will be truncated automatically.

**Section sources**
- [booking.ex:130-134](file://lib/ash_desk/booking_domain/booking.ex#L130-L134)
- [booking_status_api_test.exs:11-39](file://test/ash_desk_web/booking_status_api_test.exs#L11-L39)

## Performance Considerations

### Postgres `btree_gist` extension
The resource declares a custom statement requiring the `btree_gist` Postgres extension. This extension supports combined GiST operator class support needed by the GIN/GiST range functions used by the exclusion constraint.

### Overlap constraint index strategy
The `bookings_no_overlap` constraint uses `EXCLUDE USING gist` over:

- `facility_id` with equality comparison.
- `tsrange(start_time, end_time, '[)')` with overlap comparison.

The constraint is scoped to active bookings through the conditional expression `WHERE (status IN ('pending', 'confirmed'))`. Consequently:

- `pending` and `confirmed` bookings participate in overlap protection.
- `cancelled` and `expired` bookings do not participate in the exclusion check.
- The half-open interval `[start_time, end_time)` allows adjacent bookings to coexist without overlap.

Because the exclusion operates on a combination of `facility_id` and the booking time range, the overlap check is specific to each facility and effectively acts as a partial index over the active booking window.

### Impact of `primary? true`
Both `read :read` and `create :create` are marked `primary? true`. The `read :read` primary designation affects how the framework identifies the principal read action for listing. However, this designation alone does not create a general-purpose database index. The most efficient reads should therefore still target indexed identity columns such as `:id`, and rely on the schema-defined primary key rather than assuming that `primary? true` optimizes unindexed attribute filters.

### Batch sizing recommendation
Because `paginate_by_default?` is disabled, applications should request explicit keyset pagination for potentially large result sets. Practical batch sizes should balance network overhead and server load; begin with modest pages and measure response times and database lock duration during peak overlap writes. Avoid loading all bookings into memory on the client.

```mermaid
classDiagram
    class BookingResource {
        +string type
        +string base_route
        +state_machine status
        +actions read
        +actions create
        +actions confirm
        +actions cancel
        +actions expire
        +actions destroy
        +field_policies caller_fingerprint
    }
    class TimeWindow {
        +now() DateTime
        +latest_start() DateTime
    }
    class PostgresConstraint {
        +exclusion bookings_no_overlap
        +partial_active_filter
        +btree_gist_extension
    }
    class ObanTrigger {
        +action :expire
        +cron "* * * * *"
        +max_attempts 1
        +worker ExpireWorker
    }

    BookingResource --> PostgresConstraint : "enforces overlap"
    BookingResource --> ObanTrigger : "schedules expiration"
    BookingResource --> TimeWindow : "runtime boundary checks"
```

**Diagram sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [20261219081427_add_booking_domain.exs:38-67](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L38-L67)

**Section sources**
- [booking.ex:58-105](file://lib/ash_desk/booking_domain/booking.ex#L58-L105)
- [booking.ex:130-134](file://lib/ash_desk/booking_domain/booking.ex#L130-L134)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
|---|---|---|
| `must be in the future` | `start_time` is before the current UTC time. | Schedule using `TimeWindow.now()` and ensure the database clock is synchronized. |
| `must be within the next 365 days` | `start_time` exceeds the configured horizon. | Reduce the planned booking window to at most 365 days ahead. |
| `must equal start_time plus hours` | `end_time` differs from the calculated end. | Compute `end_time` directly from `start_time + hours * 3600`. |
| `that time slot is already booked for this facility` | Overlap detected by the `bookings_no_overlap` constraint. | Shift the window outside the existing `pending` or `confirmed` range. |
| `booking has expired` | Confirmation attempted after `expires_at`. | Use `PATCH /cancel` for expired pending bookings, or schedule a new booking. |
| Transition rejected from unexpected state | Current state is not one of the transition’s allowed source states. | Inspect the current `status` through the status endpoint and retry from a legal state. |
| Status endpoint returns 404 | No booking matches the requested UUID. | Verify `id` and read permissions. |
| Large read list returns unexpectedly | `paginate_by_default?` is disabled. | Explicitly request keyset pagination. |
| Expiration does not occur immediately after `expires_at` | Scheduler runs per-minute; job insertion is off the request path. | Allow at least one scheduler cycle after `expires_at`; verify Oban is started. |

**Section sources**
- [booking_lifecycle_test.exs:33-155](file://test/ash_desk/booking_lifecycle_test.exs#L33-L155)
- [booking_overlap_test.exs:25-127](file://test/ash_desk/booking_overlap_test.exs#L25-L127)
- [booking_expiration_test.exs:25-124](file://test/ash_desk/booking_expiration_test.exs#L25-L124)
- [booking_status_api_test.exs:41-77](file://test/ash_desk_web/booking_status_api_test.exs#L41-L77)

## Conclusion
The `booking` resource combines application validation, database overlap protection, and an Ash state machine to manage safe, deterministic facility reservations. Clients should:

- Use `POST /api/json/bookings` with consistent `start_time`, `end_time`, and `hours`.
- Use `PATCH /api/json/bookings/:id/confirm` only while `expires_at` remains in the future.
- Use `PATCH /api/json/bookings/:id/cancel` to leave either `pending` or `confirmed` bookings in `cancelled` state.
- Use `GET /api/json/bookings/:id/status` for public availability state.
- Request explicit keyset pagination for large booking lists.
- Treat expiration as asynchronous; the trigger runs separately from the API response.