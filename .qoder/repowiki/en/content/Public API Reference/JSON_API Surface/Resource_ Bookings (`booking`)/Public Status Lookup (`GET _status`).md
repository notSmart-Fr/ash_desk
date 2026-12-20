# Public Status Lookup (`GET /status`)

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
</cite>

## Table of Contents

1. [Introduction](#introduction)
2. [Endpoint Summary](#endpoint-summary)
3. [Project Structure and Routing Path](#project-structure-and-routing-path)
4. [Public Action Definition and Return Columns](#public-action-definition-and-return-columns)
5. [Request Format](#request-format)
6. [Success Response Shape](#success-response-shape)
7. [Failure Responses](#failure-responses)
8. [Security Considerations](#security-considerations)
9. [Client Decision Flow](#client-decision-flow)
10. [Test Evidence and Troubleshooting](#test-evidence-and-troubleshooting)
11. [Conclusion](#conclusion)

## Introduction

The public status lookup is a read-only shortcut for clients that do not need full booking detail. A consumer only needs to know three facts about a booking:

- its identity,
- its current lifecycle state, and
- when it becomes invalid.

It deliberately excludes facility information, pricing, cancellation policy, caller fingerprint data, negotiation context, timestamps used by overlap constraints, and other attributes returned by the primary `read` action.

This document explains the declared route, request contract, response shape, error behavior, security implications, and how a client can use the returned `status` value when deciding whether a confirm operation remains legal.

## Endpoint Summary

| Aspect | Value |
|---|---|
| Action name | `:booking_status` |
| HTTP method | `GET` |
| Route | `/api/bookings/:id/status` |
| Resource type | `booking` |
| Path parameter | Booking UUID |
| Request body | None |
| Success status code | `200 OK` |
| Response type field | `data.type == "booking"` |
| Data attribute set | `id`, `status`, `expires_at` |
| Failure handling | Ash resource-not-found returns JSON with an `errors` array; Phoenix JSON default rendering produces `errors.detail` from the template name |

The endpoint is served as part of the JSON:API router wired under `/api/json`, while the test suite exercises the public-facing `/api` routing prefix. Both share the same `AshJsonApiRouter` implementation.

**Section sources**
- [routing path definition in `json_api.routes`](file://lib/ash_desk/booking_domain/booking.ex#L1-L20)
- [/api/json routing block](file://lib/ash_desk_web/router.ex#L18-L33)
- [/api forwarding block](file://lib/ash_desk_web/router.ex#L35-L41)
- [JSON:API router declaration](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [status endpoint tests](file://test/ash_desk_web/booking_status_api_test.exs#L1-L24)

## Project Structure and Routing Path

The booking resource is exposed through two related routing layers:

1. The application router forwards `/api/json` and `/api` into `AshDeskWeb.AshJsonApiRouter`.
2. That router registers `AshDesk.BookingDomain`, which declares a JSON:API route for `:booking_status`.

```mermaid
graph TB
    Client["HTTP Client"] --> Router["Phoenix.Router<br/>scopes /api/json and /api"]
    Router --> JsonApiRouter["AshJsonApiRouter<br/>domain = BookingDomain"]
    JsonApiRouter --> BookingResource["Booking resource<br/>base = /bookings"]
    BookingResource --> StatusRoute["GET /:id/status<br/>action = :booking_status"]
    StatusRoute --> SelectClause["Narrow SELECT columns<br/>id + status + expires_at"]
    SelectClause --> Database["Bookings table"]
```

**Diagram sources**
- [/api/json and /api scopes](file://lib/ash_desk_web/router.ex#L18-L41)
- [JSON:API router declaration](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [Booking base route](file://lib/ash_desk/booking_domain/booking.ex#L1-L20)
- [Status select clause](file://lib/ash_desk/booking_domain/booking.ex#L140-L150)

The effective URL used by public consumers is `/api/bookings/:id/status`. Tests construct this path directly and also verify that negotiation offer results include a working `status_url` pointing at the created booking.

**Section sources**
- [application routing](file://lib/ash_desk_web/router.ex#L18-L41)
- [JSON:API router](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [status_url assertion test](file://test/ash_desk_web/booking_status_api_test.exs#L69-L102)

## Public Action Definition and Return Columns

The public status lookup is declared alongside the primary booking actions. Its distinguishing characteristic is an explicit `prepare build(select:)` clause.

Key elements:

| Element | Declaration | Effect |
|---|---|---|
| Action | `read :booking_status` | Read-style lookup |
| Description | Public status lookup text | Documents intent for tools and generated API surfaces |
| Select | `[:id, :status, :expires_at]` | Restricts column selection before database retrieval |
| Domain authorization | `authorize? true` on domain | Enables per-resource policy evaluation |
| Resource policy | Policy action `:read` allows `always()` | No authentication gate beyond credential presence if the transport requires it |
| Field-level protection | `caller_fingerprint` protected to admin | Prevents non-admin actors from seeing the fingerprint even if selected |

The narrow select is applied at the query-building stage. This is stronger than relying solely on field authorization because fewer columns are fetched in the first place, reducing payload size and limiting the opportunity for downstream code paths or tooling to return extra fields.

The columns returned by this action are exactly:

| Column | Type | Present in response | Notes |
|---|---|---:|---|
| `id` | Attribute | Yes | Primary identifier for PATCH requests |
| `status` | State attribute | Yes | Lifecycle state string in JSON output |
| `expires_at` | Timestamp | Yes | Used by clients to estimate validity and passed to confirm guards |
| All other attributes | Various | No | Excluded by `select:`; examples include pricing, fingerprint, facility identifiers, and timing bounds |

Because the route is a single-record lookup by identifier, pagination options such as keyset pagination configured on `read :read` have no practical effect here. The action performs one record lookup rather than a list scan.

**Section sources**
- [booking status action declaration](file://lib/ash_desk/booking_domain/booking.ex#L140-L150)
- [primary read action with keyset pagination](file://lib/ash_desk/booking_domain/booking.ex#L131-L139)
- [domain authorization flag](file://lib/ash_desk/booking_domain.ex#L9-L13)
- [field policies including caller_fingerprint](file://lib/ash_desk/booking_domain/booking.ex#L105-L124)
- [policy action(:read)](file://lib/ash_desk/booking_domain/booking.ex#L279-L283)
- [attributes-only response assertion](file://test/ash_desk_web/booking_status_api_test.exs#L25-L48)

## Request Format

A status lookup has no query parameters, filtering, or body.

Required path component:

| Component | Example | Meaning |
|---|---:|---|
| Base path | `/api/bookings` | Booking JSON:API base |
| Identifier segment | Booking UUID | Matches the bookings row by primary key |
| Status suffix | `/status` | Selects the `:booking_status` route |

Example request shapes:

```text
GET /api/bookings/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/status HTTP/1.1
Host: example.com
Accept: application/json
```

The server treats `:id` as the booking UUID and routes the request to the `:booking_status` action. No request-body parsing is required.

## Success Response Shape

A successful lookup returns a JSON:API `data` object containing only the three documented attributes.

Response structure:

| Field | Type | Value |
|---|---|---|
| `type` | String | `"booking"` |
| `attributes` | Object | Contains only `id`, `status`, and `expires_at` |
| `id` | String | Booking UUID |
| `attributes.status` | String | Current lifecycle state |
| `attributes.expires_at` | String | ISO 8601 datetime with offset |

Example responses by state:

```text
{
  "data": {
    "type": "booking",
    "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    "attributes": {
      "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      "status": "pending",
      "expires_at": "2026-12-20T08:00:00+00:00"
    }
  }
}
```

Active confirmed booking:

```text
{
  "data": {
    "type": "booking",
    "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    "attributes": {
      "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      "status": "confirmed",
      "expires_at": "2026-12-20T08:00:00+00:00"
    }
  }
}
```

Cancelled booking:

```text
{
  "data": {
    "type": "booking",
    "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    "attributes": {
      "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      "status": "cancelled",
      "expires_at": "2026-12-20T08:00:00+00:00"
    }
  }
}
```

Expired booking:

```text
{
  "data": {
    "type": "booking",
    "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    "attributes": {
      "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      "status": "expired",
      "expires_at": "2026-12-20T08:00:00+00:00"
    }
  }
}
```

The test suite verifies both the exact attribute keys and the equality of returned expiry values against the persisted booking record. It also asserts that sensitive-looking or unrelated fields do not appear in serialized output.

**Section sources**
- [success attributes and type checks](file://test/ash_desk_web/booking_status_api_test.exs#L16-L48)
- [status transition checks for confirmed, cancelled, expired](file://test/ash_desk_web/booking_status_api_test.exs#L50-L67)
- [negotiation offer status_url integration check](file://test/ash_desk_web/booking_status_api_test.exs#L69-L102)

## Failure Responses

### Unknown booking ID

If the UUID exists but there is no matching bookings row, Ash raises a not-found condition. The JSON:API layer converts this into a `404 Not Found` response with an `errors` array.

Representative failure payload:

```text
HTTP/1.1 404 Not Found
Content-Type: application/json

{
  "errors": [
    {
      "detail": "Not Found"
    }
  ]
}
```

The corresponding test uses a freshly generated UUID and asserts the response status and the presence of the top-level `errors` key.

### Existing ID but logically unusable state

This endpoint does **not** return a separate 4xx code simply because a booking is pending, confirmed, cancelled, or expired. All of those states produce `200 OK` responses. Instead:

- A missing row produces `404`.
- A valid booking produces `200` regardless of lifecycle state.
- Confirm legality is checked by the `PATCH :confirm` action, not by this status lookup.

### Default Phoenix JSON error rendering

The project’s `ErrorJSON` module provides a default render callback that converts a template-name status into an `errors.detail` message. This fallback applies when Phoenix renders an unhandled JSON error template name during normal error processing.

**Section sources**
- [unknown id 404 test](file://test/ash_desk_web/booking_status_api_test.exs#L69-L76)
- [error JSON renderer](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)

## Security Considerations

Two mechanisms combine to protect sensitive booking fields:

1. **Column narrowing** — `build(select: [:id, :status, :expires_at])` limits the columns loaded for this action. Even if later infrastructure or debugging code were extended, only those three attributes are requested here.
2. **Field policy** — `caller_fingerprint` authorizes access only to an admin actor through `actor_attribute_equals(:admin, true)`.

The public route therefore avoids leaking `caller_fingerprint`, `total_price`, hourly rate, cancellation policy, facility details, and negotiation metadata. Clients receive only identity, state, and expiry time.

For comparison, the general `read :read` action intentionally permits richer listing capability and uses keyset pagination configuration suited to multi-record queries. The `booking_status` action trades breadth for a narrower, more predictable payload optimized for lightweight polling and negotiation-step validation.

| Concern | Behavior |
|---|---|
| Sensitive fingerprint exposure | Blocked by field policy |
| Pricing leakage | Blocked by narrow select |
| Facility details leakage | Blocked by narrow select |
| Overhead of full row load | Avoided by dedicated select |
| Authentication requirement | Controlled by transport-layer credentials; the resource policy allows `read` generally |
| Pagination benefit | Limited because the action loads one record |

**Section sources**
- [column select clause](file://lib/ash_desk/booking_domain/booking.ex#L140-L150)
- [caller_fingerprint field policy](file://lib/ash_desk/booking_domain/booking.ex#L109-L114)
- [default :star policy](file://lib/ash_desk/booking_domain/booking.ex#L116-L120)
- [read action authorization](file://lib/ash_desk/booking_domain/booking.ex#L279-L283)
- [primary read pagination configuration](file://lib/ash_desk/booking_domain/booking.ex#L131-L139)
- [attribute exclusion assertions](file://test/ash_desk_web/booking_status_api_test.exs#L40-L48)

## Client Decision Flow

A consumer should treat the `status` field as an advisory signal, while allowing the server to enforce final legality.

```mermaid
flowchart TD
    Start(["Client wants to confirm"]) --> FetchStatus["GET /:id/status"]
    FetchStatus --> CheckNotFound{"HTTP 404?"}
    CheckNotFound -->|Yes| NotFound["Stop<br/>ID does not exist"]
    CheckNotFound -->|No| ReadStatus["Read data.attributes.status"]
    ReadStatus --> CheckExpiry{"expires_at > now()?"}
    CheckExpiry -->|No| Expired["Stop<br/>Confirm guard will reject"]
    CheckExpiry -->|Yes| CallPatch["Call PATCH /:id/confirm"]
    CallPatch --> ServerCheck["Server revalidates expires_at"]
    ServerCheck --> ServerLegal{"Confirm still legal?"}
    ServerLegal -->|No| Reject["Return confirmation error<br/>typically 'booking has expired'"]
    ServerLegal -->|Yes| Success["Return updated booking state"]
    NotFound --> End(["End"])
    Expired --> End
    Reject --> End
    Success --> End
```

**Diagram sources**
- [status fetch and attributes](file://test/ash_desk_web/booking_status_api_test.exs#L16-L48)
- [confirm expiration guard](file://lib/ash_desk/booking_domain/booking.ex#L189-L198)
- [confirm acceptance test](file://test/ash_desk/booking_lifecycle_test.exs#L160-L198)
- [failed confirm test expectation](file://test/ash_desk/booking_lifecycle_test.exs#L132-L158)

### Decision rules for common states

| Returned `status` | Client guidance | Why the server matters anyway |
|---|---|---|
| `pending` | Eligible to attempt confirm, provided `expires_at` is still future | The server validates `expires_at > now()` again during confirm |
| `confirmed` | No confirm needed; already accepted | Confirm transitions only apply to `:pending` |
| `cancelled` | Do not confirm; state transition is blocked | The transition source does not include `:cancelled` |
| `expired` | Do not confirm; the server rejects it | Confirm validation compares `expires_at` with current time |

### cURL usage patterns

Use a real booking UUID in place of the placeholder value.

Known active pending booking:

```text
curl -s http://example.com/api/bookings/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/status | jq '.data.attributes.status'
```

Confirmed booking:

```text
curl -s http://example.com/api/bookings/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/status | jq '.data.attributes.status'
```

Cancelled booking:

```text
curl -s http://example.com/api/bookings/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/status | jq '.data.attributes.status'
```

Expired booking:

```text
curl -s http://example.com/api/bookings/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/status | jq '.data.attributes.status'
```

The client should then call confirm only when both conditions are met:

- `status` is acceptable for confirmation, typically `pending`; and
- `expires_at` is greater than the current client or server time.

The server independently repeats the expiry check during `PATCH :confirm`, so the status endpoint alone should never be treated as proof of legality.

**Section sources**
- [confirm validation rule](file://lib/ash_desk/booking_domain/booking.ex#L189-L198)
- [past-due confirm rejection test](file://test/ash_desk/booking_lifecycle_test.exs#L132-L158)
- [successful confirm-before-expiration test](file://test/ash_desk/booking_lifecycle_test.exs#L160-L198)

## Test Evidence and Troubleshooting

The status endpoint is covered by explicit integration tests:

- Confirms that only `id`, `status`, and `expires_at` appear under `attributes`.
- Confirms `data.type` is `booking`.
- Verifies returned `expires_at` matches the persisted value.
- Asserts that unexpected fields such as `min_acceptable_rate`, `caller_fingerprint`, and `total_price` do not appear.
- Exercises confirmed, cancelled, and expired states.
- Asserts `404` with an `errors` map for unknown IDs.
- Verifies that `NegotiationOffer.submit_offer` returns a `status_url` that resolves correctly to the created booking.

Troubleshooting tips:

| Symptom | Likely cause | Resolution |
|---|---|---|
| `404` with `errors` | No bookings row for the supplied UUID | Verify the UUID is persisted and not expired out of existence or substituted from another resource |
| `200` for an old booking | Status is still readable after expiry | Use `expires_at` and confirm-server-side logic to decide eligibility |
| Unexpected attributes in payload | Custom JSON serialization or middleware added after action wiring | Inspect the `prepare build(select:)` clause and global JSON serialization configuration |
| Confirm rejected despite prior status lookup | Clock skew or concurrency between status lookup and confirm | Treat confirm as authoritative and retry with backoff |
| Fingerprint visible in response | Action was changed from the narrow select to full read or field policy disabled | Revert to `select: [:id, :status, :expires_at]` and keep the admin-only `caller_fingerprint` policy |

Expiration-related background confirms that pending bookings scheduled past their `expires_at` become `expired` through an Oban trigger. Those rows remain readable through the public status endpoint, but they must not be confirmed.

**Section sources**
- [payload attribute assertions](file://test/ash_desk_web/booking_status_api_test.exs#L16-L48)
- [status transition assertions](file://test/ash_desk_web/booking_status_api_test.exs#L50-L67)
- [unknown-ID assertion](file://test/ash_desk_web/booking_status_api_test.exs#L69-L76)
- [status_url integration assertion](file://test/ash_desk_web/booking_status_api_test.exs#L78-L102)
- [confirm expiration enforcement](file://lib/ash_desk/booking_domain/booking.ex#L189-L198)
- [expiration worker tests](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Conclusion

The `get :booking_status` route is a small, public-read optimization. Its `prepare build(select:)` clause guarantees that only `id`, `status`, and `expires_at` travel over the wire. The endpoint answers “who am I looking at, what state is it in, and when did it expire” without exposing pricing, facility data, or fingerprints.

Clients should use the returned `status` value and `expires_at` to short-circuit obviously invalid confirm attempts, but must treat `PATCH :confirm` as the authority. The server revalidates expiry and lifecycle state, so clients should handle confirm errors rather than assuming every status-compatible booking is confirmable.