# Facility Resource

<cite>
**Referenced Files in This Document**
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [repo.ex](file://lib/ash_desk/repo.ex)
- [20261219081429.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json)
- [fixtures.ex](file://test/support/fixtures.ex)
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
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

`AshDesk.BookingDomain.Facility` is the bookable-space entity for AshDesk’s booking domain. It represents a physical or virtual space that can be booked and negotiated over, and it separates visible listing information from sensitive seller pricing.

Public listing attributes include `id`, `name`, `category`, `listed_hourly_rate`, `capacity`, `required_tier`, `cancellation_policy`, and `cancellation_premium`. The only private attribute is `min_acceptable_rate`, which is the hidden seller floor price. Private fields are never selected by default, require an admin actor for access, and are redacted from error messages.

The resource supports two read actions:

- `read` — the public listing action used by both JSON:API routing and the explicit public endpoint.
- `read_floor` — an admin-only action that exposes only `id` and `min_acceptable_rate`.

Standard CRUD-style mutations (`create`, `update`, `destroy`) are also defined under `primary? true`, but are guarded by policy so that only administrative actors may execute them.

## Project Structure

The Facility resource lives in the `ash_desk/booking_domain` library directory and participates in `AshDesk.BookingDomain`, which registers the resource and turns on global authorization. The Postgres schema is registered through `AshDesk.Repo`, and the generated database snapshot records the final column mapping.

```mermaid
graph TB
  subgraph "Domain"
    Domain["AshDesk.BookingDomain"]
    Facility["Facility Resource<br/>Bookable Space"]
  end

  subgraph "Web Layer"
    ApiRouter["AshJsonApi Router"]
    PublicController["ApiFacilitiesController"]
  end

  subgraph "Data Layer"
    Repo["AshDesk.Repo"]
    Postgres["Postgres table facilities"]
  end

  Domain --> Facility
  ApiRouter --> Domain
  PublicController --> Facility
  Facility --> Repo
  Repo --> Postgres
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

### File Organization

| Responsibility | File |
|---|---|
| Facility resource definition, fields, policies, and actions | [facility.ex](file://lib/ash_desk/booking_domain/facility.ex) |
| Domain registration and global authorization | [booking_domain.ex](file://lib/ash_desk/booking_domain.ex) |
| Explicit public JSON:API controller for facility listings | [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex) |
| JSON:API router mounted to `BookingDomain` | [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex) |
| Repo implementation and Postgres version requirements | [repo.ex](file://lib/ash_desk/repo.ex) |
| Generated resource snapshot defining the Postgres column shape | [20261219081429.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json) |
| Admin-fixture helpers creating facilities with private rate values | [fixtures.ex](file://test/support/fixtures.ex) |
| Asset generator consuming the compiled Ash domain and resources | [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex) |

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)

## Core Components

### Facility Resource Definition

The Facility module declares itself as an Ash.Resource bound to `AshDesk.BookingDomain`, using the Postgres data layer and `Ash.Policy.Authorizer`. Its documentation explicitly positions `min_acceptable_rate` as the private seller floor that should never appear in default selections or public error output.

Key declaration elements include:

- Domain binding through `use Ash.Resource`.
- Postgres registration with `table "facilities"` and `repo AshDesk.Repo`.
- Authorizer wiring through `authorizers: [Ash.Policy.Authorizer]`.
- Field policies covering private fields and wildcard authorization.
- Action surface with `read`, `read_floor`, `create`, `update`, and `destroy`.
- Policy block authorizing public reads while restricting `read_floor` and mutations to admin actors.
- Attribute declarations with type, constraint, default, visibility, and selection flags.

```mermaid
classDiagram
  class BookingDomain {
    +json_api_authorize_enabled
    +resources
    +authorization_always
  }

  class Facility {
    +string id
    +string name
    +string category
    +decimal listed_hourly_rate
    +integer capacity
    +atom required_tier
    +atom cancellation_policy
    +decimal cancellation_premium
    +decimal min_acceptable_rate
    +read()
    +read_floor()
    +create()
    +update()
    +destroy()
  }

  class FieldPolicies {
    +private_fields_include
    +min_acceptable_rate_admin_only
    +wildcard_authorized
  }

  class ActionPolicies {
    +read_always
    +read_floor_strict_admin
    +mutations_admin
  }

  Facility --> BookingDomain : "belongs to"
  Facility --> FieldPolicies : "declares"
  Facility --> ActionPolicies : "declares"
  FieldPolicies --> BookingDomain : "uses global authorize always"
```

**Diagram sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Field Policy System

Field policies control whether a field value is authorized, selected, serialized, or exposed in errors.

| Policy Declaration | Effect |
|---|---|
| `private_fields :include` | Include hidden private fields such as `min_acceptable_rate` in field-policy evaluation. Without this, private fields would not participate in per-field authorization rules. |
| `field_policy :min_acceptable_rate` | Restrict access to actors whose admin attribute equals `true`. |
| `field_policy :*` | Provide wildcard authorization through `always()`, ensuring no field is rejected solely because there is no explicit field policy unless `authorize_if` is falsey. |

The interaction with the domain-level `authorize :always` is subtle but important. Global authorization controls action entry, while field policies operate after a record has been selected or projected into memory. Because `select_by_default? false` hides `min_acceptable_rate` from normal queries, `read_floor` must explicitly select it; the explicit projection then triggers field-policy evaluation.

**Section sources**
- [facility.ex:17-29](file://lib/ash_desk/booking_domain/facility.ex#L17-L29)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Actions and Accept Lists

Actions define how clients interact with Facility data. Each mutation defines its own accept list. Accept lists govern what a client may submit, not merely what fields exist.

| Action | Primary | Purpose | Client Submittable Fields |
|---|---:|---|---|
| `read` | Yes | Public listing of bookable spaces | None. Read actions do not accept client payload. |
| `read_floor` | No | Admin-only exposure of the hidden minimum rate | None. Uses prepared projection only. |
| `create` | Yes | Create a new bookable space | Name, category, hourly rate, capacity, tier, cancellation policy, premium, minimum acceptable rate. |
| `update` | Yes | Modify an existing bookable space | Same set as `create`. |
| `destroy` | Yes | Remove a bookable space | None. Destroy actions use identifiers, not payload fields. |

Both `create` and `update` accept `min_acceptable_rate`, but authorization prevents non-admin actors from succeeding. The accept list therefore expresses capability rather than effective permission.

```mermaid
flowchart TD
  Request["Client Request"] --> IdentifyAction{"Which Action?"}
  IdentifyAction -->|"read"| ReadPublic["Public Read<br/>Anonymous Actor Allowed"]
  IdentifyAction -->|"read_floor"| FloorCheck{"Is Actor Admin?"}
  IdentifyAction -->|"create/update/destroy"| MutateCheck{"Is Actor Admin?"}
  ReadPublic --> SerializePublic["Select Public Fields<br/>Redact Private Fields"]
  FloorCheck -->|No| AccessDenied["Access Denied"]
  FloorCheck -->|Yes| SelectFloor["Project Id and Min Acceptable Rate"]
  MutateCheck -->|No| MutateDenied["Access Denied"]
  MutateCheck -->|Yes| ValidateAccept["Validate Against Accept List"]
  ValidateAccept --> ApplyRules["Apply Field Policies"]
  ApplyRules --> Persist["Persist Through Repo"]
  SelectFloor --> Response["Admin Floor Response"]
  SerializePublic --> Response
  Persist --> Success["Mutation Result"]
```

**Diagram sources**
- [facility.ex:31-88](file://lib/ash_desk/booking_domain/facility.ex#L31-L88)

**Section sources**
- [facility.ex:31-88](file://lib/ash_desk/booking_domain/facility.ex#L31-L88)

### Public Listing Attribute Set

The following table documents every declared attribute, its type, default, constraints, visibility, and selection behavior.

| Attribute | Type | Allow Nil | Default | Constraints | `public?` | `select_by_default?` | `sensitive?` | Postgres Column |
|---|---:|---:|---|---|---:|---:|---:|---|
| `id` | UUID | Primary key | `gen_random_uuid()` | Primary key | Implicitly included | Implicit | No | `uuid` |
| `name` | String | No | None | Required | Yes | Yes | No | `text` |
| `category` | String | No | None | Required | Yes | Yes | No | `text` |
| `listed_hourly_rate` | Decimal | No | None | `min: 0` | Yes | Yes | No | `decimal` |
| `capacity` | Integer | No | None | `min: 1` | Yes | Yes | No | `bigint` |
| `required_tier` | Atom | No | `standard` | `one_of: standard, pro, enterprise` | Yes | Yes | No | `text` |
| `cancellation_policy` | Atom | No | `non_refundable` | `one_of: non_refundable, flexible_24h` | Yes | Yes | No | `text` |
| `cancellation_premium` | Decimal | No | `0` | `min: 0` | Yes | Yes | No | `decimal` |
| `min_acceptable_rate` | Decimal | No | None | `min: 0` | No | No | Yes | `decimal` |
| `inserted_at` | UTC datetime | No | Current UTC time | Timestamp | Internal | Yes | No | `utc_datetime_usec` |
| `updated_at` | UTC datetime | No | Current UTC time | Timestamp | Internal | Yes | No | `utc_datetime_usec` |

Enum mappings stored as text are derived from Elixir atom values. Postgres stores these as `text` columns with textual defaults such as `"standard"` and `"non_refundable"`.

**Section sources**
- [facility.ex:90-151](file://lib/ash_desk/booking_domain/facility.ex#L90-L151)
- [20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)

## Architecture Overview

The Facility resource is part of a layered architecture. Clients reach it either through the generated JSON:API routes or through the explicit `ApiFacilitiesController.index` action. Both paths ultimately invoke the same underlying `Facility.read` action, preserving authorization and field redaction consistently.

```mermaid
sequenceDiagram
  participant Client as "JSON:API Consumer"
  participant Controller as "ApiFacilitiesController"
  participant Query as "Ash.Query for Facility"
  participant Domain as "BookingDomain"
  participant Repo as "AshDesk.Repo"
  participant Database as "Postgres facilities"

  Client->>Controller: "GET /api/facilities"
  Controller->>Query: "Select id and public fields"
  Query->>Domain: "Invoke read action"
  Domain->>Repo: "Execute read with nil actor"
  Repo->>Database: "Read matching rows"
  Database-->>Repo: "Row data"
  Repo-->>Domain: "Facility structs"
  Domain-->>Query: "Authorized results"
  Query-->>Controller: "Facility list"
  Controller->>Controller: "Sort by lowercase name then name"
  Controller->>Controller: "Serialize to JSON:API structure"
  Controller-->>Client: "application/vnd.api+json response"
```

**Diagram sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

### Two Entry Paths for Public Reading

1. **Generated JSON:API route** — Mounted by `AshJsonApi.Router` against `BookingDomain`. Authorization is enabled at domain level. Anonymous actors may perform `read`, but field policies prevent projection or serialization of `min_acceptable_rate`.
2. **Explicit controller** — `ApiFacilitiesController.index` explicitly selects `[id | @public_fields]` and runs the read with `actor: nil`. It then serializes the result into `application/vnd.api+json` without depending on automatic JSON:API generation for the `Facility` resource.

Both paths deliberately avoid exposing the seller floor. The controller keeps its own `@public_fields` whitelist for deterministic JSON output even though field policy already prevents unauthorized presence of private fields.

**Section sources**
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

## Detailed Component Analysis

### Field-Level Analysis

#### Identifier

`id` is a UUID primary key generated at the database layer through a fragment expression. It is implicitly required by primary-key semantics.

#### Public Listing Attributes

| Attribute | Behavior |
|---|---|
| `name` | Required string. Public. Blank names fail validation before persistence. |
| `category` | Required string. Public. Represents the listing category. |
| `listed_hourly_rate` | Required decimal with `min: 0`. Public. This is the market-facing rate. |
| `capacity` | Required integer with `min: 1`. Public. Minimum valid value is one. |
| `required_tier` | Required atom defaulting to `standard`. Enum restricted to `standard`, `pro`, or `enterprise`. Stored as text. |
| `cancellation_policy` | Required atom defaulting to `non_refundable`. Enum restricted to `non_refundable` or `flexible_24h`. Stored as text. |
| `cancellation_premium` | Required decimal defaulting to `0` with `min: 0`. Public. Additional charge applied when cancellation terms permit. |

#### Private Seller Floor

`min_acceptable_rate` differs significantly from the public attributes:

- `allow_nil? false`: Every persisted row must have a numeric floor.
- `public? false`: It is excluded from general public metadata.
- `select_by_default? false`: Normal projections ignore it unless explicitly requested.
- `sensitive? true`: Error-output redaction should treat it as secret material.
- `constraints min: 0`: Negative floors are invalid.

Because the Postgres column allows `nil` in the snapshot, validation occurs in the application layer. However, the database default is `nil`, so the safest operational expectation is that application validations guard emptiness and negative values before write.

```mermaid
flowchart TD
  Start(["Create or Update"]) --> NameCheck{"Name Present?"}
  NameCheck -->|No| RejectName["Reject Blank Name"]
  NameCheck -->|Yes| CapacityCheck{"Capacity >= 1?"}
  CapacityCheck -->|No| RejectCapacity["Reject Non-positive Capacity"]
  CapacityCheck -->|Yes| TierCheck{"Tier Valid Enum?"}
  TierCheck -->|No| RejectTier["Reject Invalid Required Tier"]
  TierCheck -->|Yes| CancellationCheck{"Cancellation Policy Valid Enum?"}
  CancellationCheck -->|No| RejectPolicy["Reject Invalid Cancellation Policy"]
  CancellationCheck -->|Yes| RateCheck{"Listed Rate >= 0?"}
  RateCheck -->|No| RejectRate["Reject Negative Listed Rate"]
  RateCheck -->|Yes| PremiumCheck{"Premium >= 0?"}
  PremiumCheck -->|No| RejectPremium["Reject Negative Premium"]
  PremiumCheck -->|Yes| FloorCheck{"Actor May See Floor?"}
  FloorCheck -->|No| RedactFloor["Redact min_acceptable_rate From Output"]
  FloorCheck -->|Yes| UseFloor["Use Floor As Hidden Pricing Baseline"]
  RedactFloor --> Persist["Persist Record"]
  UseFloor --> Persist
  Persist --> End(["Result"])
  RejectName --> End
  RejectCapacity --> End
  RejectTier --> End
  RejectPolicy --> End
  RejectRate --> End
  RejectPremium --> End
```

**Diagram sources**
- [facility.ex:90-151](file://lib/ash_desk/booking_domain/facility.ex#L90-L151)

**Section sources**
- [facility.ex:90-151](file://lib/ash_desk/booking_domain/facility.ex#L90-L151)

### Action Surface Analysis

#### Read

`read` is marked as `primary? true`. It has no explicit `accept` list, so it is a pure read operation. The domain enables `authorize :always`, so any actor including anonymous consumers may call it. The controller passes `actor: nil`, which relies on per-action and per-field policies rather than an authenticated actor identity.

#### Read Floor

`read_floor` describes itself as an admin-only read exposing the hidden minimum acceptable rate. Its prepare step projects only `id` and `min_acceptable_rate`, which limits both query and result scope. Action policy requires strict access and an admin actor. Field policy enforces `actor_attribute_equals(:admin, true)` again, providing defense-in-depth if the action is called directly.

#### Create, Update, Destroy

All three are `primary? true`. Their `accept` lists include `min_acceptable_rate`, but the action policy for the grouped mutations requires `actor_attribute_equals(:admin, true)`. Therefore, non-admin submissions receive denial even if their payload includes the private rate.

```mermaid
flowchart LR
  Read["Read"] --> Always["Authorize always"]
  ReadFloor["Read Floor"] --> Strict["Strict access"]
  Strict --> AdminFloor["Admin actor required"]
  CreateUpdateDestroy["Create, Update, Destroy"] --> AdminMutations["Admin actor required"]
  AdminFloor --> FieldPolicy["Field policy protects min_acceptable_rate"]
  AdminMutations --> FieldPolicy
  FieldPolicy --> PrivateFieldsInclude["Private fields included in policy evaluation"]
```

**Diagram sources**
- [facility.ex:31-88](file://lib/ash_desk/booking_domain/facility.ex#L31-L88)

**Section sources**
- [facility.ex:31-88](file://lib/ash_desk/booking_domain/facility.ex#L31-L88)

### Public JSON:API Endpoint Pattern

`ApiFacilitiesController.index` performs the following steps:

1. Build a query selecting `[id | @public_fields]`.
2. Execute the read with `actor: nil`.
3. Sort results by downcased `name`, original `name`, and `id`.
4. Serialize each facility into a simple JSON:API-like document containing `id`, `type`, and `attributes`.
5. Return a `200 OK` response with content type `application/vnd.api+json`.

Notably, `listed_hourly_rate` and `cancellation_premium` are converted to strings via `Decimal.to_string`, while enum attributes are converted to strings using `to_string`. The controller does not include `min_acceptable_rate` anywhere in serialization.

#### Example: Public GET /api/json/facilities Response

The public endpoint conceptually returns a collection of `facility` items. The following diagram shows the expected shape; actual keys depend on the server’s external routing prefix.

```mermaid
flowchart TD
  Root["Top-Level Data Collection"] --> ItemA["First Facility Item"]
  Root --> ItemB["Second Facility Item"]
  ItemA --> AttrA["Attributes"]
  ItemB --> AttrB["Attributes"]
  AttrA --> PublicA["Public Fields Only"]
  AttrB --> PublicB["Public Fields Only"]
  PublicA --> NoFloorA["No min_acceptable_rate"]
  PublicB --> NoFloorB["No min_acceptable_rate"]
```

Conceptual example response structure:

- Top level contains a `data` array.
- Each item contains `id`, `type: "facility"`, and `attributes`.
- `attributes` contain `name`, `category`, `listed_hourly_rate`, `capacity`, `required_tier`, `cancellation_policy`, and `cancellation_premium`.
- `min_acceptable_rate` is absent.

#### Example: Admin GET /api/json/facilities/:id/read_floor Response

The `read_floor` action exists on the resource, but the current `ApiFacilitiesController` only implements `index`. An admin consumer would typically invoke `read_floor` through a code path that supplies an admin actor and receives only `id` and `min_acceptable_rate`. Conceptually, the response includes:

- `id`
- `min_acceptable_rate`

The request must be made by an actor whose admin attribute equals `true`; otherwise the strict action policy denies access.

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [facility.ex:31-88](file://lib/ash_desk/booking_domain/facility.ex#L31-L88)

### Database Mapping

The resource maps to `table "facilities"` and uses `AshDesk.Repo`. The generated snapshot confirms column types, defaults, and the repository reference.

| Row | Source Column | Elixir Type | Postgres Type | Default | Notes |
|---|---|---|---|---|---|
| Identifier | `id` | UUID | `uuid` | `gen_random_uuid()` | Primary key. |
| Listing | `name` | String | `text` | `nil` | Required by allow-nil rule. |
| Listing | `category` | String | `text` | `nil` | Required by allow-nil rule. |
| Pricing | `listed_hourly_rate` | Decimal | `decimal` | `nil` | Application `min: 0` constraint. |
| Sizing | `capacity` | Integer | `bigint` | `nil` | Application `min: 1` constraint. |
| Visibility | `required_tier` | Atom | `text` | `"standard"` | Enum stored as normalized text. |
| Policy | `cancellation_policy` | Atom | `text` | `"non_refundable"` | Enum stored as normalized text. |
| Premium | `cancellation_premium` | Decimal | `decimal` | `"0"` | Application `min: 0` constraint. |
| Private Floor | `min_acceptable_rate` | Decimal | `decimal` | `nil` | Protected by field policy and sensitivity flag. |
| Audit | `inserted_at` | UTC datetime | `utc_datetime_usec` | Current UTC time | Auto-set timestamp. |
| Audit | `updated_at` | UTC datetime | `utc_datetime_usec` | Current UTC time | Auto-set timestamp. |

Repository configuration uses `AshPostgres.Repo` with OTP application `:ash_desk`, installs the `ash-functions` extension, avoids unnecessary transactions, and requires Postgres 16.0 or later.

**Section sources**
- [facility.ex:11-20](file://lib/ash_desk/booking_domain/facility.ex#L11-L20)
- [20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

### Usage Patterns

#### API Facilities Controller Pattern

The controller demonstrates the recommended public pattern:

- Explicit attribute white-list.
- Explicit query projection.
- Anonymous actor invocation.
- Deterministic sort key composed of lowercase name, original name, and identifier.
- Controlled JSON structure returned directly instead of relying on JSON:API route generation for that resource.

This design choice keeps the locked policy meta test assertion intact: the `Facility` resource has no generated JSON:API routes, while still supporting public reads through controlled code.

#### Fixture and Test Pattern

`AshDesk.Fixtures.facility_fixture` creates a complete Facility instance using `%{admin: true}` as the actor. It supplies sensible defaults, including a private `min_acceptable_rate` of `70.00`. Tests can then exercise create, update, destroy, and read flows safely because the fixture bypasses client authorization boundaries through an admin actor.

#### Asset Generator Pattern

`Mix.Tasks.AshAgenticWeb.Gen` compiles the application, inspects the compiled Ash domain, and generates assets based on resource actions, public attributes, arguments, and JSON:API routes. Running the task writes files under `priv/static/`, while `--check` fails when generated output diverges from disk. This means changes to `Facility.public?` or `select_by_default?` can affect generated asset consistency checks.

**Section sources**
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Dependency Analysis

The Facility resource depends on several components. Its dependency direction is intentionally one-way: the resource does not know about controllers, routers, or tests.

```mermaid
graph TD
  Facility["Facility Resource"]
  Domain["BookingDomain"]
  Policy["Ash.Policy.Authorizer"]
  Repo["AshDesk.Repo"]
  Postgres["Postgres facilities"]
  Router["AshJsonApi Router"]
  Controller["ApiFacilitiesController"]
  Generator["Asset Generator"]

  Facility --> Domain
  Facility --> Policy
  Facility --> Repo
  Repo --> Postgres
  Router --> Domain
  Controller --> Facility
  Generator --> Domain
```

**Diagram sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

### Coupling and Cohesion

| Relationship | Coupling Type | Risk |
|---|---|---|
| Resource to Domain | Strong | Required for action execution and JSON:API mounting. |
| Resource to Postgres data layer | Medium | Confirmed by generated snapshots and migration expectations. |
| Controller to Resource | Low to medium | Controller explicitly whitelists fields, adding duplication risk. |
| Fixtures to Resource | Low | Fixes test convenience; should keep `admin_actor` behavior aligned with policy. |
| Generator to Domain | Low | Reads compile-time representation; safe as long as resource compiles. |

There are no circular dependencies between the resource, domain, repo, controller, and router. The main maintenance risk is duplication between `@public_fields` in the controller and the implicit set of public attributes. Any future public attribute should be added in both places where deterministic public output matters.

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

## Performance Considerations

The Facility resource is primarily a lightweight relational listing resource. Performance characteristics derive mainly from the action strategy and query projection rather than from complex business logic.

Recommended considerations:

1. Prefer `read_floor` for private-rate retrieval. It pre-restricts projection to `id` and `min_acceptable_rate`, avoiding unnecessary column load and triggering minimal authorization work.
2. Avoid selecting all fields through wide queries when only public listing is needed. The controller explicitly selects `[id | @public_fields]`, which mirrors this optimization.
3. Keep `min_acceptable_rate` out of normal projections because `select_by_default? false` already excludes it from default behavior. Adding broad explicit selections increases serialization overhead if consumers unintentionally read protected data.
4. Use the generated JSON:API index or the controller’s sorted list consistently. Sorting in application memory is acceptable for moderate-sized facility catalogs, but large enumerations should push ordering to the data layer through query options where supported.
5. Avoid wrapping unrelated reads in larger transactions than necessary. The repo explicitly disables transaction preference by default, reducing transactional overhead for simple reads.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Authorization Failures When Reading `min_acceptable_rate`

**Symptoms:**
- A regular client receives no `min_acceptable_rate` in response.
- An anonymous or non-admin actor calling `read_floor` receives access denial.
- A request succeeds but `min_acceptable_rate` is absent even when selected.

**Diagnosis and Resolution:**

1. Confirm the actor carries `{admin: true}` when invoking `read_floor` or writing `min_acceptable_rate`.
2. Verify the action is actually `read_floor`, not plain `read`. Plain `read` should not expose the private floor.
3. Confirm an explicit projection includes `:min_acceptable_rate`, because `select_by_default? false` suppresses it automatically.
4. Ensure `private_fields :include` is present. Without it, hidden fields would not participate in field-policy evaluation as intended.
5. Remember that field policies evaluate after selection. An actor who cannot see the field will typically experience authorization failure or redaction depending on the caller and serializer.

### Authorization Failures When Writing `min_acceptable_rate`

**Symptoms:**
- `create` or `update` silently ignores the field.
- Mutation raises an authorization error.
- Admin mutation succeeds, but another actor sees a different effect.

**Diagnosis and Resolution:**

1. Check the submitted actor. Both `create` and `update` actions accept `min_acceptable_rate`, but the grouping policy requires admin membership.
2. Inspect whether the mutation is reaching the correct action. Destroy operations do not accept field payloads, so rate updates cannot occur through `destroy`.
3. Confirm that the caller is not relying on JSON:API automatic route generation if the test suite asserts no JSON:API route exists for the resource.
4. If an admin mutation works but subsequent reads hide the value, remember that reading still requires `read_floor` to project the column.

### Blank Names Cause Validation Errors

**Symptoms:**
- `create` or `update` rejects a facility with an empty or missing name.
- Tests report that the name is required.

**Diagnosis and Resolution:**

1. `name` has `allow_nil? false`.
2. Add a non-blank name before submission.
3. For testing, prefer `AshDesk.Fixtures.facility_fixture`, which supplies a unique non-empty name.
4. Validate input upstream in the controller or transport layer for better user feedback before reaching Ash.

### Invalid Enum Values for `required_tier` or `cancellation_policy`

**Symptoms:**
- Submission accepts an unexpected atom or string.
- Postgres text mismatch appears during validation.
- Default `standard` or `non_refundable` behaves unexpectedly.

**Diagnosis and Resolution:**

1. `required_tier` must be one of `standard`, `pro`, or `enterprise`.
2. `cancellation_policy` must be one of `non_refundable` or `flexible_24h`.
3. Defaults are `standard` and `non_refundable` respectively, so omitting these attributes produces validated defaults rather than blank values.
4. Because atoms map to text columns, callers must send canonical values recognized by the application.
5. For generated JSON:API consumers, ensure enum labels conform to the Elixir atom spelling expected by Ash.

### Rate Values Below Zero Are Rejected

**Symptoms:**
- `listed_hourly_rate` of `-1` fails validation.
- `cancellation_premium` below zero is rejected.
- `min_acceptable_rate` below zero is rejected for admins.

**Diagnosis and Resolution:**

1. All three attributes use `constraints min: 0`.
2. Positive values only are accepted.
3. Zero is valid unless application-specific business rules reject it later in the workflow.
4. Negative inputs should be corrected upstream to produce clearer validation messages before they reach the domain.
5. In tests, use positive `Decimal` values as fixtures currently do.

### Redaction of Private Fields in Error Messages

**Symptoms:**
- Error logs or responses leak `min_acceptable_rate`.
- Debug output shows the hidden floor unexpectedly.

**Diagnosis and Resolution:**

1. Confirm `sensitive? true` is declared on `min_acceptable_rate`.
2. Ensure error serialization honors the sensitive flag.
3. Avoid logging raw Facility structs in production contexts.
4. Prefer structured audit fields for financial values, and exclude `min_acceptable_rate` from human-readable summaries unless strictly required.
5. Keep secrets out of developer-visible traces; treat the seller floor like other confidential pricing data.

### Database Schema Mismatches Between Snapshot and Migration

**Symptoms:**
- Generated snapshot differs from live schema.
- Migration or snapshot tool reports inconsistency.
- Postgres defaults differ from expected values.

**Diagnosis and Resolution:**

1. Compare `priv/resource_snapshots/repo/facilities/20261219081429.json` with the running schema.
2. Note that some defaults are framework-managed, including UUID generation and UTC timestamps.
3. If the column becomes mandatory at the database level, change `allow_nil?` accordingly.
4. Regenerate snapshots only after intentional schema changes.
5. Confirm Postgres meets the required minimum version configured by the repo.

**Section sources**
- [facility.ex:17-151](file://lib/ash_desk/booking_domain/facility.ex#L17-L151)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)
- [20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

## Conclusion

The Facility resource cleanly separates public listing data from the private seller floor while preserving a simple, well-scoped action surface. Public clients receive stable listing attributes through either generated JSON:API or the explicit controller path. Admin clients gain controlled access to the hidden minimum rate through `read_floor`.

Field policies provide layered protection: `private_fields :include` ensures hidden fields participate in authorization evaluation, `min_acceptable_rate` restricts access to admin actors, and the wildcard policy guarantees no unintentional field rejection. Domain-level `authorize :always` authorizes action entry, while per-action and per-field policies refine that decision.

The Postgres mapping is straightforward: UUID primary key, textual enums for tier and cancellation policy, decimals for monetary rates, and standard UTC timestamps. The generated snapshot is useful evidence for schema drift and helps maintain consistency across environments.

For production reliability, maintain alignment between public attribute intent and controller serialization, enforce admin-only mutation workflows, validate null and negative values early, and keep private rates out of logs, error traces, and public responses.

[No sources needed since this section summarizes without analyzing specific files]