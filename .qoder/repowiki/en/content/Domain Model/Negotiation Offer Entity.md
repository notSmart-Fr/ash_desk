# Negotiation Offer Entity

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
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

The `NegotiationOffer` entity is the deterministic negotiation arbiter at the heart of AshDesk's booking domain. It sits between a caller (an external agent or client identified by a canonical fingerprint) and a bookable `Facility`, applying purely mathematical pricing rules — no large-language model is involved. The entity records every attempt, enforces an anti-probing budget per caller/facility pair, and either converts the attempt into a provisional `Booking` row or rejects it with a generic, floor-redacting message.

The key design goals are determinism, probe resistance, and isolation from the public quote disclosure surface: an offer that accepts the published price reveals nothing about the seller's hidden minimum (`min_acceptable_rate`), while a below-quote agreement is marked as a probe and consumed against a rolling 24-hour budget of three probes.

**Section sources**
- [negotiation_offer.ex:1-130](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L130)

## Project Structure

The negotiation feature lives under `lib/ash_desk/booking_domain/`, which groups the three core resources of the booking domain together:

| File | Responsibility |
| --- | --- |
| `negotiation_offer.ex` | Resource definition, action, validation, SQL claim, settlement logic |
| `facility.ex` | Bookable space with public listing attributes and a private floor rate |
| `booking.ex` | State-machine-driven booked slot with overlap exclusion constraint |
| `time_window.ex` | Runtime clock helpers used by validations |
| `booking_domain.ex` | Domain root aggregating resources, JSON:API config, and tool endpoints |

Database schema is defined in Ecto migrations under `priv/repo/migrations/`. The base domain table layout is in `20261219081427_add_booking_domain.exs`; the `counts_as_probe` column was added later in `20261219093135_add_counts_as_probe.exs`.

