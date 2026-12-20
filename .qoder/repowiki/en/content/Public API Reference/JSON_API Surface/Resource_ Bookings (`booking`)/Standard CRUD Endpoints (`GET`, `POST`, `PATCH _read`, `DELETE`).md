# Standard CRUD Endpoints (`GET`, `POST`, `PATCH :read`, `DELETE`)

<cite>
**Referenced Files in This Document**   
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [test/ash_desk_web/agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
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

This document describes the standard JSON:API endpoints exposed for the `Booking` resource. All booking paths are rooted at `/bookings` through `json_api.routes.base "/bookings"`, so every standard CRUD action under the `Booking` resource is served relative to that base regardless of which Phoenix scope matches it.

Two separate request roots forward requests into the same router:

| Request path | Routing rule | Resulting booking endpoint prefix |
|---|---|---|
| `/api/json/bookings` | `forward "/", AshDeskWeb.AshJsonApiRouter` inside `scope "/api/json"` | `/api/json/bookings` |
| `/api/bookings` | `forward "/", AshDeskWeb.AshJsonApiRouter` inside `scope "/api"` | `/api/bookings` |

Both paths reach `AshDeskWeb.AshJsonApiRouter`, which registers `AshDesk.BookingDomain` and therefore both `Facility` and `Booking`. The distinction covered by this document is limited to `Booking`, because only its primary read, create, destroy, and unspecified-patch behaviors affect these standard paths.

The top-level JSON:API type used for resource objects is controlled by `json_api.type "booking"`, not by the module name. Every payload entry produced from a `Booking` has `"type": "booking"`, including list responses.

### Authentication and policy summary

Policy configuration determines whether authentication is required and which fields become visible:

| Aspect | Rule | Practical effect |
|---|---|---|
| Domain authorization | `authorization do authorize :always end` | Authorization is active but permits most actions unless a specific policy denies them |
| `create`, `expire`, `destroy` | `authorize_if actor_attribute_equals(:admin, true)` | Admin attribute is required |
| `read`, `booking_status`, `confirm`, `cancel` | `authorize_if always()` | Publicly allowed; no token is needed |
| `caller_fingerprint` field | `field_policy` with `actor_attribute_equals(:admin, true)` | Read-only for admin actors |
| Non-sensitive attributes | `field_policy :* do authorize_if always()` | Publicly readable |
| `caller_fingerprint` visibility | `public? false`, `select_by_default? false`, `sensitive? true` | Not selected or returned unless explicitly authorized and included |
| Primary read access | `policy action(:read) do authorize_if always() end` | Anyone may list bookings |

This design makes read publicly accessible while restricting mutation and fingerprint visibility.

## Project Structure

The JSON:API behavior is implemented across four main layers:

```mermaid
graph TB
    Client["JSON:API Client"]
    Router["AshDeskWeb.Router"]
    ApiScope["/api scope"]
    JsonApiScope["/api/json scope"]
    JsonApiRouter["AshDeskWeb.AshJsonApiRouter"]
    Domain["AshDesk.BookingDomain"]
    BookingResource["Booking Resource"]
    FacilityResource["Facility Resource"]

    Client --> Router
    Router --> ApiScope
    Router --> JsonApiScope
    ApiScope --> JsonApiRouter
    JsonApiScope --> JsonApiRouter
    JsonApiRouter --> Domain
    Domain --> BookingResource
    Domain --> FacilityResource
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:19-42](file://lib/ash_desk_web/router.ex#L19-L42)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

Routing itself is thin. Phoenix defines an `:api` pipeline accepting JSON and forwards both scopes to `AshDeskWeb.AshJsonApiRouter`. That router declares domains and exposes Open API metadata at `/open_api`. Action routing then comes from each resource's `json_api.routes` block.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components

### Booking resource structure

The `Booking` resource is defined in a dedicated domain module and uses several Ash extensions together:

| Extension | Purpose |
|---|---|
| `AshStateMachine` | Enforces the `pending → confirmed/cancelled/expired` lifecycle |
| `AshJsonApi.Resource` | Exposes actions as JSON:API routes |
| `AshOban` | Schedules expiration workers |
| `Ash.Policy.Authorizer` | Evaluates policies |

The primary read action is declared alongside keyset pagination settings, and the `create` action contains domain validation plus an expiration-triggering change.

```mermaid
classDiagram
    class Booking {
        +uuid id
        +utc_datetime_usec start_time
        +utc_datetime_usec end_time
        +integer hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +atom cancellation_policy
        +string caller_fingerprint
        +utc_datetime_usec expires_at
        +read()
        +create(params)
        +destroy(id)
    }

    class Facility {
        +uuid id
        +string name
        +decimal listed_hourly_rate
        +integer capacity
    }

    Booking --> Facility : "belongs_to facility_id"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:201-287](file://lib/ash_desk/booking_domain/booking.ex#L201-L287)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Field visibility model

`private_fields :include` ensures that private, non-defaulted fields are evaluated by field policies rather than silently ignored. With `caller_fingerprint` marked `public? false` and `select_by_default? false`, public clients receive no fingerprint data even if they ask for all attributes. Admin actors see it only when it is part of the selected attribute set.

Non-public writable attributes can still be accepted by `accept [...]`. For `create`, the attribute list includes `caller_fingerprint`, so callers may send it. Acceptance differs from selection: acceptance controls which input attributes are bound, while field policies control output visibility and explicit write permissions.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:75-91](file://lib/ash_desk/booking_domain/booking.ex#L75-L91)
- [lib/ash_desk/booking_domain/booking.ex:261-269](file://lib/ash_desk/booking_domain/booking.ex#L261-L269)

## Architecture Overview

The standard CRUD endpoints are not individually defined as Phoenix routes under the `Booking` resource. Instead, `AshJsonApi.Router` inspects registered actions and automatically serves:

| Action | Default route shape |
|---|---|
| Primary `read` | `GET /bookings` |
| Primary `create` | `POST /bookings` |
| `destroy` | `DELETE /bookings/:id` |
| Unspecified update | `PATCH /bookings/:id` |

Explicit `get`, `patch`, and related routes exist for lifecycle transitions and status, but they use custom route names and do not override the primary actions.

```mermaid
flowchart LR
    Req["HTTP Request<br/>/api/bookings/*"]
    Scope["Phoenix scope"]
    Router["AshJsonApiRouter"]
    Domain["BookingDomain"]
    Action["Booking action"]
    Serializer["JSON:API response envelope"]

    Req --> Scope
    Scope --> Router
    Router --> Domain
    Domain --> Action
    Action --> Serializer
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:19-42](file://lib/ash_desk_web/router.ex#L19-L42)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain/booking.ex:16-26](file://lib/ash_desk/booking_domain/booking.ex#L16-L26)

## Detailed Component Analysis

### GET /bookings

**Full URL pattern**

- `/api/json/bookings`
- `/api/bookings`

**HTTP method**

`GET`

**Path parameters**

None. The base route accepts optional query parameters only.

**Query parameters**

Keyset pagination options come from the action definition:

| Option | Value | Effect |
|---|---|---|
| `keyset` | `true` | Enables keyset-style cursor pagination |
| `required` | `false` | Pagination keys are not strictly required |
| `paginate_by_default` | `false` | Returns the entire collection without cursors when no pagination keys are supplied |

Because `keyset?: true` is set, keyset cursors are supported. Because `required?: false` and `paginate_by_default?: false`, a client may omit pagination entirely and receive all matching records. However, no permissive default page size is configured, so unlimited collection reads can return arbitrarily large payloads. Clients should supply explicit pagination keys whenever possible for predictable responses.

A typical list call looks like this:

```text
GET /api/json/bookings
Accept: application/vnd.api+json
Content-Type: application/vnd.api+json
```

A call using keyset cursors would include appropriate cursor and direction query parameters recognized by Ash keyset pagination.

**Success response shape**

AshJsonApi wraps the result in the standard JSON:API envelope. A successful read produces a `data` array containing `booking` resources:

| Field | Type | Description |
|---|---|---|
| `data` | array | List of booking entries |
| `data[].id` | string | UUID identifier |
| `data[].type` | string | Always `booking` |
| `data[].attributes` | object | Visible booking attributes |
| `links` | object | JSON:API links object generated by the router |

Public booking attributes include `id`, `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, and `expires_at`. `caller_fingerprint` is excluded because it is private and sensitive, and field policy requires an admin actor.

**Failure behavior**

Authorization failure returns a 4xx error through the normal JSON:API error flow. Query failures surface as JSON errors rather than raw database exceptions.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:32-44](file://lib/ash_desk/booking_domain/booking.ex#L32-L44)
- [lib/ash_desk/booking_domain/booking.ex:244-251](file://lib/ash_desk/booking_domain/booking.ex#L244-L251)
- [lib/ash_desk/booking_domain/booking.ex:253-260](file://lib/ash_desk/booking_domain/booking.ex#L253-L260)
- [lib/ash_desk/booking_domain/booking.ex:191-198](file://lib/ash_desk/booking_domain/booking.ex#L191-L198)

### POST /bookings

**Full URL pattern**

- `/api/json/bookings`
- `/api/bookings`

**HTTP method**

`POST`

**Path parameters**

None.

**Accepted body fields**

`post /bookings` serves the primary `create` action, which accepts exactly these attributes:

| Field | Type | Required by domain | Constraints | Notes |
|---|---|---|---|---|
| `facility_id` | uuid | Yes | Must reference a real facility | Referential integrity applies |
| `start_time` | utc_datetime_usec | Yes | Greater than current time and within 365 days | Validated by the action |
| `end_time` | utc_datetime_usec | Yes | Must equal `start_time` plus `hours` seconds | Attribute-level validation rejects earlier values |
| `hours` | integer | Yes | 1–720 | Attribute constraint is 1 to 720 |
| `agreed_hourly_rate` | decimal | Yes | At least 0 | Non-null decimal |
| `total_price` | decimal | Yes | At least 0 | Non-null decimal |
| `cancellation_policy` | enum | Yes | `non_refundable` or `flexible_24h` | Defaults to `non_refundable` |
| `caller_fingerprint` | string, 1–255 characters | No | Private, sensitive | Accepted but not returned unless authorized and included |
| `expires_at` | utc_datetime_usec | No | Non-null datetime | Defaults to current time plus 600 seconds |

The word “accepted” means `accept [...]` allows the field to be bound. Whether it is *required* depends on validation and attribute configuration:

- `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, and `cancellation_policy` behave as effectively required because their attributes are `allow_nil? false`, have constraints, or fail domain validations.
- `facility_id` is required by referential logic and test fixtures.
- `expires_at` has a default value, so it is not strictly required in the request.
- `caller_fingerprint` is accepted but is nullable and invisible to non-admin clients.

The request body must follow the JSON:API resource format:

```text
{
  "data": {
    "type": "booking",
    "attributes": {
      "facility_id": "...",
      "start_time": "2026-01-20T08:00:00Z",
      "end_time": "2026-01-20T09:00:00Z",
      "hours": 1,
      "agreed_hourly_rate": "90.00",
      "total_price": "90.00",
      "cancellation_policy": "non_refundable",
      "expires_at": "2026-01-20T08:10:00Z"
    }
  }
}
```

**Success response shape**

A successful creation returns `{:ok, booking}` through Ash, which JsonApi serialization converts into a single-resource envelope:

| Field | Type | Description |
|---|---|---|
| `data.id` | string | New booking UUID |
| `data.type` | string | `booking` |
| `data.attributes.facility_id` | string | Linked facility UUID |
| `data.attributes.start_time` | iso timestamp | UTC datetime |
| `data.attributes.end_time` | iso timestamp | UTC datetime |
| `data.attributes.hours` | number | Integer hours |
| `data.attributes.agreed_hourly_rate` | decimal string | Formatted decimal |
| `data.attributes.total_price` | decimal string | Formatted decimal |
| `data.attributes.cancellation_policy` | string | Enum string |
| `data.attributes.expires_at` | iso timestamp | Expiration datetime |
| `links` | object | JSON:API link map |

After persistence, the `after_action` change schedules an expiration trigger tied to `expires_at`.

**Failure payload shapes**

Validation failures use the JSON:API error envelope:

```json
{
  "errors": [
    {
      "title": "validation failed",
      "detail": "message describing the field error"
    }
  ]
}
```

Representative failures documented by tests and validation rules include:

| Scenario | Reason | Error presence |
|---|---|---|
| Missing required attribute | Required input omitted | `errors` array |
| Past `start_time` | Must be in the future | Validation message |
| `start_time` more than 365 days ahead | Maximum planning horizon exceeded | Validation message |
| `end_time` not equal to `start_time` plus `hours` | End-time consistency check fails | Field-level error |
| `end_time` earlier than `start_time` | Attribute-level validation fails | Validation message |
| `hours` beyond maximum | Constraint violation near 720 | Constraint error |
| Unknown `type` or malformed JSON:API structure | Request parsing/validation failure | JSON:API error envelope |
| Non-admin mutation | Policy denies `create` | Authorization error |

A concrete cURL example for creating a booking follows the exact fields described above:

```text
curl -X POST "https://host/api/json/bookings" \
  -H "Content-Type: application/vnd.api+json" \
  -H "Accept: application/vnd.api+json" \
  --data-binary @payload.json
```

where `payload.json` contains the `{"data":{"type":"booking","attributes":{...}}}` object shown earlier.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:47-53](file://lib/ash_desk/booking_domain/booking.ex#L47-L53)
- [lib/ash_desk/booking_domain/booking.ex:93-143](file://lib/ash_desk/booking_domain/booking.ex#L93-L143)
- [lib/ash_desk/booking_domain/booking.ex:235-287](file://lib/ash_desk/booking_domain/booking.ex#L235-L287)
- [test/ash_desk/booking_lifecycle_test.exs:15-87](file://test/ash_desk/booking_lifecycle_test.exs#L15-L87)
- [test/support/fixtures.ex:30-62](file://test/support/fixtures.ex#L30-L62)

### PATCH /bookings/:id

**Full URL pattern**

- `/api/json/bookings/:id`
- `/api/bookings/:id`

**HTTP method**

`PATCH`

**Path parameters**

| Parameter | Meaning |
|---|---|
| `:id` | Existing booking UUID |

**Intended behavior**

`PATCH /bookings/:id` resolves to the primary `read` action because no primary update action is defined for `Booking`. In practice, passing a mutation-shaped payload to this route does not invoke a general-purpose attribute-based updater.

The intended update path is the explicit lifecycle route:

| Path | Action | Allowed state transition |
|---|---|---|
| `PATCH /bookings/:id/confirm` | `update :confirm` | `pending → confirmed`, if `expires_at` is in the future |
| `PATCH /bookings/:id/cancel` | `update :cancel` | `pending → cancelled` or `confirmed → cancelled` |

These routes are explicitly registered with custom routes and carry descriptions confirming their lifecycle role.

**What happens if `PATCH /bookings/:id` does not match an update action**

A caller sending update-like data to the primary route will not reach a standard attribute update endpoint. If the request cannot be resolved to a valid action, the server responds with a routing or action-matching failure. Even if partial processing occurs, the route is not designed for arbitrary field mutations such as changing `facilities_id`, `hours`, or financial fields after creation.

Clients requiring updates should use the documented lifecycle routes instead. Tests confirm that `PATCH` against the lifecycle routes carries a minimal JSON:API payload where `data.type` is `booking` and `data.id` identifies the target record.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:16-26](file://lib/ash_desk/booking_domain/booking.ex#L16-L26)
- [lib/ash_desk/booking_domain/booking.ex:145-189](file://lib/ash_desk/booking_domain/booking.ex#L145-L189)
- [test/ash_desk_web/agentic_api_test.exs:164-198](file://test/ash_desk_web/agentic_api_test.exs#L164-L198)
- [test/ash_desk_web/agentic_api_test.exs:221-235](file://test/ash_desk_web/agentic_api_test.exs#L221-L235)

### DELETE /bookings/:id

**Full URL pattern**

- `/api/json/bookings/:id`
- `/api/bookings/:id`

**HTTP method**

`DELETE`

**Path parameters**

| Parameter | Meaning |
|---|---|
| `:id` | Existing booking UUID |

**Behavior and return contract**

`destroy :destroy` is the primary destroy action. Its success contract is the deleted `booking` resource serialized back as a JSON:API data object, identical in top-level shape to other successful resource operations.

The practical return cases are:

| Outcome | Response shape |
|---|---|
| Successful deletion | `data` object containing the deleted booking resource |
| Unknown ID | Not-found error through JSON:API |
| Concurrency conflict | Concurrency-related error through JSON:API |
| Validation failure during destroy | `errors` array |
| Authorization failure | Permission error through JSON:API |
| Non-admin caller | Policy denies `destroy` |

`destroy` requires an admin actor, unlike `read`, `booking_status`, `confirm`, and `cancel`, which allow any actor.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:185-189](file://lib/ash_desk/booking_domain/booking.ex#L185-L189)
- [lib/ash_desk/booking_domain/booking.ex:204-211](file://lib/ash_desk/booking_domain/booking.ex#L204-L211)

### Keyset Pagination Behavior

The read action enables keyset pagination but makes it opt-in through defaults:

```mermaid
flowchart TD
    Start(["Client calls read"]) --> CheckCursors["Client supplies pagination cursors?"]
    CheckCursors -->|No| ReturnAll["Return all matching bookings"]
    CheckCursors -->|Yes| EnableKeyset["Use keyset cursor pagination"]
    EnableKeyset --> ValidateCursor["Validate cursor format and ordering"]
    ValidateCursor --> Success["Return next page window"]
    ValidateCursor --> Error["Return pagination error"]
    ReturnAll --> Envelope["Wrap results in JSON:API envelope"]
    Success --> Envelope
    Error --> JsonError["Return JSON:API error"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:32-44](file://lib/ash_desk/booking_domain/booking.ex#L32-L44)

The key practical consequences are:

1. Pagination is available because `keyset?` is enabled.
2. Cursors are optional because `required?` is false.
3. Without explicit cursors, pagination is disabled by default.
4. There is no built-in safety net limiting unlimited reads.
5. Large result sets should not depend on implicit default sizing.

Clients should prefer explicit cursor-driven paging when collections grow.

## Dependency Analysis

The booking endpoints depend on a small chain of modules and resources.

```mermaid
graph LR
    Router["AshDeskWeb.Router"]
    JsonApiRouter["AshDeskWeb.AshJsonApiRouter"]
    Domain["AshDesk.BookingDomain"]
    Booking["Booking Resource"]
    Facility["Facility Resource"]
    Policies["Policies and Field Policies"]
    StateMachine["State Machine Transitions"]
    Oban["Expiration Trigger"]
    Repo["PostgreSQL Bookings Table"]

    Router --> JsonApiRouter
    JsonApiRouter --> Domain
    Domain --> Booking
    Domain --> Facility
    Booking --> Policies
    Booking --> StateMachine
    Booking --> Oban
    Booking --> Repo
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:19-42](file://lib/ash_desk_web/router.ex#L19-L42)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/booking_domain/booking.ex:1-74](file://lib/ash_desk/booking_domain/booking.ex#L1-L74)

Cross-resource dependency exists primarily through `facility_id`. Deleting a booking removes one row; deleting the referenced facility may constrain bookings through foreign-key semantics at the data layer. Overlap enforcement runs through PostgreSQL, not through Elixir read-path code.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:133-173](file://lib/ash_desk/booking_domain/booking.ex#L133-L173)
- [lib/ash_desk/booking_domain/booking.ex:270-287](file://lib/ash_desk/booking_domain/booking.ex#L270-L287)

## Performance Considerations

The following considerations apply directly to how the booking endpoints are configured and validated:

| Concern | Current behavior | Recommendation |
|---|---|---|
| List volume | No default page size | Supply explicit keyset cursors for large datasets |
| Keyset support | Enabled via `keyset?` | Use cursor-based paging in production clients |
| Future-window validation | Checks start time now and 365-day maximum | Reject clearly invalid requests early |
| End-time validation | Attribute level and action-level rules | Keep both for defensive consistency |
| Financial fields | Decimal constraints enforce non-negative values | Treat zero as a meaningful boundary, not free |
| Hours bounds | Attribute constraint 1–720 | Preserve upper bound when calculating durations |
| Expiration scheduling | One Oban job per booking | Monitor queue depth after bulk creation |
| Overlap check | PostgreSQL exclusion constraint | Avoid retry storms around colliding time windows |
| Serialization costs | JSON:API envelope adds `type`, `id`, `attributes`, and `links` | Include only selected fields when clients need partial reads |

## Troubleshooting Guide

### Common HTTP and validation outcomes

| Symptom | Likely cause | What to inspect |
|---|---|---|
| `errors` array with missing field | Required attribute absent or attribute rejected during accept | Confirm all required attributes are present in `data.attributes` |
| `must be in the future` | `start_time` is before the current time | Send a future UTC timestamp |
| `must be within the next 365 days` | Planning too far ahead | Reduce `start_time` within one year |
| `must equal start_time plus hours` | Duration mismatch | Ensure `end_time == start_time + hours` |
| `must be after start_time` | End-time before start-time | Swap or correct timestamps |
| Maximum hours exceeded | `hours > 720` | Reduce duration to 720 hours or fewer |
| Unknown booking ID on delete | Idempotent lookup failure | Verify UUID and ownership context |
| Confirmation fails | Offer expired | Use a `expires_at` later than the confirmation attempt |
| `type` mismatch | Client sends wrong top-level resource type | Use `booking` for all booking objects |

### How fingerprint exposure reveals policy problems

Tests verify that non-admin responses do not contain `min_acceptable_rate`, `caller_fingerprint`, or other sensitive values. When fingerprints unexpectedly appear, investigate:

1. Whether the actor includes `admin: true`.
2. Whether field policy coverage is correctly configured.
3. Whether a custom projection selects `caller_fingerprint`.
4. Whether the client explicitly passes `caller_fingerprint` without expecting it in responses.

For the public path, the absence of `caller_fingerprint` from encoded output is intentional. Only admin actors with appropriate selection can view it.

**Section sources**
- [test/ash_desk/booking_lifecycle_test.exs:26-87](file://test/ash_desk/booking_lifecycle_test.exs#L26-L87)
- [test/ash_desk_web/agentic_api_test.exs:20-37](file://test/ash_desk_web/agentic_api_test.exs#L20-L37)
- [test/ash_desk_web/agentic_api_test.exs:126-146](file://test/ash_desk_web/agentic_api_test.exs#L126-L146)
- [test/ash_desk_web/agentic_api_test.exs:200-216](file://test/ash_desk_web/agentic_api_test.exs#L200-L216)

## Conclusion

The standard booking endpoints provide a conventional JSON:API interface over a stateful, policy-aware Ash resource:

| Endpoint | Method | Route base | Primary purpose |
|---|---|---|---|
| List bookings | `GET` | `/bookings` | Public read with optional keyset pagination |
| Create booking | `POST` | `/bookings` | Bounded, validated creation with expiration scheduling |
| Update booking | `PATCH` | `/bookings/:id` | Falls back to read mapping; use explicit lifecycle routes |
| Delete booking | `DELETE` | `/bookings/:id` | Destroy with serialized deletion result |

The important operational differences between these routes and the lifecycle routes are intentional. General CRUD paths expose safe, broadly permitted operations, while lifecycle changes require explicit routes and state checks. Read access is intentionally public, whereas mutation and destruction require an admin actor, and `caller_fingerprint` remains protected behind a narrow field policy.

Clients should treat list responses as unbounded unless explicit keyset cursors are supplied, validate all required fields before posting, and use the documented lifecycle endpoints rather than treating `PATCH /bookings/:id` as a general updater.