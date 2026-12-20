# BookingDomain Aggregate

<cite>
**Referenced Files in This Document**   
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/mix/tasks/ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [config/config.exs](file://config/config.exs)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)
- [priv/resource_snapshots/repo/bookings/20261219081428.json](file://priv/resource_snapshots/repo/bookings/20261219081428.json)
- [priv/resource_snapshots/repo/facilities/20261219081429.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json)
- [priv/resource_snapshots/repo/negotiation_offers/20261219081430.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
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
The `BookingDomain` aggregate is the single bounded context for AshDesk’s booking business logic. It groups three related resources, a policy boundary, and JSON:API integration into one authoritative runtime unit. Instead of allowing callers to interact with isolated tables, the domain packages authorization rules, public interfaces, persistence mapping, state behavior, pricing determinism, concurrency protection, and schema snapshots into a coherent contract.

The module-level declaration enables global authorization and registers its resources. The actual resource modules then define actions, field access, validations, constraints, relationships, and lifecycle transitions. Together they form the application's data plane for facilities, bookings, negotiation attempts, and time-window validation helpers.

## Project Structure
At the top level, the domain module delegates work to four focused files plus one shared runtime clock helper:

| File | Responsibility |
|---|---|
| `lib/ash_desk/booking_domain.ex` | Domain registration, JSON:API domain settings, tool declarations, resource list, and global authorization policy. |
| `lib/ash_desk/booking_domain/facility.ex` | Public listing resource, protected minimum rate, and admin-only floor read. |
| `lib/ash_desk/booking_domain/booking.ex` | Bookings, status state machine, overlap constraint, Oban expiration trigger, and read-field policies. |
| `lib/ash_desk/booking_domain/negotiation_offer.ex` | Deterministic offer arbiter, probe budget, duplicate protection, conflict handling, and optional booking creation. |
| `lib/ash_desk/booking_domain/time_window.ex` | Runtime clock helpers used by validations. |
| `lib/ash_desk_web/ash_json_api_router.ex` | Phoenix router wiring that exposes the entire domain as JSON:API endpoints. |
| `lib/mix/tasks/ash_agentic_web.gen.ex` | Mix task driving deterministic frontend asset generation from compiled domain information. |
| `lib/ash_desk/agentic_web/generator.ex` | Generator implementation that introspects the domain and writes static files. |
| `config/config.exs` | Domain registration, Ash runtime options, and MIME configuration relevant to JSON:API output. |
| `priv/resource_snapshots/repo/*` | Compiled resource shapes that migrations compare against. |
| `priv/repo/migrations/*` | DDL artifacts generated from snapshots. |

```mermaid
graph TB
    Domain["AshDesk.BookingDomain"]
    Facility["Facility Resource"]
    Booking["Booking Resource"]
    Offer["NegotiationOffer Resource"]
    TimeWindow["TimeWindow Helper"]
    Router["AshJsonApiRouter"]
    Generator["Agentic Web Generator"]
    Migrations["Repo Migrations"]
    Snapshots["Resource Snapshots"]

    Domain --> Facility
    Domain --> Booking
    Domain --> Offer
    Domain --> TimeWindow
    Router --> Domain
    Generator --> Domain
    Migrations --> Snapshots
    Migrations --> FacilitiesTable["facilities table"]
    Migrations --> BookingsTable["bookings table"]
    Migrations --> OffersTable["negotiation_offers table"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/agentic_web/generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

**Section sources**
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

## Core Components
The domain uses four cooperating components:

| Component | Role | Primary Access Boundary |
|---|---|---|
| Facility | Public listing with private floor price | Reads are public; creation, update, destruction, and minimum-rate inspection are admin-only. |
| Booking | State-managed reservation slot | Public reads and status lookup; confirmed/canceled transitions enforced by state machine; expiry is background scheduled. |
| NegotiationOffer | Deterministic pricing arbiter | Public submission; admin-only direct reads and mutations; outcome records remain auditable but constrained by unique identity. |
| TimeWindow | Stateless clock facade | Not an ORM entity; called at runtime from validations on other resources. |

### Module-Level Authorization Policy
The domain configures `authorize :always`, which means every access controlled by policy goes through the authorizer. Because no per-resource or per-action policy was declared at domain level, individual resource modules own the final decision for each operation.

In this project:

- Public reads on `Facility`, `Booking`, and `NegotiationOffer` explicitly authorize unauthenticated actors using `authorize_if always()`.
- Admin-only behavior appears in dedicated policies such as `read_floor`, restricted resource reads, and most write operations.
- Field policies refine access further after action authorization succeeds. For example, `Facility.min_acceptable_rate` requires `admin: true` and is redacted from sensitive outputs; wildcard field policies permit reading every remaining public attribute.

Authorization decisions therefore apply in layered order:

1. Action-level policy decides whether the operation is allowed at all.
2. Field policy filters readable attributes when fields are selected.
3. Lifecycle transitions require either explicit action authorization or valid state-machine configuration.
4. Background expiration runs with an administrator actor.

Public versus administrative boundaries can be summarized as follows:

| Operation Category | Typical Policy Pattern | Result for Non-Admin Caller |
|---|---|---|
| Public listing and status | `authorize_if always()` | Allowed within publicly exposed attributes. |
| Create/update/destroy Facility | `actor_attribute_equals(:admin, true)` | Denied before writing. |
| Read Floor Facility | Strict action access + admin check | Only administrators see the hidden rate. |
| Submit NegotiationOffer | `authorize_if always()` | Allowed as a stateless pricing evaluation entry point. |
| Direct read/write NegotiationOffer | Admin-only | Only administrators mutate or inspect raw offer rows. |
| Booking confirmation/expiry | Transition change | Depends on transition availability and validator checks. |

**Section sources**
- [lib/ash_desk/booking_domain.ex:15-32](file://lib/ash_desk/booking_domain.ex#L15-L32)
- [lib/ash_desk/booking_domain/facility.ex:20-110](file://lib/ash_desk/booking_domain/facility.ex#L20-L110)
- [lib/ash_desk/booking_domain/booking.ex:110-200](file://lib/ash_desk/booking_domain/booking.ex#L110-L200)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:201-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L235)

## Architecture Overview
`BookingDomain` is the canonical bounded context for the application. Every external data-facing interface references it directly rather than accessing resources independently.

```mermaid
sequenceDiagram
    participant Client as "JSON:API or Tool Client"
    participant Router as "AshJsonApiRouter"
    participant Domain as "AshDesk.BookingDomain"
    participant Resource as "Facility / Booking / NegotiationOffer"
    participant Authorizer as "Policy Authorizer"
    participant DB as "PostgreSQL via Repo"

    Client->>Router: Request to JSON:API route
    Router->>Domain: Resolve resource action
    Domain->>Authorizer: Evaluate action authorization
    alt Authorized
      Domain->>Resource: Execute prepared query or change
      Resource->>DB: Persist or read persisted row
      DB-->>Resource: Rows or changeset result
      Resource-->>Domain: Resource object or error
      Domain-->>Client: JSON:API response
    else Unauthorized
      Authorizer-->>Client: Forbidden response
    end
```

**Diagram sources**
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [config/config.exs:37-47](file://config/config.exs#L37-L47)

The domain also participates in two broader integration points:

- **JSON:API router**: Declares `domains: [AshDesk.BookingDomain]`, so every JSON:API route becomes a member of the same authorization scope.
- **Asset generator**: Reads compiled domain metadata, including resource actions, public attributes, arguments, and routes, to produce deterministic agentic web assets.

**Section sources**
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/mix/tasks/ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [lib/ash_desk/agentic_web/generator.ex:200-240](file://lib/ash_desk/agentic_web/generator.ex#L200-L240)
- [config/config.exs:104-108](file://config/config.exs#L104-L108)

## Detailed Component Analysis

### Facility
The facility represents a bookable space. Its public attributes expose the searchable listing, while the minimum acceptable rate remains strictly protected.

Key behaviors:

- `read` is public and primary.
- `read_floor` returns only the facility identifier and hidden minimum rate, using strict action access and an explicit admin requirement.
- Create, update, destroy, and direct attribute selection require administrators.
- `min_acceptable_rate` is flagged sensitive, excluded from default selects, and guarded by a field policy.
- Wildcard field policy permits public reading of all remaining public attributes.
- `listed_hourly_rate`, cancellation policy, cancellation premium, capacity, required tier, name, and category are part of the public listing surface.

The relationship direction is conceptually “a facility has many bookings,” because booking rows carry the foreign key pointing to the facility. Negotiation offers also reference a facility through a stored foreign key column and an Ash `belongs_to` relationship.

```mermaid
flowchart TD
    Start["Facility Access Request"] --> ReadAction{"Is the read action public?"}
    ReadAction -->|Yes| AllowRead["Allow public read under field policies"]
    ReadAction -->|No| FloorRead{"Is the read_floor action requested?"}
    FloorRead -->|Yes| AdminCheck{"Caller is admin?"}
    AdminCheck -->|Yes| ReturnFloor["Return id and min_acceptable_rate"]
    AdminCheck -->|No| Deny["Deny access"]
    FloorRead -->|No| WriteAction{"Create, Update, Destroy?"}
    WriteAction -->|Yes| AdminOnly["Require admin policy"]
    WriteAction -->|No| Default["Apply resource-level policy"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/facility.ex:20-110](file://lib/ash_desk/booking_domain/facility.ex#L20-L110)

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Booking
A booking is the booked time slot itself. It owns a state machine, overlapping-schedule enforcement, and scheduled expiration.

State-machine states and transitions:

| Current State | Transition | Target State | Trigger Source |
|---|---|---|---|
| `pending` | Confirm | `confirmed` | Patch action or internal state transition |
| `pending` | Cancel | `cancelled` | Patch action or internal state transition |
| `pending` or `confirmed` | Cancel | `cancelled` | Patch action or internal state transition |
| `pending` | Expire | `expired` | Automated `expire` action |

Validation highlights:

- `start_time` must be in the future.
- `start_time` must not exceed one year from now.
- `end_time` must equal `start_time` plus the requested hours.
- PostgreSQL enforces non-overlapping pending and confirmed slots through a GIST exclusion constraint scoped to `facility_id` and the half-open time range.
- An Oban trigger scans for pending bookings whose `expires_at` has passed and invokes the `expire` action.
- Creation schedules the expiration event immediately.

Field policy coverage includes caller fingerprint visibility behind an admin condition, with wildcard policy permitting public attribute read.

```mermaid
stateDiagram-v2
    [*] --> Pending
    Pending --> Confirmed : "confirm"
    Pending --> Cancelled : "cancel"
    Pending --> Expired : "expire"
    Confirmed --> Cancelled : "cancel"
    Expired --> [*]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:35-53](file://lib/ash_desk/booking_domain/booking.ex#L35-L53)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)

### NegotiationOffer
The negotiation offer is the pricing gatekeeper between a visitor’s budget and the facility’s public and hidden rates. Its design goal is deterministic, LLM-free evaluation with strong anti-probing guarantees.

Operational flow:

1. Inputs are validated, including start time, duration, budget, normalized caller fingerprint, and cancellation preference.
2. Duplicate slot parameters for the same caller return a stable duplicate-attempt error.
3. A conditional atomic claim reserves one probe-consumed attempt within a 24-hour rolling window.
4. Admission depends on the advisory transaction lock and probe count.
5. Settlement calculates the applicable public quote using the cancellation premium when flexible cancellation is requested and offered.
6. Budget below the effective minimum produces a rejected offer without revealing the minimum.
7. At or above the public quote yields the public hourly rate; otherwise the caller’s budget divided across hours is rounded down.
8. On successful creation, the system records an agreed outcome, links a booking identifier, and marks the outcome as a probe when the agreed rate is below the public quote.
9. A database uniqueness identity prevents repeated identical slot attempts.

```mermaid
flowchart TD
    Submit["submit_offer inputs"] --> Normalize["Normalize fingerprint"]
    Normalize --> Fetch["Fetch facility with quoted rates"]
    Fetch --> Duplicate{"Duplicate slot for caller?"}
    Duplicate -->|Yes| ErrorDuplicate["Return duplicate attempt error"]
    Duplicate -->|No| Claim["Conditional probe claim under advisory lock"]
    Claim --> Claimed{"Claim succeeded?"}
    Claimed -->|No| ProbeLimit["Return probe limit rejection"]
    Claimed -->|Yes| Quote["Compute public quote from cancellation policy"]
    Quote --> BelowMin{"Budget below effective minimum?"}
    BelowMin -->|Yes| Reject["Record rejected probe outcome"]
    BelowMin -->|No| Rate["Derive agreed rate"]
    Rate --> CreateBooking["Create pending booking"]
    CreateBooking --> Conflict{"Database slot conflict?"}
    Conflict -->|Yes| RecordConflict["Record conflict outcome and return generic error"]
    Conflict -->|No| RecordAgreed["Record agreed outcome and optional probe flag"]
    RecordAgreed --> Success["Return agreed booking payload"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:240-315](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L240-L315)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:446-590](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L446-L590)

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L235)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:240-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L240-L618)

### TimeWindow
`TimeWindow` contains no persistent data. It provides two functions used at runtime by Ash validations:

| Function | Purpose |
|---|---|
| `now/0` | Returns current UTC time for “must be in the future” checks. |
| `latest_start/0` | Returns a fixed horizon exactly one year ahead. |

Both are remote captures so the compiled validation code can resolve them during evaluation. The booking and negotiation offer resources depend on these functions instead of hardcoding calendar limits.

**Section sources**
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [lib/ash_desk/booking_domain/booking.ex:136-175](file://lib/ash_desk/booking_domain/booking.ex#L136-L175)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:237-257](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L237-L257)

## Dependency Analysis

### ER Relationship Map
The physical database retains referential integrity through foreign keys even though the Ecto resource model emphasizes logical usage patterns:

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
    timestamp inserted_at
    timestamp updated_at
  }

  BOOKING {
    uuid id PK
    utc_datetime_usec start_time
    utc_datetime_usec end_time
    bigint hours
    decimal agreed_hourly_rate
    decimal total_price
    text cancellation_policy
    text caller_fingerprint
    utc_datetime_usec expires_at
    text status
    timestamp inserted_at
    timestamp updated_at
    uuid facility_id FK
  }

  NEGOTIATION_OFFER {
    uuid id PK
    utc_datetime_usec start_time
    bigint hours
    decimal max_budget
    text caller_fingerprint
    boolean include_flexible_cancellation
    text outcome
    decimal agreed_hourly_rate
    uuid booking_id
    boolean counts_as_probe
    timestamp inserted_at
    timestamp updated_at
    uuid facility_id FK
  }

  FACILITY ||--o{ BOOKING : "has many booked slots"
  FACILITY ||--o{ NEGOTIATION_OFFER : "is referenced by offer"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:55-105](file://lib/ash_desk/booking_domain/booking.ex#L55-L105)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:585-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L585-L618)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/resource_snapshots/repo/bookings/20261219081428.json:1-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L217)
- [priv/resource_snapshots/repo/negotiation_offers/20261219081430.json:1-213](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json#L1-L213)

### Resource-to-Resource Usage Matrix

| Resource Pair | Direction | Enforcement Mechanism |
|---|---|---|
| Facility → Booking | One facility can have many bookings | Foreign key and PostgreSQL exclusion constraint protect overlapping slots. |
| NegotiationOffer → Facility | Many offer attempts may reference one facility | Foreign key, query fetch, and unique offer identity. |
| NegotiationOffer → Booking | Optional created link from agreement | `booking_id` column updated during settlement. |
| Booking → Facility | Required booking ownership | Foreign key prevents orphaned bookings. |
| Booking → TimeWindow | Validation dependency | Runtime function calls inside validators. |

### Domain Consumers
| Consumer | Integration Point | What It Consumes |
|---|---|---|
| JSON:API router | `domains: [AshDesk.BookingDomain]` | Actions, routes, and domain-scoped authorization. |
| Agentic web generator | Domain info and public action introspection | Tool definitions, public attributes, argument metadata, and JSON:API routes. |
| Repository layer | `repo AshDesk.Repo` | Persistence connection and migration-aware schema evolution. |
| Asset generator task | Mix task driver | Deterministic output path and `--check` mode. |

**Section sources**
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/agentic_web/generator.ex:200-240](file://lib/ash_desk/agentic_web/generator.ex#L200-L240)
- [lib/mix/tasks/ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Performance Considerations
The negotiation arbiter deliberately balances correctness with throughput. Key performance characteristics include:

| Concern | Implementation | Expected Effect |
|---|---|---|
| Rate limiting | 24-hour rolling probe budget with conditional `INSERT ... SELECT` | Reduces repeated probing without blocking accepted offers. |
| Concurrency safety | Transaction-scoped advisory lock plus single atomic statement | Prevents multiple concurrent claims from exceeding the budget. |
| Idempotent duplicate detection | Unique offer attempt identity over caller, facility, start time, and hours | Avoids creating duplicate rows and gives predictable errors. |
| Overlap prevention | GIST exclusion constraint on facility and half-open time range | Rejects concurrent overlapping bookings at the database level. |
| Expiration scheduling | Oban cron trigger polling periodically | Keeps pending expired bookings off active schedules. |
| Backend limits | Basic engine with a single default queue and limited poll interval | Simple operational profile suitable for demonstration-scale workloads. |

Optimization opportunities should focus on scaling consumers first: adding separate queues, tuning retry and lifetime configuration, and adding targeted indexes if audit queries grow beyond the current minimal shape. The current approach favors predictable, verifiable correctness over aggressive parallelism, especially for the probe budget and slot claims.

[No sources needed since this section summarizes observable implementation properties already cited in earlier sections]

## Troubleshooting Guide

### Authorization Failures
When a call is denied:

1. Confirm whether the failure occurs at the domain-level authorization pass or at the resource policy.
2. Check whether the action is intended to be public. Public booking and facility reads, plus `submit_offer`, use `authorize_if always()`.
3. Check whether a strict-access action such as `read_floor` or resource read requires an administrator actor.
4. Verify the supplied `actor` map contains the expected `admin` boolean.
5. Inspect whether a field policy filters readable attributes even after action authorization passes.

Typical causes:

| Symptom | Likely Cause | Resolution |
|---|---|---|
| Forbidden on create or update Facility | Create/update policy requires admin | Supply `admin: true` in the actor. |
| Missing field or empty field in public read | Sensitive or non-public field | Use the correct action and verify field policy coverage. |
| `submit_offer` returns unauthorized | Domain-level authorization unexpectedly applied | Ensure the request enters the JSON:API path registered for the domain and supplies the expected actor. |
| Admin-only endpoint fails | `read_floor` or resource read uses strict access | Elevate actor to admin or restrict clients accordingly. |

### Misconfigured Policies
Policy confusion often arises because three mechanisms coexist:

| Layer | Purpose | Common Mistake |
|---|---|---|
| Domain `authorize :always` | Enables authorization checks across the domain | Assuming domain setting alone defines permissions; actual permission comes from resource policies. |
| Action policy | Allows or denies entire operations | Setting `access_type :strict` only for some actions while leaving others permissive. |
| Field policy | Filters attributes within authorized actions | Omitting `private_fields :include` or wildcard policy, causing unexpected field redaction. |

Checklist:

- Is the action explicitly declared?
- Does the action have a matching policy clause?
- Does strict access match the intended audience?
- Are sensitive fields both marked private and covered by a field policy?
- Do wildcards intentionally leave remaining public attributes readable?

**Section sources**
- [lib/ash_desk/booking_domain.ex:24-32](file://lib/ash_desk/booking_domain.ex#L24-L32)
- [lib/ash_desk/booking_domain/facility.ex:20-110](file://lib/ash_desk/booking_domain/facility.ex#L20-L110)
- [lib/ash_desk/booking_domain/booking.ex:110-200](file://lib/ash_desk/booking_domain/booking.ex#L110-L200)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:201-235](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L235)

### Snapshot Drift Between Code, Snapshots, and Migrations
Resource shape changes belong to two places:

| Artifact | Generated From | Stores |
|---|---|---|
| `priv/resource_snapshots/repo/*` | Compiled resource modules | Attributes, defaults, types, references, identities, timestamps, and schema metadata. |
| `priv/repo/migrations/*` | Snapshot diff command | Executable DDL that creates or alters tables, indexes, extensions, and constraints. |

Current snapshot files reflect:

- Extension registry.
- Booking table shape with timestamps, status, timestamps, and facility foreign key.
- Facility table shape with public listing columns, cancellation options, and sensitive minimum rate.
- Negotiation offer table shape with budget inputs, cancellation preference, outcomes, linked booking identifier, and facility reference.
- Unique offer attempt identity metadata in the negotiation offer snapshot.

The latest migration adds the `counts_as_probe` column, corresponding to the later negotiation offer snapshot revision. If the snapshot is regenerated but the migration file is forgotten, new deployments can fail to align schema and compiled definition. Conversely, running code against a stale migration leaves the database inconsistent with what the domain declares.

Maintenance workflow:

```mermaid
flowchart LR
    CodeChange["Edit Resource Module"] --> RegenerateSnapshot["Regenerate Resource Snapshots"]
    RegenerateSnapshot --> Compare["Compare Snapshot Hash"]
    Compare --> CommitSnapshot["Commit Snapshot Files"]
    CommitSnapshot --> GenerateMigration["Generate Migration from Snapshot Diff"]
    GenerateMigration --> CommitMigration["Commit Migration Files"]
    CommitMigration --> Deploy["Deploy Code and Run Migrations"]
```

**Diagram sources**
- [priv/resource_snapshots/repo/extensions.json:1-6](file://priv/resource_snapshots/repo/extensions.json#L1-L6)
- [priv/resource_snapshots/repo/bookings/20261219081428.json:1-217](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L217)
- [priv/resource_snapshots/repo/facilities/20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)
- [priv/resource_snapshots/repo/negotiation_offers/20261219081430.json:1-213](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json#L1-L213)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

**Section sources**
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

### Booking Rejections and Slot Conflicts
A booking may be rejected for several distinct reasons:

| Reason | Origin | Recommended Response |
|---|---|---|
| Start time too far in the past | Booking validator using `TimeWindow.now/0` | Use a future start time. |
| Start time exceeds one year | Validator using `TimeWindow.latest_start/0` | Narrow the search window. |
| End time does not match start time plus hours | Custom booking validator | Adjust end time or hours. |
| Overlapping slot | PostgreSQL exclusion constraint | Choose a different facility or time slot. |
| Expired pending booking | Update validator on confirm | Create a new offer. |
| Failed Oban expiration | Scheduled worker and cron setup | Inspect queue configuration and logs. |
| Duplicate slot attempt | Negotiation offer identity | Retry only with different parameters; do not spam retries. |
| Probe budget exceeded | Conditional claim under advisory lock | Wait until the 24-hour window rolls forward. |
| Negotiation budget below floor | Deterministic settlement | Increase budget or accept a shorter duration. |

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:130-200](file://lib/ash_desk/booking_domain/booking.ex#L130-L200)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:315-446](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L315-L446)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:446-590](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L446-L590)

## Conclusion
`AshDesk.BookingDomain` centralizes the application’s booking context into one coherent aggregate. It connects public listings, protected pricing floors, stateful bookings, deterministic negotiations, and schema evolution into a single deployment boundary. The global authorization setting establishes a security-first posture, while resource-specific policies and field policies deliver precise public versus administrative boundaries.

External systems should treat the domain as their contract surface:

- Use JSON:API endpoints through the configured router.
- Treat the generator’s published tools as the documented public surface.
- Keep resource snapshots and migrations synchronized whenever the data model changes.
- Remember that time validation depends on runtime clock functions rather than compile-time values.
- Respect the negotiation arbiter’s deterministic pricing rules and anti-probing guardrails when designing automated clients.

This separation makes it possible to evolve public interfaces, strengthen authorization, optimize concurrency, and add observability without scattering responsibilities across unrelated modules.