```mermaid
graph TB
    subgraph "Domain Resources"
        NO["NegotiationOffer"]
        FAC["Facility"]
        BK["Booking"]
        TW["TimeWindow"]
    end

    subgraph "Data Layer"
        PG["PostgreSQL<br/>negotiation_offers / facilities / bookings"]
    end

    subgraph "Migrations"
        M1["20261219081427_add_booking_domain.exs"]
        M2["20261219093135_add_counts_as_probe.exs"]
    end

    NO --> FAC
    NO --> BK
    NO --> TW
    FAC -.-> PG
    BK -.-> PG
    NO -.-> PG
    M1 --> PG
    M2 --> PG
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Core Components

### NegotiationOffer Resource Definition

The resource declares its data layer, extensions, and authorization policy, then defines attributes, relationships, identities, and the JSON:API route for `submit_offer`.

Key constants and constants-at-module-level settings:

| Constant | Value | Meaning |
| --- | --- | --- |
| `@offer_ttl_seconds` | 600 | TTL in seconds before a pending booking expires |
| `@probe_budget` | 3 | Maximum probe-consumed outcomes per (caller, facility) per 24 hours |
| `@probe_window_seconds` | 86_400 | Rolling window length in seconds (one day) |
| `@rejection_message` | `"The proposed budget was not accepted for this request."` | Generic rejection envelope |
| `@probe_limit_reason` | `"offer_limit_reached"` | Probe-budget exceeded reason code |
| `@probe_limit_message` | `"Too many offer attempts for this facility. Try again later."` | Generic limit message |
| `@duplicate_message` | `"An offer for these slot parameters has already been submitted by this caller."` | Duplicate attempt error |
| `@conflict_message` | `"That time slot is already booked for this facility."` | Slot-conflict error |

Attributes on the entity:

| Attribute | Type | Null | Default | Notes |
| --- | --- | --- | --- | --- |
| `id` | uuid (primary key) | no | gen_random_uuid() | Row identity |
| `start_time` | utc_datetime_usec | no | none | Requested slot start |
| `hours` | integer | no | none | Duration in hours; min 1 in attribute constraints |
| `max_budget` | decimal | no | none | Caller's maximum total spend |
| `caller_fingerprint` | string | no | none | Canonicalized caller id (trimmed, lowercased, ≤255 chars) |
| `include_flexible_cancellation` | boolean | no | false | Whether flexible pricing should be applied |
| `outcome` | atom | no | `:rejected` | One of `:agreed`, `:rejected`, `:conflict` |
| `agreed_hourly_rate` | decimal | yes | nil | Filled when outcome is `:agreed` |
| `booking_id` | uuid | yes | nil | Back-reference to the created booking row |
| `counts_as_probe` | boolean | no | true | Whether this row increments the rolling budget counter |
| `inserted_at` / `updated_at` | utc_datetime_usec | no | now() UTC | Timestamps |

Relationship:

| Relationship | Cardinality | Purpose |
| --- | --- | --- |
| `belongs_to :facility` | required | Foreign key to `facilities.id`; loaded during settlement |

Identity:

| Identity | Fields | Effect |
| --- | --- | --- |
| `unique_offer_attempt` | `[caller_fingerprint, facility_id, start_time, hours]` | Guarantees one attempt per slot; deliberately **excludes** `include_flexible_cancellation` so toggling that flag cannot probe floors |

Actions:

| Action | Type | Accepts | Purpose |
| --- | --- | --- | --- |
| `read` | read (primary) | — | Admin-only reading |
| `create` | create (primary) | `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation`, `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe` | Admin write-through |
| `update` | update (primary) | `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe` | Outcome settling |
| `submit_offer` | action (returns map) | `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation` | Public entry point for the deterministic arbiter |

Policy summary:

| Action | Authorization |
| --- | --- |
| `submit_offer` | Always authorized |
| `read` | Strict access, admin only |
| `create` / `update` | Admin only |

**Section sources**
- [negotiation_offer.ex:130-240](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L130-L240)

### Facility Reference

The related `Facility` resource provides the pricing inputs used by the arbiter:

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `listed_hourly_rate` | decimal | none | Public listing price; never zero or negative |
| `cancellation_policy` | atom | `:non_refundable` | Either `:non_refundable` or `:flexible_24h` |
| `cancellation_premium` | decimal | 0 | Premium multiplier for the flexible policy |
| `min_acceptable_rate` | decimal | none | Private seller floor; protected by admin field policy, not selected by default |

Pricing fields are intentionally public except `min_acceptable_rate`, which is `private?` and `select_by_default? false`.

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Booking Record

An accepted offer produces a `Booking` record with a state machine (`:pending` → `:confirmed` / `:cancelled` / `:expired`). The critical link back to the negotiated result is `booking_id` on the `NegotiationOffer`, which carries the freshly created booking's primary key. A PostgreSQL exclusion constraint `bookings_no_overlap` prevents overlapping pending or confirmed bookings for the same facility.

**Section sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)

### Time Window Helpers

`TimeWindow.now/0` returns the current UTC time; `TimeWindow.latest_start/0` adds 365 days (in seconds) to the current time. These remote functions are evaluated at runtime by Ash validations to enforce the future-slot rule.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Architecture Overview

The `submit_offer` flow proceeds through argument normalization, duplicate detection, atomic probe claiming, and final settlement. The following sequence diagram maps directly onto the function chain in the resource module.

```mermaid
sequenceDiagram
    participant Client as "Caller"
    participant Submit as "submit_offer/6"
    participant Input as "ActionInput (:submit_offer)"
    participant Normalizer as "normalize_fingerprint"
    participant Facility as "fetch_facility"
    participant Duplicate as "check_duplicate"
    participant Claim as "claim_attempt"
    participant Settle as "settle"
    participant Booking as "Booking.create"
    participant DB as "PostgreSQL"

    Client->>Submit: POST /api/negotiations {facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation}
    Submit->>Input: for_action(:submit_offer, params) |> run_action()
    Input->>Normalizer: normalize_fingerprint(fingerprint)
    Normalizer-->>Input: trimmed, downcased fingerprint
    Input->>Facility: read facility by id
    alt Facility missing
        Facility-->>Input: NotFound error
        Input-->>Client: {:error, %Ash.Error.Query.NotFound{}}
    else Facility found
        Facility-->>Input: {:ok, facility}
        Input->>Duplicate: check identical slot params
        alt Duplicate exists
            Duplicate-->>Input: {:error, duplicate_error()}
            Input-->>Client: {:error, %Ash.Error.Invalid{}}
        else No duplicate
            Duplicate-->>Input: :ok
            Input->>Claim: conditional INSERT ... SELECT WHERE count < 3
            Claim->>DB: SELECT pg_advisory_xact_lock(...)
            DB-->>Claim: advisory lock obtained
            Claim->>DB: INSERT INTO negotiation_offers SELECT ... WHERE count(*) < 3
            alt Count >= 3 or lock contention
                DB-->>Claim: empty rows
                Claim-->>Input: :refused -> probe_limit_response()
                Input-->>Client: {:ok, %{status: :rejected, reason: "offer_limit_reached", message: "..."}}
            else Claim succeeded
                DB-->>Claim: offer_id
                Claim-->>Input: {:claimed, offer_id}
                Input->>Settle: settle(offer, facility, args)
                Settle->>DB: read facility quoted rates
                alt Budget below effective floor
                    Settle->>DB: UPDATE outcome = :rejected, counts_as_probe = true
                    Settle-->>Input: {:ok, rejected envelope}
                    Input-->>Client: {:ok, %{status: :rejected, reason: "budget_not_accepted", message: "..."}}
                else Budget covers floor
                    Settle->>Booking: create booking record
                    alt Booking conflict
                        Booking-->>Settle: exclusion_violation
                        Settle->>DB: UPDATE outcome = :conflict, counts_as_probe = true
                        Settle-->>Input: {:error, conflict_error()}
                        Input-->>Client: {:error, %Ash.Error.Invalid{}}
                    else Booking created
                        Settle->>DB: UPDATE outcome = :agreed, agreed_hourly_rate, booking_id, counts_as_probe = (below_quote?)
                        Settle-->>Input: {:ok, agreed envelope}
                        Input-->>Client: {:ok, %{status: :agreed, agreed_rate, total_price, booking_id, ...}}
                    end
                end
            end
        end
    end
