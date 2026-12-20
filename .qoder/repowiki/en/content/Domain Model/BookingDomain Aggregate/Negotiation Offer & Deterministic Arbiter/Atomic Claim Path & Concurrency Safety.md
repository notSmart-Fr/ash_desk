# Atomic Claim Path & Concurrency Safety

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [20261219093136.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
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
This document explains the atomic claim path and concurrency safety guarantees of `AshDesk.BookingDomain.NegotiationOffer.submit_offer/6`, the public entry point for deterministic negotiation between a caller and a facility. The central concern is that at most three probe-consuming outcomes per `(caller_fingerprint, facility_id)` pair are allowed inside a 24-hour rolling window, and that concurrent submissions cannot overdraw this budget or create duplicate slot settlements.

The implementation achieves these guarantees through a single conditional SQL `INSERT ... SELECT` guarded by an advisory transaction lock scoped to the caller-and-facility pair. Agreements at or above the facility's public quote subsequently clear the `counts_as_probe` flag on the claim row so it no longer contributes to rolling-window counts, while preserving a complete audit trail. When the agreement settles successfully, the function also creates a pending `Booking` with an expiry derived from `@offer_ttl_seconds`.

## Project Structure
The negotiation offer logic lives in a single Ash resource under the booking domain module, with its own JSON API routes, database migration, snapshot, and extensive test coverage for the atomic claim path and concurrent behavior.

```mermaid
graph TB
    subgraph "Web Layer"
        Router["Phoenix Router<br/>scope /api"]
        JsonApiRouter["AshJsonApiRouter<br/>domains: BookingDomain"]
    end

    subgraph "Domain"
        NegotiationOffer["NegotiationOffer resource<br/>submit_offer action"]
        Booking["Booking resource<br/>pending state machine"]
        Facility["Facility lookup"]
        TimeWindow["TimeWindow helpers"]
    end

    subgraph "Data Layer"
        Repo["AshDesk.Repo"]
        PG["PostgreSQL<br/>pg_advisory_xact_lock<br/>INSERT...SELECT WHERE count < N"]
    end

    subgraph "Persistence Metadata"
        Migration["Migration<br/>add counts_as_probe"]
        Snapshot["Resource snapshot<br/>unique_offer_attempt identity"]
    end

    Router --> JsonApiRouter
    JsonApiRouter --> NegotiationOffer
    NegotiationOffer --> Facility
    NegotiationOffer --> Booking
    NegotiationOffer --> Repo
    Repo --> PG
    NegotiationOffer --> Migration
    NegotiationOffer --> Snapshot
    NegotiationOffer --> TimeWindow
```

**Diagram sources**
- [router.ex:24-34](file://lib/ash_desk_web/router.ex#L24-L34)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:40-68](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L40-L68)
- [booking.ex:1-50](file://lib/ash_desk/booking_domain/booking.ex#L1-L50)

**Section sources**
- [router.ex:24-34](file://lib/ash_desk_web/router.ex#L24-L34)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:1-68](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L68)

## Core Components
The negotiation offer component provides the following core pieces:

- `submit_offer/6` — public positional function that forwards arguments into an Ash `ActionInput` and runs the `:submit_offer` action.
- `perform_submit_offer/1` — action handler that normalizes the fingerprint, validates input, enforces duplicate-attempt identity, claims one probe slot atomically, and settles the outcome.
- `claim_attempt/1` — opens a transaction, acquires `pg_advisory_xact_lock(hashtextextended(...))`, and executes the conditional `INSERT ... SELECT WHERE (count(*) ...) < @probe_budget`.
- `settle/3` — decides whether the call is rejected due to budget, agreed at the public quote, or agreed at a budget-derived rate; writes the outcome and probes flag, then creates a pending booking.
- `record_outcome/5` — updates the attempt row via an `update` action.

Key constants:
- `@probe_budget = 3` — maximum probe-consuming outcomes per caller and facility within the window.
- `@probe_window_seconds = 86_400` — 24-hour rolling window used by the conditional count.
- `@offer_ttl_seconds = 600` — seconds before a pending booking expires after an agreement.

These constants appear together as bind parameters fed to the claim SQL.

**Section sources**
- [negotiation_offer.ex:60-96](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L60-L96)
- [negotiation_offer.ex:260-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L370)
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)

## Architecture Overview
The submission flow begins with an HTTP request routed into the Ash JSON API layer, then descends into the `:submit_offer` action and finally executes a single Postgres statement protected by a session-scoped advisory lock.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Router as "Phoenix Router"
    participant ApiRouter as "AshJsonApiRouter"
    participant Action as "submit_offer action"
    participant Handler as "perform_submit_offer"
    participant Repo as "AshDesk.Repo"
    participant PG as "PostgreSQL"

    Client->>Router: "POST /api/negotiations"
    Router->>ApiRouter: "forward / to AshJsonApiRouter"
    ApiRouter->>Action: "dispatch :submit_offer"
    Action->>Handler: "for_action + run_action"
    Handler->>Repo: "transaction { advisory_xact_lock }"
    Repo->>PG: "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))"
    PG-->>Repo: "lock held for duration"
    Repo->>PG: "INSERT ... SELECT WHERE count(...) < $8 RETURNING id::text"
    PG-->>Repo: "row or empty rows"
    alt "claimed"
      Repo-->>Handler: "{:claimed, offer_id}"
      Handler->>Handler: "settle(offer, facility, args)"
      Handler->>Repo: "create Booking(pending, expires_at=now()+600s)"
      Repo->>PG: "insert bookings"
      Handler->>Repo: "update negotiation_offers outcome, booking_id, counts_as_probe"
      Repo-->>Client: "{status: :agreed|:rejected, booking_id, status_url}"
    else "refused"
      Repo-->>Handler: ":refused"
      Handler-->>Client: "{status: :rejected, reason: :offer_limit_reached}"
    end
```

**Diagram sources**
- [negotiation_offer.ex:260-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L370)
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)

**Section sources**
- [negotiation_offer.ex:60-96](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L60-L96)
- [negotiation_offer.ex:260-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L370)
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)

## Detailed Component Analysis

### The Conditional SQL Claim
The claim is implemented as a raw SQL fragment stored in the resource:

- Column set: `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation`, `outcome`, and `counts_as_probe`.
- Source: a `SELECT` returning a constant `'rejected'` and constant `true` for `counts_as_probe`.
- Guard: the `WHERE` clause contains a correlated scalar subquery that counts existing rows for the same `caller_fingerprint` and `facility_id` where `counts_as_probe = true` and `inserted_at >= $7`.
- Budget gate: the insertion is permitted only when that count is strictly less than `$8`.
- Return value: `RETURNING id::text` yields the newly inserted row identifier.

The role of each bind parameter is summarized below.

| Position | Parameter | Conceptual role in the guard |
| --- | --- | --- |
| $1 | `facility_id` | Partitioning key used by the count scan, limiting the probe budget to a specific facility. |
| $2 | `start_time` | Persisted slot start time on the attempt row; not part of the budget count but written unconditionally if the guard passes. |
| $3 | `hours` | Written attempt data; not part of the budget count but required for later overlap resolution. |
| $4 | `max_budget` | Written attempt data; does not influence the guard because the guard only inspects `counts_as_probe` and timestamps. |
| $5 | `caller_fingerprint` | Global partitioning key for the rolling budget; normalized earlier to lowercase trimmed string. |
| $6 | `include_flexible_cancellation` | Written attempt metadata; deliberately excluded from the unique-identity index so toggling it cannot be used as a probing axis. |
| $7 | Window lower bound | A naive timestamp computed in Erlang/Elixir as `DateTime.utc_now()` minus `@probe_window_seconds` (86,400 seconds); restricts the counted rows to the past 24 hours. |
| $8 | Probe budget | Integer `$8::integer` compared against the row count; equals `@probe_budget` which is `3`. |

Because the guard, the row insertion, and the `RETURNING id` occur in a single statement, the count and the insert are evaluated atomically by PostgreSQL. No other connection can observe or modify the intermediate state of this check.

**Section sources**
- [negotiation_offer.ex:70-96](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L70-L96)
- [negotiation_offer.ex:300-355](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L355)
- [negotiation_offer_test.exs:320-375](file://test/ash_desk/negotiation_offer_test.exs#L320-L375)

### Transaction-Scoped Advisory Lock
`claim_attempt/1` builds a lock key by concatenating the normalized fingerprint and facility ID with a colon separator, then issues `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))` inside a transaction body.

- `pg_advisory_xact_lock` is **transaction-scoped**, meaning the lock is released automatically at transaction commit or rollback. There is no explicit unlock call and no long-lived lock leaking past a failed settlement step.
- The lock serializes all real connections submitting for the same `(fingerprint, facility_id)` pair. Parallel callers therefore evaluate the conditional insert one at a time from PostgreSQL's perspective.
- Lock acquisition failure surfaces as a PostgreSQL error from `Repo.query!`, which is handled by the enclosing `try/rescue`. Duplicate constraint errors from the identity constraint are reclassified into a generic duplicate-attempt error; everything else is propagated unchanged.

The code comment explicitly documents why this is safe alongside single-connection test sandboxes: the advisory lock serializes genuine multi-connection traffic, while the conditional insert itself remains correct even when tests share one connection.

```mermaid
flowchart TD
    Start(["claim_attempt(args)"]) --> BuildParams["Build params[facility_id, start_time, hours,<br/>max_budget, fingerprint, include_flexible_cancellation,<br/>window_start, @probe_budget]"]
    BuildParams --> BuildLock["lock_key = fingerprint:facility_id"]
    BuildLock --> BeginTx["Repo.transaction { }"]
    BeginTx --> AcquireLock["Repo.query!(\"SELECT pg_advisory_xact_lock(hashtextextended($1,0))\", [lock_key])"]
    AcquireLock --> ClaimSql["Repo.query!(@claim_sql, params)"]
    ClaimSql --> Result{"rows?"}
    Result -->|[[id]]| Claimed["{:claimed, offer_id}"]
    Result -->|[]| Refused[":refused"]
    Claimed --> Lookup["Ash.get(NegotiationOffer, offer_id)"]
    Lookup --> TxOk["{:ok, offer}"]
    Refused --> TxRefuse["{:ok, :refused}"]
    TxOk --> HandleClaimed["return offer"]
    TxRefuse --> HandleRefused["return {:refuse, probe_limit_response()}"]
    BeginTx --> Rescued["rescue Postgrex.Error"]
    Rescued --> Duplicated{"duplicate attempt?"}
    Duplicated -->|Yes| DupError["{:error, duplicate_error()}"]
    Duplicated -->|No| Propagate["{:error, original error}"]
```

**Diagram sources**
- [negotiation_offer.ex:300-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L370)

**Section sources**
- [negotiation_offer.ex:300-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L370)

### Provisional Counting and Settle
The claim inserts the attempt row with `outcome = 'rejected'` and `counts_as_probe = true` regardless of the eventual pricing outcome. This means every successful claim **provisionally consumes one unit of the probe budget**. Only after `settle/3` does the probe flag become authoritative.

`settle/3` computes:

- Cancellation policy: `flexible_24h` when the caller requested flexible cancellation **and** the facility offers it; otherwise `non_refundable`.
- Public hourly rate: `listed_hourly_rate * (1 + cancellation_premium)` for the flexible case, or `listed_hourly_rate` otherwise.
- Effective minimum total: `min_acceptable_rate * multiplier * hours`.

Two branches follow:

1. **Budget rejected:** if `max_budget < effective_min_total`, the attempt is recorded as `:rejected` with nil rate and booking id, and still marked `counts_as_probe = true`. The function returns `{:ok, %{status: :rejected, reason: "budget_not_accepted"}}`.
2. **Agreement:** compute `agreed_hourly_rate`; when `max_budget` covers the public total the caller gets the public quote, otherwise their budget divided by hours rounded down to cents. Compute `total_price` and `expires_at = now() + @offer_ttl_seconds`. Create a pending `Booking` carrying `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, and `expires_at`. Mark the attempt `counts_as_probe = false` when the agreed rate is at or above the public quote, `true` when it is below; record the booking id; and return `{status: :agreed, booking_id, status_url}`.

If booking creation fails due to the exclusion constraint (`bookings_no_overlap`), the attempt is recorded as `:conflict`, still counts as a probe, and a generic conflict error is returned. If any other error occurs, it propagates upward without marking the attempt.

```mermaid
flowchart TD
    Entry(["settle(offer, facility, args)"]) --> Policy["Compute policy and multipliers<br/>flexible_24h vs non_refundable"]
    Policy --> MinCheck{"max_budget < min_total?"}
    MinCheck -->|Yes| RecordRejected["record_outcome(:rejected, nil, nil, true)"]
    RecordRejected --> ReturnRejected["{status: :rejected, reason: budget_not_accepted}"]
    MinCheck -->|No| Rate["agreed_rate(max_budget, hours, public_hourly_rate)"]
    Rate --> Booking["Ash.create(Booking, pending, expires_at=now()+600s)"]
    Booking --> BkOk{"booking created?"}
    BkOk -->|Yes| ProbeFlag{"agreed_rate < public_hourly_rate?"}
    ProbeFlag -->|Yes| RecordBelow["record_outcome(:agreed, rate, booking.id, true)"]
    ProbeFlag -->|No| RecordAbove["record_outcome(:agreed, rate, booking.id, false)"]
    RecordBelow --> ReturnAgreed["{status: :agreed, booking_id, status_url}"]
    RecordAbove --> ReturnAgreed
    BkOk -->|Conflict| RecordConflict["record_outcome(:conflict, nil, nil, true)"]
    RecordConflict --> ReturnConflict["{error: generic conflict message}"]
    BkOk -->|Other error| PropagateError["{:error, error}"]
```

**Diagram sources**
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)

