# REST Endpoints

<cite>
**Referenced Files in This Document**
- [router.ex](file://lib/ash_desk_web/router.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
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

This document describes the hand-written REST endpoints exposed above the JSON:API layer in AshDesk. It covers three responsibility groups:

| Group | Purpose | Route prefix | Implementation |
|---|---|---|---|
| Public facility listing | Returns a stable JSON:API `facility` array without exposing hidden pricing data | `/api/facilities` | `AshDeskWeb.ApiFacilitiesController.index` |
| Deterministic negotiation submission | Evaluates an offer against facility pricing rules and optionally reserves a slot | `/api/negotiations` via JsonApi action routing | `NegotiationOffer.submit_offer`, forwarded by `AshJsonApiRouter` |
| Human- and agent-friendly discovery | Markdown facility search, plus a capability index page | `/.well-known/search` and `/llms.txt` | `AshDeskWeb.DiscoveryController.search` and `llms` |

The endpoints are intentionally narrow. They read or mutate only public domain fields where appropriate, use `actor: nil` for anonymous reads, and avoid leaking internal values such as `min_acceptable_rate`. The JSON:API routes live under `/api/json` in the same router, which keeps the public scope clean and prevents generated JSON:API routes on the `Facility` resource.

No authentication header is used for these endpoints. Access control relies instead on caller-provided fingerprint identity, per-call argument validation, database constraints, and the hidden-floor policy enforcement performed inside the arbiter.

## Project Structure

The routes are registered in the Phoenix router under distinct scopes:

```mermaid
graph TB
    Router["AshDeskWeb.Router"]
    ApiJson["scope /api/json"]
    ApiScope["scope /api"]
    RootScope["scope /"]
    Facilities["GET /facilities<br/>ApiFacilitiesController.index"]
    JsonApiRouter["forward '/' to AshJsonApiRouter"]
    Negotiations["POST /negotiations<br/>via JsonApi submit_offer"]
    Search["GET /.well-known/search<br/>DiscoveryController.search"]
    Llmstxt["GET /llms.txt<br/>DiscoveryController.llms"]
    ScheduleBoard["GET /<br/>ScheduleBoardLive"]

    Router --> ApiJson
    Router --> ApiScope
    Router --> RootScope
    ApiJson --> JsonApiRouter
    ApiScope --> Facilities
    ApiScope --> JsonApiRouter
    JsonApiRouter --> Negotiations
    RootScope --> Search
    RootScope --> Llmstxt
    RootScope --> ScheduleBoard
```

**Diagram sources**
- [router.ex:28-45](file://lib/ash_desk_web/router.ex#L28-L45)
- [router.ex:47-52](file://lib/ash_desk_web/router.ex#L47-L52)
- [router.ex:54-56](file://lib/ash_desk_web/router.ex#L54-L56)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [discovery_controller.ex:38-56](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L56)
- [negotiation_offer.ex:152-158](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L152-L158)

Key structural observations:

1. `/api/json` is reserved exclusively for generated JSON:API routing through `AshJsonApiRouter`.
2. `/api/facilities` is declared before the `/api` catch-all forward, so it receives facility listing requests before reaching the JSON:API router.
3. Discovery routes are mounted directly under the root scope, independent from both API scopes.
4. Policy-driven access remains in the Ash resources rather than in an HTTP-layer authentication plug for this surface.

**Section sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

## Core Components

### Public Facility Listing Controller

`ApiFacilitiesController.index` implements a thin read-only endpoint with deterministic ordering and explicit field selection. It:

- Selects `id` and the public fields defined in the module's private `@public_fields` constant.
- Executes an anonymous read using `actor: nil`.
- Sorts results by lowercase name, then original name, then numeric ID.
- Serializes every value into a canonical JSON:API document structure.
- Sets `Content-Type` to `application/vnd.api+json` and returns status code `200`.

The controller exists because the policy meta test asserts that no JSON:API route is attached to `Facility`. Attaching `Facility` to the JSON:API router would violate that contract. Running the same `:read` action under `actor: nil` preserves the existing behavior while allowing manual field shaping. Hidden fields such as `min_acceptable_rate` are never selected and therefore cannot leak through serialization.

The public field set includes:

| Field | Type after serialization | Notes |
|---|---|---|
| `id` | UUID string | Facility identifier |
| `name` | String | Non-empty public field |
| `category` | String | Non-empty public field |
| `listed_hourly_rate` | String | Decimal formatted as its textual representation |
| `capacity` | Integer | Minimum value is `1` at the resource level |
| `required_tier` | String | Atom converted with `to_string` |
| `cancellation_policy` | String | Atom converted with `to_string` |
| `cancellation_premium` | String | Decimal formatted as its textual representation |

Field-level policies further protect `min_acceptable_rate` by requiring an admin actor and redacting it from error paths, although the controller does not select it anyway.

```mermaid
flowchart TD
    Request["GET /api/facilities"] --> Read["Read Facility.<br/>select id + public fields<br/>actor = nil"]
    Read --> Sort["Sort by lowercase name,<br/>original name, id"]
    Sort --> Serialize["Build {data: [{id, type:<br/>'facility', attributes: {...}}]}"]
    Serialize --> Response["Status 200<br/>Content-Type:<br/>application/vnd.api+json"]
```

**Diagram sources**
- [api_facilities_controller.ex:30-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L56)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Negotiation Offer Submission

`POST /api/negotiations` maps to the `submit_offer` action on `NegotiationOffer`. The JSON:API mapping is declared in the resource itself and routed through the shared `AshJsonApiRouter`.

Arguments accepted by the action input layer are:

| Parameter | Required | Validation constraint |
|---|---|---|
| `facility_id` | Yes | Non-null UUID |
| `start_time` | Yes | Future timestamp within the next 365 days |
| `hours` | Yes | Integer between `1` and `720` inclusive |
| `max_budget` | Yes | Non-negative decimal |
| `caller_fingerprint` | Yes | Trimmed, non-blank string; minimum length 1; maximum length 255 |
| `include_flexible_cancellation` | No | Boolean defaulting to `false` |

Field validation errors return client input errors through the JSON:API mechanism rather than raw stack traces. Invalid input is reported as a request validation failure.

Outcome structures follow this general shape:

| Outcome | Status body shape | Meaning |
|---|---|---|
| Agreed offer | `status: :agreed`, agreed hourly rate, total price, cancellation policy, expiry, booking identifier, and status URL | Slot held as a pending booking |
| Budget rejected | `status: :rejected`, `reason: "budget_not_accepted"`, generic message | Budget below the applicable floor |
| Probe limit reached | `status: :rejected`, `reason: "offer_limit_reached"`, generic message | Callers exhausted their rolling budget |
| Duplicate attempt | `status: :rejected` style conflict mapped to `Ash.Error.Invalid` | Same caller, facility, start time, and hours already submitted |
| Booking conflict | `status: :rejected` style conflict mapped to `Ash.Error.Invalid` | Time slot excluded by an overlapping booking |

Quote computation depends on whether the caller requests flexible cancellation and whether the facility actually offers it:

- Non-refundable quote uses the facility's listed hourly rate.
- Flexible-24h quote multiplies the listed hourly rate by `1 + cancellation_premium`, but is only offered when the facility's own cancellation policy equals `flexible_24h`. Otherwise the system falls back to the non-refundable rule.

The agreed hourly rate is either the public quote when the caller's budget covers it or `max_budget / hours` rounded down to two decimal places. Total price equals the agreed hourly rate multiplied by hours.

Duplicate detection considers only `caller_fingerprint`, `facility_id`, `start_time`, and `hours`. It deliberately excludes `include_flexible_cancellation`, so toggling flexible cancellation cannot be used to probe hidden pricing floors. Identical slot parameters always produce the duplicate-attempt response, even after probe-budget lockout.

Rolling probe-budget semantics count probe-consuming outcomes within a 24-hour window per `(caller_fingerprint, facility_id)` pair. At most three probe-consuming outcomes are permitted per facility and caller within that window. Outcomes count as probes when they result in rejection or agreement at a rate below the applicable public quote. Agreements at or above the public quote do not consume the probe budget.

Concurrent submissions are serialized per fingerprint and facility through a transaction-scoped advisory lock. The claim statement performs a conditional insert only when fewer than three probe-consuming rows exist in the current window. This protects both the budget cap and the one-attempt-per-slot invariant against concurrency.

The internal floor comparison and `min_acceptable_rate` are evaluated only for policy determination. That value never appears in output, rejection text, or returned error payloads.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant JsonApi as "AshJsonApiRouter"
    participant Action as "NegotiationOffer.submit_offer"
    participant Arbiter as "perform_submit_offer"
    participant Facility as "Facility read"
    participant DB as "Postgres"

    Client->>JsonApi: POST /api/negotiations
    JsonApi->>Action: validate arguments
    Action->>Arbiter: run action
    Arbiter->>Arbiter: normalize caller_fingerprint
    Arbiter->>Facility: fetch by facility_id
    Facility-->>Arbiter: public and internal pricing fields
    Arbiter->>DB: check duplicate attempt
    DB-->>Arbiter: none or existing row
    Arbiter->>DB: conditional INSERT under advisory lock
    DB-->>Arbiter: claimed or refused
    Arbiter->>Arbiter: compute quote and apply floor
    alt Below floor
        Arbiter-->>Client: status rejected, budget_not_accepted
    else Valid offer
        Arbiter->>DB: create pending Booking
        DB-->>Arbiter: booking_id
        Arbiter-->>Client: status agreed with pricing and status_url
    end
```

**Diagram sources**
- [negotiation_offer.ex:152-158](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L152-L158)
- [negotiation_offer.ex:200-203](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L203)
- [negotiation_offer.ex:260-295](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L295)
- [negotiation_offer.ex:297-352](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L297-L352)
- [negotiation_offer.ex:393-465](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L393-L465)

### Discovery Endpoints

Discovery endpoints serve Markdown and plain-text index content backed by public facility reads.

#### GET /.well-known/search

Query parameter:

| Parameter | Default | Normalization | Filter effect |
|---|---|---|---|
| `q` | Empty string | Trimmed binary only | Matches `name`, `category`, `required_tier`, or `cancellation_policy` |

Matching is case-insensitive and substring-based across all four searchable attributes. Sorting follows the same convention as the facilities list: lowercase name, original name, then ID. An empty result set returns the literal line `No matching facilities.` under a search heading.

A typical successful response has `Content-Type: text/markdown` and contains human-readable blocks such as facility headings, identifiers, category, tier, capacity, listed hourly rate, cancellation policy, premium ratio, and calculated flexible-24h pricing when applicable.

#### GET /llms.txt

| Property | Value |
|---|---|
| Method | `GET` |
| Path | `/llms.txt` |
| Query parameters | None |
| Headers required | None |
| Accept header | Not validated |
| Content type | `text/plain` |
| Success status | `200` |
| Main contents | Capability summary, discovery endpoints, agent assets, API surface, negotiation flow steps, and privacy statements |

The index describes the full negotiation workflow, including facility discovery, offer submission, deterministic quoting, retry limits, and subsequent booking status checks. It also states that internal thresholds and caller identities are not included in responses or discovery output.

```mermaid
flowchart TD
    SearchRequest["GET /.well-known/search?q=..."] --> Normalize["Trim query value"]
    Normalize --> Read["Read public Facility fields"]
    Read --> Filter{"Query matches<br/>name, category,<br/>tier, or policy?"}
    Filter -->|No| Sort["Sort by lowercase name,<br/>name, id"]
    Filter -->|Yes| Sort
    Sort --> Render{"Any results?"}
    Render -->|No| Empty["Return 'No matching facilities.'"]
    Render -->|Yes| Blocks["Render facility blocks"]
    Blocks --> MarkdownResponse["Content-Type: text/markdown<br/>Status 200"]
    Empty --> MarkdownResponse
```

**Diagram sources**
- [discovery_controller.ex:38-56](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L56)
- [discovery_controller.ex:58-95](file://lib/ash_desk_web/controllers/discovery_controller.ex#L58-L95)

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [discovery_controller.ex:1-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L201)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

## Architecture Overview

The three endpoint families share one important architectural decision: public safety comes from explicit field selection and actor-based policy evaluation, not from duplicating authorization logic at the HTTP layer.

```mermaid
graph LR
    Client["HTTP Client"]
    Router["AshDeskWeb.Router"]
    ApiController["ApiFacilitiesController.index"]
    DiscoveryController["DiscoveryController.search / llms"]
    JsonApi["AshJsonApiRouter"]
    SubmitAction["NegotiationOffer.submit_offer"]
    ResourceLayer["BookingDomain resources"]
    Database["Postgres"]

    Client --> Router
    Router --> ApiController
    Router --> DiscoveryController
    Router --> JsonApi
    JsonApi --> SubmitAction
    ApiController --> ResourceLayer
    DiscoveryController --> ResourceLayer
    SubmitAction --> ResourceLayer
    ResourceLayer --> Database
```

**Diagram sources**
- [router.ex:28-56](file://lib/ash_desk_web/router.ex#L28-L56)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [discovery_controller.ex:38-56](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L56)
- [negotiation_offer.ex:152-158](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L152-L158)

At the resource boundary:

- `Facility` declares public fields with `public? true` and hides `min_acceptable_rate` with `public? false`, `select_by_default? false`, and `sensitive? true`.
- A field policy authorizes `min_acceptable_rate` only for actors whose admin attribute is true.
- A dedicated `read_floor` action exists only for administrative contexts.
- `NegotiationOffer.perform_submit_offer` reads the facility with `actor: %{admin: true}` internally, so the floor can participate in silent evaluation without being returned publicly.
- All negotiated outcomes map constraint-related failures back to `Ash.Error.Invalid` messages suitable for JSON:API serialization rather than raw database diagnostics.

## Detailed Component Analysis

### GET /api/facilities

**Method**: `GET`  
**Path**: `/api/facilities`  
**Query parameters**: None  
**Request headers required**: None  
**Accept header**: Not enforced  
**Success response content type**: `application/vnd.api+json`  
**Success status code**: `200`  
**Error status codes observed in implementation**: `200` or server-side exceptions propagated through the application pipeline

Request requirements:

| Aspect | Rule |
|---|---|
| Authentication | Not required |
| Authorization header | Not used |
| Body | Not expected; GET has no body |
| Parameters | No supported query parameters |
| Result order | Lowercase name, original name, numeric ID |

Success response structure:

| Path | Type | Description |
|---|---|---|
| `data` | Array | One entry per visible facility |
| `data[].id` | String | UUID identifier |
| `data[].type` | String | Always `"facility"` |
| `data[].attributes.name` | String | Facility name |
| `data[].attributes.category` | String | Facility category |
| `data[].attributes.listed_hourly_rate` | String | Decimal string representation |
| `data[].attributes.capacity` | Integer | Seats, rooms, or capacity units |
| `data[].attributes.required_tier` | String | `standard`, `pro`, or `enterprise` |
| `data[].attributes.cancellation_policy` | String | Cancellation policy atom as a string |
| `data[].attributes.cancellation_premium` | String | Premium as a decimal string |

Example request:

```
GET /api/facilities
```

Example success response body:

```json
{
  "data": [
    {
      "id": "facility-uuid",
      "type": "facility",
      "attributes": {
        "name": "Sunrise Studio",
        "category": "music",
        "listed_hourly_rate": "49.50",
        "capacity": 12,
        "required_tier": "standard",
        "cancellation_policy": "non_refundable",
        "cancellation_premium": "0.20"
      }
    }
  ]
}
```

Example response when no facilities exist:

```json
{
  "data": []
}
```

Common error cases:

| Situation | Expected result |
|---|---|
| Missing route path | 404 from the router |
| Wrong HTTP method | Method-not-allowed behavior from the router or pipeline |
| Internal read failure | Application-level error propagated outside the controller |
| Database downtime | Service-level error propagated outside the controller |

Security considerations:

- No authentication header is inspected.
- Only explicitly listed public attributes are selected.
- `min_acceptable_rate` is neither queried nor serialized.
- Caller identity is irrelevant to listing behavior.

Client usage notes:

- Treat every `listed_hourly_rate` and `cancellation_premium` as a string and parse decimals explicitly.
- Use lowercase name first when implementing deterministic local sorting.
- Do not assume future attributes remain absent; clients should ignore unknown fields.
- Cache moderately, but verify freshness if downstream clients depend on current availability.

**Section sources**
- [api_facilities_controller.ex:30-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L56)
- [facility.ex:85-143](file://lib/ash_desk/booking_domain/facility.ex#L85-L143)

### POST /api/negotiations

**Method**: `POST`  
**Path**: `/api/negotiations`  
**Parent router**: `AshJsonApiRouter` under the JSON:API scope  
**Mapped function**: `NegotiationOffer.submit_offer`  
**Request body format**: JSON object containing action arguments  
**Success status code**: `200`  
**Invalid input status code**: `400`  
**Conflict status codes**: `422` or application-level `500`, depending on where input validation or infrastructure errors occur  
**Error exposure**: Clean `Ash.Error.Invalid` structures; database constraint names are not surfaced

Required arguments:

| Argument | Required | Validation |
|---|---|---|
| `facility_id` | Yes | UUID, non-nil |
| `start_time` | Yes | Future timestamp, ≤ 365 days ahead |
| `hours` | Yes | Integer, range `1..720` |
| `max_budget` | Yes | Decimal ≥ `0` |
| `caller_fingerprint` | Yes | Trimmed, non-blank, 1–255 characters |
| `include_flexible_cancellation` | No | Boolean defaulting to `false` |

Fingerprint normalization is applied during action execution:

1. Blank or whitespace-only fingerprints are rejected by input validation.
2. Binary fingerprints are trimmed.
3. Fingerprints are lowercased to canonical form.
4. Identity sharing means `"Agent-A"` and `"agent-a"` count toward the same facility-level probing allowance.

Idempotency applies strictly to identical slot parameters:

- `caller_fingerprint`
- `facility_id`
- `start_time`
- `hours`

Toggling `include_flexible_cancellation` does not make a previously denied offer succeed or bypass the duplicate check. A repeat with any differing accepted parameter is considered a new attempt and may still fail due to the rolling budget.

Outcome models:

| Result | Outcome shape | Side effects |
|---|---|---|
| `:agreed` | `{status: :agreed, ...}` | Pending booking created; optional probe flag recorded |
| `:rejected` with `budget_not_accepted` | Generic message | Attempt recorded as probe when below effective floor |
| `:rejected` with `offer_limit_reached` | Generic message | No attempt or booking created |
| Duplicate attempt | `Ash.Error.Invalid` | No additional attempt created |
| Booking conflict | `Ash.ErrorInvalid` derived from exclusion error | Attempt marked as probe when the conflict consumes a probe slot |

Quote rules:

| Request | Effective public quote |
|---|---|
| `include_flexible_cancellation: false` | Listed hourly rate |
| `include_flexible_cancellation: true` and facility policy is `flexible_24h` | Listed hourly rate × (1 + cancellation_premium) |
| `include_flexible_cancellation: true` and facility policy is not `flexible_24h` | Listed hourly rate |

Budget vs floor comparison:

- The floor used for acceptance is `min_acceptable_rate` multiplied by the same premium factor applied to the public quote.
- If `max_budget` is below the effective floor, the offer is rejected with reason `budget_not_accepted`.
- The floor value itself is never returned in output or rejection text.

Agreed rate derivation:

- If `max_budget` covers the effective public quote, agreed hourly rate equals the public quote.
- Otherwise, agreed hourly rate equals `floor(max_budget / hours, 2)`.
- Total price equals agreed hourly rate multiplied by hours.

Probe-budget behavior:

- Window: 24 hours.
- Maximum probe-consuming outcomes: 3 per `(caller_fingerprint, facility_id)`.
- Counted outcomes: rejected below floor, conflict, or agreed below public quote.
- Agreed at or above public quote: free; does not reduce remaining budget.
- Lockout rejects further attempts regardless of slot, budget, or flexible-cancellation setting.

Example request:

```
POST /api/negotiations
Content-Type: application/json

{
  "facility_id": "facility-uuid",
  "start_time": "2026-12-20T10:00:00Z",
  "hours": 2,
  "max_budget": 120.00,
  "caller_fingerprint": "client-app-uid-7",
  "include_flexible_cancellation": false
}
```

Example agreed response:

```json
{
  "data": {
    "id": "attempt-id",
    "status": "agreed",
    "agreed_rate": "59.75",
    "agreed_rate_unit": "hourly",
    "hours": 2,
    "total_price": 119.50,
    "cancellation_policy": "flexible_24h",
    "expires_at": "2026-12-19T10:11:00Z",
    "booking_id": "booking-uuid",
    "status_url": "/api/bookings/booking-uuid/status"
  }
}
```

Example rejected response:

```json
{
  "data": {
    "status": "rejected",
    "reason": "budget_not_accepted",
    "message": "The proposed budget was not accepted for this request."
  }
}
```

Example probe-limit response:

```json
{
  "data": {
    "status": "rejected",
    "reason": "offer_limit_reached",
    "message": "Too many offer attempts for this facility. Try again later."
  }
}
```

Example duplicate error:

```json
{
  "errors": [
    {
      "field": "caller_fingerprint",
      "message": "An offer for these slot parameters has already been submitted by this caller."
    }
  ]
}
```

Common error cases:

| Input condition | Error behavior |
|---|---|
| Negative hours | Invalid-input error |
| Hours greater than `720` | Invalid-input error |
| Blank fingerprint | Invalid-input error |
| Fingerprint longer than 255 characters | Invalid-input error |
| Start time in the past | Invalid-input error |
| Start time more than 365 days ahead | Invalid-input error |
| Unknown facility | `Ash.Error.Query.NotFound` |
| Existing identical attempt | `Ash.Error.Invalid` with generic duplicate text |
| Overlapping booking | `Ash.Error.Invalid` with generic conflict text |
| Probe budget exhausted | `status: :rejected` with reason `offer_limit_reached` |
| Database uniqueness violation from another connection | Handled back into the generic duplicate error |
| Exclusion constraint violation from another connection | Converted into the generic conflict error |

Security considerations:

- Endpoint does not read an authentication header.
- Caller identity is provided by the caller as `caller_fingerprint`.
- Fingerprint rotation allows a caller to open fresh budgets unless external IP or session rate limiting is added elsewhere.
- Private pricing thresholds never appear in outputs or generic error messages.
- Concurrent submissions are guarded by advisory locks and atomic SQL inserts.

Client usage notes:

- Normalize and persist the fingerprint exactly once per logical client identity.
- Retry on transient failures, but do not repeatedly resubmit the same slot expecting a different result.
- Respect the negotiation response's `expires_at` and use the provided `status_url` for confirmation or cancellation.
- Round and compare monetary values carefully; treat returned values as exact server-side calculations, not floats.

```mermaid
flowchart TD
    Start(["Receive POST /api/negotiations"]) --> Validate["Validate arguments"]
    Validate --> Valid{"Input valid?"}
    Valid -->|No| ReturnInvalid["Return invalid-input error"]
    Valid --> Normalize["Normalize fingerprint"]
    Normalize --> Fetch["Fetch facility by ID"]
    Fetch --> Exists{"Facility exists?"}
    Exists -->|No| NotFound["Return not found error"]
    Exists --> Duplicate{"Identical slot<br/>already submitted?"}
    Duplicate -->|Yes| ReturnDuplicate["Return generic duplicate error"]
    Duplicate --> Claim{"Conditional claim succeeded?"}
    Claim -->|No| Refuse["Reject with offer_limit_reached"]
    Claim --> Settle["Compute quote and compare floor"]
    Settle BelowFloor{"Budget below floor?"}
    BelowFloor -->|Yes| Reject["Record outcome and reject"]
    BelowFloor -->|No| Book["Create pending booking"]
    Book --> Conflict{"Booking conflict?"}
    Conflict -->|Yes| RecordConflict["Record conflict and return generic error"]
    Conflict -->|No| Agree["Record outcome and return agreed offer"]
    Reject --> End(["Return status body"])
    Refuse --> End
    ReturnDuplicate --> End
    NotFound --> End
    ReturnInvalid --> End
    RecordConflict --> End
    Agree --> End
```

**Diagram sources**
- [negotiation_offer.ex:200-295](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L295)
- [negotiation_offer.ex:297-352](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L297-L352)
- [negotiation_offer.ex:393-465](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L393-L465)
- [negotiation_offer.ex:550-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L550-L618)

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

### GET /.well-known/search

**Method**: `GET`  
**Path**: `/.well-known/search`  
**Query parameters**:

| Parameter | Type | Default | Normalization | Effect |
|---|---|---|---|---|
| `q` | String | Empty | Trims binaries only | Case-insensitive substring match across name, category, required tier, and cancellation policy |

**Success status code**: `200`  
**Content type**: `text/markdown`

Successful response includes:

| Block | Content |
|---|---|
| Heading | Facility search title |
| Optional query line | Present only when `q` is not blank |
| Match count | Number of matching facilities |
| Facility blocks | Per-facility markdown properties |
| Cancellation details | Standard and flexible rates when offered |

Empty-query response:

```
# AshDesk facility search

No matching facilities.
```

Non-empty example response pattern:

```
# AshDesk facility search

Query: studio

2 matching facilities.

## Sunrise Studio

- id: facility-uuid
- name: Sunrise Studio
- category: music
- required tier: standard
- capacity: 12
- listed hourly rate: $49.50
- cancellation policy: non_refundable
- cancellation premium: 0.20
- standard non-refundable hourly rate: $49.50
- flexible 24h hourly rate: not offered
- cancellation trade-off: only the standard non-refundable rate of $49.50 per hour is available.

## Another Studio
...
```

Common error cases:

| Condition | Result |
|---|---|
| Unknown or missing `q` | Treat as empty query and sort all facilities |
| Non-binary `q` | Normalized to empty string |
| Zero matches | Empty search response |
| Database or read failure | Propagated outside the controller |

Security considerations:

- Only public fields are selected.
- Matching runs over lowercase comparisons and does not execute schema introspection queries.
- No authentication header is used.

Client usage notes:

- Parse Markdown lines rather than embedding raw HTML.
- Prefer exact line parsing for `id`, `category`, `required tier`, `listed hourly rate`, and cancellation information.
- Use `?q=` to cache filtered lists, but refresh when underlying listings change.

**Section sources**
- [discovery_controller.ex:38-95](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L95)

### GET /llms.txt

**Method**: `GET`  
**Path**: `/llms.txt`  
**Query parameters**: None  
**Request headers required**: None  
**Success status code**: `200`  
**Content type**: `text/plain`  
**Caching guidance**: Suitable for moderate caching by agents scanning capabilities, but clients should handle network changes explicitly.

Main sections returned by the implementation:

| Section | Content |
|---|---|
| System description | AshDesk is a booking system for bookable facilities such as studios and rooms |
| Discovery | Facility search and index endpoints |
| Agent assets | Manifest, network, links, actions, universal bridge, facts card, MCP descriptor, runtime path |
| API surface | Facilities listing, booking status, confirm, cancel, and negotiations |
| Negotiation flow | Six conceptual steps covering discovery, submission, deterministic evaluation, limits, and post-agreement confirmation |
| Privacy | Public-only output and no leakage of internal thresholds or caller identities |

Example curl request:

```
curl https://example.com/llms.txt
```

Common error cases:

| Condition | Result |
|---|---|
| Missing route | 404 from router |
| Server startup failure | Application-level error outside the controller |

Security considerations:

- Content is generated statically at response time.
- It references other public endpoints and capabilities but does not render live database secrets.
- It is intended for agent discovery and should be treated as part of the public API surface.

**Section sources**
- [discovery_controller.ex:58-56](file://lib/ash_desk_web/controllers/discovery_controller.ex#L58-L56)
- [discovery_controller.ex:170-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L170-L201)

## Dependency Analysis

```mermaid
graph LR
    ApiController["ApiFacilitiesController"]
    FacilityResource["Facility resource"]
    DiscoveryController["DiscoveryController"]
    NegotiationAction["NegotiationOffer.submit_offer"]
    ResourceLayer["BookingDomain resources"]
    Postgres["Postgres tables"]

    ApiController --> FacilityResource
    DiscoveryController --> FacilityResource
    NegotiationAction --> FacilityResource
    NegotiationAction --> ResourceLayer
    FacilityResource --> Postgres
    ResourceLayer --> Postgres
```

**Diagram sources**
- [api_facilities_controller.ex:30-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L56)
- [discovery_controller.ex:38-95](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L95)
- [negotiation_offer.ex:260-295](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L295)
- [facility.ex:85-143](file://lib/ash_desk/booking_domain/facility.ex#L85-L143)

Coupling summary:

- Controllers and the JSON:API action do not implement business rules themselves.
- Controllers select explicit public fields and pass control to Ash resources.
- Policy enforcement, field protection, and argument validation live in resource modules.
- Atomic probe-budget checks and advisory locking occur at the resource boundary through low-level Postgres helpers.
- No circular dependency exists between controllers and resources; controllers depend on resources, and resources depend only on the data layer.

Potential coupling risks:

- Hardcoded response content types mean changing them requires controller updates rather than centralized configuration.
- Discovery Markdown rendering is closely tied to field names and atom values; renaming `flexible_24h` or related atoms affects output strings.
- The negotiation response envelope depends on how `Ash.JsonApi` serializes the `submit_offer` return map.

## Performance Considerations

The facility listing performs a single sorted Elixir enumeration after fetching the selected columns. For large facility sets, consider adding pagination at the resource or controller layer while preserving the current deterministic sort order.

The negotiation endpoint is more sensitive to database contention:

- Advisory locks serialize concurrent submissions per fingerprint and facility.
- Conditional inserts prevent repeated counting beyond the probe budget.
- Repeated failed claims are cheap because no attempt row is inserted.
- Successful agreements create a booking record and update the attempt outcome.

Recommended operational practices:

- Keep `caller_fingerprint` and `facility_id` indexed, especially if historical lookup grows.
- Monitor `exclusion_violation` occurrence counts as an indicator of real-time booking pressure.
- Avoid high-frequency retry loops without backoff, since duplicate and probe-limit responses are instantaneous.
- Cache facility listings aggressively when clients tolerate short staleness, but keep negotiation calls live to preserve inventory consistency.

## Troubleshooting Guide

| Symptom | Likely cause | Resolution approach |
|---|---|---|
| `GET /api/facilities` returns `404` | Router prefix mismatch or deployed path differs | Verify `/api/facilities` and confirm the application is serving under the expected base path |
| Response lacks `listed_hourly_rate` | Unknown field filtering or serializer override | Confirm the public field list and that the response is `application/vnd.api+json` |
| Hidden pricing appears in output | Custom action selecting private fields | Ensure anonymous reads use `actor: nil` and do not add `min_acceptable_rate` to selects |
| POST negotiation returns invalid-input error | Bad hour range, negative budget, blank fingerprint, or out-of-range timestamp | Inspect the validation error payload and confirm integer bounds and fingerprint trimming |
| POST negotiation returns duplicate error immediately | Exact previous attempt with same caller, facility, start time, and hours | Change slot parameters or wait until the attempt's lifecycle resolves according to application policy |
| POST negotiation reports `budget_not_accepted` | Budget below effective floor | Compare `max_budget` against floor-derived totals without learning the hidden threshold |
| POST negotiation reports `offer_limit_reached` | Three probe-consuming outcomes in the last 24 hours | Wait for the rolling window to expire or use a distinct facility/caller identity |
| Repeated requests behave differently for `true` versus `false` include-flexible | Intent is deliberate; duplicate checking excludes flexible cancellation | Treat the toggle as an outcome modifier, not a separate idempotency key |
| Conflict message exposes constraint details | Raw database error escaping normal handling | Report the generic conflict message to callers and log internals server-side only |

Diagnostics checklist:

1. Confirm the route registered under the correct scope.
2. Confirm `Content-Type` expectations for each endpoint family.
3. Validate fingerprint normalization behavior locally.
4. Check whether the attempt row or booking row existed before the error.
5. Confirm whether the call consumed one of the three probe slots.
6. Review server-side logs for Postgres violations before inspecting client-visible errors.
7. Never log `min_acceptable_rate`, caller fingerprints, or budget values unless strictly necessary and authorized.

**Section sources**
- [negotiation_offer.ex:297-352](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L297-L352)
- [negotiation_offer.ex:354-391](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L354-L391)

## Conclusion

These hand-written endpoints provide a controlled extension surface above the generated JSON:API layer:

- `GET /api/facilities` publishes public facility data deterministically without granting `Facility` a JSON:API route.
- `POST /api/negotiations` provides a deterministic, policy-aware negotiation arbiter with strict input validation, anti-probing budget limits, and sanitized error surfaces.
- `GET /.well-known/search` and `GET /llms.txt` expose readable discovery metadata without embedding sensitive internal state.

Together they satisfy public visibility, deterministic pricing, budget fairness, and privacy while keeping authorization and field protection at the Ash resource boundary. Clients should treat all monetary values as exact strings, normalize caller fingerprints once per identity, respect retries and expiration values, and avoid probing behavior after receiving `budget_not_accepted` or `offer_limit_reached`.