```

**Diagram sources**
- [negotiation_offer.ex:300-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L420)
- [negotiation_offer.ex:540-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L540-L618)

### Pricing Rules Summary

The arbiter derives two public-facing rates from the facility record:

| Scenario | Public hourly rate | Effective floor |
| --- | --- | --- |
| Non-refundable quote | `listed_hourly_rate` | `min_acceptable_rate` |
| Flexible-24h quote | `listed_hourly_rate * (1 + cancellation_premium)` | `min_acceptable_rate * (1 + cancellation_premium)` |

If the caller requests flexible cancellation but the facility does not offer it, the non-refundable path is used instead.

The agreed hourly rate is either the public quote (when the caller's `max_budget` covers it) or the caller's own budget divided by hours and rounded down to cents. The `min_acceptable_rate` only acts as a pass/floor gate — it never appears in any output or error message.

**Section sources**
- [negotiation_offer.ex:3-50](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L3-L50)
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)

## Detailed Component Analysis

### submit_offer Signature and Argument Validation

The public entry point accepts six positional arguments with `include_flexible_cancellation` defaulting to `false`. Internally it wraps them into an `Ash.ActionInput` and dispatches to the `submit_offer` action, whose implementation runs `perform_submit_offer/1`.

Argument specifications:

| Argument | Type | Nil Allowed | Constraints |
| --- | --- | --- | --- |
| `facility_id` | uuid | no | None beyond type |
| `start_time` | utc_datetime_usec | no | Must be greater than now; must be within next 365 days |
| `hours` | integer | no | `min: 1`, `max: 720` |
| `max_budget` | decimal | no | `min: 0` |
| `caller_fingerprint` | string | no | `trim?: true`, `allow_empty?: false`, `min_length: 1`, `max_length: 255` |
| `include_flexible_cancellation` | boolean | no | default `false` |

The fingerprint is normalized to trim whitespace and lowercase it, so `"Agent-A"` and `"agent-a"` share identity and budget. The duplicate check happens **before** the probe budget, meaning repeated attempts after a lockout still report the duplicate-attempt error rather than consuming budget.

```mermaid
flowchart TD
    Start(["submit_offer(args)"]) --> Params["Build ActionInput map"]
    Params --> Dispatch["run_action(:submit_offer)"]
    Dispatch --> Normalize["normalize_fingerprint()"]
    Normalize --> FetchFac["fetch_facility(facility_id)"]
    FetchFac --> FacFound{"Facility found?"}
    FacFound -->|No| NotFound["{:error, NotFound}"]
    FacFound -->|Yes| DupCheck["check_duplicate(slot_params)"]
    DupCheck --> DupFound{"Existing attempt?"}
    DupFound -->|Yes| DupErr["{:error, duplicate_error()}"]
    DupFound -->|No| Claim["claim_attempt()"]
    Claim --> ClaimOK{"Claim granted?"}
    ClaimOK -->|No| ProbeLimit["{:ok, probe_limit_response()}"]
    ClaimOK -->|Yes| Settle["settle(offer, facility, args)"]
    Settle --> BelowFloor{"Budget < effective floor?"}
    BelowFloor -->|Yes| Rejected["record_outcome(:rejected, true)"]
    BelowFloor -->|No| Agreed["calculate agreed rate & create booking"]
    Agreed --> Conflict{"Booking conflict?"}
    Conflict -->|Yes| ConflictErr["record_outcome(:conflict, true)"]
    Conflict -->|No| Success["record_outcome(:agreed, booking_id, probe_flag)"]
    Rejected --> End(["Return envelopes"])
    ProbeLimit --> End
    DupErr --> End
    NotFound --> End
    ConflictErr --> End
    Success --> End
