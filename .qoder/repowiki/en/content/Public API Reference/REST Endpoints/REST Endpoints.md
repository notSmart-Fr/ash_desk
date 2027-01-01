# REST Endpoints

<cite>
**Referenced Files in This Document**
- [router.ex](file://lib/ash_desk_web/router.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [health_controller.ex](file://lib/ash_desk_web/controllers/health_controller.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [prod.exs](file://config/prod.exs)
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

This document describes the hand-written REST endpoints exposed above the JSON:API layer in AshDesk. It covers four responsibility groups:

| Group | Purpose | Route prefix | Implementation |
|---|---|---|---|
| Readiness probe | Lightweight database availability check for orchestrators and load balancers | `/healthz` | `AshDeskWeb.HealthController.show` |
| Public facility listing | Returns a stable JSON:API `facility` array without exposing hidden pricing data | `/api/facilities` | `AshDeskWeb.ApiFacilitiesController.index` |
| Deterministic negotiation submission | Evaluates an offer against facility pricing rules and optionally reserves a slot | `/api/negotiations` via JsonApi action routing | `NegotiationOffer.submit_offer`, forwarded by `AshJsonApiRouter` |
| Human- and agent-friendly discovery | Markdown facility search, plus a capability index page | `/.well-known/search` and `/llms.txt` | `AshDeskWeb.DiscoveryController.search` and `llms` |

The endpoints are intentionally narrow. They read or mutate only public domain fields where appropriate, use `actor: nil` for anonymous reads, and avoid leaking internal values such as `min_acceptable_rate`. The JSON:API routes live under `/api/json` in the same router, which keeps the public scope clean and prevents generated JSON:API routes on the `Facility` resource.

No authentication header is used for these endpoints. Access control relies instead on caller-provided fingerprint identity, per-call argument validation, database constraints, and the hidden-floor policy enforcement performed inside the arbiter.

The `/healthz` probe is deliberately separated from the rate-limited `/api` pipeline so that infrastructure tooling does not consume a client quota or trigger negotiation rate limits.

## Project Structure

The routes are registered in the Phoenix router under distinct scopes:

```mermaid
graph TB
    Router["AshDeskWeb.Router"]
    ApiJson["scope /api/json"]
    ApiScope["scope /api"]
    RootScope["scope /"]
    Healthz["GET /healthz<br/>HealthController.show"]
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
    RootScope --> Healthz
    RootScope --> Search
    RootScope --> Llmstxt
    RootScope --> ScheduleBoard
```

**Diagram sources**
- [router.ex:28-56](file://lib/ash_desk_web/router.ex#L28-L56)
- [router.ex:54-56](file://lib/ash_desk_web/router.ex#L54-L56)
- [health_controller.ex:20-26](file://lib/ash_desk_web/controllers/health_controller.ex#L20-L26)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [discovery_controller.ex:38-56](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L56)
- [negotiation_offer.ex:152-158](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L152-L158)

Key structural observations:

1. `/api/json` is reserved exclusively for generated JSON:API routing through `AshJsonApiRouter`.
2. `/api/facilities` is declared before the `/api` catch-all forward, so it receives facility listing requests before reaching the JSON:API router.
3. Discovery routes and the readiness probe are mounted directly under the root scope.
4. The health route uses neither the `:api` nor the `:browser` pipe, leaving it free of rate limiting and cookie/session middleware.
5. Policy-driven access remains in the Ash resources rather than in an HTTP-layer authentication plug for this surface.

**Section sources**
- [router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)

## Core Components

### Readiness Probe Controller

`HealthController.show` implements a small readiness probe whose contract is defined entirely by its return value, not by an API schema generator. The module documents three behaviors:

1. A successful `SELECT 1` round-trip returns `200` with body `{"status":"ok"}`.
2. Any query failure, error tuple, exit, or caught exception returns `503` with body `{"status":"unavailable"}`.
3. Failure diagnostics are never serialized into the response body.

The controller sets `Content-Type: application/json` explicitly and encodes the body with `Jason.encode!`. Because the implementation raises only after `send_resp` is executed, an encoding failure becomes an application-level server error rather than leaked diagnostic text.

Database health is resolved once per request through a function obtained from `Application.get_env(:ash_desk, :ash_desk, :database_health_check, &default_check/0)`. The default checker runs:

```elixir
AshDesk.Repo.query("SELECT 1", [], timeout: @check_timeout)
```

where `@check_timeout = 2_000`. A `:ok` result maps to healthy; any other shape maps to unhealthy.

Test code replaces the function via the same config key, returning a zero-arity closure that yields `:ok`, `true`, an error tuple, an exception, or an exit atom. All non-healthy variants produce `503` without including the injected payload. This makes `/healthz` suitable for container startup liveness checks, load balancer probes, and rolling deployment rollbacks.

| Property | Value |
|---|---|
| Method | `GET` |
| Path | `/healthz` |
| Query parameters | None |
| Headers required | None |
| Content type | `application/json` |
| Success status | `200` |
| Body when healthy | `{"status": "ok"}` |
| Status when unhealthy | `503` |
| Body when unhealthy | `{"status": "unavailable"}` |
| Timeout applied to `SELECT 1` | `2000` ms |
| Pipeline membership | None — outside `:api` and `:browser` |
| Production SSL exclusion | `paths: ["/healthz"]` under `localhost` and `127.0.0.1` |

A typical healthy invocation looks like:

```
curl --silent https://example.com/healthz
{"status":"ok"}
```

Common error situations:

| Condition | Result |
|---|---|
| Missing route path | 404 from the router |
| Wrong HTTP method | Router method-not-allowed behavior |
| Repository unavailable | `503` with the generic unavailable body |
| Check function throws or exits | `503` with the generic unavailable body |
| Check function returns anything except `:ok` or `true` | `503` with the generic unavailable body |
| Response JSON encoder fails | Application-level server error |

Security considerations:

- No authentication header is inspected.
- No caller-provided argument is accepted.
- Error branches swallow stack traces, reason tuples, and message strings.
- Only the literal `"ok"` or `"unavailable"` string can escape into the response body under normal operation.
- The `2` second timeout bounds worst-case latency during prolonged network partition diagnosis.

Client usage notes:

- Treat `200` as healthy, everything else as unhealthy.
- Do not retry aggressively on transient `503` values if the upstream deployment process already performs retries; the probe is intended as a quick pass/fail signal.
- Prefer short polling intervals (for example seconds rather than tens of seconds) because each request costs one Postgres round trip within a bounded 2-second window.
- Avoid embedding sensitive values anywhere near the probe call chain unless absolutely necessary for debugging.

Production deployment also excludes `/healthz` from `force_ssl` redirects for `localhost` and `127.0.0.1`. Load-balancer or Kubernetes health checks should still treat the endpoint as an unauthenticated, fast, read-only probe, even when the rest of the site enforces HSTS and mandatory HTTPS.

**Section sources**
- [health_controller.ex:1-53](file://lib/ash_desk_web/controllers/health_controller.ex#L1-L53)
- [router.ex:54-56](file://lib/ash_desk_web/router.ex#L54-L56)
- [prod.exs:12-21](file://config/prod.exs#L12-L21)
- [test/ash_desk_web/health_controller_test.exs:1-53](file://test/ash_desk_web/health_controller_test.exs#L1-L53)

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

The four endpoint families share one important architectural decision: public safety comes from explicit field selection and actor-based policy evaluation, not from duplicating authorization logic at the HTTP layer.

```mermaid
graph LR
    Client["HTTP Client"]
    Router["AshDeskWeb.Router"]
    HealthController["HealthController.show"]
    ApiController["ApiFacilitiesController.index"]
    DiscoveryController["DiscoveryController.search / llms"]
    JsonApi["AshJsonApiRouter"]
    SubmitAction["NegotiationOffer.submit_offer"]
    ResourceLayer["BookingDomain resources"]
    Database["Postgres"]

    Client --> Router
    Router --> HealthController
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
- [health_controller.ex:20-26](file://lib/ash_desk_web/controllers/health_controller.ex#L20-L26)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [discovery_controller.ex:38-56](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L56)
- [negotiation_offer.ex:152-158](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L152-L158)

At the resource boundary:

- `Facility` declares public fields with `public? true` and hides `min_acceptable_rate` with `public? false`, `select_by_default? false`, and `sensitive? true`.
- A field policy authorizes `min_acceptable_rate` only for actors whose admin attribute is true.
- A dedicated `read_floor` action exists only for administrative contexts.
- `NegotiationOffer.perform_submit_offer` reads the facility with `actor: %{admin: true}` internally, so the floor can participate in silent evaluation without being returned publicly.
- All negotiated outcomes map constraint-related failures back to `Ash.Error.Invalid` messages suitable for JSON:API serialization rather than raw database diagnostics.
- The health controller isolates the Postgres connectivity check behind an injectable function and a fixed 2-second timeout, so it behaves predictably for infrastructure tooling regardless of client volume or API-wide rate limits.

## Detailed Component Analysis

### GET /healthz

**Method**: `GET`  
**Path**: `/healthz`  
**Parent router**: `AshDeskWeb.Router` under the root scope  
**Mapped function**: `AshDeskWeb.HealthController.show`  
**Request body**: None  
**Query parameters**: None  
**Request headers required**: None  
**Success status code**: `200`  
**Content type**: `application/json`  
**Body when healthy**: `{"status":"ok"}`  
**Status when unhealthy**: `503`  
**Body when unhealthy**: `{"status":"unavailable"}`  
**Error exposure**: No internal failure message or Postgres reason is included in the response body

The probe performs exactly one database round trip when enabled:

```elixir
AshDesk.Repo.query("SELECT 1", [], timeout: 2_000)
```

A `:ok` tuple causes the controller to return `200`. Every other result branch—including `{:error, _}`, an exited process, a thrown value, or any function value that returns something unexpected—results in `503`. There is no separate `400` or `404` range, because the endpoint takes no mutable user input.

Test coverage replaces the entire checker through `Application.put_env(:ash_desk, :database_health_check, fun)`. Injected functions may return `:ok`, `true`, an error tuple, raise a string, or exit. In all unhealthy cases the response is `503` containing only `{"status":"unavailable"}`; test assertions confirm that raised payloads such as `boom`, `secret`, and `db_down_secret` do not appear in `resp_body`.

| Property | Value |
|---|---|
| Authentication | Not required |
| Authorization header | Not used |
| Body | Not expected |
| Parameters | No supported query parameters |
| Timeout bound | 2000 milliseconds |
| Rate limiting | Outside `:api` pipe |
| SSL redirection | Excluded at `paths: ["/healthz"]` for `localhost` and `127.0.0.1` |
| Test override key | `:ash_desk` application env `:database_health_check` |

Example healthy request:

```
curl --silent https://example.com/healthz
{"status":"ok"}
```

Example unhealthy response:

```http
HTTP/1.1 503 Service Unavailable
Content-Type: application/json

{"status":"unavailable"}
```

Common error cases:

| Situation | Expected result |
|---|---|
| Unknown route path | 404 from the router |
| Unsupported HTTP method | Method-not-allowed behavior from the router |
| Repository connection error | `503` with `{\"status\":\"unavailable\"}` |
| Network read exceeds 2 seconds | `503` with the generic unavailable body |
| Checker function raises | `503`; exception is caught and suppressed |
| Checker function exits | `503`; exit is caught and suppressed |
| Return value is neither `:ok` nor `true` | `503` with the generic unavailable body |
| `Jason.encode!` failure after the response is written | Application-level server error |

Security considerations:

- No authentication header is inspected and no parameter is trusted.
- Secrets raised or returned by injected test functions are never logged to the HTTP response.
- Failure paths deliberately choose uniform wording so that partial visibility cannot distinguish transient connection errors from permanent misconfiguration.
- Keep monitoring alert thresholds aware that a genuine database outage will cause continuous `503` responses until recovery.

Client usage notes:

- Use `200` as ready and anything else as not ready.
- Short-timeout polling works best because the controller bounds the blocking call to `2000` ms.
- Treat repeated `503` values as a deployment warning rather than retrying indefinitely.
- If your proxy rewrites or terminates TLS, remember that production configuration excludes `/healthz` from automatic `force_ssl` redirects only for loopback hostnames.

**Section sources**
- [health_controller.ex:1-53](file://lib/ash_desk_web/controllers/health_controller.ex#L1-L53)
- [router.ex:54-56](file://lib/ash_desk_web/router.ex#L54-L56)
- [prod.exs:12-21](file://config/prod.exs#L12-L21)
- [test/ash_desk_web/health_controller_test.exs:1-53](file://test/ash_desk_web/health_controller_test.exs#L1-L53)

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
- [discovery_controller.ex:58-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L58-L201)

## Dependency Analysis

```mermaid
graph LR
    HealthController["HealthController"]
    ApiController["ApiFacilitiesController"]
    FacilityResource["Facility resource"]
    DiscoveryController["DiscoveryController"]
    NegotiationAction["NegotiationOffer.submit_offer"]
    ResourceLayer["BookingDomain resources"]
    Postgres["Postgres tables"]

    HealthController --> Postgres
    ApiController --> FacilityResource
    DiscoveryController --> FacilityResource
    NegotiationAction --> FacilityResource
    NegotiationAction --> ResourceLayer
    FacilityResource --> Postgres
    ResourceLayer --> Postgres
```

**Diagram sources**
- [health_controller.ex:42-52](file://lib/ash_desk_web/controllers/health_controller.ex#L42-L52)
- [api_facilities_controller.ex:30-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L56)
- [discovery_controller.ex:38-95](file://lib/ash_desk_web/controllers/discovery_controller.ex#L38-L95)
- [negotiation_offer.ex:260-295](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L295)
- [facility.ex:85-143](file://lib/ash_desk/booking_domain/facility.ex#L85-L143)

Coupling summary:

- Controllers and the JSON:API action do not implement business rules themselves.
- Controllers select explicit public fields and pass control to Ash resources.
- Policy enforcement, field protection, and argument validation live in resource modules.
- Atomic probe-budget checks and advisory locking occur at the resource boundary through low-level Postgres helpers.
- The health controller bypasses the resource layer entirely and calls `AshDesk.Repo.query` directly, accepting whatever shape the driver returns.
- No circular dependency exists among controllers and resources; controllers and the health controller depend only on the data layer.

Potential coupling risks:

- Hardcoded response content types mean changing them requires controller updates rather than centralized configuration.
- Discovery Markdown rendering is closely tied to field names and atom values; renaming `flexible_24h` or related atoms affects output strings.
- The negotiation response envelope depends on how `Ash.JsonApi` serializes the `submit_offer` return map.
- Changing `/healthz` contract without updating orchestration configurations breaks load balancer readiness checks.

## Performance Considerations

The facility listing performs a single sorted Elixir enumeration after fetching the selected columns. For large facility sets, consider adding pagination at the resource or controller layer while preserving the current deterministic sort order.

The negotiation endpoint is more sensitive to database contention:

- Advisory locks serialize concurrent submissions per fingerprint and facility.
- Conditional inserts prevent repeated counting beyond the probe budget.
- Repeated failed claims are cheap because no attempt row is inserted.
- Successful agreements create a booking record and update the attempt outcome.

The `/healthz` probe must remain inexpensive:

- Each healthy check issues exactly one lightweight `SELECT 1` query.
- The `2000` millisecond timeout ensures a hung repository does not stall incoming probe traffic indefinitely.
- Exceptions and exits are caught inside the controller instead of bubbling through supervisor trees.
- Because the route skips the `:api` pipe, it avoids negotiation-specific rate limiting and JSON negotiation overhead.

Recommended operational practices:

- Keep `caller_fingerprint` and `facility_id` indexed, especially if historical lookup grows.
- Monitor `exclusion_violation` occurrence counts as an indicator of real-time booking pressure.
- Avoid high-frequency retry loops without backoff, since duplicate and probe-limit responses are instantaneous.
- Cache facility listings aggressively when clients tolerate short staleness, but keep negotiation calls live to preserve inventory consistency.
- Use `GET /healthz` polling intervals tuned to the slowest acceptable recovery path; aggressive polling during an actual outage adds unnecessary load while producing predictable `503` responses.

## Troubleshooting Guide

| Symptom | Likely cause | Resolution approach |
|---|---|---|
| `GET /healthz` returns `503` | Repository down, unreachable network, or injected unhealthy function | Inspect infrastructure logs separately; the response deliberately omits the failure reason |
| `GET /healthz` exceeds 2000 ms | Underlying Postgres round trip blocked | Increase timeout only after diagnosing database load; shorter waits better detect partitions |
| `GET /healthz` unexpectedly redirects to HTTPS in production | Custom proxy or non-loopback SSL termination | Confirm whether the deployment uses the default `exclude` for `/healthz` only on `localhost` and `127.0.0.1` |
| `GET /api/facilities` returns `404` | Router prefix mismatch or deployed path differs | Verify `/api/facilities` and confirm the application is serving under the expected base path |
| Response lacks `listed_hourly_rate` | Unknown field filtering or serializer override | Confirm the public field list and that the response is `application/vnd.api+json` |
| Hidden pricing appears in output | Custom action selecting private fields | Ensure anonymous reads use `actor: nil` and do not add `min_acceptable_rate` to selects |
| POST negotiation returns invalid-input error | Bad hour range, negative budget, blank fingerprint, or out-of-range timestamp | Inspect the validation error payload and confirm integer bounds and fingerprint trimming |
| POST negotiation returns duplicate error immediately | Exact previous attempt with same caller, facility, start time, and hours | Change slot parameters or wait until the attempt's lifecycle resolves according to application policy |
| POST negotiation reports `budget_not_accepted` | Budget below effective floor | Compare `max_budget` against floor-derived totals without learning the hidden threshold |
| POST negotiation reports `offer_limit_reached` | Three probe-consuming outcomes in the last 24 hours | Wait for the rolling window to expire or use a distinct facility/caller identity |
| Repeated requests behave differently for `true` versus `false` include-flexible | Intent is deliberate; duplicate checking excludes flexible cancellation | Treat the toggle as an outcome modifier, not a separate idempotency key |
| Conflict message exposes constraint details | Raw database error escaping normal handling | Report the generic conflict message to callers and log internals server-side only |
| Test replacement does not affect probe behavior | Config key or function arity mismatch | Ensure the injected value is a zero-arity function returning `:ok`, `true`, an error, an exception, or an exit |

Diagnostics checklist:

1. Confirm the route registered under the correct scope.
2. Confirm `Content-Type` expectations for each endpoint family.
3. Validate fingerprint normalization behavior locally.
4. Check whether the attempt row or booking row existed before the error.
5. Confirm whether the call consumed one of the three probe slots.
6. Review server-side logs for Postgres violations before inspecting client-visible errors.
7. Never log `min_acceptable_rate`, caller fingerprints, or budget values unless strictly necessary and authorized.
8. When diagnosing `/healthz`, capture the timing and status first, then examine the underlying database connection pool separately, because the endpoint swallows detailed failure reasons.

**Section sources**
- [health_controller.ex:20-52](file://lib/ash_desk_web/controllers/health_controller.ex#L20-L52)
- [negotiation_offer.ex:297-352](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L297-L352)
- [negotiation_offer.ex:354-391](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L354-L391)

## Conclusion

These hand-written endpoints provide a controlled extension surface above the generated JSON:API layer:

- `GET /healthz` is a lightweight, unauthenticated readiness probe returning `{"status":"ok"}` or `{"status":"unavailable"}` with a bounded 2-second database check, a stable `application/json` contract, and immunity to API-wide rate limiting.
- `GET /api/facilities` publishes public facility data deterministically without granting `Facility` a JSON:API route.
- `POST /api/negotiations` provides a deterministic, policy-aware negotiation arbiter with strict input validation, anti-probing budget limits, and sanitized error surfaces.
- `GET /.well-known/search` and `GET /llms.txt` expose readable discovery metadata without embedding sensitive internal state.

Together they satisfy public visibility, deterministic pricing, budget fairness, infrastructure observability, and privacy while keeping authorization, field protection, and readiness evaluation at clearly bounded components. Clients should treat all monetary values as exact strings, normalize caller fingerprints once per identity, respect retries and expiration values, avoid probing behavior after receiving `budget_not_accepted` or `offer_limit_reached`, and rely on `/healthz` as a coarse pass-or-fail readiness signal rather than a diagnostic channel.