**Section sources**
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)

### Post-Settlement Probe-Flag Release
The `counts_as_probe` column is added by the dedicated migration, defaults to `true`, and is nullable-free. Once an agreement reaches the public quote or exceeds it, `record_outcome` writes `counts_as_probe = false` for that attempt row. From that moment onward, the row no longer participates in future rolling-window counts because every claim query filters on `counts_as_probe = true`. The historical row remains readable, which preserves full auditability of how many times the caller probed and how each attempt was resolved.

The test suite asserts the two contrasting cases: agreements at or above the public quote have `counts_as_probe == false`, while both budget-lowered agreements and rejected budgets have `counts_as_probe == true`.

**Section sources**
- [negotiation_offer.ex:130-165](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L130-L165)
- [negotiation_offer.ex:505-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L505-L520)
- [negotiation_offer_test.exs:106-110](file://test/ash_desk/negotiation_offer_test.exs#L106-L110)
- [negotiation_offer_test.exs:239-244](file://test/ash_desk/negotiation_offer_test.exs#L239-L244)
- [negotiation_offer_test.exs:741-775](file://test/ash_desk/negotiation_offer_test.exs#L741-L775)

### Unique Identity Constraint Interaction
The resource declares an identity `unique_offer_attempt` over `[caller_fingerprint, facility_id, start_time, hours]`. Notably, `include_flexible_cancellation` is intentionally absent from this identity. That design allows a caller to toggle flexibility without creating a new slot identity, while still preventing repeated submissions targeting the identical slot tuple.

Interaction with the claim path:

- `check_duplicate/1` performs a cheap read-before-write existence check using the same four-key tuple. It runs **before** the advisory lock and the conditional claim, so duplicate attempts for the same slot parameters never touch the probe budget and always report the duplicate error regardless of budget exhaustion.
- The database-level unique index is the final enforcement boundary. If two requests somehow bypassed the in-process check, the database rejects the second insertion and the `try/rescue` converts the `Postgrex.Error` into the same generic duplicate error.
- Because the advisory lock already serializes submissions for one caller-and-facility pair, and the conditional claim prevents more than three claim rows, the unique constraint together with the advisory lock ensures no duplicate slot settlement can ever appear.

**Section sources**
- [negotiation_offer.ex:160-175](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L160-L175)
- [negotiation_offer.ex:230-260](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L230-L260)
- [negotiation_offer.ex:345-395](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L345-L395)
- [20261219093136.json:185-222](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L185-L222)

### Endpoint Entry Point and Error Surfaces
The generated endpoint is driven by the resource's `json_api` configuration: the route is declared as `post "/negotiations", :submit_offer`. The Phoenix router forwards the `/api/json/` prefix and `/api/` scope through `AshJsonApiRouter`, which enumerates `AshDesk.BookingDomain` domains. Consequently, clients reach the action through either `POST /api/json/negotiations` or `POST /api/negotiations`.

Errors surface to the client as follows:

| Branch | Returned value | Client-facing shape |
| --- | --- | --- |
| Invalid input or missing facility | `{:error, %Ash.Error.Invalid{}}` | JSON validation error; includes the normalized attribute field. |
| Same slot parameters already submitted | `{:error, %Ash.Error.Invalid{}}` with `field: :caller_fingerprint` | Generic message: an offer for these slot parameters has already been submitted by this caller. |
| Slot already booked | `{:error, %Ash.Error.Invalid{}}` with `field: :start_time` | Generic message: that time slot is already booked for this facility. |
| Budget rejected | `{:ok, %{status: :rejected, reason: "budget_not_accepted", message: ...}}` | Generic rejection message revealing no floor details. |
| Probe budget exhausted | `{:ok, %{status: :rejected, reason: "offer_limit_reached", message: ...}}` | Generic limit message; retry-after behavior is left to the caller. |
| Conflict during booking reservation | `{:error, %Ash.Error.Invalid{}}` with `field: :start_time` | Generic conflict message. |
| Unexpected database failure | `{:error, error}` | The underlying `Postgrex.Error` or Ash error. |

**Section sources**
- [negotiation_offer.ex:96-105](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L96-L105)
- [negotiation_offer.ex:230-260](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L230-L260)
- [negotiation_offer.ex:370-430](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L370-L430)
- [negotiation_offer_test.exs:248-276](file://test/ash_desk/negotiation_offer_test.exs#L248-L276)

### Relationship With the Booking Resource
Once the agreement branch succeeds, `settle/3` builds a `Booking` record whose lifecycle is defined in the booking resource.

- Initial state: `:pending`.
- Expiry trigger: the create change schedules an `AshOban` trigger on the booking's `expires_at`, calling the `expire` worker once `now()` passes that bound.
- Overlap protection: PostgreSQL enforces `bookings_no_overlap`, an exclusion constraint over `(facility_id, tsrange(start_time, end_time, '[)'))` filtered to `status IN ('pending', 'confirmed')`.
- Handoff: the attempt row receives `booking_id`, and the response exposes `status_url` built as `/api/bookings/<id>/status`, which matches the booking resource's `booking_status` route.

The test verifies that the pending booking's `expires_at` falls within 590 to 600 seconds after the current time, confirming the 600-second TTL is applied consistently.

**Section sources**
- [booking.ex:1-45](file://lib/ash_desk/booking_domain/booking.ex#L1-L45)
- [booking.ex:96-190](file://lib/ash_desk/booking_domain/booking.ex#L96-L190)
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)
- [negotiation_offer_test.exs:100-110](file://test/ash_desk/negotiation_offer_test.exs#L100-L110)

### End-to-End Flow Summary
The table below traces the intended control flow for an at-or-above-quote agreement.

```mermaid
flowchart TD
    L["Acquire advisory lock<br/>caller_fingerprint:facility_id"]
    U["Unique-identity check<br/>same caller+facility+start+hours?"]
    C["Conditional claim<br/>INSERT ... SELECT WHERE count < 3"]
    S["Settle:<br/>reject if below min<br/>agree otherwise"]
    P["Probe-flag update:<br/>false when at-or-above quote"]
    B["Create pending booking<br/>expires_at = now + 600s"]

    L --> U --> C --> S --> P --> B
    C -->|Count exhausted| Refused["Return offer_limit_reached"]
    P -->|Failed booking conflict| Conflict["Record :conflict,<br/>generic conflict error"]
```

**Diagram sources**
- [negotiation_offer.ex:230-260](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L230-L260)
- [negotiation_offer.ex:300-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L370)
- [negotiation_offer.ex:430-505](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L430-L505)

## Dependency Analysis
`NegotiationOffer` depends on several collaborators, and the dependency graph is acyclic within the booking domain.

```mermaid
graph TB
    NegotiationOffer["NegotiationOffer"]
    Booking["Booking"]
    Facility["Facility"]
    Repo["AshDesk.Repo"]
    Policy["Ash.Policy.Authorizer"]
    StateMachine["AshStateMachine"]
    Oban["AshOban"]
    Postgres["PostgreSQL"]

    NegotiationOffer --> Booking
    NegotiationOffer --> Facility
    NegotiationOffer --> Repo
    NegotiationOffer --> Policy
    Booking --> Postgres
    Booking --> Oban
    Booking --> StateMachine
    Facility --> Postgres
```

**Diagram sources**
- [negotiation_offer.ex:60-75](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L60-L75)
- [booking.ex:20-45](file://lib/ash_desk/booking_domain/booking.ex#L20-L45)

**Section sources**
- [negotiation_offer.ex:60-75](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L60-L75)
- [booking.ex:20-45](file://lib/ash_desk/booking_domain/booking.ex#L20-L45)

## Performance Considerations
Several characteristics affect performance under load:

- **Advisory lock granularity.** The lock key is `caller_fingerprint:facility_id`. Every distinct caller targeting the same facility forms its own critical section, so the worst case is one serialized chain per facility. Hot facilities with many active callers will serialize submissions for every one of those callers separately, keeping cross-caller contention low but making intra-caller ordering strict.
- **Claim query cost.** Each claim evaluates a correlated `count(*)` over the `negotiation_offers` table for the matching fingerprint/facility combination plus the window predicate. The scan is expected to use the unique index indirectly through the equality predicates on `caller_fingerprint` and `facility_id`, but adding an explicit index covering those two columns plus `counts_as_probe` and `inserted_at` would make the rolling-window count predictable under high throughput.
- **Provisional counting avoids extra work.** Because the row is inserted with `counts_as_probe = true` before pricing is computed, there is no risk of a wasted probe-count increment followed by a rollback of the pricing decision; the entire block is one transaction, and the provisional count is replaced atomically by `record_outcome`.
- **Bookings table growth.** Agreement rows accumulate indefinitely for audit purposes. If retention becomes important, an archive or cleanup job keyed on `inserted_at` should be introduced rather than deleting settled attempts, since they are the evidence backing the rolling probe budget.
- **TTL bounded exposure.** A 600-second pending booking window limits how long the exclusion constraint must hold active overlap checks on recently agreed slots.

## Troubleshooting Guide

### Concurrent submissions for the same caller and facility
Symptoms: calls arrive concurrently but only three succeed with a claim row, while the rest return `reason: "offer_limit_reached"` and do not consume additional budget.

Explanation: `pg_advisory_xact_lock` serializes submissions for the same `fingerprint:facility_id` pair, so the conditional `INSERT ... SELECT` is the sole point where the rolling count is inspected. The database guarantees the count is stale-free at the instant of evaluation, so the number of claim rows exactly equals the budget.

Verification steps:
1. Inspect `negotiation_offers` for the fingerprint and facility; the row count must equal the number of accepted claims, never more.
2. Confirm every claimed row has `outcome` of either `:rejected` or `:agreed`, and `counts_as_probe == true`.
3. Confirm the test pattern in the concurrency test: eight concurrent streams with `max_concurrency: 8` produce exactly three budget rejections and five limit refusals.

**Section sources**
- [negotiation_offer.ex:300-370](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L370)
- [negotiation_offer_test.exs:824-863](file://test/ash_desk/negotiation_offer_test.exs#L824-L863)

### Lock contention under many callers targeting the same facility
When a popular facility receives many distinct callers, each caller maintains its own serialized chain. Total throughput is bounded by the number of concurrent transactions holding the same lock across all callers, but because lock keys differ per caller, different callers do not block each other.

Mitigations:
- Keep the advisory lock as narrow as currently implemented; broadening the key would increase contention.
- Tune application-side retries with backoff for `:offer_limit_reached`.
- Monitor `pg_stat_activity` for idle-in-transaction sessions holding the advisory lock, which usually indicates long-running settlement work downstream.

**Section sources**
- [negotiation_offer.ex:315-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L315-L345)

### Probe-count drift after interrupted transactions
Risk model: because the claim is written inside a transaction that also holds the advisory lock, a transaction that rolls back releases both the lock and the claim row. No orphaned `counts_as_probe = true` row can survive a rollback, so drift caused solely by a crashed transaction is impossible.

Caveat: if an external process or manual maintenance alters `negotiation_offers` directly, the rolling count may diverge from reality. Always settle through `record_outcome`. After such incidents, prefer a reconciliation run that compares `COUNT(counts_as_probe AND inserted_at > window)` with the observed number of claim rows instead of mutating rows by hand.

**Section sources**
- [negotiation_offer.ex:300-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L345)
- [negotiation_offer.ex:505-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L505-L520)

### Retry-after-failure behavior
Retry guidance per branch:

| Branch | Should the caller retry immediately? | Recommended policy |
| --- | --- | --- |
| `:offer_limit_reached` | No | Treat as permanent for the rolling window; wait until older probe rows fall outside the 24-hour window or the caller rotates identity. |
| `:budget_not_accepted` | Yes, but expect the same result | Re-presentation only makes sense if the caller changes `max_budget` or `include_flexible_cancellation`. |
| Duplicate attempt | No | Identical parameters already exist; retrying has no effect. |
| Slot conflict | Maybe | The slot may have been taken in another race; pick a nearby slot and resubmit. |
| Network or transient DB error | Yes | Exponential backoff with jitter; avoid thundering herd. |

Validation failures never consume the probe budget, so retrying invalid inputs does not shorten the window.

**Section sources**
- [negotiation_offer.ex:240-260](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L240-L260)
- [negotiation_offer_test.exs:486-500](file://test/ash_desk/negotiation_offer_test.exs#L486-L500)

### Handling unique-identity and conflict duplicates
A `Postgrex.Error` carrying `:unique_violation` for the attempt row, or an Ash error whose flattened attributes reference `constraint_type: :unique`, is rewritten to the same generic duplicate message. Similarly, an `exclusion_violation` from the `bookings_no_overlap` constraint triggers the generic conflict message rather than leaking constraint names to the client. These mappings live in the helper functions and are exercised by the error classification tests.

**Section sources**
- [negotiation_offer.ex:345-395](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L345-L395)
- [negotiation_offer_test.exs:866-901](file://test/ash_desk/negotiation_offer_test.exs#L866-L901)