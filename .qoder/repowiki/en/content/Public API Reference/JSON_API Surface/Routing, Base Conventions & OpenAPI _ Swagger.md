# Routing, Base Conventions & OpenAPI / Swagger

<cite>
**Referenced Files in This Document **
- [mix.exs](file://mix.exs)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [test/ash_desk_web/agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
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
This document is a routing and base-convention reference for the JSON:API surface exposed by `AshDesk.BookingDomain`. It explains how the generated `AshJsonApi` router is declared, how it is mounted twice under two URI prefixes with identical behavior, what the global pipeline does to content negotiation and authentication, how Ash authorization controls which fields are visible, and how the generated OpenAPI document and development-time SwaggerUI endpoint are reached. It also clarifies that the project version in `mix.exs` is `0.1.0`, that no route-level or URL path version prefix exists today, and that consumers should pin against the current `0.1.0` semantics while monitoring breaking changes manually.

The intended audience includes application consumers and developers integrating with the booking platform. No prior knowledge of Phoenix or Ash is required beyond the explanations provided.

## Project Structure
The routing configuration is intentionally small and concentrated:

- The generated JSON:API router module declares the domain list and OpenAPI schema path.
- The application router mounts this router once under `/api/json`, with its own SwaggerUI plug.
- The same router is mounted again under `/api` alongside one hand-rolled controller route.
- The domain resource declaration registers the three top-level resources: `Facility`, `Booking`, and `NegotiationOffer`.
- Each resource contributes actions that become JSON:API routes.

```mermaid
graph TB
    Client["HTTP client"] --> Router["Phoenix.Router"]
    Router --> ApiPrefix["Scope /api"]
    Router --> JsonPrefix["Scope /api/json"]

    ApiPrefix --> FacilitiesController["GET /facilities<br/>ApiFacilitiesController.index"]
    ApiPrefix --> GeneratedRouter["Forward /<br/>AshDeskWeb.AshJsonApiRouter"]
    JsonPrefix --> SwaggerUi["OpenApiSpex.Plug.SwaggerUI<br/>path /api/json/open_api"]
    JsonPrefix --> GeneratedRouter

    GeneratedRouter --> BookingDomain["AshDesk.BookingDomain"]
    BookingDomain --> Facility["Facility resource"]
    BookingDomain --> Booking["Booking resource"]
    BookingDomain --> NegotiationOffer["NegotiationOffer resource"]
```

**Diagram sources **
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components
### Ash JSON:API Router Declaration
`AshDeskWeb.AshJsonApiRouter` is minimal and declarative. It enables `AshJsonApi.Router` and supplies:

| Option | Value | Effect |
|---|---|---|
| `domains` | `[AshDesk.BookingDomain]` | All resources registered inside `AshDesk.BookingDomain` are automatically added to this router’s JSON:API surface. |
| `open_api` | `"/open_api"` | The generated OpenAPI document is served at the mount point plus `/open_api`. |

Because the domain uses `AshJsonApi.Domain`, every resource included through `resources do ...` becomes part of this single generated router without additional route declarations.

**Section sources**
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Reservation Domain Surface
`AshDesk.BookingDomain` centralizes all three resource surfaces:

| Resource | JSON:API type | Primary operations | Notes |
|---|---|---|---|
| `Facility` | `facility` | List via primary `read`; create; update; destroy | Public read allows anonymous callers. Hidden field policy guards `min_acceptable_rate`. |
| `Booking` | `booking` | Create; list; custom status lookup; confirm; cancel; expire; destroy | Custom nested routes such as `/:id/status` and `/:id/confirm`. |
| `NegotiationOffer` | `negotiation_offer` | Primary read; create; update; POST `submit_offer` | `submit_offer` is mounted as POST `/negotiations`. |

The domain also sets `json_api do authorize? true`, which causes JSON:API actions to be evaluated through the per-action authorizer composition rather than being bypassed.

**Section sources**
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

## Architecture Overview
The Phoenix router wires together two distinct entry points for the same generated router:

```mermaid
flowchart TD
    Start(["Incoming HTTP request"]) --> Match{"Path starts with"}
    Match -->|"/api/json"| JsonPrefix["pipe_through :api"]
    Match -->|"/api"| ApiPrefix["pipe_through :api"]
    Match -->|"Other route"| Other["Application-scoped handler"]

    JsonPrefix --> SwaggerCheck{"Path is /swaggerui?"}
    SwaggerCheck -->|Yes| Swagger["Serve OpenApiSpex SwaggerUI"]
    SwaggerCheck -->|No| GeneratedRouter["forward / to AshDeskWeb.AshJsonApiRouter"]

    ApiPrefix --> FacilitiesCheck{"Path is /facilities?"}
    FacilitiesCheck -->|Yes| StaticHandler["GET /api/facilities via ApiFacilitiesController"]
    FacilitiesCheck -->|No| GeneratedRouter
```

**Diagram sources **
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

### Prefix Behavior Equivalence
Both prefixes run `[:api]`:

- `/api/json` forwards unmatched paths to `AshDeskWeb.AshJsonApiRouter`.
- `/api` first handles `GET /api/facilities` through `ApiFacilitiesController.index` and forwards every other path to the same generated router.

Therefore:

- A request to `/api/bookings` reaches the generated `Booking` read route.
- A request to `/api/json/bookings` reaches the identical generated `Booking` read route.
- A request to `/api/negotiations` posts through `submit_offer`.
- `/api/json/negotiations` posts through the same action.
- `/api/facilities` is handled by the hand-rolled controller instead of the JSON:API router because its match comes before the forward.

The hand-rolled controller deliberately reads through the same public `Facility.read` action with `actor: nil` and explicitly serializes only the public attribute list, keeping hidden fields out even though the JSON:API router itself is not attached directly for facilities in that branch.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

## Detailed Component Analysis
### Global Pipeline Characteristics
`AshDeskWeb.Router` defines two pipelines used by these prefixes:

| Pipeline | Plugs applied | Implications |
|---|---|---|
| `:browser` | Accept HTML, fetch session, fetch live flash, root layout, CSRF protection, secure browser headers | Intended for browser sessions and LiveView pages. Not used by JSON:API routes. |
| `:api` | Accept JSON only | Every `/api/*` and `/api/json/*` request negotiates for JSON. Sessions, LiveView flashes, CSRF cookie setup, and browser layouts are not applied automatically. |

Important consequences:

- Clients must send requests whose `Accept` header matches JSON media types; otherwise the pipeline may reject them with an error response.
- Cookie-based browser sessions are not set up by `:api`, so client code cannot rely on cookies established by normal browser middleware.
- Authentication and authorization therefore depend on the application's actor model supplied by the caller — most commonly a token, identifier, or server-side actor context — rather than on cookie sessions.
- The reservation routes are authorized through the resource authorizers and policies rather than through traditional browser form-authentication mechanics.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

### Content Negotiation
The `:api` pipeline restricts accepted media types to JSON. A browser requesting default HTML over these endpoints can receive a 406 Not Acceptable response, because the router does not include `html` in the `:api` accept list. This is deliberate: the API is machine-readable.

For convenience, a consumer generating an OpenAPI client should use the documented OpenAPI endpoint and treat `/api/json/open_api` as the authoritative contract.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

### Authorization Composition and Field Policies
The booking domain applies authorization at several layers:

1. `json_api do authorize? true` turns on JSON:API action authorization.
2. `authorization do authorize :always` provides a global default authorizer policy for the domain.
3. Per-action policies override defaults when a policy clause matches a specific action.
4. `field_policies` can further limit visibility of individual attributes, independently of the main action policy.

Example patterns observed in the codebase:

- `Booking` defines `field_policy :caller_fingerprint` restricted to admin actors, with a catch-all field policy `:*` allowing `always()`.
- `Facility` protects `min_acceptable_rate` through a field policy requiring admin access and marks the attribute private and sensitive.
- Action policies commonly allow anonymous reads through `authorize_if always()` while restricting mutations and special administrative reads through checks such as `actor_attribute_equals(:admin, true)`.

Because the global authorizer evaluates per action, adding `authorize_if always()` to an action usually makes read-only operations available to anonymous callers. Sensitive attributes remain subject to their field policies even when the action itself permits access.

#### Anonymous Callers
Anonymous actors behave consistently across the booking domain:

- Read actions guarded by `authorize_if always()` allow unauthenticated callers.
- Mutations and administrative reads expect stronger actor credentials.
- Field policies remove or refuse access to hidden attributes regardless of whether the action itself succeeds.
- Request bodies containing protected fields are still validated and processed according to each resource’s `accept` and validation rules; they are not automatically stripped unless the framework and action configuration perform that check before persistence or serialization.

**Section sources**
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### OpenAPI Entry Point and SwaggerUI
The `open_api: "/open_api"` option directs AshJSONAPI to publish the generated schema at the mounted prefix plus `/open_api`. Consequently:

- `/api/json/open_api` returns the OpenAPI document describing `booking`, `negotiation_offer`, and `facility`.
- `/api/json/swaggerui` serves the OpenApiSpex SwaggerUI interface.
- SwaggerUI is configured with `path: "/api/json/open_api"` and `default_model_expand_depth: 4`.

To inspect all generated types, request bodies, parameters, and response objects:

1. Start the application locally.
2. Open `http://localhost:4000/api/json/swaggerui` in a browser.
3. Select a path such as `/api/negotiations`, `/api/bookings`, or `/api/facilities` if listed by the generated schema.
4. Expand request schemas to view expected fields.
5. Use Try it Out where available to submit a test request directly from the documentation interface.

Note that SwaggerUI points at the `/open_api` document; if an action or resource is renamed, recompile and refresh the UI to load the updated schema. Stale local definitions appear when the running application has not regenerated the OpenAPI document after a route change.

```mermaid
sequenceDiagram
    participant DevBrowser as "Developer Browser"
    participant PhoenixRouter as "Phoenix.Router"
    participant SwaggerUI as "OpenApiSpex SwaggerUI"
    participant OpenApi as "Generated open_api document"
    participant JsonApi as "JSON:API routes"

    DevBrowser->>PhoenixRouter: GET /api/json/swaggerui
    PhoenixRouter->>SwaggerUI: Serve SwaggerUI page
    SwaggerUI->>OpenApi: GET /api/json/open_api
    OpenApi-->>SwaggerUI: Return OpenAPI document
    SwaggerUI-->>DevBrowser: Render interactive docs
    DevBrowser->>PhoenixRouter: Choose operation and submit request
    PhoenixRouter->>JsonApi: Invoke matching generated action
    JsonApi-->>DevBrowser: Return JSON:API response body
```

**Diagram sources **
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

### Equivalent Requests Over Both Prefixes
Clients may choose either supported prefix. The following table describes equivalent requests and typical behaviors.

| Intent | `/api` prefix | `/api/json` prefix | Status and output shape |
|---|---|---|---|
| Read all public facilities | `GET /api/facilities` | Use `GET /api/json/facilities` only when the generated route exposes that resource; the canonical documented list endpoint is `/api/facilities`. | Returns a JSON:API document. For the explicit listing controller, tests assert a `data` array of `facility` entries with attributes. |
| Submit a negotiation offer | `POST /api/negotiations` | `POST /api/json/negotiations` | `submit_offer` responds with negotiation details; successful agreement often creates a pending booking. |
| Get booking status | `PATCH /api/bookings/:id/status` | `PATCH /api/json/bookings/:id/status` | Returns booking identity, status, and expiration information. |
| Confirm a booking | `PATCH /api/bookings/:id/confirm` | `PATCH /api/json/bookings/:id/confirm` | Transitions a pending booking into confirmed. |
| Cancel a booking | `PATCH /api/bookings/:id/cancel` | `PATCH /api/json/bookings/:id/cancel` | Transitions a booking to cancelled. |

The test suite validates both the negotiated offer flow and the confirm/cancel flows, confirming that responses are JSON documents without leaking protected values such as the facility floor rate, the booking fingerprint, or internal decision data.

**Section sources**
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [test/ash_desk_web/agentic_api_test.exs:1-250](file://test/ash_desk_web/agentic_api_test.exs#L1-L250)

### JSON Envelope Returned by the JSON:API Surface
The reservation endpoints serialize into conventional JSON structures shaped around the JSON:API idea of a typed data object or a list of typed data objects. Conceptually, a single-object success body resembles:

| Path | Meaning |
|---|---|
| `data` | The result payload. |
| `data.id` | Resource identifier. |
| `data.type` | Resource name used by the API, for example `booking`, `negotiation_offer`, or `facility`. |
| `data.attributes` | Public, selected attributes. Protected fields are omitted by field policies or by selective action queries. |

A list response places multiple typed objects into `data` and repeats `type` per element. The negotiation endpoint additionally returns top-level outcome keys such as agreed or rejected status, pricing totals, cancellation policy, expiration time, and related identifiers such as `booking_id` and `status_url`.

The exact serialization is produced by `AshJsonApi` during resource handling. Developers should prefer the generated OpenAPI document over manual assumptions when building strict clients.

**Section sources**
- [test/ash_desk_web/agentic_api_test.exs:1-250](file://test/ash_desk_web/agentic_api_test.exs#L1-L250)

### Extending the Surface Without Editing the Router
Adding new routing capability normally requires no manual change to `AshDeskWeb.AshJsonApiRouter` because it already publishes the entire `AshDesk.BookingDomain`. When a developer wants to extend the public JSON:API surface:

1. Add or register a resource inside `AshDesk.BookingDomain.resources do`.
2. Define routes inside the resource's `json_api.routes` block.
3. Declare `primary? true` on any action the client should discover as the default read endpoint for that resource.
4. Recompile and regenerate the OpenAPI document.
5. Refresh `http://localhost:4000/api/json/swaggerui` to verify the new action appears.

Existing routes remain stable until the resource or its route definition is changed. The automatic mounting means that once a resource and its routes exist under the domain, the router discovers them by convention.

```mermaid
flowchart TD
    Developer["Developer modifies a resource"] --> NewRoute["Add json_api.route or routes"]
    NewRoute --> DomainRegister{"Resource registered in BookingDomain?"}
    DomainRegister -->|No| AddRegistration["Add resource to BookingDomain.resources"]
    DomainRegister -->|Yes| Recompile["Recompile application"]
    AddRegistration --> Recompile
    Recompile --> OpenApi["Regenerate open_api document"]
    OpenApi --> Swagger["Refresh /api/json/swaggerui"]
    Swagger --> Verify{"New action visible?"}
    Verify -->|Yes| Publish["Use new route"]
    Verify -->|No| Investigate["Investigate registration or route config"]
```

**Diagram sources **
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Dependency Analysis
Routing depends on a short chain:

- `AshDeskWeb.Router` imports Phoenix router helpers and defines pipelines.
- Two scopes forward to `AshDeskWeb.AshJsonApiRouter`.
- The JSON:API router delegates to `AshDesk.BookingDomain`.
- `AshDesk.BookingDomain` exposes `Facility`, `Booking`, and `NegotiationOffer`.
- Hand-rolled `/api/facilities` shares behavior with the public read action rather than sharing the generated JSON:API router directly.

```mermaid
graph LR
    Router["AshDeskWeb.Router"] --> PipeApi[":api pipeline"]
    Router --> JsonPrefix["/api/json scope"]
    Router --> ApiPrefix["/api scope"]
    JsonPrefix --> JsonApiRouter["AshDeskWeb.AshJsonApiRouter"]
    ApiPrefix --> Facilities["GET /facilities"]
    ApiPrefix --> JsonApiRouter
    JsonApiRouter --> Domain["AshDesk.BookingDomain"]
    Domain --> Facility["Facility"]
    Domain --> Booking["Booking"]
    Domain --> Negotiation["NegotiationOffer"]
```

**Diagram sources **
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Performance Considerations
- The generated JSON:API router avoids redundant route registrations because all routes come from domain resources. Keep action descriptions and `select` lists concise to avoid selecting large or unnecessary columns.
- Public listings already select only required attributes. Extend that pattern for new list endpoints to prevent unintentionally loading expensive associations or private metadata.
- OpenAPI generation and SwaggerUI overhead occurs primarily during document retrieval and UI rendering. Caching the generated OpenAPI document behind an appropriate proxy or CDN reduces repeated generation costs in high-throughput development environments.
- CORS is intentionally limited to agent discovery assets. The `/api/*` routes are not modified by `AgenticCors`, preserving predictable and narrow cross-origin behavior.

[No sources needed since this section provides general guidance tied to observable behavior described earlier]

## Troubleshooting Guide
| Symptom | Likely cause | Resolution |
|---|---|---|
| `406 Not Acceptable` when opening a JSON:API route in a regular browser tab | The browser sends HTML as the preferred `Accept` value, but the `:api` pipeline accepts JSON only. | Send JSON-compatible requests or inspect the response body as returned by a programmatic client. |
| Route returns 404 for a base read | The resource's primary `read` action lacks `primary? true`, or the resource is not registered in the domain. | Mark the intended base `read` action with `primary? true` and ensure the resource is present in `AshDesk.BookingDomain.resources do`. |
| SwaggerUI shows old fields or missing actions | The running server has not been restarted or the OpenAPI document was not regenerated after renaming or adding routes. | Restart the application, recompile, and reload `http://localhost:4000/api/json/swaggerui`. |
| Protected attribute unexpectedly visible | Action acceptance or query selection overrides the default field policy, or the actor context passed by the caller satisfies the field policy. | Restrict `accept` to necessary inputs and audit actor context used by the integration layer. |
| Negotiation endpoint rejects input but the database record is not created | Validation or anti-probing budget logic prevented persistence. | Inspect the response envelope; the codebase asserts clean non-success envelopes for invalid input. |
| Facility list differs from the JSON:API listing expectation | `/api/facilities` uses the dedicated controller instead of the forward-generated route. | Treat `/api/facilities` as the documented static controller behavior and `/api/json/facilities` only where the generated resource schema exposes it. |

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-57)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-288)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-151)
- [test/ash_desk_web/agentic_api_test.exs:1-250](file://test/ash_desk_web/agentic_api_test.exs#L1-250)

## Conclusion
The reservation JSON:API surface is deliberately centralized in one generated router. `AshDeskWeb.AshJsonApiRouter` declares the `BookingDomain` and the OpenAPI path, so every registered resource participates without extra Phoenix route wiring. `AshDeskWeb.Router` then mounts that router under both `/api` and `/api/json`, ensuring two equivalent prefixes resolve to the same underlying behavior. The `:api` pipeline enforces JSON-only content negotiation, excludes browser-specific security plugs, and delegates identity responsibilities to the application's authorization model. Authorization combines a per-domain global policy, per-action authorizer composition, and field policies that protect sensitive attributes such as `min_acceptable_rate` and `caller_fingerprint`. The generated OpenAPI document at `/api/json/open_api` feeds SwaggerUI at `/api/json/swaggerui`, giving developers a working inspection surface for all resource shapes. Finally, the project version is `0.1.0`, there is no URL-level API versioning, and consumers should pin against the current semantics while reviewing changes carefully.

[No sources needed since this section summarizes without analyzing specific files]