```

**Diagram sources**
- [negotiation_offer.ex:300-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L420)
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)

### The Conditional SQL Claim

The atomic claim uses a single `INSERT ... SELECT` statement guarded by a subquery counting probe-consuming rows within the rolling window:

```sql
INSERT INTO negotiation_offers (...)
SELECT $1::uuid, $2::timestamp, $3::bigint, $4::text::numeric, $5::text, $6::boolean, 'rejected', true
WHERE (
  SELECT count(*)
  FROM negotiation_offers
  WHERE caller_fingerprint = $5::text
    AND facility_id = $1::uuid
    AND counts_as_probe = true
    AND inserted_at >= $7::timestamp
) < $8::integer
RETURNING id::text
```

This is wrapped in a transaction holding a PostgreSQL `pg_advisory_xact_lock` on the composite key `fingerprint:facility_id` via `hashtextextended($1, 0)`. The advisory lock serializes concurrent connections for the same pair, while the `count(*) < 3` guard prevents exceeding the budget even under contention. When the clause yields no rows, the claim returns an empty result set and is translated into the probe-limit rejection response.

**Section sources**
- [negotiation_offer.ex:60-115](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L60-L115)
- [negotiation_offer.ex:360-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L420)

### How `counts_as_probe` Controls the Budget

The `counts_as_probe` column is the switch determining whether a row contributes to the rolling 24-hour budget counter. It defaults to `true`, which means every probe row normally counts unless explicitly released.

| Outcome | `counts_as_probe` value | Why |
| --- | --- | --- |
| `:rejected` (budget below floor) | `true` | Consumes one probe against the budget |
| `:conflict` (slot already booked) | `true` | Consumes one probe against the budget |
| `:agreed` at or above public quote | `false` | Free attempt; reveals nothing about the floor |
| `:agreed` below public quote | `true` | Consumes one probe because it revealed probing intelligence |

When an agreement lands at or above the public quote, the settlement logic sets `probe? = false` and calls `record_outcome(..., false)`, effectively releasing the probe flag. This means that once a caller successfully books at the public rate, further attempts can proceed without spending the remaining probe budget — provided they still do not collide with the duplicate identity or existing bookings.

Provisional rows that remain in `:rejected` or `:conflict` state are never explicitly deleted by this module; they accumulate in the `negotiation_offers` table and are counted against the budget for the full 24-hour window via the `inserted_at >= window_start` predicate in the SQL claim.

**Section sources**
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

### Accepted Offer Producing a Booking

When the budget passes the floor gate, `settle/3` computes the public hourly rate and effective floor, determines the agreed rate via `agreed_rate/3`, and builds a `Booking` payload containing `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, and `expires_at`. After successful insertion, the offer row is updated with `:agreed`, the calculated `agreed_hourly_rate`, the new `booking_id`, and the computed `counts_as_probe` flag. The response envelope includes `status`, `agreed_rate`, `agreed_rate_unit`, `hours`, `total_price`, `cancellation_policy`, `expires_at`, `booking_id`, and a `status_url` pointing at `/api/bookings/:id/status`.

