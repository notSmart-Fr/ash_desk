# Public API Reference

<cite>
**Referenced Files in This Document**
- [router.ex](file://lib/ash_desk_web/router.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [error_html.ex](file://lib/ash_desk_web/controllers/error_html.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [actions.js](file://priv/static/actions.js)
- [agent-manifest.json](file://priv/static/agent-manifest.json)
- [agent-mcp.json](file://priv/static/agent-mcp.json)
- [links.json](file://priv/static/links.json)
- [ash_desk.network.json](file://priv/static/ash_desk.network.json)
- [universal-bridge.md](file://docs/universal-bridge.md)
- [mix.exs](file://mix.exs)
- [agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
- [discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
- [agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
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

AshDesk exposes three externally consumable surface areas:

| Surface | Purpose | Primary Consumers |
| --- | --- | --- |
| REST JSON:API endpoints under `/api` | Public facility listing, negotiation submission, and booking status transitions | Browser automation, agents, and manual HTTP clients |
| Generated JSON:API under `/api/json/*` | Generated routes backed by `BookingDomain`, including SwaggerUI and an OpenAPI description | Generic JSON:API clients, developers, and documentation tools |
| Static agent assets and bridges under `/` | Manifests, MCP descriptors, action modules, HOCON metadata, links, and the universal bridge | Agent runtimes, browser tool registries, and multi-host tool loaders |

The service version is `0.1.0`, defined as the application version in the Mix project configuration. Clients should not assume that additional fields will already be present; the recommended field migration pattern is to add optional fields, preserve existing values, never remove required identifiers, and verify behavior with both legacy and expanded consumers.

CORS is intentionally narrow. Permissive cross-origin headers are added only for the public discovery and agent-discovery paths documented in the agentic CORS module. All other responses, including the core API, do not include these headers.

**Section sources**
- [mix.exs:7-13](file://mix.exs#L7-L13)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

## Project Structure

The publicly relevant routing boundaries are declared in the router:

```mermaid
graph TB
    Root["HTTP Requests"] --> ApiJsonScope["Scope /api/json<br/>JSON:API + SwaggerUI"]
    Root --> ApiScope["Scope /api<br/>Custom controller + JSON:API"]
    Root --> DiscoveryScope["Root path<br/>Public discovery"]
    Root --> BrowserScope["Browser scope<br/>LiveView index"]

    ApiJsonScope --> JsonApiRouter["AshJsonApiRouter"]
    ApiJsonScope --> SwaggerUi["OpenApiSpex SwaggerUI"]
    ApiScope --> FacilitiesController["ApiFacilitiesController"]
    ApiScope --> JsonApiRouter
    DiscoveryScope --> SearchEndpoint[".well-known/search"]
    DiscoveryScope --> LlmTxt["/llms.txt"]

    JsonApiRouter --> BookingResource["Booking resource"]
    JsonApiRouter --> NegotiationOfferResource["NegotiationOffer resource"]
    JsonApiRouter --> FacilityResource["Facility resource"]
```

**Diagram sources**
- [router.ex:17-46](file://lib/ash_desk_web/router.ex#L17-L46)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:26-55](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L26-L55)
- [discovery_controller.ex:34-57](file://lib/ash_desk_web/controllers/discovery_controller.ex#L34-L57)

### Route Family Mapping

| Category | Path Pattern | Handler | Response family |
| --- | --- | --- | --- |
| Public JSON:API facility list | `GET /api/facilities` | `ApiFacilitiesController.index` | JSON:API document |
| JSON:API generated routes | `POST /api/negotiations`, `GET /api/bookings/:id/status`, `PATCH /api/bookings/:id/confirm`, `PATCH /api/bookings/:id/cancel` | AshJsonApi-backed resources | JSON:API document or custom negotiation payload |
| Discovery search | `GET /.well-known/search` | `DiscoveryController.search` | Markdown |
| Discovery index | `GET /llms.txt` | `DiscoveryController.llms` | Plain text |
| SwaggerUI | `GET /api/json/swaggerui` | OpenApiSpex plug | Web UI |
| OpenAPI description | Base path plus `/open_api` from `AshJsonApiRouter.open_api` | OpenApiSpex generator | Application-specific OpenAPI schema |

**Section sources**
- [router.ex:17-46](file://lib/ash_desk_web/router.ex#L17-L46)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Core Components

The REST surfaces combine two implementations. The dedicated `GET /api/facilities` endpoint deliberately bypasses the generic JSON:API `Facility` route so that only explicitly selected public attributes are serialized. The JSON:API-generated routes expose `Booking` and `NegotiationOffer`, where the booking status read limits its response fields through an explicit domain action.

```mermaid
flowchart LR
    Request["Incoming HTTP request"] --> Router{"Path and accept type"}
    Router --> |"/api/facilities"| Facilities["Facility controller"]
    Router --> |"Generated booking routes"| BookingRoutes["Booking JSON:API routes"]
    Router --> |"POST /api/negotiations"| NegotiationRoutes["Negotiation offer JSON:API routes"]
    Router --> |"Generated JSON:API"| JsonApiRouter["Shared JSON:API router"]
    Facilities --> PublicKey["Public facility attributes only"]
    BookingRoutes --> StatusAction["Booking status action"]
    NegotiationRoutes --> Arbiter["Deterministic negotiation arbiter"]
    StatusAction --> PublicStatus["id, status, expires_at"]
    Arbiter --> OfferResult["Agreed, rejected, probe-limited, conflict, or invalid"]
```

**Diagram sources**
- [api_facilities_controller.ex:26-55](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L26-L55)
- [booking.ex:24-43](file://lib/ash_desk/booking_domain/booking.ex#L24-L43)
- [negotiation_offer.ex:231-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L231-L235)

### Authentication and authorization model

No authentication cookie or bearer scheme is configured for these routes. Instead, access control is expressed at the Ash layer:

- Anonymous requests are accepted for read operations.
- Field policies restrict `min_acceptable_rate` and `caller_fingerprint` to admin actors.
- The negotiated offer output hides sensitive values from error messages.

Clients must therefore treat the server's success/failure response as authoritative and must never derive secret pricing thresholds from observed rejections.

**Section sources**
- [facility.ex:16-33](file://lib/ash_desk/booking_domain/facility.ex#L16-L33)
- [booking.ex:105-116](file://lib/ash_desk/booking_domain/booking.ex#L105-L116)
- [negotiation_offer.ex:11-46](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L11-L46)

## Architecture Overview

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Router as "Phoenix Router"
    participant Controller as "Controller or JSON:API action"
    participant Domain as "BookingDomain"
    participant Repo as "Postgres storage"

    Client->>Router: "GET /api/facilities"
    Router->>Controller: "ApiFacilitiesController.index"
    Controller->>Domain: "Read public Facility attributes"
    Domain->>Repo: "SELECT only permitted columns"
    Repo-->>Domain: "Public rows"
    Domain-->>Controller: "Public facility records"
    Controller-->>Client: "application/vnd.api+json, 200"

    Client->>Router: "POST /api/negotiations"
    Router->>Controller: "NegotiationOffer submit_offer"
    Controller->>Domain: "Apply pricing rules and budget checks"
    Domain->>Repo: "Insert attempt row"
    alt "Budget accepted"
        Domain->>Repo: "Create pending booking"
        Repo-->>Domain: "Booking id and expiry"
        Domain-->>Controller: "Agreed result"
        Controller-->>Client: "201 with agreed rate, total price, expiry, booking_id, status_url"
    else "Budget rejected or rate limit hit"
        Domain-->>Controller: "Generic rejection without floor details"
        Controller-->>Client: "201 with rejected status or appropriate error"
    end
```

**Diagram sources**
- [api_facilities_controller.ex:26-55](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L26-L55)
- [negotiation_offer.ex:231-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L231-L235)
- [negotiation_offer.ex:92-129](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L92-L129)

## Detailed Component Analysis

### REST Endpoint: GET `/api/facilities`

**Method:** `GET`

**URL:** `/api/facilities`

**Headers:** No header is required by the implementation, but static consumers commonly send `Accept: application/vnd.api+json`.

**Path parameters:** None.

**Query parameters:** None. The query parameter belongs to the Markdown discovery endpoint, not this JSON:API listing.

**Request body:** Not supported.

**Success response schema:**

| Field | Type | Description |
| --- | --- | --- |
| `data` | array | One entry per visible facility |
| `data[].id` | string | UUID string |
| `data[].type` | string | Always `"facility"` |
| `data[].attributes.name` | string | Required non-blank facility name |
| `data[].attributes.category` | string | Required category label |
| `data[].attributes.listed_hourly_rate` | string | Decimal formatted as a string |
| `data[].attributes.capacity` | integer | Minimum value `1` |
| `data[].attributes.required_tier` | string | One of `standard`, `pro`, or `enterprise` |
| `data[].attributes.cancellation_policy` | string | One of `non_refundable` or `flexible_24h` |
| `data[].attributes.cancellation_premium` | string | Decimal formatted as a string; defaults to `0` |

Responses use content type `application/vnd.api+json`. The ordering is deterministic by lowercase name, then case-sensitive name, then `id`. Private fields such as `min_acceptable_rate` are not selected and are not included.

**Error response schema:** A standard Phoenix JSON error is returned when the request cannot be served, with structure:

| Field | Type | Description |
| --- | --- | --- |
| `errors` | object | Phoenix error container |
| `errors.detail` | string | Human-readable status message |

**Status codes:**

| Code | Meaning |
| --- | --- |
| `200` | Facility list returned |
| Other | Phoenix error contract applied through `ErrorJSON` |

**Idempotency semantics:** Read-only. Repeated requests return the same ordered public listing.

**Authentication requirements:** None. Policy authorizations are evaluated through the anonymous actor; protected fields remain excluded.

**curl example:**

```sh
curl -i -H "Accept: application/vnd.api+json" "https://example.com/api/facilities"
```

**Sample success response:**

```json
{
  "data": [
    {
      "id": "a1b2c3d4-0000-0000-0000-000000000000",
      "type": "facility",
      "attributes": {
        "name": "Example Studio",
        "category": "Studio",
        "listed_hourly_rate": "100.00",
        "capacity": 8,
        "required_tier": "standard",
        "cancellation_policy": "flexible_24h",
        "cancellation_premium": "0.20"
      }
    }
  ]
}
```

**Section sources**
- [api_facilities_controller.ex:5-55](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L5-L55)
- [facility.ex:97-148](file://lib/ash_desk/booking_domain/facility.ex#L97-L148)
- [agentic_api_test.exs:21-52](file://test/ash_desk_web/agentic_api_test.exs#L21-L52)

### REST Endpoint: POST `/api/negotiations`

**Method:** `POST`

**URL:** `/api/negotiations`

**Path parameters:** None.

**Query parameters:** None.

**Request headers:** `Content-Type: application/vnd.api+json` and `Accept: application/vnd.api+json` are used by the browser action and test helpers.

**Request body schema:**

| Property | Required | Type | Constraints |
| --- | --- | --- | --- |
| `data.facility_id` | Yes | string (UUID) | Non-null UUID |
| `data.start_time` | Yes | string (ISO-8601 UTC date-time) | Must be in the future and within the next 365 days |
| `data.hours` | Yes | integer | Range `1` to `720` |
| `data.max_budget` | Yes | decimal encoded as number or string | Non-negative |
| `data.include_flexible_cancellation` | No | boolean | Defaults to false |
| `data.caller_fingerprint` or `data.fingerprint` | Yes | string | Trimmed, normalized, between 1 and 255 characters |

The client-side action writes the caller identifier through the underscore-form key combining `caller` and `fingerprint`. Both `caller_fingerprint` and `fingerprint` names are consumed by the same canonical identity.

**Success response (offer accepted):**

| Field | Type | Description |
| --- | --- | --- |
| `status` | string | `agreed` |
| `agreed_rate` | string | Agreed hourly rate as a string |
| `agreed_rate_unit` | string | Rate unit, typically `hourly` |
| `hours` | integer | Number of booked hours |
| `total_price` | string | `agreed_rate × hours` |
| `cancellation_policy` | string | Final policy, either `non_refundable` or `flexible_24h` |
| `expires_at` | string | ISO-8601 expiry timestamp |
| `booking_id` | string | Id of the created `pending` booking |
| `status_url` | string | URL for the public booking status lookup |

A rejected offer still returns HTTP success but carries negotiation state:

| Field | Type | Description |
| --- | --- | --- |
| `status` | string | `rejected` |
| `reason` | string | Either `budget_not_accepted` or `offer_limit_reached` |
| `message` | string | Generic human-readable explanation |

**Error response schema:** Invalid input produces a JSON error containing an `errors` array. Sensitive pricing floor and caller fingerprint data must not appear anywhere in the serialized response, including errors.

**Status codes:**

| Code | Meaning |
| --- | --- |
| `201` | Accepted or rejected outcome processed |
| `400` or `422` | Argument or validation failure |
| Other | Server error through the standard error contract |

**Idempotency semantics:** Identical slot parameters submitted by the same caller identifier once return a duplicate-attempt result rather than creating another booking. However, repeated probing across facilities and call time windows remains subject to a rolling budget limit; it is not globally idempotent across distinct fingerprints.

**Rate-limiting and anti-probing limits:** At most three probe-consuming outcomes can count within a 24-hour window for each `(caller_fingerprint, facility_id)` pair. Outcomes consume budget when they are rejected because of a low budget or confirmed as a conflict at a rate below the applicable public quote. Agreed offers at or above the public quote reveal nothing about the floor and do not consume the probe budget. Reaching the limit returns a generic refusal before evaluating further arguments. The current deployment does not apply edge IP- or session-based rate limiting beyond this fingerprint-and-facility budget.

**Security constraint:** The hidden minimum acceptable rate and caller fingerprint are never returned or quoted, even in rejection reasons or error messages.

**curl example:**

```sh
curl -i \
  -X POST https://example.com/api/negotiations \
  -H "Content-Type: application/vnd.api+json" \
  -H "Accept: application/vnd.api+json" \
  -d '{
    "data": {
      "facility_id": "f1a2b3c4-0000-0000-0000-000000000000",
      "start_time": "2026-12-20T09:00:00Z",
      "hours": 2,
      "max_budget": "200.00",
      "include_flexible_cancellation": true,
      "caller_fingerprint": "web-client-example"
    }
  }'
```

**Sample accepted response:**

```json
{
  "status": "agreed",
  "agreed_rate": "100.00",
  "agreed_rate_unit": "hourly",
  "hours": 2,
  "total_price": "200.00",
  "cancellation_policy": "flexible_24h",
  "expires_at": "2026-12-19T10:10:00Z",
  "booking_id": "b1c2d3e4-0000-0000-0000-000000000000",
  "status_url": "/api/bookings/b1c2d3e4-0000-0000-0000-000000000000/status"
}
```

**Section sources**
- [negotiation_offer.ex:1-129](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L129)
- [negotiation_offer.ex:131-205](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L131-L205)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [agentic_api_test.exs:54-159](file://test/ash_desk_web/agentic_api_test.exs#L54-L159)
- [actions.js:157-209](file://priv/static/actions.js#L157-L209)

### REST Endpoint: GET `/api/bookings/:id/status`

**Method:** `GET`

**URL:** `/api/bookings/:id/status`

**Path parameters:**

| Parameter | Required | Type | Description |
| --- | --- | --- | --- |
| `id` | Yes | UUID string | Booking id returned from an agreed offer or the booking status URL |

**Success response schema:**

| Field | Type | Description |
| --- | --- | --- |
| `data.id` | string | Booking id |
| `data.type` | string | Always `"booking"` |
| `data.attributes.status` | string | `pending`, `confirmed`, `cancelled`, or `expired` |
| `data.attributes.expires_at` | string | ISO-8601 expiry timestamp for the booking's decision window |

This endpoint serves a narrowly scoped public view. It returns only `id`, `status`, and `expires_at`, and it excludes `caller_fingerprint`, `total_price`, and any private pricing information. Its primary purpose is to let callers confirm or cancel a pending booking before expiry without exposing the full booking record.

For unknown booking ids, the response contains a `404` status together with the standard JSON error structure.

**Status codes:**

| Code | Meaning |
| --- | --- |
| `200` | Booking status returned |
| `404` | Unknown booking id |
| Other | Standard error contract |

**Authentication requirements:** The read action accepts anonymous actors and is restricted to the public attribute set.

**Idempotency semantics:** Read-only and safe to retry. Clients may poll before acting on confirmation or cancellation results.

**curl example:**

```sh
curl -i -H "Accept: application/vnd.api+json" "https://example.com/api/bookings/b1c2d3e4-0000-0000-0000-000000000000/status"
```

**Sample success response:**

```json
{
  "data": {
    "id": "b1c2d3e4-0000-0000-0000-000000000000",
    "type": "booking",
    "attributes": {
      "status": "pending",
      "expires_at": "2026-12-19T10:10:00Z"
    }
  }
}
```

**Sample error response:**

```json
{
  "errors": {
    "detail": "Not Found"
  }
}
```

**Section sources**
- [booking.ex:24-43](file://lib/ash_desk/booking_domain/booking.ex#L24-L43)
- [booking.ex:118-141](file://lib/ash_desk/booking_domain/booking.ex#L118-L141)
- [booking_status_api_test.exs:12-31](file://test/ash_desk_web/booking_status_api_test.exs#L12-L31)
- [booking_status_api_test.exs:57-64](file://test/ash_desk_web/booking_status_api_test.exs#L57-L64)

### REST Endpoint: PATCH `/api/bookings/:id/confirm`

**Method:** `PATCH`

**URL:** `/api/bookings/:id/confirm`

**Path parameters:**

| Parameter | Required | Type | Description |
| --- | --- | --- | --- |
| `id` | Yes | UUID string | Pending booking id |

**Request body:** A JSON:API update document with the booking resource type and empty attributes.

**Success response schema:**

| Field | Type | Description |
| --- | --- | --- |
| `data.id` | string | Booking id |
| `data.type` | string | `"booking"` |
| `data.attributes.status` | string | `confirmed` |
| `data.attributes.expires_at` | string | Expiry timestamp retained with the booking record |

A successful transition moves a `pending` booking into `confirmed`. An expired booking receives a client-style validation or conflict error with the JSON error `errors` container instead of performing the transition. Existing tests assert that an expired confirm request can return any of the following error statuses while leaving the booking in `pending`: `400`, `409`, or `422`.

**Status codes:**

| Code | Meaning |
| --- | --- |
| `200` | Booking now `confirmed` |
| `400` | Validation or precondition failure |
| `409` | Conflict reported by tests for expired booking confirms |
| `422` | Validation failure |
| Other | Standard error contract |

**Idempotency semantics:** After a successful confirmation, repeating the operation does not restore `pending`. Clients should read the current status before retrying transitions.

**curl example:**

```sh
curl -i \
  -X PATCH https://example.com/api/bookings/b1c2d3e4-0000-0000-0000-000000000000/confirm \
  -H "Content-Type: application/vnd.api+json" \
  -H "Accept: application/vnd.api+json" \
  -d '{"data":{"type":"booking","id":"b1c2d3e4-0000-0000-0000-000000000000","attributes":{}}}'
```

**Section sources**
- [booking.ex:24-43](file://lib/ash_desk/booking_domain/booking.ex#L24-L43)
- [booking.ex:160-170](file://lib/ash_desk/booking_domain/booking.ex#L160-L170)
- [agentic_api_test.exs:161-181](file://test/ash_desk_web/agentic_api_test.exs#L161-L181)
- [agentic_api_test.exs:198-214](file://test/ash_desk_web/agentic_api_test.exs#L198-L214)

### REST Endpoint: PATCH `/api/bookings/:id/cancel`

**Method:** `PATCH`

**URL:** `/api/bookings/:id/cancel`

**Path parameters:**

| Parameter | Required | Type | Description |
| --- | --- | --- | --- |
| `id` | Yes | UUID string | Booking id |

**Request body:** A JSON:API update document with the booking resource type and empty attributes.

**Success response schema:**

| Field | Type | Description |
| --- | --- | --- |
| `data.id` | string | Booking id |
| `data.type` | string | `"booking"` |
| `data.attributes.status` | string | `cancelled` |

Cancellation supports both `pending` and `confirmed` bookings. Once cancelled, the booking reaches terminal state `cancelled`; it does not revert to `pending`. The client-side action also prevents cancellation of bookings already in `cancelled` or `expired` states, returning `not_cancellable` locally after reading the current status.

**Status codes:**

| Code | Meaning |
| --- | --- |
| `200` | Booking now `cancelled` |
| `4xx` | Invalid input or server-side validation error |
| Other | Standard error contract |

**Idempotency semantics:** Cancellation is not fully idempotent in a retry-after-success sense. Clients should read the current status and avoid sending a second mutation if the booking is already `cancelled` or `expired`.

**curl example:**

```sh
curl -i \
  -X PATCH https://example.com/api/bookings/b1c2d3e4-0000-0000-0000-000000000000/cancel \
  -H "Content-Type: application/vnd.api+json" \
  -H "Accept: application/vnd.api+json" \
  -d '{"data":{"type":"booking","id":"b1c2d3e4-0000-0000-0000-000000000000","attributes":{}}}'
```

**Section sources**
- [booking.ex:24-43](file://lib/ash_desk/booking_domain/booking.ex#L24-L43)
- [booking.ex:172-177](file://lib/ash_desk/booking_domain/booking.ex#L172-L177)
- [agentic_api_test.exs:183-197](file://test/ash_desk_web/agentic_api_test.exs#L183-L197)
- [actions.js:232-247](file://priv/static/actions.js#L232-L247)

### Discovery Endpoint: GET `/.well-known/search`

**Method:** `GET`

**URL:** `/.well-known/search`

**Query parameters:**

| Parameter | Required | Type | Description |
| --- | --- | --- | --- |
| `q` | No | string | Words matched case-insensitively against `name`, `category`, `required_tier`, and `cancellation_policy` |

An empty, blank, or non-string query returns every facility using the public selection. Results are sorted deterministically by lowercase name, name, then id.

**Success response:**

- Content type: `text/markdown`
- Body: Markdown with a heading, optional query line, match count, and one facility section per result
- Per facility: id, name, category, required tier, capacity, listed hourly rate, cancellation policy, cancellation premium, and computed cancellation trade-off lines
- For `flexible_24h` facilities: both standard non-refundable and flexible 24h rates, with the premium computed as `listed_hourly_rate × (1 + cancellation_premium)`
- For `non_refundable` facilities: the flexible rate is marked as not offered
- Empty matches: response includes `No matching facilities.`
- CORS header `access-control-allow-origin: *` is set
- Private fields are absent

**Error response schema:** Errors are returned through the standard Phoenix contract.

**Status code:** `200` is used even for an empty result set.

**Idempotency semantics:** Read-only and cache-friendly.

**Authentication requirements:** None.

**curl example:**

```sh
curl -i "https://example.com/.well-known/search?q=studio"
```

**Sample partial response:**

```markdown
# AshDesk facility search

2 matching facilities.

## Amber Studio

- id: amber-id
- name: Amber Studio
- category: Studio
- required tier: standard
- capacity: 8
- listed hourly rate: $120.00
- cancellation policy: flexible_24h
- cancellation premium: 0.25
- standard non-refundable hourly rate: $120.00
- flexible 24h hourly rate: $150.00
- cancellation trade-off: non-refundable is $120.00 per hour; flexible 24h cancellation is $150.00 per hour (listed rate times 1 + 0.25).
```

**Section sources**
- [discovery_controller.ex:34-57](file://lib/ash_desk_web/controllers/discovery_controller.ex#L34-L57)
- [discovery_controller.ex:59-139](file://lib/ash_desk_web/controllers/discovery_controller.ex#L59-L139)
- [discovery_controller_test.exs:53-132](file://test/ash_desk_web/discovery_controller_test.exs#L53-L132)

### Discovery Endpoint: GET `/llms.txt`

**Method:** `GET`

**URL:** `/llms.txt`

**Query parameters:** None.

**Success response:**

- Content type: `text/plain`
- Markdown-capable plain text listing discovery endpoints, agent assets, the full API surface, negotiation flow, and privacy constraints
- No private field appears in the output

**Status code:** `200`

**Authentication requirements:** None.

**curl example:**

```sh
curl -i "https://example.com/llms.txt"
```

**Section sources**
- [discovery_controller.ex:59-64](file://lib/ash_desk_web/controllers/discovery_controller.ex#L59-L64)
- [discovery_controller.ex:168-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L168-L201)
- [discovery_controller_test.exs:21-39](file://test/ash_desk_web/discovery_controller_test.exs#L21-L39)

### Generated JSON:API Surface

The shared JSON:API router forwards `/api/json/` and all unmatched `/api/` routes to `BookingDomain` resources. The `NegotiationOffer` resource registers `POST /negotiations` under its base path, which resolves to `POST /api/negotiations` through the parent scope. The `Booking` resource registers the status, confirm, and cancel routes shown earlier.

SwaggerUI is forwarded to `OpenApiSpex.Plug.SwaggerUI` at `/api/json/swaggerui`, using `/open_api` relative to the JSON:API base path as its source document. Adding a new JSON:API resource requires confirming that the generated OpenAPI description, the generated routes, and any related agent tool metadata remain consistent.

**Section sources**
- [router.ex:19-42](file://lib/ash_desk_web/router.ex#L19-L42)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:231-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L231-L235)
- [booking.ex:24-43](file://lib/ash_desk/booking_domain/booking.ex#L24-L43)

### Static Asset: `agent-manifest.json`

**Method:** `GET`

**URL:** `/agent-manifest.json`

**Purpose:** Declares brand, network, actions, tool metadata, input schemas, and deployment posture for agent runtimes.

| Top-level field | Relevant type | Consumer expectation |
| --- | --- | --- |
| `brand` | string | Display name |
| `networks[]` | array | Network registration, including `name`, `front_man`, `hocon`, and sample queries |
| `actions.version` | integer | Currently `1` |
| `actions.module` | string | Action ES module path |
| `actions.agentTools` | array | Tool names registered with the agent runtime |
| `actions.toolMetadata.*.method` | string | HTTP method bound to the tool |
| `actions.toolMetadata.*.path` | string | Bound API path |
| `actions.toolMetadata.*.effect` | string | `read` or `irreversible` |
| `actions.inputSchemas.*` | object | Tool input shape enforced or validated upstream |

The manifest declares `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking`, and `cancel_booking`. Tools marked `irreversible` are confirmed before execution by the universal bridge unless a custom confirmation function refuses them.

**Status code:** `200`

**CORS:** Included in the exact covered path list, so browsers may fetch it from other origins.

**curl example:**

```sh
curl -i "https://example.com/agent-manifest.json"
```

**Section sources**
- [agent-manifest.json:1-211](file://priv/static/agent-manifest.json#L1-L211)
- [agentic_assets_test.exs:109-200](file://test/ash_desk_web/agentic_assets_test.exs#L109-L200)
- [agentic_cors.ex:14-34](file://lib/ash_desk_web/plugs/agentic_cors.ex#L14-L34)

### Static Asset: `agent-mcp.json`

**Method:** `GET`

**URL:** `/agent-mcp.json`

**Response:** Protocol name, network, front man, availability flag, and reason. Availability is currently `false` because a public MCP facade requires an application host.

**Status code:** `200`

**CORS:** Covered by the exact path list.

**curl example:**

```sh
curl -i "https://example.com/agent-mcp.json"
```

**Section sources**
- [agent-mcp.json:1-7](file://priv/static/agent-mcp.json#L1-L7)
- [agentic_cors.ex:14-34](file://lib/ash_desk_web/plugs/agentic_cors.ex#L14-L34)

### Static Asset: `actions.js`

**Method:** `GET`

**URL:** `/actions.js`

**Purpose:** Registers five top-level agent tools: `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking`, and `cancel_booking`. Each definition provides `name`, `description`, `effect`, `inputSchema`, and `execute`. The module exports `registerActions(registry)` and does not import external modules.

The `confirm_booking` and `cancel_booking` flows read the current booking status first. Confirmation requires `pending` and a future expiry; cancellation refuses already cancelled or expired bookings.

**Status code:** `200`

**CORS:** Covered by the exact path list.

**curl example:**

```sh
curl -i "https://example.com/actions.js"
```

**Section sources**
- [actions.js:1-200](file://priv/static/actions.js#L1-L200)
- [actions.js:201-384](file://priv/static/actions.js#L201-L384)

### Static Asset: `ash_desk.network.json`

**Method:** `GET`

**URL:** `/ash_desk.network.json`

**Purpose:** Declares agent network metadata, LLM configuration, step limit, Cruse format version, replacement strings, and the specialist and website tool graph.

Key consumer contracts tested include:

| Requirement | Expected behavior |
| --- | --- |
| Metadata | Contains site description and sample queries |
| LLM config | Specifies a model name |
| Max steps | Present and numeric |
| Cruse version | Integer version |
| Replacement strings | Non-empty grounding, result, and presentation rules |
| Agents | Front man, facility specialist, booking specialist, arbiter specialist |
| Website tools | Wrapper entries for the five hand-written actions |
| Irreversible routing | Irreversible tools are not assigned directly to the front man |

Network files matching `/<name>.network.json` receive CORS headers; nested directory paths are not covered.

**Status code:** `200`

**CORS:** Covered by the wildcard `<name>.network.json` rule.

**curl example:**

```sh
curl -i "https://example.com/ash_desk.network.json"
```

**Section sources**
- [ash_desk.network.json:1-120](file://priv/static/ash_desk.network.json#L1-L120)
- [agentic_assets_test.exs:201-294](file://test/ash_desk_web/agentic_assets_test.exs#L201-L294)
- [agentic_cors.ex:36-42](file://lib/ash_desk_web/plugs/agentic_cors.ex#L36-L42)

### Static Asset: `links.json`

**Method:** `GET`

**URL:** `/links.json`

**Purpose:** Publishes the current linking version and available networks.

**Expected shape:** Version `1` with the `ash_desk` network.

**Status code:** `200`

**CORS:** Covered by the exact path list.

**curl example:**

```sh
curl -i "https://example.com/links.json"
```

**Section sources**
- [links.json:1-6](file://priv/static/links.json#L1-L6)
- [agentic_assets_test.exs:319-324](file://test/ash_desk_web/agentic_assets_test.exs#L319-L324)

### Static Asset: `universal-bridge.js`

**Method:** `GET`

**URL:** `/universal-bridge.js`

**Purpose:** Zero-dependency loader that imports the agent manifest, loads the action module, and registers tools for the Cognizant browser runtime and Chrome WebMCP when available. It respects irreversible-action confirmation and preserves original action schemas.

| Option | Purpose |
| --- | --- |
| `manifestUrl` | Manifest URL; defaults to `./agent-manifest.json` |
| `baseUrl` | Explicit base for resolving a relative manifest URL |
| `manifest` | Preloaded manifest to skip the fetch |
| `fetch` | Custom manifest fetch implementation |
| `actionsUrl` | Override the action module URL |
| `loadModule` | Custom dynamic module loader |
| `runtimeRegistry` | Existing registry receiving definitions |
| `runtimeScope` or `scope` | `{ base, network }` passed to registries expecting both |
| `modelContext` | Chrome WebMCP override |
| `confirm` | Confirmation callback for irreversible tools |
| `requestIdPrefix` | Prefix for deterministic context ids |

When irreversible tools run in a browser without a custom confirmation provider, the fallback uses `window.confirm`. If confirmation is unavailable, the bridge refuses with `ok: false` and `reason: confirmation_unavailable`. Reading tools skip confirmation entirely.

**Status code:** `200`

**CORS:** Covered by the exact path list.

**curl example:**

```sh
curl -i "https://example.com/universal-bridge.js"
```

**Section sources**
- [universal-bridge.md:1-119](file://docs/universal-bridge.md#L1-L119)
- [agentic_cors.ex:14-34](file://lib/ash_desk_web/plugs/agentic_cors.ex#L14-L34)

### Bridge HTML Asset

**Method:** `GET`

**URL:** `/bridge/action-bridge.html`

**Purpose:** The reference bridge page referenced by the manifest's `actions.bridge` field. Tests assert that the bridge references the runtime bundle, has no Windows carriage returns, and ends with a newline.

**Status code:** `200`

**CORS:** Covered indirectly because asset discovery paths include `/.well-known/` and the test suite verifies its presence alongside other static assets.

**curl example:**

```sh
curl -i "https://example.com/bridge/action-bridge.html"
```

**Section sources**
- [agent-manifest.json:150-170](file://priv/static/agent-manifest.json#L150-L170)
- [agentic_assets_test.exs:326-331](file://test/ash_desk_web/agentic_assets_test.exs#L326-L331)

### General Error Contract: `ErrorJSON`

Every JSON-level error response produced by the endpoint follows the same simple container:

| Field | Type | Description |
| --- | --- | --- |
| `errors` | object | Error container |
| `errors.detail` | string | Status message derived from the template name |

The negotiator's own `errors` arrays are separate from this default container and appear on client-validation and conflict responses such as `400` or `422`.

**Section sources**
- [error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)
- [agentic_api_test.exs:150-159](file://test/ash_desk_web/agentic_api_test.exs#L150-L159)

### General Error Contract: `ErrorHTML`

Every HTML-level error response renders a plain-text status message derived from the template name. When customized pages are needed, template files and an embedded templates directive replace this default behavior.

**Section sources**
- [error_html.ex:1-24](file://lib/ash_desk_web/controllers/error_html.ex#L1-L24)

## Dependency Analysis

```mermaid
graph LR
    Router["Phoenix Router"] --> ApiFacilities["ApiFacilitiesController"]
    Router --> JsonApiRouter["AshJsonApiRouter"]
    Router --> Discovery["DiscoveryController"]
    Router --> Assets["Static file serving"]

    ApiFacilities --> FacilityResource["Facility resource"]
    JsonApiRouter --> BookingResource["Booking resource"]
    JsonApiRouter --> NegotiationOffer["NegotiationOffer resource"]
    Discovery --> FacilityResource

    FacilityResource --> Postgres["Postgres table"]
    BookingResource --> Postgres
    NegotiationOffer --> Postgres

    NegotiationOffer --> TimeWindow["TimeWindow.now<br/>TimeWindow.latest_start"]
    BookingResource --> TimeWindow
    BookingResource --> Oban["Oban expiration trigger"]

    ActionsJs["actions.js"] --> ApiFacilities
    ActionsJs --> BookingStatus["Booking status route"]
    ActionsJs --> NegotiationOfferRoute["POST /api/negotiations"]

    UniversalBridge["universal-bridge.js"] --> Manifest["agent-manifest.json"]
    UniversalBridge --> ActionsJs
```

**Diagram sources**
- [router.ex:17-46](file://lib/ash_desk_web/router.ex#L17-L46)
- [api_facilities_controller.ex:26-55](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L26-L55)
- [booking.ex:24-43](file://lib/ash_desk/booking_domain/booking.ex#L24-L43)
- [booking.ex:143-198](file://lib/ash_desk/booking_domain/booking.ex#L143-L198)
- [negotiation_offer.ex:231-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L231-L235)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [actions.js:55-209](file://priv/static/actions.js#L55-L209)

### Coupling Notes

- `ApiFacilitiesController` duplicates the public facility attribute selection. This keeps JSON:API generation from automatically exposing the public route while the test asserts the policy boundary remains isolated from that controller.
- `Booking` depends on `TimeWindow` for time bounds. Changing the allowed booking window affects both validation and Oban expiration scheduling.
- `NegotiationOffer.submit_offer` controls probe counting, conflict detection, and the unique-duplicate attempt check before those counts change. This order means invalid inputs do not consume the probe budget.
- CORS logic is centralized in one plug, so changing coverage only requires modifying its allowed path sets.

**Section sources**
- [api_facilities_controller.ex:5-22](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L5-L22)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [negotiation_offer.ex:47-90](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L47-L90)

## Performance Considerations

- Facility listing sorts in memory by name and id. Large datasets should expect full enumeration and sorting before serialization.
- Discovery filtering performs lowercased in-memory substring matching over selected public fields. Filtering happens after reading all selected public records.
- The negotiation budget is enforced atomically per `(caller_fingerprint, facility_id)` pair using a transaction-scoped advisory lock and a conditional insert count. Concurrent probes are not permitted to exceed the rolling limit.
- Overlap between pending and confirmed bookings is enforced by a PostgreSQL exclusion constraint. Clients should handle conflict-like errors and avoid retry loops around valid overlapping requests.
- Expired pending bookings are scheduled asynchronously through an Oban trigger and cron expression. Polling clients should respect their own backoff schedule rather than tight polling.

[No sources needed since this section summarizes architectural consequences rather than analyzing specific code snippets]

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
| --- | --- | --- |
| Offer rejected with `budget_not_accepted` | Caller's `max_budget` is below the pricing floor | Adjust budget or select a different facility without changing assumptions about the hidden rate |
| Offer refused with `offer_limit_reached` | Three probe-consuming outcomes occurred within 24 hours for the same caller and facility | Wait for the rolling window and/or use a different caller fingerprint, or wait before retrying under normal retries |
| Duplicate attempt result | Exact same slot parameters were previously submitted by the same caller fingerprint | Treat as a known attempted outcome; do not create a redundant booking |
| Booking status returns `404` | Booking id is unknown or has been removed | Validate identifiers before calling transitions |
| Confirm fails for an expired booking | `expires_at` has passed or the database constraint reports a conflict | Check the status URL again and proceed to cancellation or discard the offer |
| Cancel returns `not_cancellable` locally | Booking is already `cancelled` or `expired` | Do not retry; refresh status and inform the caller |
| Browser action throws `request_failed` or `invalid_request` | Non-2xx response or malformed JSON payload | Inspect `errors` from the response and distinguish client validation from transport failure |
| Network error during `submit_offer` | Server responded with `5xx` or the network failed | Treat outcome as unknown; do not blindly retry write operations |
| CORS request denied | Request target is outside the covered static and discovery paths | Use an origin-visible asset or server-proxied endpoint |

All negotiated responses, including rejected ones, exclude the private pricing floor and caller fingerprint. If an unexpected private value appears, investigate serialization output and error rendering rather than assuming it is an intentional API field.

**Section sources**
- [negotiation_offer.ex:11-90](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L11-L90)
- [actions.js:55-247](file://priv/static/actions.js#L55-L247)
- [agentic_api_test.exs:54-214](file://test/ash_desk_web/agentic_api_test.exs#L54-L214)
- [agentic_assets_test.exs:68-107](file://test/ash_desk_web/agentic_assets_test.exs#L68-L107)

## Conclusion

The current public API consists of a small, carefully scoped REST surface, a generated JSON:API backbone, and a set of static agent assets. The design favors explicit public fields, deterministic negotiations, narrow CORS coverage, and minimal exposure of sensitive pricing or caller identity data.

When extending the API, prioritize stable backward-compatible changes, keep private data out of every response path, update generated JSON:API routes only through their designated resources, and keep the manifest, action module, and network specialist graph synchronized. Rate-limiting currently centers on the per-call fingerprint and facility probe budget; higher-layer edge or IP-based protection is noted as deferred.

**Section sources**
- [mix.exs:7-13](file://mix.exs#L7-L13)
- [router.ex:17-46](file://lib/ash_desk_web/router.ex#L17-L46)
- [negotiation_offer.ex:47-90](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L47-L90)

## Appendices

### Field Migration Guidance

1. Add new optional fields to the resource and serializer rather than replacing existing ones.
2. Preserve the public/private distinction: mark non-public fields as non-default-selecting and protected by field policies.
3. Update the dedicated controller, discovery output, static action expectations, and OpenAPI generation where a field becomes part of the externally documented surface.
4. Keep version numbers in manifest and binding artifacts when the action contract changes.
5. Test both missing-field and expanded-field clients.
6. Avoid adding fields to default selections until they are safe for the anonymous actor.

### Client Implementation Guidelines

- Prefer `accept: application/vnd.api+json` for all JSON:API requests.
- Never infer private pricing from a rejection response.
- Retry reads but treat POST and PATCH responses differently.
- Record `expires_at` immediately after agreement and check it before confirm or cancel.
- Send only necessary attributes for mutations.
- Treat `5xx` as indeterminate for write endpoints and avoid automatic exponential retries.
- Respect `offer_limit_reached` and back off per fingerprint and facility.
- Confirm irreversible browser actions through the universal bridge confirmation interface.

**Section sources**
- [actions.js:1-53](file://priv/static/actions.js#L1-L53)
- [actions.js:157-247](file://priv/static/actions.js#L157-L247)
- [universal-bridge.md:75-119](file://docs/universal-bridge.md#L75-L119)
- [negotiation_offer.ex:1-90](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L90)