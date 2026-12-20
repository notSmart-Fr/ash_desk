# Facility Entity

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [priv/resource_snapshots/repo/facilities/20261219081429.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json)
- [test/support/fixtures.ex](file://test/support/fixtures.ex)
- [test/ash_desk_web/agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [test/ash_desk/domain_policy_meta_test.exs](file://test/ash_desk/domain_policy_meta_test.exs)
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
The `Facility` entity represents a bookable space. It is an Ash resource backed by the Postgres `facilities` table and exposed publicly through a dedicated JSON:API-style listing controller rather than automatic resource routes. The model separates public listing information from an internal pricing floor stored in `min_acceptable_rate`. Only administrative actors may read that floor rate through the specialized `read_floor` action.

## Project Structure
The facility data shape lives in the booking domain resource, while its public HTTP surface is controlled explicitly through a thin Phoenix controller and router entry point.

```mermaid
graph TB
    subgraph "Booking Domain"
        Facility["Facility<br/>Ash Resource"]
        NegotiationOffer["NegotiationOffer<br/>Uses Facility fields for pricing"]
    end

    subgraph "Web Layer"
        Router["Phoenix Router"]
        ApiFacilitiesController["ApiFacilitiesController<br/>GET /api/facilities"]
        Generator["Generator<br/>Documents search_facilities tool"]
    end

    subgraph "Persistence"
        FacilitiesTable["Postgres facilities table"]
    end

    Router --> ApiFacilitiesController
    ApiFacilitiesController --> Facility
    NegotiationOffer --> Facility
    Generator --> ApiFacilitiesController
    Facility --> FacilitiesTable
```

**Diagram sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [lib/ash_desk_web/router.ex:30-31](file://lib/ash_desk_web/router.ex#L30-L31)
- [lib/ash_desk/agentic_web/generator.ex:201-233](file://lib/ash_desk/agentic_web/generator.ex#L201-L233)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:293-320](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L293-L320)

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk_web/router.ex:30-31](file://lib/ash_desk_web/router.ex#L30-L31)

## Core Components
The `Facility` resource defines:
- Primary key `id`.
- Public listing attributes for name, category, hourly rate, capacity, tier, cancellation policy, premium, and timestamps.
- A private field, `min_acceptable_rate`, hidden from default selections, marked sensitive, and protected by an admin-only field policy.
- Read actions including a general `:read` and the admin-only `read_floor`.
- Create, update, and destroy actions accepting both public and admin-sensitive fields internally.
- Policies allowing any actor to read normal records, reserving `read_floor` and mutation actions for administrators.

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

## Architecture Overview
The API endpoint does not use automatic JSON:API routing for `Facility`. Instead, the route calls a controller that selects only public columns, sorts results, serializes them manually into a JSON:API document, and enforces policies by running the request under `actor: nil`. The agent tool generator documents the same logical endpoint as `search_facilities`, pointing to `/api/facilities`.

```mermaid
sequenceDiagram
    participant Client as "Client or Agent Tool"
    participant Router as "Phoenix Router"
    participant Controller as "ApiFacilitiesController.index"
    participant Resource as "Facility resource"
    participant Repo as "Postgres facilities table"

    Client->>Router: "GET /api/facilities"
    Router->>Controller: "Dispatch index conn"
    Controller->>Resource: "Select id and public fields<br/>Run anonymous read"
    Resource->>Repo: "Query facilities"
    Repo-->>Resource: "Public facility rows"
    Resource-->>Controller: "Facility structs"
    Controller->>Controller: "Sort by lowercase name and id"
    Controller->>Client: "JSON:API document without min_acceptable_rate"
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:30-31](file://lib/ash_desk_web/router.ex#L30-L31)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:22-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L22-L56)
- [lib/ash_desk/booking_domain/facility.ex:36-42](file://lib/ash_desk/booking_domain/facility.ex#L36-L42)
- [priv/resource_snapshots/repo/facilities/20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)

## Detailed Component Analysis

### Attribute Reference
The model maps Elixir attribute types and constraints onto explicit Postgres column definitions. All attributes are non-nil unless otherwise documented below; decimal fields store numeric precision through Postgres decimals.

| Elixir attribute | Postgres type | Allow nil | Default | Constraint | Policy or serialization notes |
|---|---|---:|---|---|---|
| `id` | `uuid` | No | `gen_random_uuid()` | Primary key | Always returned in list responses |
| `name` | `text` | No | None | Required string | Public string |
| `category` | `text` | No | None | Required string | Enum-like text used by search and validation |
| `listed_hourly_rate` | `decimal` | No | None | Minimum 0 | Public; serialized as decimal string |
| `capacity` | `bigint` | No | None | Minimum 1 | Public integer |
| `required_tier` | `text` | No | `standard` | One of `standard`, `pro`, `enterprise` | Public atom serialized to string |
| `cancellation_policy` | `text` | No | `non_refundable` | One of `non_refundable`, `flexible_24h` | Public atom serialized to string |
| `cancellation_premium` | `decimal` | No | `0` | Minimum 0 | Public decimal serialized as string |
| `min_acceptable_rate` | `decimal` | No | None | Minimum 0 | Admin-only; not selected by default and redacted as sensitive |
| `inserted_at` | `utc_datetime_usec` | No | Current UTC time | Timestamp | Automatically set |
| `updated_at` | `utc_datetime_usec` | No | Current UTC time | Timestamp | Automatically updated |

There are no custom database indexes or named unique identities in the resource snapshot. The primary key constraint comes from `uuid_primary_key :id`. Constraints declared on attributes are applied within Ash's data layer and validations; they do not automatically create additional Postgres indexes.

```mermaid
erDiagram
  FACILITY {
    uuid id PK
    text name
    text category
    decimal listed_hourly_rate
    bigint capacity
    text required_tier
    text cancellation_policy
    decimal cancellation_premium
    decimal min_acceptable_rate
    utc_datetime_usec inserted_at
    utc_datetime_usec updated_at
  }
```

**Diagram sources**
- [priv/resource_snapshots/repo/facilities/20261219081429.json:3-115](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L3-L115)
- [lib/ash_desk/booking_domain/facility.ex:96-151](file://lib/ash_desk/booking_domain/facility.ex#L96-L151)

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:36-151](file://lib/ash_desk/booking_domain/facility.ex#L36-L151)
- [priv/resource_snapshots/repo/facilities/202612190819081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)

### Admin-Only Floor Action
The `read_floor` action is intended for administrative access. It selects only `id` and `min_acceptable_rate`, hiding other columns even when called directly. Because it is bound by an `access_type :strict` policy, callers must carry an administrator context with `admin: true`; anonymous or non-admin actors cannot invoke it.

```mermaid
flowchart TD
    Start["Admin requests read_floor"] --> CheckActor["Validate actor.admin == true"]
    CheckActor -->|True| SelectFloor["Select id and min_acceptable_rate"]
    CheckActor -->|False| Deny["Reject as unauthorized or forbidden"]
    SelectFloor --> ReturnFloor["Return restricted floor result"]
    Deny --> End(["Action exit"])
    ReturnFloor --> End
```

**Diagram sources**
- [lib/ash_desk/booking_domain/facility.ex:43-50](file://lib/ash_desk/booking_domain/facility.ex#L43-L50)
- [lib/ash_desk/booking_domain/facility.ex:74-82](file://lib/ash_desk/booking_domain/facility.ex#L74-L82)

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:43-50](file://lib/ash_desk/booking_domain/facility.ex#L43-L50)
- [lib/ash_desk/booking_domain/facility.ex:74-82](file://lib/ash_desk/booking_domain/facility.ex#L74-L82)

### Field-Level Policy Hiding `min_acceptable_rate`
Field policies enforce fine-grained visibility beyond action policies:
- `min_acceptable_rate` requires `admin: true`.
- All attributes inherit a permissive wildcard policy, but private-field coverage includes `min_acceptable_rate`.
- The attribute is marked `select_by_default? false` and `sensitive? true`, ensuring ordinary reads do not load or print it unintentionally.

Tests assert that a normal `read` call does not include the floor rate in public output, while the field remains recognized and covered by the resource’s policy framework.

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:26-38](file://lib/ash_desk/booking_domain/facility.ex#L26-L38)
- [lib/ash_desk/booking_domain/facility.ex:139-146](file://lib/ash_desk/booking_domain/facility.ex#L139-L146)
- [test/ash_desk/domain_policy_meta_test.exs:339-406](file://test/ash_desk/domain_policy_meta_test.exs#L339-L406)

### Public Listing Endpoint
`GET /api/facilities` returns a JSON:API object containing only permitted fields. Its behavior differs from automatic JSON:API routing:
- The router mounts the controller at `/api/facilities`.
- The controller selects `id` plus the public fields, runs the standard read action under `actor: nil`, sorts facilities deterministically by lowercase name and then by id, and encodes every record manually.
- Decimal rates and enum atoms are converted into safe strings.
- Sensitive fields are excluded because they are neither selected nor included in the serializer map.

```mermaid
flowchart TD
    Request["GET /api/facilities"] --> Route["Phoenix Router dispatches ApiFacilitiesController.index"]
    Route --> Query["Select id + public fields"]
    Query --> RunRead["Run Facility.read with anonymous actor"]
    RunRead --> Sort["Sort by lowercase name, name, id"]
    Sort --> Serialize["Map struct to JSON:API attribute shape"]
    Serialize --> Encode["Encode response as application/vnd.api+json"]
    Encode --> Response["Return 200 JSON:API array"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:30-31](file://lib/ash_desk_web/router.ex#L30-L31)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:22-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L22-L56)

A representative listing record has this JSON shape:

```json
{
  "data": [
    {
      "id": "facility-uuid",
      "type": "facility",
      "attributes": {
        "name": "Sunset Studio",
        "category": "studio",
        "listed_hourly_rate": "120.00",
        "capacity": 8,
        "required_tier": "standard",
        "cancellation_policy": "non_refundable",
        "cancellation_premium": "0"
      }
    }
  ]
}
```

No `min_acceptable_rate` appears in this response, regardless of the authenticated caller.

**Section sources**
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:22-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L22-L56)
- [test/ash_desk_web/agentic_api_test.exs:17-30](file://test/ash_desk_web/agentic_api_test.exs#L17-L30)

### Asset Generation Exposure
The agentic asset generator treats `/api/facilities` as the external discovery contract for the `search_facilities` tool. It describes the tool as reading facilities with public details, accepts an optional `q` parameter for browser-side filtering against name or category, and declares the method and path as `GET /api/facilities`. Crucially, the generator intentionally omits administrative or lifecycle actions, including `read_floor`.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-23](file://lib/ash_desk/agentic_web/generator.ex#L1-L23)
- [lib/ash_desk/agentic_web/generator.ex:201-233](file://lib/ash_desk/agentic_web/generator.ex#L201-L233)

### Relationship to Negotiation Offers
Pricing decisions depend on three public or internal facility values:
- `listed_hourly_rate` determines the public quote.
- `cancellation_policy` and `cancellation_premium` determine the flexible 24-hour quote multiplier when requested and offered.
- `min_acceptable_rate` defines the seller floor. The negotiation implementation loads only the fields it needs, compares the floor against the caller’s budget per hour, and never exposes, quotes, or prints it.

A missing facility fails the negotiation offer before any policy value leaks.

```mermaid
flowchart TD
    Offer["Submit offer for facility"] --> Fetch["Load listed_hourly_rate,<br/>cancellation_policy,<br/>cancellation_premium,<br/>min_acceptable_rate"]
    Fetch --> Exists{"Facility exists?"}
    Exists -->|No| NotFound["Fail negotiation with generic error"]
    Exists -->|Yes| Quote["Compute public quote<br/>and flexible premium"]
    Quote --> Floor["Compare budget-per-hour against hidden floor"]
    Floor --> Decision{"Budget accepted?"}
    Decision -->|No| Reject["Return generic rejection"]
    Decision -->|Yes| Agree["Create pending booking and agreed offer"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:293-320](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L293-L320)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:321-357](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L321-L357)

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-80](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L80)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:293-357](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L293-L357)

## Dependency Analysis
- The public controller depends on the `Facility.read` action.
- The negotiator depends on `Facility.id`, `listed_hourly_rate`, `cancellation_policy`, `cancellation_premium`, and `min_acceptable_rate`.
- The asset generator depends on public attributes and actions so it can expose `search_facilities`, but deliberately excludes `read_floor`.
- Tests validate both the visible JSON:API contract and the admin-only protection around the pricing floor.

```mermaid
graph LR
    ApiFacilitiesController["ApiFacilitiesController"] --> FacilityResource["Facility resource"]
    NegotiationOffer["NegotiationOffer"] --> FacilityResource
    Generator["Asset Generator"] --> ApiFacilitiesController
    TestSuite["Policy and API Tests"] --> FacilityResource
    PostgresDB["facilities table"] --> FacilityResource
```

**Diagram sources**
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:22-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L22-L56)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:293-320](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L293-L320)
- [lib/ash_desk/agentic_web/generator.ex:201-233](file://lib/ash_desk/agentic_web/generator.ex#L201-L233)

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:36-93](file://lib/ash_desk/booking_domain/facility.ex#L36-L93)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:293-357](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L293-L357)
- [lib/ash_desk/agentic_web/generator.ex:201-233](file://lib/ash_desk/agentic_web/generator.ex#L201-L233)

## Performance Considerations
- **Full table scan:** The listing action performs an unordered `read` and sorts in process using `Enum.sort_by`. On large datasets, this moves sorting from Postgres to Elixir and can become memory-intensive.
- **Explicit projection:** Using `Ash.Query.select` limits loading to `id` and the public fields, avoiding the expensive and protected `min_acceptable_rate`.
- **Indexing:** The current resource snapshot contains no custom indexes. Adding an index over frequently filtered columns such as `category` and `required_tier` would make server-side category and tier filtering faster than client-side filtering alone.
- **Sorting cost:** Deterministic sorting by name and id avoids random ordering, but duplicate names still incur full sorting. Normalizing names or adding a stable ordering index can reduce work.
- **Admin floor access:** `read_floor` should be reserved for internal administrative operations; calling it widely defeats its purpose and may increase risk if misused elsewhere.
- **Listing volume:** A large number of facilities multiplies JSON serialization overhead. Pagination or cursor-based listing is advisable as facility count grows.

[No sources needed since this section provides general guidance derived from analyzed files]

## Troubleshooting Guide

### Missing facility causes negotiation failure
When an offer targets a nonexistent facility, `fetch_facility` returns a query-not-found error. The overall flow converts this into a negotiation error instead of leaking database detail. Ensure offers reference a valid facility id returned by `GET /api/facilities` or another authoritative source.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:293-320](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L293-L320)

### Unknown or invalid categories and cancellation policies
`category` uses the `:string` Elixir type without a one-of constraint, while `required_tier` and `cancellation_policy` use atoms constrained to explicit sets. If a consumer sends an unexpected category value, it will be stored as plain text rather than validated through the same atom enumeration. Keep consumer input aligned with actual categories and ensure backend migration applies expected category values consistently.

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:103-130](file://lib/ash_desk/booking_domain/facility.ex#L103-L130)
- [priv/resource_snapshots/repo/facilities/20261219081429.json:22-115](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L22-L115)

### `min_acceptable_rate` unexpectedly absent or forbidden
Ordinary lists and reads intentionally omit the field. Administrators must read explicitly through `read_floor`, which carries an admin-only policy. If code attempts to access the field through a normal read or an anonymous request, it receives a forbidden result rather than the value.

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:26-38](file://lib/ash_desk/booking_domain/facility.ex#L26-L38)
- [lib/ash_desk/booking_domain/facility.ex:139-146](file://lib/ash_desk/booking_domain/facility.ex#L139-L146)
- [test/ash_desk/domain_policy_meta_test.exs:339-406](file://test/ash_desk/domain_policy_meta_test.exs#L339-L406)

### Public listing format mismatch
Clients must consume the JSON:API document sent by `ApiFacilitiesController`. The response contains a top-level `data` array where each element has `id`, `type`, and `attributes`. Numerical decimal fields arrive as strings to preserve precision, and enum fields arrive as their underlying string values.

**Section sources**
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:22-56](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L22-L56)

### Facility generation and distribution
Facility fixtures and test data demonstrate how facilities are created through the standard Ash create action. Data can be seeded from migrations or seed files, while asset generation publishes only the public search interface. Generated assets never expose `read_floor`; those administrative capabilities remain inside the application actor boundary.

**Section sources**
- [test/support/fixtures.ex:6-26](file://test/support/fixtures.ex#L6-L26)
- [lib/ash_desk/agentic_web/generator.ex:1-23](file://lib/ash_desk/agentic_web/generator.ex#L1-L23)

## Conclusion
The `Facility` entity cleanly separates public listing data from confidential pricing floors. Public consumers receive a deterministic, sorted JSON:API list through `/api/facilities`. Administrative consumers can inspect the hidden minimum acceptable rate through the guarded `read_floor` action. As facility data grows, consider database indexes for frequently filtered category and tier values, pagination for the full listing, and careful governance around the admin floor read. Common failures usually trace back to missing facility identifiers or consumer inputs that exceed the typed constraints for `required_tier` and `cancellation_policy`.