```mermaid
classDiagram
    class NegotiationOffer {
        +uuid id
        +utc_datetime_usec start_time
        +integer hours
        +decimal max_budget
        +string caller_fingerprint
        +boolean include_flexible_cancellation
        +atom outcome
        +decimal agreed_hourly_rate
        +uuid booking_id
        +boolean counts_as_probe
        +submit_offer(facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation)
        +perform_submit_offer(input)
        +agree_or_reject(outcome, rate, booking_id, probe_flag)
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
    }

    class Booking {
        +uuid id
        +uuid facility_id FK
        +utc_datetime_usec start_time
        +utc_datetime_usec end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +text cancellation_policy
        +string caller_fingerprint
        +utc_datetime_usec expires_at
        +text status
    }

    class TimeWindow {
        +now()
        +latest_start()
    }

    NegotiationOffer --> Facility : "belongs_to"
    NegotiationOffer --> Booking : "creates, links booking_id"
    NegotiationOffer --> TimeWindow : "validates start_time"
    Booking --> Facility : "references"
```

**Diagram sources**
- [negotiation_offer.ex:130-240](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L130-L240)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)

### Sample Requests, Responses, and Failure Cases

Request payloads use the JSON:API shape routed at `POST /api/negotiations`:

| Field | Required | Example |
| --- | --- | --- |
| `facility_id` | Yes | `"e68f8b91-..."` |
| `start_time` | Yes | `"2026-12-21T14:00:00.000000Z"` |
| `hours` | Yes | `2` |
| `max_budget` | Yes | `"200.00"` |
| `caller_fingerprint` | Yes | `"agent-a"` |
| `include_flexible_cancellation` | No | `false` |

Expected success envelope for an agreement:

| Field | Type | Description |
| --- | --- | --- |
| `status` | atom | `:agreed` |
| `agreed_rate` | decimal | Per-hour rate paid |
| `agreed_rate_unit` | atom | `:hourly` |
| `hours` | integer | Hours requested |
| `total_price` | decimal | `agreed_rate * hours` |
| `cancellation_policy` | atom | `:non_refundable` or `:flexible_24h` |
| `expires_at` | datetime | TTL timestamp (default 600 s) |
| `booking_id` | uuid | Created booking reference |
| `status_url` | string | `/api/bookings/:id/status` |

Failure envelopes:

| Reason Code | Status | Message Semantics |
| --- | --- | --- |
| `budget_not_accepted` | `:rejected` | Budget below effective floor; no floor disclosed |
| `offer_limit_reached` | `:rejected` | Probe budget exhausted within 24-hour window |
| Duplicate attempt | `{:error, %Ash.Error.Invalid{}}` | Same `(caller_fingerprint, facility_id, start_time, hours)` already submitted |
| Slot conflict | `{:error, %Ash.Error.Invalid{}}` | Another booking occupies the slot |
| Facility not found | `{:error, %Ash.Error.Query.NotFound{}}` | Invalid or absent facility UUID |

**Section sources**
- [negotiation_offer.ex:240-300](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L240-L300)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)

## Dependency Analysis

The `NegotiationOffer` module depends on four collaborators: `Facility` for pricing data, `Booking` for creating booked slots, `TimeWindow` for clock-aware validation, and `Repo` for raw advisory locks and custom SQL. The resource also relies on Ash framework primitives (`Ash.Query`, `Ash.Resource`, `Ash.Changeset`, `Ash.Domain`) and PostgreSQL-specific features (`pg_advisory_xact_lock`, `generate_random_uuid`, `EXCLUDE` constraints).

```mermaid
graph LR
    NO["NegotiationOffer"] --> FAC["Facility"]
    NO --> BK["Booking"]
    NO --> TW["TimeWindow"]
    NO --> REPO["Repo / Postgres"]
    FAC --> EXCL["Postgres btree_gist exclusion"]
    BK --> EXCL
    NO --> ASH["Ash Framework"]
    NO --> PG["PostgreSQL"]
    EXCL --> PG
```

