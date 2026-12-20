# Feature: Facility Management

<cite>
**Referenced Files in This Document**
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
- [domain_policy_meta_test.exs](file://test/ash_desk/domain_policy_meta_test.exs)
- [agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
- [discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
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
This document describes the Facility Management feature as implemented in the AshDesk Booking Domain. It explains how a `Facility` is modeled as an Ash resource, how its attributes and enum-typed fields are declared, and how field policies protect sensitive pricing data. It then documents the two public/admin access surfaces — the anonymous listing route and the admin-only floor-rate read action — and shows how Facilities integrate with bookings and negotiation offers. The document concludes with concrete invocation shapes, error handling guidance, and performance considerations.

## Project Structure
The Facility resource lives under the booking domain module tree and is wired into both the HTTP layer (a dedicated JSON:API-ish controller) and the general Ash JSON:API router. Routing for the public endpoint is explicit in the Phoenix router; the JSON:API router declares the domain so that other resources may be exposed later without affecting Facility's policy-driven behavior.

```mermaid
graph TB
    Router["Phoenix Router<br/>(scope /api)"] --> ApiCtrl["ApiFacilitiesController.index"]
    Router --> JsonApiRouter["AshJsonApiRouter<br/>(forwards to /api/)"]
    ApiCtrl --> Query["Facility |> Ash.Query.select(...) |> Ash.read!"]
    Query --> Domain["BookingDomain<br/>(authorize :always)"]
    Domain --> Resource["Facility Resource<br/>attributes + policies + actions"]
    JsonApiRouter --> Domain
```

**Diagram sources**
- [router.ex:23-40](file://lib/ash_desk_web/router.ex#L23-L40)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:25-52](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L25-L52)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

**Section sources**
- [router.ex:23-40](file://lib/ash_desk_web/router.ex#L23-L40)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components
At the heart of the feature is the `Facility` resource inside the `AshDesk.BookingDomain`. Its responsibilities include declaring typed attributes, enforcing constraints, exposing read/write actions, and defining the authorization posture that protects sensitive pricing data.

Key characteristics:
- **Attributes**: `name`, `category`, `listed_hourly_rate` (decimal), `capacity` (integer), `required_tier` (atom enum), `cancellation_policy` (atom enum), `cancellation_premium` (decimal), plus the protected `min_acceptable_rate` (decimal).
- **Enum-like atom fields**: `required_tier` defaults to `:standard` and accepts only `:standard`, `:pro`, or `:enterprise`; `cancellation_policy` defaults to `:non_refundable` and accepts only `:non_refundable` or `:flexible_24h`.
- **Protected field policy**: `min_acceptable_rate` is excluded from default selects, marked sensitive, and gated behind an actor attribute check (`actor_attribute_equals(:admin, true)`). A catch-all field policy allows all other fields through unconditionally after private fields are included explicitly.
- **Policy posture**: Domain-level `authorize :always` requires every request to be authorized; per-action policies on `read` allow `always()`, while `read_floor`, `create`, `update`, and `destroy` require an admin actor.
- **Actions**: `read` (default select hides the protected floor), `read_floor` (admin-only, selects only `id` and `min_acceptable_rate`), plus `create`, `update`, and `destroy`.

```mermaid
classDiagram
    class BookingDomain {
        +authorize always()
        +tool list_facilities
        +resources Facility, Booking, NegotiationOffer
    }

    class Facility {
        +uuid id
        +string name
        +string category
        +decimal listed_hourly_rate
        +integer capacity
        +atom required_tier
        +atom cancellation_policy
        +decimal cancellation_premium
        +decimal min_acceptable_rate
        +read read
        +read read_floor
        +create create
        +update update
        +destroy destroy
    }

    class Booking {
        +uuid facility_id FK
        +read read
        +create create
        +patch confirm/cancel
    }

    BookingDomain --> Facility : "declares resource"
    Booking --> Facility : "references via facility_id"
```

**Diagram sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-80](file://lib/ash_desk/booking_domain/booking.ex#L1-L80)

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Architecture Overview
The facility feature exposes two distinct entry points that share the same underlying resource but differ in authorization and select shape:

| Surface | Route / Action | Actor | Select Shape | Sensitive Fields |
|---|---|---|---|---|
| Public listing | `GET /api/facilities` (controller) | `nil` (anonymous) | `id` + public listing fields | Not exposed |
| Admin floor rate | `read_floor` action (domain query) | `admin: true` | `id`, `min_acceptable_rate` | Exposed |

The controller does not attach `AshJsonApi` to `Facility`. Instead it runs the plain `:read` action with `actor: nil`, sorts results by lowercase name, then manually serializes only public fields into a JSON:API-style document with content type `application/vnd.api+json`. Because `:min_acceptable_rate` is neither in the select nor in the controller's public field list, it never leaks through the public endpoint.

The JSON:API router includes `BookingDomain` globally, but the metadata tests verify that `Facility` has no generated JSON:API routes and that `min_acceptable_rate` is absent from public attribute lists.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Router as "Phoenix Router"
    participant Ctrl as "ApiFacilitiesController"
    participant Query as "Facility Query"
    participant Domain as "BookingDomain"
    participant DB as "Postgres"

    Client->>Router: GET /api/facilities
    Router->>Ctrl: index(conn, params)
    Ctrl->>Query: Facility |> select(public fields) |> read!(actor: nil)
    Query->>Domain: authorize(:always) -> policy(action read) always()
    Domain->>DB: SELECT id, name, category, listed_hourly_rate, capacity, required_tier, cancellation_policy, cancellation_premium FROM facilities
    DB-->>Domain: rows
    Domain-->>Query: Facilitiy structs (no min_acceptable_rate)
    Query-->>Ctrl: list of facilities
    Ctrl->>Ctrl: sort_by(name, id)
    Ctrl->>Ctrl: serialize each struct
    Ctrl-->>Client: 200 application/vnd.api+json { data: [...] }
```

**Diagram sources**
- [api_facilities_controller.ex:25-52](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L25-L52)
- [router.ex:23-40](file://lib/ash_desk_web/router.ex#L23-L40)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:68-100](file://lib/ash_desk/booking_domain/facility.ex#L68-L100)

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [router.ex:23-40](file://lib/ash_desk_web/router.ex#L23-L40)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Detailed Component Analysis

### Facility Resource Schema and Field Policies
The resource declares a UUID primary key and seven public attributes plus one protected attribute. All non-key attributes are non-nil, giving strict schema validation at write time. The protected attribute carries `public? false`, `select_by_default? false`, and `sensitive? true`, which means:

- It is excluded from default reads unless explicitly requested.
- It is redacted from error messages.
- It requires field-policy authorization to project or mutate.

Field policies are registered with `private_fields :include`, then:
- `field_policy :min_acceptable_rate` grants access when the actor has `admin: true`.
- `field_policy :*` grants access unconditionally for any other field.

```mermaid
flowchart TD
    Start(["Read / mutation entry"]) --> CheckAttr{"Target attribute?"}
    CheckAttr -->|"min_acceptable_rate"| PolicyCheck["Actor has admin: true?"]
    PolicyCheck -->|Yes| Allow["Allow projection/mutation"]
    PolicyCheck -->|No| Block["ForbiddenField error / omitted"]
    CheckAttr -->|"other fields"| Always["Always allowed"]
    Always --> Allow
    Allow --> End(["Proceed"])
    Block --> End
```

**Diagram sources**
- [facility.ex:28-40](file://lib/ash_desk/booking_domain/facility.ex#L28-L40)
- [facility.ex:118-148](file://lib/ash_desk/booking_domain/facility.ex#L118-L148)

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Public Listing Route: GET `/api/facilities`
The controller defines a narrow whitelist of public attributes and selects exactly those columns. Results are sorted by `{lowercase(name), name, id}` to yield deterministic order across runs. Serialization converts decimals to strings and atoms to their string representation, producing a stable payload shape.

Return value shape (JSON:API-style envelope):
- Top-level key `data`: an array of facility objects.
- Each object contains `id`, `type: "facility"`, and `attributes` holding `name`, `category`, `listed_hourly_rate`, `capacity`, `required_tier`, `cancellation_policy`, `cancellation_premium`.

Error behavior:
- If no facilities exist, the database returns zero rows, the list stays empty, and the response body is `{"data": []}`.
- Authorization failures cannot occur here because the `read` action policy allows `always()` and the actor is `nil`.

```mermaid
flowchart TD
    Req(["GET /api/facilities"]) --> Sort["Sort results by {lower(name), name, id}"]
    Sort --> Serialize["Map each facility to {id, type, attributes}"]
    Serialize --> Resp["Response: 200 application/vnd.api+json { data: [...] }"]
```

**Diagram sources**
- [api_facilities_controller.ex:32-52](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L32-L52)

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

### Admin-Only Floor-Rate Action: `read_floor`
`read_floor` is a named read action guarded by a strict policy requiring an admin actor and preselecting only `id` and `min_acceptable_rate`. It exists so that administrative tooling can obtain the hidden minimum acceptable rate without opening a general write surface.

Invocation example (domain query shape):
- Build a query selecting only the necessary fields and pass `actor: %{admin: true}`.
- Use `Ash.read!` or `Ash.read` depending on desired error handling.

Return-value shape:
- A single `Facility` struct where `min_acceptable_rate` is a `%Decimal{}` containing the seller floor.

Non-admin invocation:
- The action policy rejects the request before the read executes, returning a forbidden error rather than leaking the field.

```mermaid
sequenceDiagram
    participant Caller as "Admin Caller"
    participant Domain as "BookingDomain"
    participant Resource as "Facility"
    participant DB as "Postgres"

    Caller->>Domain: read_floor(actor: %{admin: true})
    Domain->>Resource: policy(action read_floor) access_type :strict
    Resource->>Resource: authorize_if actor_attribute_equals(admin, true)
    alt admin present
        Resource->>DB: SELECT id, min_acceptable_rate FROM facilities WHERE ...
        DB-->>Resource: row(s)
        Resource-->>Caller: %Facility{... min_acceptable_rate: Decimal}
    else non-admin
        Resource-->>Caller: ForbiddenField / policy rejection
    end
```

**Diagram sources**
- [facility.ex:42-54](file://lib/ash_desk/booking_domain/facility.ex#L42-L54)
- [facility.ex:68-100](file://lib/ash_desk/booking_domain/facility.ex#L68-L100)

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Integration with Bookings and Negotiation Offers
Bookings reference a facility through a foreign key column and rely on PostgreSQL exclusion constraints to reject overlapping pending or confirmed bookings for the same facility within the same time window. This coupling means the facility determines availability, while bookings store the negotiated pricing used at booking time.

Negotiation offers use `min_acceptable_rate` as the floor during pricing arbitration. Tests assert that `min_acceptable_rate` never appears in inspection output and is absent from returned payloads, confirming redaction and field-policy enforcement even during error reporting paths.

```mermaid
erDiagram
  FACILITY {
    uuid id PK
    string name
    string category
    decimal listed_hourly_rate
    integer capacity
    atom required_tier
    atom cancellation_policy
    decimal cancellation_premium
    decimal min_acceptable_rate
  }

  BOOKING {
    uuid id PK
    uuid facility_id FK
    datetime start_time
    datetime end_time
    float hours
    float agreed_hourly_rate
    float total_price
    atom cancellation_policy
    string caller_fingerprint
    datetime expires_at
    enum status
  }

  FACILITY ||--o{ BOOKING : "has many"
```

**Diagram sources**
- [facility.ex:118-148](file://lib/ash_desk/booking_domain/facility.ex#L118-L148)
- [booking.ex:1-80](file://lib/ash_desk/booking_domain/booking.ex#L1-L80)

**Section sources**
- [booking.ex:1-80](file://lib/ash_desk/booking_domain/booking.ex#L1-L80)
- [negotiation_offer_test.exs:20-40](file://test/ash_desk/negotiation_offer_test.exs#L20-L40)
- [negotiation_offer_test.exs:230-360](file://test/ash_desk/negotiation_offer_test.exs#L230-L360)

### Concrete Invocation Examples and Return Shapes

#### Public listing via the HTTP route
- **Request**: `GET /api/facilities`
- **Response body shape**:
  - `data` array, each item having `id`, `type: "facility"`, and `attributes` with the public set listed above.
- **Empty result**: `{"data": []}` when no facilities match.

#### Domain read (anonymous, public fields)
- Build a query over `Facility`, call `Ash.read!` or `Ash.read` with `actor: nil`.
- Returned structs contain all public attributes except `min_acceptable_rate`, which is omitted.

#### Domain read (admin, floor rate)
- Call the `read_floor` action with `actor: %{admin: true}`.
- Returned struct includes `min_acceptable_rate` as a `%Decimal{}`.

#### Write (admin only)
- `create`, `update`, and `destroy` all require `actor_attribute_equals(:admin, true)`.
- `create` and `update` accept the full listing of fields including `min_acceptable_rate`; field-policy protection still governs projection during reads.

**Section sources**
- [domain_policy_meta_test.exs:332-405](file://test/ash_desk/domain_policy_meta_test.exs#L332-L405)
- [agentic_api_test.exs:17-100](file://test/ash_desk_web/agentic_api_test.exs#L17-L100)
- [fixtures.ex:1-30](file://test/support/fixtures.ex#L1-L30)

### Pagination Details
`Facility.read` uses the default select and has no explicit pagination configuration on the action; there is no `paginate_by_default?` setting for this action in the source, and the controller performs an in-process sort of the entire returned set. Only `Booking.read` is configured with keyset pagination (`keyset?: true, required?: false`). Consequently, clients should treat the facilities list as fully loaded and must not assume cursor semantics. For large catalogs, prefer client-side caching or a paginated extension of the listing action rather than relying on implicit full-table retrieval.

**Section sources**
- [facility.ex:42-54](file://lib/ash_desk/booking_domain/facility.ex#L42-L54)
- [booking.ex:120-132](file://lib/ash_desk/booking_domain/booking.ex#L120-L132)

## Dependency Analysis
The following diagram summarizes how Facility depends on the domain and how it is referenced by related resources.

```mermaid
graph LR
    Domain["BookingDomain"] --> Facility["Facility Resource"]
    Domain --> Booking["Booking Resource"]
    Domain --> NegotiationOffer["NegotiationOffer"]
    Booking --> Facility : "facility_id"
    NegotiationOffer --> Facility : "floor-based pricing"
    Controller["ApiFacilitiesController"] --> Facility : "runs :read"
    Router["Phoenix Router"] --> Controller : "GET /api/facilities"
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [router.ex:23-40](file://lib/ash_desk_web/router.ex#L23-L40)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

## Performance Considerations
- **Selection pruning**: The controller's explicit `select([:id | @public_fields])` limits transferred columns and avoids fetching `min_acceptable_rate`. This is the main performance optimization for the listing path.
- **Sorting cost**: Results are sorted in-memory by a tuple involving lower-cased names and identifiers. For very large facility sets, move sorting to the database (e.g., `order_by`) to avoid loading and sorting the whole table in application memory.
- **Authorization overhead**: Domain-level `authorize :always` ensures a fast per-request policy check. Because the `read` policy allows `always()`, the actual policy computation is minimal, but keep the actor context consistent across calls to avoid redundant checks.
- **Pagination gap**: No default pagination on `Facility.read`. Plan to extend the action with pagination keys or a filtered view once the catalog grows beyond a few thousand records.
- **Redaction cost**: `sensitive? true` and field-policy evaluation add negligible overhead for protected fields since they are not selected in the common path.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Requesting unauthorized sensitive fields
If code attempts to read or inspect `min_acceptable_rate` without passing an admin actor, the field policy denies projection and returns a forbidden-field result rather than the value. Inspectors, error messages, and JSON serialization will omit the field entirely. When writing such logic defensively:
- Pass `actor: %{admin: true}` and read the `read_floor` action instead of forcing `min_acceptable_rate` into the select.
- Guard callers by checking the actor attribute before invoking admin-only actions.

Evidence: assertions in the policy meta test confirm that `min_acceptable_rate` is absent from public attribute introspection, from the default read payload, and that `read_floor` succeeds only with an admin actor, producing a `%Decimal{}` value.

**Section sources**
- [domain_policy_meta_test.exs:332-405](file://test/ash_desk/domain_policy_meta_test.exs#L332-L405)

### Handling empty facility sets
A listing with no matching rows returns an empty `data` array from the controller, and a domain read returns an empty list. Clients should handle zero-element lists gracefully and must not assume the presence of facility data. Discovery-layer tests similarly assert "no matching facilities" messaging and verify that sensitive fields do not leak in the rendered output.

**Section sources**
- [discovery_controller_test.exs:140-172](file://test/ash_desk_web/discovery_controller_test.exs#L140-L172)
- [api_facilities_controller.ex:32-52](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L32-L52)

### Unexpected exposure of hidden fields
If `min_acceptable_rate` appears in public responses:
- Confirm the controller still selects only the public field list.
- Verify no custom JSON encoder bypasses field policies.
- Run the asset-audit tests that assert `min_acceptable_rate` is forbidden across generated assets.

**Section sources**
- [agentic_assets_test.exs:12-13](file://test/ash_desk_web/agentic_assets_test.exs#L12-L13)

## Conclusion
The Facility Management feature models bookable spaces with precise attribute types, enum constraints, and a strong authorization posture driven by `authorize :always` and fine-grained field policies. The public listing route intentionally projects only safe fields, while `read_floor` safely exposes the seller floor exclusively to admin actors. Integration with bookings and negotiation offers keeps pricing decisions anchored to the facility's declared rates, with PostgreSQL constraints ensuring scheduling integrity. Careful selection, awareness of the current lack of pagination, and strict actor context are the keys to correct and efficient usage.