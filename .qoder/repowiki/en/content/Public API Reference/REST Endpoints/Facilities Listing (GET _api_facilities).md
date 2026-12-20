# Facilities Listing (GET /api/facilities)

<cite>
**Referenced Files in This Document**
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [domain_policy_meta_test.exs](file://test/ash_desk/domain_policy_meta_test.exs)
- [agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [agent-manifest.json](file://priv/static/agent-manifest.json)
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

The `GET /api/facilities` endpoint is the public listing surface for bookable facilities. It does not go through Ash's generated JSON:API router. Instead, Phoenix registers a lightweight controller that reads all facilities with an anonymous actor and returns only whitelisted attributes as a JSON:API document.

The design is intentional. The locked policy meta test asserts that `Facility` has no JSON:API routes and every non-public field must remain private by default and protected by an admin-only field policy. The hidden floor pricing attribute `min_acceptable_rate` is therefore never selected or serialized by this endpoint. Public consumers receive identifiers, names, categories, listed prices, capacities, cancellation options, and cancellation premiums, but never the seller’s internal pricing floor.

The endpoint is part of the agent discovery contract: `search_facilities` refers to `/api/facilities` in the manifest, so the route must remain stable and always return the documented top-level `data` array.

## Project Structure

The route lives alongside Phoenix pipelines and the resource-specific JSON:API router. The `/api` scope contains both the manual facility listing and a forward to the generated JSON:API router, while `/api/json` holds its own OpenAPI-aware entry point.

```mermaid
graph TB
    Router["AshDeskWeb.Router"]
    ApiScope["Scope /api<br/>pipe_through :api"]
    JsonApiScope["Scope /api/json<br/>pipe_through :api"]
    FacilityRoute["GET /facilities"]
    Controller["ApiFacilitiesController.index"]
    ResourceRouter["AshJsonApiRouter"]
    FacilityResource["Facility resource"]
    ErrorJSON["ErrorJSON"]

    Router --> ApiScope
    Router --> JsonApiScope
    ApiScope --> FacilityRoute
    ApiScope --> ResourceRouter
    JsonApiScope --> ResourceRouter
    FacilityRoute --> Controller
    Controller --> FacilityResource
    ResourceRouter --> FacilityResource
    ApiScope --> ErrorJSON
```

**Diagram sources**
- [router.ex:22-39](file://lib/ash_desk_web/router.ex#L22-L39)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

**Section sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Core Components

| Component | Responsibility |
|---|---|
| `AshDeskWeb.Router` | Registers the `:api` pipeline and the `GET /api/facilities` route under the shared `/api` scope. |
| `AshDeskWeb.AshJsonApiRouter` | Mounts Ash JSON:API routing for resources attached to the booking domain. |
| `AshDeskWeb.ApiFacilitiesController` | Executes the public facility read with `actor: nil`, selects only whitelisted attributes, sorts them deterministically, and serializes them into a JSON:API `data` array. |
| `AshDesk.BookingDomain.Facility` | Declares public attributes, protects `min_acceptable_rate` through both metadata and field policies, and exposes an anonymous-read action covered by `authorize_if always()`. |
| `AshDesk.ErrorJSON` | Returns Phoenix error JSON bodies when request handling fails before a normal response is sent. |

The controller avoids attaching `Facility` to the JSON:API router because the policy tests enforce two guarantees: no auto-generated JSON:API route exists for the resource, and every non-public field must stay hidden by default. Hand-written serialization keeps those guarantees visible rather than relying on framework defaults.

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [router.ex:12-39](file://lib/ash_desk_web/router.ex#L12-L39)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)

## Architecture Overview

```mermaid
sequenceDiagram
    participant Client as "HTTP client"
    participant Router as "Phoenix Router"
    participant APIPipeline as ":api Pipeline"
    participant Controller as "ApiFacilitiesController.index"
    participant Repository as "AshPostgres.DataLayer"
    participant Policy as "Policy Authorizer"
    participant Serializer as "serialize_facility"

    Client->>Router: "GET /api/facilities"
    Router->>APIPipeline: "Apply accepts json"
    APIPipeline-->>Router: "Conn ready for JSON handlers"
    Router->>Controller: "Dispatch index(conn, _params)"
    Controller->>Repository: "Select id and whitelisted attributes"
    Controller->>Policy: "Read with actor: nil"
    Policy-->>Controller: "Public rows"
    Controller->>Controller: "Sort by lowercase name, original name, and id"
    Controller->>Serializer: "Map each row"
    Serializer-->>Controller: "id + type + string-encoded attributes"
    Controller-->>Client: "200 application/vnd.api+json"
```

**Diagram sources**
- [router.ex:32-36](file://lib/ash_desk_web/router.ex#L32-L36)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [facility.ex:49-60](file://lib/ash_desk/booking_domain/facility.ex#L49-L60)

## Detailed Component Analysis

### Route Registration

The `:api` pipeline applies the `accepts ["json"]` plug. The `/api` scope then registers the facility listing directly and forwards the remaining path to the resource-specific JSON:API router. Keeping these routes adjacent makes it easy to see that the controller is intentionally distinct from generated JSON:API resource routes.

- HTTP method: `GET`
- URL path: `/api/facilities`
- Query parameters: none required
- Request content type: any value is accepted, because the pipeline only requires the request to be acceptable as JSON but does not enforce request validation
- Response content type: `application/vnd.api+json`

The route uses `_params`, which means the implementation does not currently parse or validate query parameters. Consumers should treat the listing as an unfiltered, deterministic collection.

**Section sources**
- [router.ex:15-18](file://lib/ash_desk_web/router.ex#L15-L18)
- [router.ex:32-39](file://lib/ash_desk_web/router.ex#L32-L39)

### Controller Implementation

The controller performs four steps:

1. Build a query over `AshDesk.BookingDomain.Facility`.
2. Select only `id` plus the explicitly declared public fields.
3. Execute the read with `actor: nil`.
4. Sort the results deterministically and serialize them into JSON:API objects.

#### Sorting Contract

Sorting uses `{String.downcase(&1.name), &1.name, &1.id}`. This produces case-insensitive primary ordering based on the normalized name, breaks ties using the original casing, and finally distinguishes identical-named records using their unique identifier. Deterministic ordering matters because consumers enumerate the list without assuming database insert order.

#### Attribute Serialization

Each record becomes an object with three keys:

| Key | Type | Source or Conversion |
|---|---|---|
| `id` | String | Primary key UUID rendered as string |
| `type` | String | Always `"facility"` |
| `attributes.name` | String | Exact facility name |
| `attributes.category` | String | Exact category value |
| `attributes.listed_hourly_rate` | String | `Decimal.to_string` result |
| `attributes.capacity` | Integer | Direct integer value |
| `attributes.required_tier` | String | Atom converted to string |
| `attributes.cancellation_policy` | String | Atom converted to string |
| `attributes.cancellation_premium` | String | `Decimal.to_string` result |

Every numeric or atom attribute is explicitly converted before encoding. Decimal values never reach the JSON encoder as Elixir decimal structures. The response is intentionally conservative: only whitelisted attributes are included.

```mermaid
flowchart TD
    Start(["index/2 called"]) --> BuildQuery["Build Facility read query"]
    BuildQuery --> SelectFields["Select id and whitelisted fields"]
    SelectFields --> ReadAnonymous["Read with actor: nil"]
    ReadAnonymous --> Sort["Sort by {lowercase name, name, id}"]
    Sort --> MapRecords["Map each record"]
    MapRecords --> Serialize["Create id, type, and attributes"]
    Serialize --> Encode["Encode data array as application/vnd.api+json"]
    Encode --> Success([Return 200])
    Sort -.-> DBFailure["Database or authorization failure"]
    DBFailure --> ErrorJSON["Phoenix error JSON handler"]
```

**Diagram sources**
- [api_facilities_controller.ex:30-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L57)
- [error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)

#### Why the Controller Exists Instead of Using `AshJsonApiRouter`

Three constraints reinforce this hand-written controller:

1. **No generated JSON:API route for `Facility`.** The policy meta test lists `{Facility, :read}` among the only public actions, and asserts that every resource lacks an exposed JSON:API route. Attaching the resource to the generated router would weaken that auditability.
2. **Explicit field whitelist.** By selecting `[id | @public_fields]` and mapping only the permitted attributes, the endpoint cannot accidentally include new public attributes unless the developer also updates the whitelist and serializer.
3. **Hidden floor protection.** The `min_acceptable_rate` attribute is marked `select_by_default? false`, `sensitive? true`, `public? false`, and guarded by an admin-only field policy. Because the controller neither selects nor renders it, the seller pricing floor cannot escape even when the actor is anonymous.

The same underlying `:read` action remains available to other internal callers; the controller simply constrains the network-facing shape of that read.

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [facility.ex:8-23](file://lib/ash_desk/booking_domain/facility.ex#L8-L23)
- [facility.ex:109-121](file://lib/ash_desk/booking_domain/facility.ex#L109-L121)
- [domain_policy_meta_test.exs:23-32](file://test/ash_desk/domain_policy_meta_test.exs#L23-L32)
- [domain_policy_meta_test.exs:332-362](file://test/ash_desk/domain_policy_meta_test.exs#L332-L362)

### Request Signature

| Aspect | Value |
|---|---|
| Method | `GET` |
| Path | `/api/facilities` |
| Authentication | None |
| Required headers | None |
| Accepted content types | Any; the router only enforces JSON acceptance for the `/api` scope |
| Request body | Not used |
| Query parameters | No required parameters; the current implementation ignores params |
| Response content type | `application/vnd.api+json` |
| Response status codes | `200`, `404`, or errors handled by `ErrorJSON` |

Consumers can send any `Content-Type` header. The server responds with `application/vnd.api+json`, which allows strict JSON:API clients to validate both structure and media type.

**Section sources**
- [router.ex:15-18](file://lib/ash_desk_web/router.ex#L15-L18)
- [router.ex:32-36](file://lib/ash_desk_web/router.ex#L32-L36)
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)

### Response Schema

Top level:

```json
{
  "data": [
    {
      "id": "<uuid-string>",
      "type": "facility",
      "attributes": {
        "name": "<string>",
        "category": "<string>",
        "listed_hourly_rate": "<decimal-as-string>",
        "capacity": <integer>,
        "required_tier": "<standard-or-pro-or-enterprise>",
        "cancellation_policy": "<non_refundable-or-flexible_24h>",
        "cancellation_premium": "<decimal-as-string>"
      }
    }
  ]
}
```

Key schema rules:

- `data` is always an array. When no facilities exist, it is empty rather than `null`.
- Every element has exactly `id`, `type`, and `attributes`.
- `listed_hourly_rate` and `cancellation_premium` are strings because the code calls `Decimal.to_string`.
- `capacity` is an integer because the attribute is stored as an integer and returned directly.
- `required_tier` and `cancellation_policy` are atoms at the domain level but become strings in JSON.
- `min_acceptable_rate` never appears in `data`, regardless of how the row was created.
- Timestamps are not selected or serialized.

#### Sample Request

```text
GET /api/facilities
Host: example.com
Accept: application/vnd.api+json
```

#### Sample Response

```json
{
  "data": [
    {
      "id": "1a2b3c4d-0000-0000-0000-000000000000",
      "type": "facility",
      "attributes": {
        "name": "Central Studio A",
        "category": "studio",
        "listed_hourly_rate": "150.00",
        "capacity": 4,
        "required_tier": "pro",
        "cancellation_policy": "non_refundable",
        "cancellation_premium": "0.20"
      }
    }
  ]
}
```

#### Empty Listing Response

```json
{
  "data": []
}
```

**Section sources**
- [api_facilities_controller.ex:30-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L57)
- [agentic_api_test.exs:17-47](file://test/ash_desk_web/agentic_api_test.exs#L17-L47)
- [facility.ex:60-121](file://lib/ash_desk/booking_domain/facility.ex#L60-L121)

### Related Agent Discovery

The static agent manifest declares `search_facilities` with `method` `GET`, `path` `/api/facilities`, `effect` `read`, and `irreversible` set to `false`. Generator and bridge tests assert these exact fields. Because agents discover tools through `/agent-manifest.json`, the availability of `/api/facilities` is part of the tool contract.

| Manifest Field | Expected Value |
|---|---|
| `method` | `GET` |
| `path` | `/api/facilities` |
| `effect` | `read` |
| `irreversible` | `false` |

The universal bridge loads actions from `./actions.js` and forwards execution to matching paths. Its CORS behavior is restricted to explicitly allowed discovery paths, so `/api/facilities` runs under normal Phoenix request handling rather than special CORS preflight responses.

**Section sources**
- [agent-manifest.json:96-108](file://priv/static/agent-manifest.json#L96-L108)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### Negotiation Submission Sub-Section

Facility listings describe what buyers can search before submitting negotiation offers. The facilities returned by `/api/facilities` provide the input contract for the negotiation submission flow: `facility_id`, hourly cost context through `listed_hourly_rate`, cancellation preference through `cancellation_policy` and `cancellation_premium`, and capacity constraints. The hidden floor `min_acceptable_rate` must never influence offer payloads produced from client-side rendering.

For details on offer creation, validation, caller fingerprints, and refusal semantics, consult the Negotiation Submission section. That section explains why `listed_hourly_rate` and `cancellation_premium` appear as string decimals: the listing preserves the same decimal-to-string conversion contract negotiated between the controller and the rest of the booking workflow.

**Section sources**
- [api_facilities_controller.ex:37-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L37-L56)
- [agent-manifest.json:96-108](file://priv/static/agent-manifest.json#L96-L108)

### Concurrency and Consistency Context

The listing uses `Actor: nil`, so authorization permits anonymous access but does not imply transactional isolation across multiple requests. The controller performs a read and then sorts the entire result set in memory. Sorting guarantees deterministic output per snapshot, but there is no explicit snapshot or read lock beyond the domain’s current transaction configuration.

When discussing consistency, distinguish between:

- **Deterministic ordering**, guaranteed by sorting on lowercase name, original name, and id.
- **Field visibility**, guaranteed by `select` and the explicit serializer.
- **Read permissions**, guaranteed by the `authorize_if always()` policy on `Facility.read`.
- **Transaction boundaries**, inherited from the hosting Phoenix/Ash process rather than enforced by this controller.

Do not infer exclusive reading or write isolation from the presence of this endpoint.

**Section sources**
- [api_facilities_controller.ex:34-38](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L34-L38)
- [facility.ex:63-68](file://lib/ash_desk/booking_domain/facility.ex#L63-L68)
- [facility.ex:89-93](file://lib/ash_desk/booking_domain/facility.ex#L89-L93)

## Dependency Analysis

```mermaid
graph LR
    Router["AshDeskWeb.Router"]
    ApiController["ApiFacilitiesController"]
    FacilityResource["Facility Resource"]
    JSONAPIMount["AshJsonApiRouter"]
    ErrorJSON["ErrorJSON"]
    Manifest["Agent Manifest"]
    Test["Policy and API Tests"]

    Router --> ApiController
    Router --> JSONAPIMount
    ApiController --> FacilityResource
    JSONAPIMount --> FacilityResource
    Router --> ErrorJSON
    Manifest --> ApiController
    Test --> ApiController
    Test --> FacilityResource
```

**Diagram sources**
- [router.ex:32-39](file://lib/ash_desk_web/router.ex#L32-L39)
- [api_facilities_controller.ex:6-10](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L6-L10)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

Coupling summary:

- The controller depends on Phoenix controller behavior, the `Facility` domain alias, Ash query execution, and Jason for JSON encoding.
- The router couples the controller to the `:api` pipeline and leaves `/api/negotiations` and other JSON:API resources to the mounted resource router.
- The controller intentionally bypasses `AshJsonApiRouter`, keeping the Facility resource's public surface auditable by tests.
- Tests couple the endpoint to both the public-field schema and the forbidden-private-field guarantee.

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [router.ex:32-39](file://lib/ash_desk_web/router.ex#L32-L39)
- [agentic_api_test.exs:17-47](file://test/ash_desk_web/agentic_api_test.exs#L17-L47)
- [domain_policy_meta_test.exs:332-406](file://test/ash_desk/domain_policy_meta_test.exs#L332-L406)

## Performance Considerations

This endpoint returns every facility. Its main costs are:

1. Database load proportional to the number of facility rows.
2. In-memory sorting over the full result set.
3. Per-row formatting of two decimals and two atoms.

Recommendations if facility volume grows:

- Add pagination once the agent manifest or upstream consumers accept offset, page size, or cursor parameters.
- Introduce server-side filtering only after `/api/facilities` acquires validated query parameters.
- Keep the sort tuple because stability is a contract; avoid replacing it with raw name-only ordering.
- Do not materialize unused attributes; continue using `select([:id | @public_fields])`.
- Measure JSON encoding overhead when facility counts approach thousands.

## Troubleshooting Guide

| Symptom | Likely Cause | Resolution |
|---|---|---|
| `200` with an empty `data` array | No facilities exist yet | Populate facilities before testing agent discovery |
| Unexpected `406` or similar acceptance error | Request rejected by the `:api` JSON accepts plug | Send requests compatible with JSON processing |
| JSON decode error | Client expects a plain array instead of `{ data: [...] } | Update consumer to read `response.data` |
| Non-deterministic listing order across environments | Missing or changed sort criteria | Preserve the three-key tuple including id |
| Private rate appearing in the response | Manual read added `min_acceptable_rate` to the select map or serializer | Remove the field from both selection and serialization |
| `500 Internal Server Error` | Database or process failure | Phoenix invokes `ErrorJSON.render("500.json")`, returning `{ errors: { detail: "..." } }` |
| `404 Not Found` | Unknown path or wrong method | Confirm the path `/api/facilities` and `GET` method |

`ErrorJSON.render/2` converts the template name such as `500.json` into a Phoenix status message. Clients should check the `errors.detail` field rather than depending on the exact text.

**Section sources**
- [api_facilities_controller.ex:30-49](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L30-L49)
- [error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)
- [domain_policy_meta_test.exs:332-362](file://test/ash_desk/domain_policy_meta_test.exs#L332-L362)

## Conclusion

`GET /api/facilities` is deliberately hand-written so the public listing stays auditable, deterministic, and narrow. The route shares the `:api` JSON pipeline with the resource router but does not depend on automatic JSON:API generation for `Facility`. That separation allows the project to keep a locked policy model, hide the minimum acceptable rate, expose only whitelisted fields, and maintain the exact `search_facilities` path required by the agent manifest.

Consumers should treat the endpoint as a stable, read-only catalog sorted deterministically by normalized name and id. All monetary values must be parsed as strings, atoms must be treated as strings, and `data` must always be an array. If changes are needed, preserve the whitelist, sort tuple, decimal-to-string conversion, and absence of `min_acceptable_rate`.