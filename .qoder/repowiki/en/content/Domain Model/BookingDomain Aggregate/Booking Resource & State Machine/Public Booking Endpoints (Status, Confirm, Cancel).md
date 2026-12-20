# Public Booking Endpoints (Status, Confirm, Cancel)

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [priv/resource_snapshots/repo/bookings/20261219081428.json](file://priv/resource_snapshots/repo/bookings/20261219081428.json)
- [test/ash_desk_web/booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [test/ash_desk/booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [test/ash_desk/booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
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
10. [Appendices](#appendices)

## Introduction

This document describes the public Booking JSON:API endpoints under `/api/bookings` that are declared by the `json_api` block in the `Booking` resource and routed through the application router and Ash JSON:API router. It covers three operations:

| Endpoint | Method | URL Pattern | Action | Primary Purpose |
|---|---:|---|---|---|
| Booking status lookup | GET | `/api/bookings/:id/status` | `get :booking_status` | Return the booking identifier, current status, and expiration time without exposing pricing or internal fields. |
| Confirm booking | PATCH | `/api/bookings/:id/confirm` | `patch :confirm` | Move a pending booking to confirmed if its offer has not expired. |
| Cancel booking | PATCH | `/api/bookings/:id/cancel` | `patch :cancel` | Move an eligible pending or confirmed booking to cancelled. |

The domain enables JSON:API authorization at the Domain level while the Booking resource grants read access to every caller. The resource declares `default_fields: [:id, :status, :expires_at]` for the status endpoint so clients receive only the three documented attributes. Cross-origin requests are served permissively only for static agent assets; the API endpoints themselves are not CORS preflight targets.

## Project Structure

The relevant implementation is split across four files:

- `lib/ash_desk/booking_domain/booking.ex` declares the `Booking` resource, its state machine, actions, validations, policies, and the `json_api` route table.
- `lib/ash_desk/booking_domain.ex` registers the `AshJsonApi.Domain` extension and enables authorization at the Domain level.
- `lib/ash_desk_web/router.ex` mounts the JSON:API router under `/api/json` and `/api`, so each route becomes reachable as `/api/bookings/...`.
- `lib/ash_desk_web/ash_json_api_router.ex` wires `AshDesk.BookingDomain` to the generated JSON:API router.
- `lib/ash_desk_web/plugs/agentic_cors.ex` answers `OPTIONS` preflight requests only for public asset paths.

```mermaid
flowchart TD
    Client["HTTP client"] --> Router["Phoenix Router<br/>scope /api/json"]
    Router --> JsonRouter["AshJsonApiRouter<br/>domains: BookingDomain"]
    JsonRouter --> StatusRoute["GET /bookings/:id/status<br/>get :booking_status"]
    JsonRouter --> ConfirmRoute["PATCH /bookings/:id/confirm<br/>patch :confirm"]
    JsonRouter --> CancelRoute["PATCH /bookings/:id/cancel<br/>patch :cancel"]
    StatusRoute --> Resource["Booking resource action"]
    ConfirmRoute --> Resource
    CancelRoute --> Resource
    Resource --> Repo["PostgreSQL bookings table"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:14-23](file://lib/ash_desk_web/router.ex#L14-L23)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)
- [lib/ash_desk/booking_domain.ex:8-11](file://lib/ash_desk/booking_domain.ex#L8-L11)
- [lib/ash_desk_web/router.ex:14-23](file://lib/ash_desk_web/router.ex#L14-L23)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Core Components

### Booking resource declarations

The `Booking` resource uses `AshStateMachine`, `AshJsonApi.Resource`, and `AshOban`, and is attached to the `BookingDomain` domain. Its lifecycle permits these transitions:

- `pending → confirmed` through the `confirm` action.
- `pending → cancelled` through the `cancel` action.
- `pending → expired` through the `expire` action.
- `confirmed → cancelled` through the `cancel` action.

No transition exists from `confirmed` to `confirmed`, `cancelled`, or `expired`. No transition exists from `expired` or `cancelled` back into any active state.

The `json_api.routes` block establishes base path `/bookings` and registers the three public-facing routes. The `booking_status` action narrows selection to `[:id, :status, :expires_at]`. The `create` action accepts facility identifiers, scheduling values, payment fields, cancellation policy metadata, fingerprinting data, and expiration time.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:1-14](file://lib/ash_desk/booking_domain/booking.ex#L1-L14)
- [lib/ash_desk/booking_domain/booking.ex:16-30](file://lib/ash_desk/booking_domain/booking.ex#L16-L30)
- [lib/ash_desk/booking_domain/booking.ex:32-47](file://lib/ash_desk/booking_domain/booking.ex#L32-L47)
- [lib/ash_desk/booking_domain/booking.ex:76-156](file://lib/ash_desk/booking_domain/booking.ex#L76-L156)
- [lib/ash_desk/booking_domain/booking.ex:158-196](file://lib/ash_desk/booking_domain/booking.ex#L158-L196)

### Routing assembly

The Phoenix router applies the `api` pipeline accepting JSON and then forwards `/` under `/api/json` to `AshJsonApiRouter`. A second scope also forwards `/` under `/api` to the same router, which is why documentation may refer to `/api/bookings`. The router does not include authentication plugs on either scope.

The JSON:API router itself only requires the `BookingDomain` module and the OpenAPI mount point. It inherits the Domain-level configuration where `authorize? true` is set.

**Section sources**
- [lib/ash_desk_web/router.ex:14-37](file://lib/ash_desk_web/router.ex#L14-L37)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:8-11](file://lib/ash_desk/booking_domain.ex#L8-L11)

### Access control summary

| Layer | Setting | Effect on these endpoints |
|---|---|---|
| Domain | `authorization do authorize :always end` | Domain authorization permits all callers for registered resources. |
| Domain | `json_api do authorize? true end` | Each JSON:API action passes through the resource authorizers. |
| Booking read | `policy action(:read) do authorize_if always() end` | The status read is reachable without credentials. |
| Field policy | default `authorize_if always()` | Most fields remain readable by anonymous actors. |
| Field policy | `caller_fingerprint` requires admin | The field is intentionally excluded from the status response and from general public access. |
| CORS | `AgenticCors` | No CORS headers or preflight replies are applied to `/api/*`. |

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:158-196](file://lib/ash_desk/booking_domain/booking.ex#L158-L196)
- [lib/ash_desk/booking_domain.ex:22-31](file://lib/ash_desk/booking_domain.ex#L22-L31)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

## Architecture Overview

```mermaid
graph TB
    subgraph PhoenixRouting["Phoenix routing"]
        ApiScope["/api/json + /api scopes"]
        ApiRouter["AshJsonApiRouter"]
    end

    subgraph BookingDomain["BookingDomain and Booking resource"]
        ReadAction["read :read"]
        StatusAction["read :booking_status"]
        CreateAction["create :create"]
        ConfirmAction["update :confirm"]
        CancelAction["update :cancel"]
        ExpireAction["update :expire"]
        DestroyAction["destroy :destroy"]
        StateMachine["State machine<br/>pending, confirmed, cancelled, expired"]
        Validation["Guard validators"]
        Policy["Field and read policies"]
    end

    subgraph Persistence["PostgreSQL"]
        BookingsTable["bookings"]
        OverlapConstraint["bookings_no_overlap exclusion constraint"]
        BtreeExtension["btree_gist extension"]
    end

    ApiScope --> ApiRouter
    ApiRouter --> StatusAction
    ApiRouter --> ConfirmAction
    ApiRouter --> CancelAction
    StatusAction --> Policy
    StatusAction --> StateMachine
    StatusAction --> BookingsTable
    ConfirmAction --> Validation
    ConfirmAction --> StateMachine
    ConfirmAction --> Policy
    CancelAction --> StateMachine
    CancelAction --> Policy
    CreateAction --> Validation
    CreateAction --> StateMachine
    CreateAction --> Policy
    ValidateState["Bookings must match transition rules"]
    StateMachine --> ValidateState
    BookingsTable --> OverlapConstraint
    OverlapConstraint --> BtreeExtension
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:14-37](file://lib/ash_desk_web/router.ex#L14-L37)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain/booking.ex:16-74](file://lib/ash_desk/booking_domain/booking.ex#L16-L74)
- [lib/ash_desk/booking_domain/booking.ex:76-196](file://lib/ash_desk/booking_domain/booking.ex#L76-L196)

## Detailed Component Analysis

### GET /api/bookings/:id/status

| Property | Value |
|---|---|
| HTTP method | `GET` |
| Base path | `/bookings` |
| Route pattern | `/:id/status` |
| Full URL | `/api/bookings/:id/status` |
| Required path parameter | `:id` — a valid UUID string matching the primary key |
| Request body | Not applicable |
| Required headers | `Accept: application/json` |
| Default selected attributes | `id`, `status`, `expires_at` |
| Success status code | `200 OK` |
| Error status codes | `404 Not Found` for unknown `:id`; validation error payloads when downstream processing fails |

#### Response shape on success

A successful request returns a JSON:API document containing exactly one booking node:

| JSON property | Type | Description |
|---|---|---|
| `data.id` | `uuid` | The booking primary key. |
| `data.type` | `"booking"` | Stable JSON:API resource type. |
| `data.attributes.id` | `uuid` | Duplicate of `data.id`. |
| `data.attributes.status` | `text` enum | One of `pending`, `confirmed`, `cancelled`, or `expired`. |
| `data.attributes.expires_at` | `utc_datetime_usec` | ISO 8601 UTC timestamp stored with microsecond precision. |

The status test asserts that the top-level attributes contain only `id`, `status`, and `expires_at`. It also verifies that `min_acceptable_rate`, `caller_fingerprint`, and `total_price` are absent from the serialized payload.

#### Request example

```bash
curl -i https://example.com/api/bookings/3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a/status \
  -H "Accept: application/json"
```

#### Example success response

```json
{
  "data": {
    "id": "3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a",
    "type": "booking",
    "attributes": {
      "id": "3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a",
      "status": "pending",
      "expires_at": "2026-12-19T10:00:00Z"
    }
  }
}
```

The status test confirms the following behaviors:

- The response status is `200`.
- `data.type` is `booking`.
- `data.attributes.status` reflects the actual persisted value.
- Subsequent calls after `:confirm` return `confirmed`.
- Subsequent calls after `:cancel` return `cancelled`.
- Subsequent calls after `:expire` return `expired`.
- An unknown UUID returns `404` with an error array inside the response body.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)
- [lib/ash_desk/booking_domain/booking.ex:84-90](file://lib/ash_desk/booking_domain/booking.ex#L84-L90)
- [test/ash_desk_web/booking_status_api_test.exs:16-42](file://test/ash_desk_web/booking_status_api_test.exs#L16-L42)
- [test/ash_desk_web/booking_status_api_test.exs:44-84](file://test/ash_desk_web/booking_status_api_test.exs#L44-L84)
- [test/ash_desk_web/booking_status_api_test.exs:86-88](file://test/ash_desk_web/booking_status_api_test.exs#L86-L88)

### PATCH /api/bookings/:id/confirm

| Property | Value |
|---|---|
| HTTP method | `PATCH` |
| Base path | `/bookings` |
| Route pattern | `/:id/confirm` |
| Full URL | `/api/bookings/:id/confirm` |
| Required path parameter | `:id` — the existing booking's UUID |
| Request body | Empty object is sufficient because no attribute write is required before the guard |
| Required headers | `Content-Type: application/json` |
| Success status code | `200 OK` |
| Error status codes | `422 Unprocessable Entity` for validation failures; state-machine errors for invalid transitions |

#### Validation behavior

The `confirm` action contains one explicit validator:

- `compare(:expires_at, greater_than: &TimeWindow.now/0)`
- Failure message: `"booking has expired"`

If `expires_at` is equal to or earlier than the current server time, confirmation fails and the record remains unchanged. The lifecycle test confirms that confirming a past-due booking produces the expected error message and leaves the status as `pending`.

#### Transition behavior

The `confirm` action ends with `change transition_state(:confirmed)`. The available source states are determined by the `state_machine`:

| Current state | Can call `confirm`? | Result |
|---|---|---|
| `pending` | Yes | Moves to `confirmed` if `expires_at` is still in the future. |
| `confirmed` | No | State-machine error because no transition exists from `confirmed` to `confirmed`. |
| `cancelled` | No | State-machine error because no transition exists from `cancelled` to `confirmed`. |
| `expired` | No | State-machine error because no transition exists from `expired` to `confirmed`. |

Calling `confirm` on an already confirmed or cancelled row therefore raises a state-machine error rather than succeeding silently. Clients should treat the returned error as non-retryable unless the caller explicitly retries after verifying the current status.

#### Request examples

Successful confirmation of a pending booking:

```bash
curl -iX PATCH https://example.com/api/bookings/3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a/confirm \
  -H "Content-Type: application/json" \
  -d "{}"
```

Confirmation attempt after the offer has expired:

```bash
curl -iX PATCH https://example.com/api/bookings/bad-expire-id/status \
  -H "Content-Type: application/json" \
  -d "{}"
```

#### Example success response

```json
{
  "data": {
    "id": "3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a",
    "type": "booking",
    "attributes": {
      "status": "confirmed"
    }
  }
}
```

#### Example failure responses

Expired confirmation attempt:

```json
{
  "errors": [
    {
      "detail": "booking has expired"
    }
  ]
}
```

Already confirmed or cancelled confirmation attempt:

```json
{
  "errors": [
    {
      "detail": "Invalid transition"
    }
  ]
}
```

The exact JSON:API detail text depends on the configured Ash JSON:API error renderer, but the underlying cause is always a missing state-machine transition or a failed comparison validator.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)
- [lib/ash_desk/booking_domain/booking.ex:32-47](file://lib/ash_desk/booking_domain/booking.ex#L32-L47)
- [lib/ash_desk/booking_domain/booking.ex:140-151](file://lib/ash_desk/booking_domain/booking.ex#L140-L151)
- [test/ash_desk/booking_lifecycle_test.exs:142-171](file://test/ash_desk/booking_lifecycle_test.exs#L142-L171)

### PATCH /api/bookings/:id/cancel

| Property | Value |
|---|---|
| HTTP method | `PATCH` |
| Base path | `/bookings` |
| Route pattern | `/:id/cancel` |
| Full URL | `/api/bookings/:id/cancel` |
| Required path parameter | `:id` — the existing booking's UUID |
| Request body | Empty object is sufficient because no attribute write precedes the transition |
| Required headers | `Content-Type: application/json` |
| Success status code | `200 OK` |
| Error status codes | State-machine errors for ineligible source states |

#### Allowed caller states

| Current state | Can call `cancel`? | Result |
|---|---|---|
| `pending` | Yes | Moves to `cancelled`. |
| `confirmed` | Yes | Moves to `cancelled`. |
| `cancelled` | No | No matching transition from `cancelled` to `cancelled`. |
| `expired` | No | No matching transition from `expired` to `cancelled`. |

The `cancel` action performs only `change transition_state(:cancelled)`. It has no time-based guard, so it can cancel an overdue pending booking even when `expires_at` has passed. The lifecycle test validates this explicitly: after confirmation and subsequent start-time passage, the booking remains cancellable.

Cancellation matters for overlap behavior too. The PostgreSQL exclusion constraint includes only `pending` and `confirmed` rows under `WHERE (status IN ('pending', 'confirmed'))`. Once a row is `cancelled`, it no longer participates in the exclusion check, allowing another booking to reuse the facility slot.

#### Request example

```bash
curl -iX PATCH https://example.com/api/bookings/3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a/cancel \
  -H "Content-Type: application/json" \
  -d "{}"
```

#### Example success response

```json
{
  "data": {
    "id": "3f2504e0-4f89-11e4-9a6a-8b9c0d1e2f3a",
    "type": "booking",
    "attributes": {
      "status": "cancelled"
    }
  }
}
```

#### Example failure responses

Cancel attempt on an already cancelled or expired row:

```json
{
  "errors": [
    {
      "detail": "Invalid transition"
    }
  ]
}
```

Overlap-related errors occur during the `create` action rather than `cancel`, but the two operations work together conceptually: create can fail with a database constraint violation, whereas cancel releases the constrained slot permanently.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)
- [lib/ash_desk/booking_domain/booking.ex:32-47](file://lib/ash_desk/booking_domain/booking.ex#L32-L47)
- [lib/ash_desk/booking_domain/booking.ex:49-74](file://lib/ash_desk/booking_domain/booking.ex#L49-L74)
- [lib/ash_desk/booking_domain/booking.ex:153-157](file://lib/ash_desk/booking_domain/booking.ex#L153-L157)
- [test/ash_desk/booking_lifecycle_test.exs:114-126](file://test/ash_desk/booking_lifecycle_test.exs#L114-L126)
- [test/ash_desk/booking_overlap_test.exs:83-112](file://test/ash_desk/booking_overlap_test.exs#L83-L112)

### AgenticCors interaction

`AgenticCors` implements `Plug` and inspects `request_path` before modifying the connection. It recognizes these paths:

- `/agent-manifest.json`
- `/<name>.network.json`
- `/links.json`
- `/actions.js`
- `/agent-mcp.json`
- `/universal-bridge.js`
- Any path beginning with `/.well-known/`

For those paths it adds:

- `access-control-allow-origin: *`
- `OPTIONS` answers with `204 No Content` plus `access-control-allow-methods`, `access-control-allow-headers`, and `access-control-max-age`

All other paths pass through unchanged. Because none of the listed patterns begins with `/api/`, the public Booking endpoints never receive CORS headers from this plug. Cross-origin JavaScript clients can therefore use discovery assets directly, while backend-to-backend API calls do not depend on browser preflight results.

**Section sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### Data model reference

The snapshot describes the PostgreSQL mapping used by the public endpoints:

| Attribute | Database type | JSON role | Constraints / defaults |
|---|---|---|---|
| `id` | `uuid` | Public key in every response | Generated UUID; primary key; non-nil |
| `start_time` | `utc_datetime_usec` | Internal scheduling attribute | Non-nil; validated to be in the future |
| `end_time` | `utc_datetime_usec` | Internal scheduling attribute | Must equal `start_time + hours` |
| `hours` | `bigint` | Scheduling duration | Non-nil |
| `agreed_hourly_rate` | `decimal` | Pricing attribute | Non-nil decimal |
| `total_price` | `decimal` | Pricing attribute | Non-nil decimal |
| `cancellation_policy` | `text` | Policy string | Defaults to `non_refundable` |
| `caller_fingerprint` | `text` | Audit and admin-only field | Nullable; protected by admin field policy |
| `expires_at` | `utc_datetime_usec` | Public expiration field; non-nil | Used by confirmation guard and expiry trigger |
| `inserted_at` | `utc_datetime_usec` | Audit timestamp | Non-nil UTC timestamp |
| `updated_at` | `utc_datetime_usec` | Audit timestamp | Non-nil UTC timestamp |
| `status` | `text` | Public state field | Defaults to `pending`; drives transitions |
| `facility_id` | `uuid` | Foreign key | References `facilities.id` |

The status endpoint restricts serialization to `id`, `status`, and `expires_at`. Consumers should assume pricing, scheduling, fingerprint, and audit columns are absent from the status payload and must not rely on their presence in the `attributes` object.

**Section sources**
- [priv/resource_snapshots/repo/bookings/20261219081428.json:1-147](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L147)
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)
- [lib/ash_desk/booking_domain/booking.ex:84-90](file://lib/ash_desk/booking_domain/booking.ex#L84-L90)
- [lib/ash_desk/booking_domain/booking.ex:92-136](file://lib/ash_desk/booking_domain/booking.ex#L92-L136)
- [lib/ash_desk/booking_domain/booking.ex:158-196](file://lib/ash_desk/booking_domain/booking.ex#L158-L196)

## Dependency Analysis

```mermaid
graph LR
    PhoenixRouter["Phoenix router"] --> JsonApiRouter["AshJsonApiRouter"]
    JsonApiRouter --> BookingDomain["BookingDomain"]
    BookingDomain --> BookingResource["Booking resource"]
    BookingResource --> BookingStateMachine["State machine"]
    BookingResource --> ExpiryAction["oban expire trigger"]
    BookingResource --> PostgresDataLayer["Postgres data layer"]
    PostgresDataLayer --> OverlapConstraint["bookings_no_overlap"]
    BookingResource --> FieldPolicies["Read and field policies"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:14-23](file://lib/ash_desk_web/router.ex#L14-L23)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:8-31](file://lib/ash_desk/booking_domain.ex#L8-L31)
- [lib/ash_desk/booking_domain/booking.ex:16-47](file://lib/ash_desk/booking_domain/booking.ex#L16-L47)
- [lib/ash_desk/booking_domain/booking.ex:49-74](file://lib/ash_desk/booking_domain/booking.ex#L49-L74)
- [lib/ash_desk/booking_domain/booking.ex:158-196](file://lib/ash_desk/booking_domain/booking.ex#L158-L196)

The router depends only on the JSON:API router. The JSON:API router depends only on the domain module. The domain exposes the resource, which encapsulates the state machine, persistence, Oban trigger wiring, field policies, and JSON:API route declarations. There are no circular controller dependencies between the CORS plug and the booking routes; the plug acts purely on `request_path`.

**Section sources**
- [lib/ash_desk_web/router.ex:14-37](file://lib/ash_desk_web/router.ex#L14-L37)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:8-31](file://lib/ash_desk/booking_domain.ex#L8-L31)
- [lib/ash_desk/booking_domain/booking.ex:16-196](file://lib/ash_desk/booking_domain/booking.ex#L16-L196)

## Performance Considerations

- The status action uses `prepare build(select: [:id, :status, :expires_at])`, which reduces the column set fetched from the database and avoids returning pricing or administrative fields.
- The primary-key lookup maps directly onto the `uuid` primary index. Clients should cache short-lived state such as `pending`, because repeated polling within one request lifetime produces identical responses.
- Confirmation and cancellation touch only one row and trigger a single-state transition. They do not perform cross-row overlap checks themselves; the exclusion constraint instead protects overlapping `create` operations for active rows.
- The expiration trigger schedules one background job per created booking at `expires_at`. Running every minute processes only eligible `pending` rows whose `expires_at` is in the past, so completed confirmations and cancellations do not generate additional jobs.
- CORS inspection evaluates the request path against exact strings, one regular expression, and a prefix check. It performs O(1) work and is not invoked for the API routes.

[No sources needed since this section provides general guidance derived from the referenced components]

## Troubleshooting Guide

### Invalid UUID path parameter

**Symptom:** `404 Not Found` with an empty or empty-looking `errors` list.

**Cause:** The status action uses a primary-key lookup. A malformed UUID or an ID belonging to another tenant cannot resolve to a booking.

**Resolution:** Ensure the path segment is a 36-character lowercase hexadecimal UUID including dashes. Validate it client-side before issuing the request, and retry only after logging the exact endpoint and path.

**Validation evidence:** The status test issues a request with `Ecto.UUID.generate()` and expects `404` plus a non-empty error array.

**Section sources**
- [test/ash_desk_web/booking_status_api_test.exs:86-88](file://test/ash_desk_web/booking_status_api_test.exs#L86-L88)

### Expired confirmation attempt

**Symptom:** `422 Unprocessable Entity` with a validation error mentioning the booking having expired.

**Cause:** The `confirm` validator compares `expires_at` strictly to `TimeWindow.now/0`. An equality or earlier value causes immediate rejection before the state transition runs.

**Resolution:** Refresh the booking status first. If `expires_at` is in the past, confirm again only if `status` is still `pending` and `expires_at` is still ahead of server time. Do not keep retrying indefinitely.

**Important note:** Even though confirmation fails, `:cancel` remains legal for a past-due `pending` booking. The lifecycle test asserts that the expired-pending booking stays `pending` after the failed confirm and can still be cancelled.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:140-151](file://lib/ash_desk/booking_domain/booking.ex#L140-L151)
- [test/ash_desk/booking_lifecycle_test.exs:142-171](file://test/ash_desk/booking_lifecycle_test.exs#L142-L171)

### Already confirmed or cancelled confirm or cancel attempts

**Symptom:** State-machine error indicating an invalid transition.

**Cause:** The `state_machine` block defines transitions into `confirmed` only from `pending`, and into `cancelled` only from `pending` or `confirmed`. Calling `confirm` on `confirmed`, `cancelled`, or `expired`, or calling `cancel` on `cancelled` or `expired`, has no target transition.

**Resolution:** Call the status endpoint first. For a confirmed booking, skip the confirm step entirely. For a cancelled or expired booking, handle the failure as terminal rather than retrying automatically.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:32-47](file://lib/ash_desk/booking_domain/booking.ex#L32-L47)
- [lib/ash_desk/booking_domain/booking.ex:153-157](file://lib/ash_desk/booking_domain/booking.ex#L153-L157)

### Duplicate overlap failure

**Symptom:** `create` fails with a database exception whose message indicates that the requested time slot is already booked for the facility.

**Cause:** The `bookings_no_overlap` exclusion constraint prevents overlapping `[start_time, end_time)` ranges on the same `facility_id` for rows where `status` is `pending` or `confirmed`.

**Resolution:** Check the existing booking’s time range. A new booking ending at the same instant as another’s start is permitted because the constraint uses a half-open range. Retry only with a different time window.

**Important distinction:** This error occurs during `create`, not during `confirm` or `cancel`. Cancellation changes the status to `cancelled`, which removes the row from the exclusion constraint and frees the slot.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:49-74](file://lib/ash_desk/booking_domain/booking.ex#L49-L74)
- [test/ash_desk/booking_overlap_test.exs:24-50](file://test/ash_desk/booking_overlap_test.exs#L24-L50)
- [test/ash_desk/booking_overlap_test.exs:52-74](file://test/ash_desk/booking_overlap_test.exs#L52-L74)
- [test/ash_desk/booking_overlap_test.exs:76-112](file://test/ash_desk/booking_overlap_test.exs#L76-L112)

### Malformed or inconsistent booking payload

**Symptom:** `create` rejects the payload before reaching the overlap constraint.

**Common causes:**

| Payload problem | Validation result | Resolution |
|---|---|---|
| `start_time` in the past | Message contains “must be in the future” | Schedule only future start times. |
| `start_time` more than 365 days ahead | Message contains “must be within the next 365 days” | Use a closer planning horizon. |
| `end_time ≠ start_time + hours` | Message contains “must equal start_time plus hours” | Derive `end_time` consistently from `start_time` and `hours`. |
| `hours` beyond the implemented maximum | Message references the maximum limit | Keep `hours` within the supported range. |
| Decimal price fields not compatible with `decimal` | Attribute or cast error | Supply stable numeric strings or proper decimal representations. |
| `cancellation_policy` accepted as `text` | Only type casting can reject it | Preserve the original string value; do not serialize it as nested metadata unless the consumer schema allows it. |

The status endpoint never returns these fields, so consumers validating responses must allow them to be absent even when the underlying row contains values.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:92-136](file://lib/ash_desk/booking_domain/booking.ex#L92-L136)
- [test/ash_desk/booking_lifecycle_test.exs:28-109](file://test/ash_desk/booking_lifecycle_test.exs#L28-L109)
- [priv/resource_snapshots/repo/bookings/20261219081428.json:1-147](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L147)

### CORS preflight confusion

**Symptom:** Browser console reports a CORS issue when requesting `/api/*`, or a tool assumes a `204 OPTIONS` response.

**Cause:** `AgenticCors` only handles the listed agent-discovery assets. It does not match `/api/bookings/...`.

**Resolution:** Do not rely on browser preflight for these endpoints. Use direct POST/PATCH requests from controlled servers, and reserve `OPTIONS` handling for the documented static asset paths.

**Section sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

## Conclusion

The public Booking endpoints provide three focused operations behind a single `uuid` path parameter:

- `GET /api/bookings/:id/status` returns exactly `id`, `status`, and `expires_at` for any readable booking, including cancelled and expired records.
- `PATCH /api/bookings/:id/confirm` moves `pending` to `confirmed` when `expires_at` is still ahead of server time; otherwise it returns a validation error named “booking has expired.” Calling it on non-`pending` rows raises a state-machine error.
- `PATCH /api/bookings/:id/cancel` moves `pending` or `confirmed` to `cancelled`, releasing the facility slot from the overlap exclusion constraint.

Authorization relies on the Domain enabling JSON:API authorization combined with broad permissive read policies, making the status and mutation endpoints reachable without credentials. CORS remains scoped to public asset paths and does not apply to the API routes. Consumers should validate UUIDs, refresh state before mutations, avoid retry loops on expired or terminal states, and remember that timing and overlap errors belong to `create`, not to `confirm` or `cancel`.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Request and response decision flow

```mermaid
flowchart TD
    Start(["Public booking request"]) --> Match{"Path matches<br/>/bookings/:id/status"}
    Match -->|Yes| StatusLookup["Primary-key lookup<br/>select id, status, expires_at"]
    StatusLookup --> Found{"Row found?"}
    Found -->|No| NotFound["Return 404 with errors"]
    Found -->|Yes| StatusOk["Return 200 data bookinq with status and expires_at"]

    Match -->|No| ConfirmCancel{"Path ends with<br/>/confirm or /cancel"}
    ConfirmCancel -->|No| OtherAction["Other Booking action handled elsewhere"]
    ConfirmCancel -->|Yes| StateCheck["Validate current state and guards"]
    StateCheck --> ValidTransition{"Valid transition?"}
    ValidTransition -->|No| StateError["Return state-machine error"]
    ValidTransition -->|Yes| Commit["Apply change_state"]
    Commit --> Done(["Return updated booking data"])
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:20-30](file://lib/ash_desk/booking_domain/booking.ex#L20-L30)
- [lib/ash_desk/booking_domain/booking.ex:32-47](file://lib/ash_desk/booking_domain/booking.ex#L32-L47)
- [lib/ash_desk/booking_domain/booking.ex:140-157](file://lib/ash_desk/booking_domain/booking.ex#L140-L157)