**Diagram sources**
- [negotiation_offer.ex:1-20](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L20)
- [booking.ex:60-110](file://lib/ash_desk/booking_domain/booking.ex#L60-L110)
- [20261219081427_add_booking_domain.exs:80-130](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L80-L130)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [negotiation_offer.ex:1-20](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L20)

## Performance Considerations

The claim operation is a single round-trip that combines advisory locking and a conditional insert, avoiding N+1 query patterns. The `count(*) < 3` subquery indexes on `caller_fingerprint` and `facility_id` via the unique index `negotiation_offers_unique_offer_attempt_index`, keeping probe-count checks fast even under contention. The `timestamps()` columns are populated by PostgreSQL defaults, so no extra writes are needed for audit metadata.

Because the advisory lock is transaction-scoped, test sandboxes sharing one connection retain correctness — the lock is acquired and released within the same transaction boundary as the insert. However, the advisory lock keyspace is scoped to the PostgreSQL session, so horizontal scaling beyond one connection requires care; the comment in the source notes that concurrent claims are serialized per `(caller_fingerprint, facility_id)` pair precisely for this reason.

The rolling probe window is bounded at three entries per pair, preventing unbounded growth from abuse, but rejected rows themselves are not purged. Long-running deployments will accumulate probe rows keyed by `inserted_at >= window_start`; the cost grows linearly with the number of distinct call windows in play.

**Section sources**
- [negotiation_offer.ex:360-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L420)
- [20261219081427_add_booking_domain.exs:140-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L140-L159)

## Troubleshooting Guide

### Duplicate-Probe Collisions

Symptom: `{:error, %Ash.Error.Invalid{errors: [...]}, message contains "An offer for these slot parameters has already been submitted by this caller."}`

Diagnosis: Two attempts with identical `(caller_fingerprint, facility_id, start_time, hours)` collided. Note that `include_flexible_cancellation` is **not** part of the unique identity, so requesting different flexibility settings for the same slot still reports a duplicate. If you see this after a lockout, the duplicate check runs before the probe budget, so the budget is not wasted.

Resolution: Vary the `start_time` or `hours` to produce a genuinely distinct slot, or use a different `caller_fingerprint` if you intend separate identities. Inspect the unique index `negotiation_offers_unique_offer_attempt_index` to confirm which rows are colliding.

**Section sources**
- [negotiation_offer.ex:260-340](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L340)

### Budget Miscalculation

Symptom: Agreement rate differs from expectations, or flexible premium seems wrong.

Diagnosis: Confirm which branch applies. For `include_flexible_cancellation: true` combined with a facility whose `cancellation_policy == :flexible_24h`, the multiplier is `1 + cancellation_premium` applied to both `listed_hourly_rate` and `min_acceptable_rate`. For any other combination, the multiplier is 1 (non-refundable). Verify the facility record's `cancellation_policy` and `cancellation_premium` fields. Also verify that `max_budget / hours` rounds **down** to cents via `Decimal.round(2, :down)`.

Resolution: Re-read the facility record via the admin-only `read_floor` read action (or inspect the table) to see `min_acceptable_rate` and confirm the premium. If a below-quote agreement is expected but rejected, check that `max_budget` covers `effective_min_total = min_acceptable_rate * multiplier * hours`.

**Section sources**
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

### Stale Probe Rows

Symptom: `offer_limit_reached` triggers despite apparently valid room, or probe counter appears inflated.

Diagnosis: Every row with `counts_as_probe = true` and `inserted_at` within the last 24 hours consumes one slot. Rejected and conflicted rows keep `counts_as_probe = true` and are never deleted by this module, so they occupy the budget until the window slides past their `inserted_at`. An `:agreed` outcome at or above the public quote sets `counts_as_probe = false`, effectively releasing it.

Resolution: Query `negotiation_offers` filtering by `caller_fingerprint`, `facility_id`, `counts_as_probe = true`, and `inserted_at >= now() - interval '24 hours'` to enumerate active probes. To investigate an unexpectedly blocked caller, list all their probe-consuming rows in the window and identify which earlier attempts consume the slots. Purge only rows outside the window, since in-window rows drive the policy.

**Section sources**
- [negotiation_offer.ex:360-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L420)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Conclusion

The `NegotiationOffer` entity implements a compact, fully deterministic negotiation protocol. Its six input arguments describe a single booking intent; the `submit_offer` action normalizes the caller fingerprint, guards against duplicates, claims exactly one probe slot atomically under an advisory lock, and settles into one of three outcomes — `:agreed`, `:rejected`, or a `:conflict` error. The `counts_as_probe` column is the linchpin of the rolling 24-hour anti-probing budget, allowing free-of-cost agreements at or above the public quote while counting probing attempts against the limit. The resulting `booking_id` linkage back to a `Booking` record closes the loop between negotiation and actual reservation, completing the lifecycle documented here.