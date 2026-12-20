# Database Schema & Migrations

<cite>
**Referenced Files in This Document**
- [repo.ex](file://lib/ash_desk/repo.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [extensions.json](file://priv/resource_snapshots/repo/extensions.json)
- [bookings snapshot 20261219081428.json](file://priv/resource_snapshots/repo/bookings/20261219081428.json)
- [facilities snapshot 20261219081429.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json)
- [negotiation_offers snapshot 20261219081430.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json)
- [negotiation_offers snapshot 20261219093136.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json)
- [add_oban migration](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [initialize_extensions_1 migration](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs)
- [add_booking_domain migration](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [add_counts_as_probe migration](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [mix.exs setup and test aliases](file://mix.exs)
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
9. [Data Retention and Security Notes](#data-retention-and-security-notes)
10. [Schema Evolution Guidance](#schema-evolution-guidance)
11. [Conclusion](#conclusion)

## Introduction

This document describes AshDesk’s database schema for the booking domain, including tables produced by the `Facility`, `Booking`, and `NegotiationOffer` resources, every column, type, nullability, default value, index, primary key, foreign key, and exclusion constraint. It also explains Postgres extension requirements, the role of `AshDesk.Repo`, how `ash.setup` consumes resource snapshots, and how to safely evolve this schema through migrations.

The schema centers on:

| Resource | Postgres table | Purpose |
|---|---|---|
| Facility | `facilities` | Public listing and pricing for a bookable space. |
| Booking | `bookings` | Booked time slot with lifecycle state and expiration. |
| NegotiationOffer | `negotiation_offers` | Deterministic offer attempt used for budget accounting and anti-probing enforcement. |

Three extensions are involved at the Postgres level:

| Extension or artifact | Where declared | Reason |
|---|---|---|
| `ash-functions` | `installed_extensions` callback and `extensions.json` | Project functions required by the repository implementation. |
| Elixir helper functions created by `InitializeExtensions1` | Migration file | Functions such as `uuid_generate_v7` and validation helpers expected by generated SQL and APIs. |
| `btree_gist` | `bookings_no_overlap` custom statement and generation migration | Supports the `EXCLUDE USING gist` constraint that prevents overlapping booked slots. |

PostgreSQL version 16.0 is enforced by `min_pg_version`.

## Project Structure

The schema lives across three related locations:

| Location | Content |
|---|---|
| `lib/ash_desk/booking_domain/*.ex` | Ash resource definitions that describe columns, types, defaults, constraints, actions, policies, and custom statements. |
| `priv/resource_snapshots/repo/*` | Canonical JSON snapshots of the resource schema and custom statements; consumed by `ash.setup`. |
| `priv/repo/migrations/*.exs` | Versioned migrations applied by `ecto.migrate`, starting with Oban and extension setup, then `add_booking_domain`, then `add_counts_as_probe`. |

```mermaid
graph TB
    Repo["lib/ash_desk/repo.ex"]
    Snapshots["priv/resource_snapshots/repo"]
    Migrations["priv/repo/migrations"]
    FacilitiesSnapshot["facilities snapshot"]
    BookingsSnapshot["bookings snapshot"]
    OffersSnapshot["negotiation_offers snapshot"]
    FacilitiesTable["facilities"]
    BookingsTable["bookings"]
    OffersTable["negotiation_offers"]

    Repo -->|"declares ash-functions and minimum PostgreSQL version"| Snapshots
    Snapshots -->|"describes columns, references, identities, and custom statements"| FacilitiesSnapshot
    Snapshots -->|"describes columns, timestamp defaults, and facility_id foreign key"| BookingsSnapshot
    Snapshots -->|"describes unique offer attempts and probe tracking"| OffersSnapshot
    Migrations -->|"creates or alters tables, indexes, and constraints"| FacilitiesTable
    Migrations -->|"creates bookings with exclusion constraint"| BookingsTable
    Migrations -->|"adds negotiation_offers and later counts_as_probe"| OffersTable
```

**Diagram sources**
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [extensions.json:1-6](file://priv/resource_snapshots/repo/extensions.json#L1-L6)
- [add_booking_domain migration:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [add_counts_as_probe migration:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Core Components

### Facilities table

The `Facility` resource declares `facilities` with UUID primary key and business listing fields. The private floor rate `min_acceptable_rate` is not public by default, is never selected unless explicitly requested, is marked sensitive, and requires the admin attribute.

| Column | Type | Primary key | Nullable | Default | Notes |
|---|---|---|---|---|---|
| `id` | `uuid` | Yes | No | `gen_random_uuid()` | UUID primary key. |
| `name` | `text` | No | No | None | Facility name. |
| `category` | `text` | No | No | None | Listing category. |
| `listed_hourly_rate` | `decimal` | No | No | None | Public quoted rate; constrained to be non-negative. |
| `capacity` | `bigint` | No | No | None | Capacity; constrained to at least one. |
| `required_tier` | `text` | No | No | `standard` | Enum-like field persisted as text. |
| `cancellation_policy` | `text` | No | No | `non_refundable` | Policy code persisted as text. |
| `cancellation_premium` | `decimal` | No | No | `0` | Premium multiplier basis. |
| `min_acceptable_rate` | `decimal` | No | No | None | Private floor rate; sensitive and admin-only. |
| `inserted_at` | `utc_datetime_usec` | No | No | Current UTC timestamp | Row creation time. |
| `updated_at` | `utc_datetime_usec` | No | No | Current UTC timestamp | Last update time. |

The facilities resource does not declare an explicit foreign-key dependency on another table. There is no generated identity index on facilities.

### Bookings table

The `Booking` resource maps to `bookings`. A booking is a scheduled slot with lifecycle transitions from pending to confirmed, cancelled, or expired. Pending bookings are scanned by an AshOban worker using the condition `status = :pending and expires_at <= now()`.

| Column | Type | Primary key | Nullable | Default | Notes |
|---|---|---|---|---|---|
| `id` | `uuid` | Yes | No | `gen_random_uuid()` | UUID primary key. |
| `start_time` | `utc_datetime_usec` | No | No | None | Slot start; must be in the future and within one year. |
| `end_time` | `utc_datetime_usec` | No | No | None | Derived from `start_time + hours`; validated by resource logic. |
| `hours` | `bigint` | No | No | None | Length in whole hours. |
| `agreed_hourly_rate` | `decimal` | No | No | None | Final hourly rate after negotiation settlement. |
| `total_price` | `decimal` | No | No | None | Final price derived from agreed rate and hours. |
| `cancellation_policy` | `text` | No | No | `non_refundable` | Cancellation policy code. |
| `caller_fingerprint` | `text` | No | Null allowed here | None | Admin-visible caller identifier; restricted by field policy. |
| `expires_at` | `utc_datetime_usec` | No | No | None | Expiration boundary used by the expiry trigger. |
| `inserted_at` | `utc_datetime_usec` | No | No | Current UTC timestamp | Row creation time. |
| `updated_at` | `utc_datetime_usec` | No | No | Current UTC timestamp | Last update time. |
| `status` | `text` | No | No | `pending` | State-machine-controlled status. |
| `facility_id` | `uuid` | No | No | None | Foreign key to `facilities.id`. |

Two important constraints live on this table:

1. **Primary key:** `bookings.id` (`uuid`).
2. **Foreign key:** `bookings.facility_id` → `facilities.id` with constraint name `bookings_facility_id_fkey`.
3. **Exclusion constraint:** `bookings_no_overlap` uses `EXCLUDE USING gist` over `facility_id` with equality and `tsrange(start_time, end_time, '[)')` with overlap. The partial index applies only when `status IN ('pending', 'confirmed')`.

The half-open interval means a booking ending exactly when another starts is permitted, while overlapping ranges are rejected.

The `btree_gist` extension is a prerequisite because the GIST exclusion needs additional support for timestamp ranges in this code path. Its install and uninstall are described both in the generated migration and in the booking resource’s `custom_statements`.

### Negotiation offers table

The `negotiation_offers` table records deterministic offer attempts. The newer snapshot includes `counts_as_probe`, which defaults to `true` and participates in the rolling 24-hour probe-budget query.

| Column | Type | Primary key | Nullable | Default | Notes |
|---|---|---|---|---|---|
| `id` | `uuid` | Yes | No | `gen_random_uuid()` | UUID primary key. |
| `start_time` | `utc_datetime_usec` | No | No | None | Target slot start used for deduplication and scheduling context. |
| `hours` | `bigint` | No | No | None | Requested duration in whole hours. |
| `max_budget` | `decimal` | No | No | None | Caller-supplied maximum budget. |
| `caller_fingerprint` | `text` | No | No | None | Canonicalized caller identifier. |
| `include_flexible_cancellation` | `boolean` | No | No | `false` | Whether flexible cancellation pricing was requested. |
| `outcome` | `text` | No | No | `rejected` | Negotiation outcome. |
| `agreed_hourly_rate` | `decimal` | Yes | Yes | None | Populated when the offer settles into a rate. |
| `booking_id` | `uuid` | Yes | Yes | None | Links an offer to a created booking after agreement. |
| `counts_as_probe` | `boolean` | No | No | `true` | Indicates whether this attempt contributes to the per-caller, per-facility probe budget. |
| `inserted_at` | `utc_datetime_usec` | No | No | Current UTC timestamp | Row creation time. |
| `updated_at` | `utc_datetime_usec` | No | No | Current UTC timestamp | Last update time. |
| `facility_id` | `uuid` | No | No | None | Foreign key to `facilities.id` named `negotiation_offers_facility_id_fkey`. |

Unique offer attempt identity is enforced by:

| Index | Name | Columns | Notes |
|---|---|---|---|
| Unique identity index | `negotiation_offers_unique_offer_attempt_index` | `caller_fingerprint`, `facility_id`, `start_time`, `hours` | Prevents duplicate requests for the same slot parameters by the same caller. |

There is no separate unique index on `facility_id`. The facility foreign key itself exists but is not declared unique, so many offers can reference one facility.

### Index and constraint summary

| Object | Table | Key or condition | Effect |
|---|---|---|---|
| `bookings` primary key | `bookings` | `id` | Every row has a unique UUID identifier. |
| `bookings.facility_id` foreign key | `bookings` → `facilities.id` | `bookings_facility_id_fkey` | Referential integrity with cascade behavior determined by later definition. |
| `bookings_no_overlap` | `bookings` | GIST exclusion over `facility_id =` and range overlap | Rejects overlapping `pending` or `confirmed` slots for the same facility. |
| `negotiation_offers.unique_offer_attempt` | `negotiation_offers` | Composite unique index | Enforces one active offer per `(caller_fingerprint, facility_id, start_time, hours)` set. |
| `negotiation_offers.facility_id` foreign key | `negotiation_offers` → `facilities.id` | `negotiation_offers_facility_id_fkey` | Referential integrity between offers and facilities. |
| `timestamps` rows | All three tables | `inserted_at`, `updated_at` | Created by `timestamps()` on `facility` and by explicit additions on `bookings` and `negotiation_offers`. |

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [facilities snapshot 20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [bookings snapshot 20261219081428.json:1-200](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L200)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [negotiation_offers snapshot 20261219081430.json:1-200](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json#L1-L200)
- [negotiation_offers snapshot 20261219093136.json:1-200](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L200)
- [add_booking_domain migration:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Architecture Overview

The schema is authored in Ash resources and materialized into Postgres through two complementary mechanisms:

1. **Resource snapshots under `priv/resource_snapshots/repo/*`:** Canonical declarations of attributes, defaults, references, identities, and custom statements. Each resource has its own snapshot folder and dated JSON files.
2. **Hand-written migrations under `priv/repo/migrations/`:** Explicit, versioned SQL operations executed by `ecto.migrate`, starting with Oban, then extension and resource bootstrap, then incremental column changes.

```mermaid
flowchart LR
    Resources["Ash resources<br/>facilities, bookings, negotiation_offers"]
    SnapshotJSON["Resource snapshots<br/>priv/resource_snapshots/repo"]
    ExtensionsFile["extensions.json"]
    MixSetup["mix setup / mix test"]
    AshSetup["ash.setup"]
    GeneratedMigration["Generated migrations<br/>add_booking_domain"]
    HandwrittenMigration["Incremental migration<br/>add_counts_as_probe"]
    Database["PostgreSQL"]

    Resources --> SnapshotJSON
    Resources --> GeneratedMigration
    ExtensionsFile --> AshSetup
    SnapshotJSON --> AshSetup
    MixSetup --> AshSetup
    AshSetup -->|"generates or validates against"| GeneratedMigration
    MixSetup -->|"runs sequentially"| GeneratedMigration
    MixSetup -->|"runs sequentially"| HandwrittenMigration
    GeneratedMigration --> Database
    HandwrittenMigration --> Database
```

**Diagram sources**
- [mix.exs:125-128](file://mix.exs#L125-L128)
- [extensions.json:1-6](file://priv/resource_snapshots/repo/extensions.json#L1-L6)
- [add_booking_domain migration:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [add_counts_as_probe migration:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Detailed Component Analysis

### Repository and extension configuration

`AshDesk.Repo` uses `AshPostgres.Repo` with OTP application `ash_desk`, declares `ash-functions` as an installed extension, disables unnecessary transaction wrapping, and enforces PostgreSQL 16.0 as the minimum version. The migration generator consumes `installed_extensions/0`, so new entries here affect generated output.

| Callback | Value | Operational effect |
|---|---|---|
| `otp_app` | `ash_desk` | Connects the repo to the application environment. |
| `installed_extensions` | `ash-functions` | Declares project-level PostgreSQL functions. |
| `prefer_transaction?` | `false` | Avoids opening transactions where they are unnecessary. |
| `min_pg_version` | `16.0.0` | Fails early if an older Postgres backend is connected. |

**Section sources**
- [repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

### Reservation overlap protection

The `bookings_no_overlap` exclusion constraint is defined twice conceptually:

- In `booking.ex` as a `custom_statement` bound to run after the `bookings` table exists.
- In the generated `add_booking_domain` migration as raw `ALTER TABLE ... ADD CONSTRAINT ... EXCLUDE USING gist`.

Both define the same shape:

| Element | Value |
|---|---|
| Constraint name | `bookings_no_overlap` |
| Operator class | `gist` |
| Key expression 1 | `facility_id WITH =` |
| Key expression 2 | `tsrange(start_time, end_time, '[)') WITH &&` |
| Partial predicate | `status IN ('pending', 'confirmed')` |
| Required extension | `btree_gist` |

The half-open `'[)'` interval allows back-to-back bookings but rejects true overlap. Because the constraint is partial, already-cancelled or expired bookings do not participate in the overlap check. The human-readable error is configured through `exclusion_constraint_names`, mapping the constraint to “that time slot is already booked for this facility”.

```mermaid
flowchart TD
    Start(["Create or confirm booking"])
    ValidateInput["Validate inputs:<br/>future start_time, ≤ 365 days, matching end_time and hours"]
    InsertRow["Attempt insert or update into bookings"]
    ConstraintCheck{"Row violates<br/>bookings_no_overlap?"}
    Success["Booking succeeds"]
    Rejection["Return user-facing slot-conflict message"]
    ExtendRange(["Exclude range<br/>(start, end)"], "Half-open interval")
    SameFacility(["Compare facility_id with equality"])

    Start --> ValidateInput --> InsertRow --> ConstraintCheck
    ConstraintCheck -->|No| Success
    ConstraintCheck -->|Yes| Rejection
    InsertRow --> SameFacility --> ExtendRange --> ConstraintCheck
```

**Diagram sources**
- [booking.ex:52-76](file://lib/ash_desk/booking_domain/booking.ex#L52-L76)
- [add_booking_domain migration:36-51](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L36-L51)

### Negotiation offer uniqueness and probe counting

`negotiation_offers` has a composite unique index on `(caller_fingerprint, facility_id, start_time, hours)`. Duplicate input for the same fingerprint and slot immediately fails before probe budget is considered.

The `counts_as_probe` column is central to anti-probing. When the resource performs the atomic claim insertion, it sets `counts_as_probe = true` and filters the windowed counter on `counts_as_probe = true`. Agreements at or above the public quote clear this flag after settlement so they no longer consume budget.

| Concern | Mechanism |
|---|---|
| One attempt per identical slot | Unique index on four columns. |
| Rolling 24-hour probe limit | Atomic conditional INSERT filtered by `inspected_at >= (now - 24 hours)` and `counts_as_probe = true`. |
| Budget key | `(caller_fingerprint, facility_id)` pair. |
| Limit size | Three probe-consuming outcomes per window. |
| Recovery of high-value offers | After agreement at or above the public quote, the resource updates `counts_as_probe` to release the provisional probe count. |

**Section sources**
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [negotiation_offers snapshot 20261219081430.json:1-200](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json#L1-L200)
- [negotiation_offers snapshot 20261219093136.json:1-200](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L200)

### Booking lifetime and expiration

The `Booking` resource uses a state machine with initial state `pending` and transitions `confirm`, `cancel`, and `expire`. An AshOban trigger schedules an expiry job at `expires_at`, and a scheduler evaluates the read action with the filter `status == :pending and expires_at <= now()`. Tests assert that only past-due pending bookings are eligible for expiration.

This means expired rows stay in `bookings` until an explicit destroy or application cleanup process removes them. The schema itself does not contain a retention policy.

**Section sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

### Facility access control and sensitive data

`min_acceptable_rate` is declared non-public, excluded by default select lists, and flagged as sensitive. A field policy restricts reading it to actors with the admin attribute. A separate read action accepts only that single field. This column is part of the `facilities` table, even though callers normally receive public attributes.

Other security-relevant observations:

| Column | Sensitivity concern | Protection |
|---|---|---|
| `min_acceptable_rate` | Seller floor rate must remain hidden from clients | Field policy requires admin; not selected by default; marked sensitive. |
| `caller_fingerprint` | Identifies the requesting agent or caller | Restricted by field policy to admin actors. |
| `negotiation_offers.outcome` and negotiated rates | Reveal pricing decisions during negotiation | Business logic returns generic rejection messages rather than exposing floors or database details. |
| `bookings.caller_fingerprint` | Call trace information | Field policy allows admin access. |

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)

## Dependency Analysis

```mermaid
erDiagram
    FACILITIES {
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

    BOOKINGS {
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
        uuid facility_id FK
        utc_datetime_usec inserted_at
        utc_datetime_usec updated_at
    }

    NEGOTIATION_OFFERS {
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
        uuid facility_id FK
        utc_datetime_usec inserted_at
        utc_datetime_usec updated_at
    }

    FACILITIES ||--o{ BOOKINGS : "has many"
    FACILITIES ||--o{ NEGOTIATION_OFFERS : "referenced by"
    BOOKINGS ||--o| NEGOTIATION_OFFERS : "linked by booking_id"
```

**Diagram sources**
- [facilities snapshot 20261219081429.json:1-153](file://priv/resource_snapshots/repo/facilities/20261219081429.json#L1-L153)
- [bookings snapshot 20261219081428.json:1-200](file://priv/resource_snapshots/repo/bookings/20261219081428.json#L1-L200)
- [negotiation_offers snapshot 20261219093136.json:1-200](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L200)

### Foreign keys

| Source | Target | Constraint name | Behavior observed in definitions |
|---|---|---|---|
| `bookings.facility_id` | `facilities.id` | `bookings_facility_id_fkey` | Defined via `references` in the generation migration. |
| `negotiation_offers.facility_id` | `facilities.id` | `negotiation_offers_facility_id_fkey` | Defined via `references` in the generation migration. |
| `negotiation_offers.booking_id` | Implicit target of type `uuid` | Not shown as a generated foreign key name in the analyzed snapshot content | Exists as nullable `uuid` and linked to bookings after successful negotiation. |

Because neither generated definition specifies explicit `on_delete` or `on_update`, their final behavior depends on the underlying Postgres defaults and any later alterations. Backward-compatibility caution applies when changing facility deletions.

### Dependencies between components

| Upstream component | Dependent component | Relationship |
|---|---|---|
| `facilities` | `bookings` | Referenced by `facility_id`. |
| `facilities` | `negotiation_offers` | Referenced by `facility_id`. |
| `negotiation_offers` | `bookings` | Linked after agreement via `booking_id`. |
| `btree_gist` extension | `bookings_no_overlap` constraint | Required for GIST range exclusion. |
| `Insert extensions 1` functions | Repository and API tooling | Support generated functions needed by the stack. |
| `ash-setup` alias | `ash.setup` | Consumes snapshots and prepares repositories before running tests and seeds. |

**Section sources**
- [add_booking_domain migration:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [initialize_extensions_1 migration:1-154](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs#L1-L154)

## Performance Considerations

| Area | Observation | Practical recommendation |
|---|---|---|
| Exclusion index | Uses GIST over facility ID plus timestamp range | Keep queries scoped to facility and date ranges; avoid full-table scans when adding new range-based reads. |
| Probe counter | Counts rows filtered by fingerprint, facility, and recent `inserted_at` | Ensure the window predicates remain index-friendly as data grows; consider partitioning or archival if historical offer volume becomes large. |
| Uniqueness index | Covers fingerprint, facility, start time, and hours | Serves both business uniqueness and most contention points during concurrent offers. |
| Timestamp checks | Future-time and one-year bounds are asserted in resources | Push hard upper bounds to indexes if analytical queries frequently slice by `start_time`. |
| Min transactions | `prefer_transaction?` returns false | Reduces overhead when explicit transactions are not required. |
| Oban expiry trigger | Reads pending bookings after their `expires_at` | Keep `expires_at` selective and indexed if the scheduler begins to scan large tables. |

The reservation system deliberately stores expired bookings rather than deleting them immediately. If workload growth becomes an issue, archive or clean old rows through an application process after the expiration window has fully passed.

## Troubleshooting Guide

### Missing `btree_gist` extension

If creating bookings raises a GIST-related error, the extension is likely missing. Install it through the normal migration path so `custom_statements` and the `bookings_no_overlap` constraint have the required operator support. The extension appears in:

- The generated `add_booking_domain` migration.
- The `btree_gist_extension` custom statement in `booking.ex`.

When rolling back the booking domain migration, the migration drops the constraint first and then drops the extension with cascade. Do not drop `btree_gist` outside these operations if the booking table remains referenced by constraints relying on it.

**Section sources**
- [booking.ex:52-70](file://lib/ash_desk/booking_domain/booking.ex#L52-L70)
- [add_booking_domain migration:36-118](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L36-L118)

### Duplicate offer errors

An offer attempt for the same `(caller_fingerprint, facility_id, start_time, hours)` tuple fails before consuming probe budget. Treat a unique-index error from this action as a legitimate client retry guard, not necessarily a failure requiring escalation.

**Section sources**
- [negotiation_offers snapshot 20261219093136.json:1-200](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L200)

### Overlap errors

A rejection with the “already booked” message usually originates from `bookings_no_overlap`. Confirm:

1. Both candidates are `pending` or `confirmed`.
2. Ranges overlap when compared as half-open intervals `[start, end)`.
3. The facility IDs match.
4. End times equal `start_time + hours`.

Do not surface internal constraint names to end users; convert them into the documented booking conflict message.

**Section sources**
- [booking.ex:75-76](file://lib/ash_desk/booking_domain/booking.ex#L75-L76)
- [add_booking_domain migration:40-51](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L40-L51)

### Expired bookings remain visible

Expiration transitions a booking to `expired` but does not delete it. Queries must exclude `expired` rows explicitly if only active reservations should be shown. Test coverage verifies that only past-due pending bookings transition.

**Section sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

### `ash.setup` and migration ordering issues

The `mix setup` alias chains `deps.get`, `ash.setup`, asset setup/build tasks, and seed execution. The `mix test` alias runs `ash.setup --quiet` before executing tests. The oldest recorded migration installs Oban, and the next initializes project functions; the booking domain migration then creates the core schema.

If `ash.setup` reports that resource state does not match the current resource definitions, regenerate migrations using the migration task referenced by the autogeneration header in `add_booking_domain` and `add_counts_as_probe` rather than editing the snapshot or migration manually.

**Section sources**
- [mix.exs:125-128](file://mix.exs#L125-L128)
- [add_oban migration:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)
- [initialize_extensions_1 migration:1-154](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs#L1-L154)
- [add_booking_domain migration:1-10](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L10)
- [add_counts_as_probe migration:1-10](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L10)

## Data Retention and Security Notes

### Retention implications

| Entity | Retention implication | Recommended practice |
|---|---|---|
| `bookings` | Expired bookings are kept until explicitly destroyed. | Add a scheduled archival job that moves past-expiration rows to cold storage or deletes them after legal and audit retention periods expire. |
| `negotiation_offers` | Contains call fingerprints, budgets, and outcomes used for probe accounting. | Retain only what is necessary for pricing analysis and fraud prevention; add retention flags or archival partitions. |
| `facilities` | Active listing data with pricing floors. | Keep active listings with regular audits. Treat deletion carefully because both child tables reference facility IDs. |

### Data security

Sensitive values require extra care:

| Rule | Applies to | Action |
|---|---|---|
| Never return `min_acceptable_rate` publicly | `facilities.min_acceptable_rate` | Keep `public? false`, keep `select_by_default? false`, keep `sensitive? true`, and retain the admin-only field policy. |
| Restrict call tracing to administrators | `bookings.caller_fingerprint` | Use the existing field policy rather than widening general read access. |
| Hide negotiation internals | Negotiation responses | Continue returning generic rejection messages, regardless of database detail or pricing-floor calculations. |
| Protect extension rollback | Custom functions and `ash-functions` | Only remove project functions through properly rolled-back migrations. |

## Schema Evolution Guidance

### How hand-written migrations differ from resource snapshots

| Aspect | Resource snapshot | Hand-written migration |
|---|---|---|
| Authority | Canonical description of the resource. | Executable change with explicit order. |
| Consumer | `ash.setup` generates or validates migrations from resources. | `ecto.migrate` executes versions chronologically. |
| Change pattern | Preferred source for resource schema drift. | Preferred for safe, auditable DDL, especially for destructive changes. |
| Example in this repository | `bookings`, `facilities`, and `negotiation_offers` JSON files under `priv/resource_snapshots/repo/*`. | `20261219093135_add_counts_as_probe.exs` adds a single column without regenerating the whole domain. |

Best practice going forward:

1. **Edit the resource.** Modify attributes, actions, policies, or `postgres` blocks.
2. **Generate migrations.** Run the generated migration command so `ash.setup` produces a migration consistent with snapshots.
3. **Review the diff.** Verify column names, types, defaults, indexes, foreign keys, and custom statements.
4. **Write a minimal manual migration only when generation cannot express the desired change.** Prefer additive migration steps like `add_counts_as_probe`.
5. **Never edit migration history after deployment.** Always append new numbered migrations.
6. **Keep `down` implementations complete enough for local rollback,** while remembering that production rollback may still require backups.
7. **Protect sensitive defaults and indexes.** Adding `min_acceptable_rate` elsewhere would risk leaking floor prices if policies are relaxed.
8. **Preserve backward compatibility** for nullable foreign keys and optional columns in downstream systems.
9. **Extend Postgres cautiously.** Add new extensions only if the code path needs them, and ensure rollback logic removes them gracefully.

### Safe evolution checklist

| Step | Question |
|---|---|
| Does the change alter data? | Create an additive migration first, populate data, then switch consumers, then drop the old column. |
| Does it touch a foreign key? | Confirm referential integrity and decide whether `on_delete` behavior should change. |
| Does it touch the exclusion constraint? | Re-test overlapping bookings and confirm the correct index type and partial predicate. |
| Does it touch probe accounting? | Verify `counts_as_probe` semantics, existing rows, and the 24-hour window query. |
| Is the column sensitive? | Confirm field policies, public visibility, and default selects remain restrictive. |
| Is there a test? | Add or update integration tests so regression detection covers schema assumptions. |
| Is there a rollback plan? | Record backup strategy and known risks. |

### Migration history

| File | Date | Purpose | Rollback considerations |
|---|---|---|---|
| `20261210052848_add_oban.exs` | 2026-12-10 | Installs and removes Oban schema through `Oban.Migration`. | Ensure background jobs stop before dropping queues or related tables. |
| `20261210052951_initialize_extensions_1.exs` | 2026-12-10 | Creates Ash helper functions and project-defined SQL utilities. | Generated `down` function removes several functions; verify no other module depends on them before removing. |
| `20261219081427_add_booking_domain.exs` | 2026-12-19 | Creates `bookings`, `facilities`, and `negotiation_offers`; adds timestamps, foreign keys, unique offer index, `btree_gist`, and the `bookings_no_overlap` constraint. | Drop the exclusion constraint before dropping the extension; drop child tables before parent tables; ensure the migration `down` restores the original `facility_id` column. |
| `20261219093135_add_counts_as_probe.exs` | 2026-12-19 | Adds `counts_as_probe` to `negotiation_offers` with default `true` and corresponding `down` removal. | Existing probe-window queries already filter on this column; validate that older rows are handled correctly after rollback. |

**Section sources**
- [add_oban migration:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)
- [initialize_extensions_1 migration:1-154](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs#L1-L154)
- [add_booking_domain migration:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [add_counts_as_probe migration:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Conclusion

AshDesk’s booking database models a facility listing, its booked time slots, and deterministic offer attempts. The critical design commitments are:

- Public facilities expose listing and pricing, while seller floor pricing is protected by column-level sensitivity and access policies.
- Active bookings enforce half-open-range overlap only for `pending` and `confirmed` states.
- Negotiation offers use a composite unique identity and `counts_as_probe` to prevent probing budgets from being exceeded.
- Resource snapshots describe the canonical schema, while hand-written migrations record deployment-time changes with explicit order.
- Safely evolving this schema requires additive migrations, careful handling of the GIST exclusion constraint, preservation of sensitive-field policies, and explicit retention planning for expired bookings and negotiation history.

For every future schema change, update the resource, generate a migration, review constraints and defaults, preserve rollback behavior, and add tests covering both the happy path and the data-security rules.