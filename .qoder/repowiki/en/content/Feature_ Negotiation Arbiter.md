# Feature: Negotiation Arbiter

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
- [booking_status_api_test.exs](file://test/ash_desk_web/booking_status_api_test.exs)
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
The Deterministic Negotiation Arbiter is the pricing decision engine behind `POST /api/negotiations`. It evaluates a caller's budget against a Facility's published rate and hidden floor, enforces a rolling probe-budget guard, deduplicates identical attempts, records an audit row for every attempt, and either creates a pending Booking or rejects with a generic message — all without calling any LLM. The module's purpose, call signature, pricing rules, anti-probing behavior, and residual risks are documented in-module and verified by tests.

## Project Structure
The arbiter lives in the booking domain and routes through Ash JSON:API into a resource action.

```mermaid
graph TB
  Client["Client"]
  Router["JSON:API router<br/>routes POST /negotiations -> submit_offer"]
  Resource["NegotiationOffer (Ash.Resource)"]
  Action["submit_offer action"]
  Perform["perform_submit_offer"]
  Facility["Facility (Ash.Resource)"]
  OfferTable[("negotiation_offers")]
  Booking["Booking (Ash.Resource)"]
  BookingTable[("bookings")]
  Policy["Field & action policies"]

  Client --> Router
  Router --> Resource
  Resource --> Action
  Action --> Perform
  Perform --> Facility
  Perform --> OfferTable
  Perform --> Booking
  Booking --> BookingTable
  Policy --> Resource
  Policy --> Facility
  Policy --> Booking
```

**Diagram sources**
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-120](file://lib/ash_desk/booking_domain/booking.ex#L1-L120)

**Section sources**
- [negotiation_offer.ex:1-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L140)
- [negotiation_offer.ex:140-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L140-L200)

## Core Components
- **NegotiationOffer** — the arbiter resource; defines arguments, validations, identity, policy, attributes, the `submit_offer` action, and the internal flow helpers (`perform_submit_offer`, `fetch_facility`, `check_duplicate`, `claim_attempt`, `settle`, `agreed_rate`, `record_outcome`).
- **Facility** — bookable listing with `listed_hourly_rate`, `cancellation_policy`, `cancellation_premium`, and the protected `min_acceptable_rate` (admin-only field).
- **Booking** — pending slot reservation created on agreement; includes state machine (`pending → confirmed/cancelled/expired`) and an exclusion constraint that blocks overlapping slots.
- **TimeWindow** — clock helpers used by validation (`now`, `latest_start = now + 365 days`).

**Section sources**
- [negotiation_offer.ex:1-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L140)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-120](file://lib/ash_desk/booking_domain/booking.ex#L1-L120)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Architecture Overview
The arbiter composes several guarded steps that run inside transactions and advisory locks, so concurrent callers cannot exceed the probe budget even under race conditions.

```mermaid
flowchart TD
  Start(["submit_offer(args)"]) --> Validate["Argument validation<br/>hours, max_budget, fingerprint, start_time"]
  Validate --> Valid{"Valid?"}
  Valid -->|No| ErrInput["Ash.Error.Invalid"]
  Valid --> Fetch["fetch_facility(id)"]
  Fetch --> Found{"Facility found?"}
  Found -->|No| ErrNotFound["Ash.Error.Query.NotFound"]
  Found --> Dup["check_duplicate() by caller+facility+start_time+hours"]
  Dup --> IsDup{"Duplicate?"}
  IsDup -->|Yes| DupErr["duplicate attempt error"]
  IsDup --> Claim["claim_attempt()<br/>pg_advisory_xact_lock + conditional INSERT SELECT < 3"]
  Claim --> Claimed{"Claim succeeded?"}
  Claimed -->|No| ProbeLimit["rejected + reason offer_limit_reached"]
  Claimed --> Settle["settle(offer, facility, args)"]
  Settle --> Pricing{"max_budget >= effective_min_total ?"}
  Pricing -->|No| Reject["rejected + budget_not_accepted<br/>counts_as_probe = true"]
  Pricing -->|Yes| Agree["agreed_rate <= public quote?"]
  Agree --> Below["create Booking + counts_as_probe = true"]
  Agree --> AtOrAbove["create Booking + counts_as_probe = false"]
  Below --> Done["return {status: :agreed, ...}"]
  AtOrAbove --> Done
  Reject --> Done
  ProbeLimit --> Done
  Done --> End(["end"])
```

**Diagram sources**
- [negotiation_offer.ex:200-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L618)

## Detailed Component Analysis

### Call Signature and Argument Shape
`submit_offer/6` is the positional code-interface entry point; it wraps the arguments into `%{...}` and runs them through the Ash action.

- **Parameters**
  - `facility_id` — `uuid`, required.
  - `start_time` — `utc_datetime_usec`, required; must be strictly in the future and within the next 365 days.
  - `hours` — `integer`, required; `1..720`.
  - `max_budget` — `decimal`, required; `>= 0`.
  - `caller_fingerprint` — `string`, required; trimmed, lowercased, min 1, max 255 chars. Blank/whitespace-only values are rejected.
  - `include_flexible_cancellation` — `boolean`, default `false`.

- **Returns**
  - `{:ok, %{status: :agreed, agreed_rate, total_price, hours, cancellation_policy, expires_at, booking_id, status_url}}`
  - `{:ok, %{status: :rejected, reason: "budget_not_accepted" | "offer_limit_reached", message}}`
  - `{:error, %Ash.Error.Invalid{}}` for duplicates, missing facilities, invalid input, or slot conflicts.

**Section sources**
- [negotiation_offer.ex:1-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L140)
- [negotiation_offer.ex:200-260](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L260)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Internal Execution Sequence (module-documented order)
1. **Argument validation** — performed by Ash argument definitions plus two `compare` validations against `TimeWindow.now`/`TimeWindow.latest_start`. Invalid values short-circuit before any database writes.
2. **Loading the target Facility** — `fetch_facility/1` filters by id and selects only `id, listed_hourly_rate, cancellation_policy, cancellation_premium, min_acceptable_rate`. A missing facility returns a query-not-found error.
3. **Computing the quoted rate** — `settle/3` computes the public quote:
   - non_refundable quote = `facility.listed_hourly_rate`
   - flexible_24h quote = `facility.listed_hourly_rate * (1 + facility.cancellation_premium)`
   - effective floor uses the same multiplier applied to `min_acceptable_rate`.
4. **Duplicate/conflict check** — `check_duplicate/1` reads at most one existing attempt for the exact `(caller_fingerprint, facility_id, start_time, hours)` identity; `include_flexible_cancellation` is deliberately excluded from this identity so toggling it cannot be used to probe floors.
5. **Rolling probe-budget guard** — `claim_attempt/1` acquires `pg_advisory_xact_lock(hashtextextended(lock_key, 0))` keyed on `fingerprint:facility_id`, then runs a single conditional `INSERT ... SELECT ... WHERE count(...) < 3` over the rolling 24-hour window (`inserted_at >= window_start`). If no row is inserted, the caller receives the probe-limit refusal.
6. **Conditional probe row** — when the claim succeeds, a row is inserted with `outcome = :rejected` and `counts_as_probe = true` provisionally; the outcome is later finalized via `record_outcome/5`.
7. **Agree versus reject decision** — `settle/3` compares `max_budget` against `effective_min_total`:
   - Below floor → `record_outcome(:rejected, nil, nil, true)` → `{status: :rejected, reason: "budget_not_accepted", message}`.
   - At or above floor → compute `agreed_rate`; create a Booking; record the final outcome.
8. **Create or abort Booking** — a Booking is created; if it fails due to the exclusion constraint (overlapping slot), the row is recorded as `outcome = :conflict` (still consuming the probe budget) and a clean generic conflict error is returned.
9. **Return** — agreed outcomes return the enriched map including `status_url: "/api/bookings/<id>/status"`; rejections return a generic payload.

```mermaid
sequenceDiagram
  participant Client as "Client"
  participant Route as "JSON:API route /negotiations"
  participant Act as "submit_offer action"
  participant Flow as "perform_submit_offer"
  participant Fac as "Facility"
  participant DB as "Postgres (advisory lock + conditional insert)"
  participant Book as "Booking"

  Client->>Route: POST /negotiations
  Route->>Act: run :submit_offer
  Act->>Flow: perform_submit_offer(args)
  Flow->>Flow: normalize fingerprint, validate arguments
  Flow->>Fac: fetch_facility(id)
  Fac-->>Flow: {:ok, facility}
  Flow->>Flow: check_duplicate()
  Flow->>DB: pg_advisory_xact_lock(fingerprint:facility_id)
  Flow->>DB: INSERT ... SELECT ... WHERE count < 3
  DB-->>Flow: claim id OR refused
  alt refused
    Flow-->>Act: {:ok, {status: :rejected, reason: "offer_limit_reached"}}
  else claimed
    Flow->>Book: create Booking (with exclusion constraint)
    opt overlap
      Flow->>Flow: record_outcome(:conflict)
      Flow-->>Act: {:error, conflict_error()}
    else ok
      Flow->>Flow: record_outcome(:agreed, rate, booking_id, probe?)
      Flow-->>Act: {:ok, {status: :agreed, ...}}
    end
  end
  Act-->>Client: response
```

**Diagram sources**
- [negotiation_offer.ex:260-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L618)

### Pricing Rules (Deterministic, No LLM)
- Non-refundable quote: `listed_hourly_rate`.
- Flexible-24h quote: `listed_hourly_rate * (1 + cancellation_premium)`; only offered when the facility lists `cancellation_policy == :flexible_24h`; otherwise the standard non-refundable quote applies.
- Effective minimum (hidden): `min_acceptable_rate * multiplier`. Never selected as a default, never exposed in errors.
- Agreed hourly rate: `public_quote` when the caller's budget covers it; otherwise `floor(max_budget / hours)` rounded down to cents. `total_price = agreed_rate * hours`.
- TTL: agreed offers include `expires_at = now + 600 seconds`; pending bookings are expired by an Oban trigger once that passes.

**Section sources**
- [negotiation_offer.ex:1-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L140)
- [negotiation_offer.ex:420-540](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L420-L540)
- [booking.ex:120-200](file://lib/ash_desk/booking_domain/booking.ex#L120-L200)

### Provisional Counters vs Committed Rows
Every successful claim inserts exactly one provisional row with `outcome = :rejected` and `counts_as_probe = true`. After settlement:
- On rejection: outcome stays `:rejected`, `counts_as_probe = true`.
- On conflict: outcome becomes `:conflict`, `counts_as_probe = true`.
- On agreement below the public quote: outcome becomes `:agreed`, `counts_as_probe = true` (consumes budget).
- On agreement at or above the public quote: outcome becomes `:agreed`, `counts_as_probe = false` (free; does not consume budget).
Provisional rows are therefore committed immediately but their accounting contribution is finalized only after settlement. Because the probe counter in the conditional `INSERT` condition already counted the row before outcome was known, concurrent submissions cannot exceed the limit.

```mermaid
stateDiagram-v2
  [*] --> Provisional_Rejected : "claim_attempt inserts row"
  Provisional_Rejected --> Provisional_Rejected : "settle below floor"
  Provisional_Rejected --> Provisional_Agreed_Low : "settle agreed below quote"
  Provisional_Rejected --> Provisional_Conflict : "booking conflict"
  Provisional_Rejected --> Provisional_Agreed_Free : "settle agreed at/above quote"
  Provisional_Rejected --> Final_Rejected : "finalize counts_as_probe=true"
  Provisional_Agreed_Low --> Final_Agreed_Low : "finalize counts_as_probe=true"
  Provisional_Conflict --> Final_Conflict : "finalize counts_as_probe=true"
  Provisional_Agreed_Free --> Final_Agreed_Free : "finalize counts_as_probe=false"
  Final_Rejected --> [*]
  Final_Agreed_Low --> [*]
  Final_Conflict --> [*]
  Final_Agreed_Free --> [*]
```

**Diagram sources**
- [negotiation_offer.ex:300-560](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L560)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

### Anti-Probing Advisory Lock Behavior
- Each claim opens a transaction scoped to a **transaction-scoped** advisory lock keyed on `fingerprint:facility_id`.
- Inside that transaction, a single statement performs both the atomic budget check and the row insertion, preventing double-counting under concurrency.
- The probe counter is computed on rows where `counts_as_probe = true` within the rolling 24-hour window (`window_start = now - 86_400 s`); older rows are ignored.
- Once three probe-consuming outcomes are recorded for a `(fingerprint, facility_id)` pair within the window, further `submit_offer/6` calls for that caller/facility are refused with `reason: "offer_limit_reached"` regardless of `start_time`, `hours`, or `include_flexible_cancellation`.
- Different fingerprints or different facilities are unaffected. Identical slot parameters still return the duplicate-attempt error (checked before the budget).
- Validation errors and invalid inputs do not consume budget.

**Section sources**
- [negotiation_offer.ex:260-420](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L420)

### Rejection Reasons, Causes, and Recovery

| Reason | Where Produced | Cause | Client Recovery |
| --- | --- | --- | --- |
| `budget_not_accepted` | `settle/3` when `max_budget < effective_min_total` | Budget too low for the effective floor (includes premium when flexible is requested/offered) | Increase budget, change hours, try another facility, or retry later outside the probe window once budget frees up. Message is generic and never reveals the floor. |
| `offer_limit_reached` | `claim_attempt/1` when the conditional INSERT finds ≥ 3 probe-consuming rows | Caller exhausted ≤ 3 probe-consuming outcomes per `(fingerprint, facility)` in the last 24 hours | Wait for the rolling window to age out old rows; use a distinct fingerprint if legitimate separate sessions require independent budgets. |
| `duplicate` (identity violation) | `check_duplicate/1` and `duplicate_attempt?` for unique index hit | Exact same `(caller_fingerprint, facility_id, start_time, hours)` attempt already exists. Toggling `include_flexible_cancellation` does NOT bypass. | Treat as a no-op for that slot; pick a new `start_time`/`hours`. |
| Conflict (slot booked) | `settle/3` when `create Booking` raises the `bookings_no_overlap` exclusion | Another caller booked the same slot. Outcome recorded as `:conflict`, still consumes probe budget. | Choose a non-overlapping slot. Return value is a clean `Ash.Error.Invalid` whose message never exposes constraint details. |

Generic messages used by the module:
- Budget rejection: "The proposed budget was not accepted for this request."
- Probe limit: "Too many offer attempts for this facility. Try again later."
- Duplicate: "An offer for these slot parameters has already been submitted by this caller."
- Conflict: "That time slot is already booked for this facility."

**Section sources**
- [negotiation_offer.ex:80-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L80-L140)
- [negotiation_offer.ex:360-470](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L470)
- [negotiation_offer_test.exs:201-360](file://test/ash_desk/negotiation_offer_test.exs#L201-L360)

### Idempotency Expectations
- Per exact `(caller_fingerprint, facility_id, start_time, hours)` identity, repeated submissions return the duplicate-attempt error rather than creating additional rows or bookings. This makes a safe client-side retry idempotent for those parameters.
- Changing any identity component (new `start_time`, new `hours`, or new fingerprint) produces a fresh attempt.
- Note: the module documents a residual risk — fingerprints can be arbitrarily rotated because there is no edge-level IP/session rate limiting in this scope (deferred).

**Section sources**
- [negotiation_offer.ex:100-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L100-L140)
- [negotiation_offer_test.exs:201-300](file://test/ash_desk/negotiation_offer_test.exs#L201-L300)

### Monitoring the Probe Counter
Clients can monitor the number of probe-consuming attempts by reading `negotiation_offers` rows matching their fingerprint and facility where `counts_as_probe = true` and `inserted_at >= (now - 86_400 seconds)`. When that count reaches 3, further attempts will receive `reason: "offer_limit_reached"`. Admin readers access the resource; field policies protect `min_acceptable_rate` and `caller_fingerprint` on the Booking path.

**Section sources**
- [negotiation_offer.ex:200-260](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L260)
- [booking.ex:120-180](file://lib/ash_desk/booking_domain/booking.ex#L120-L180)

### Request/Response Examples

#### POST `/api/negotiations` — agree at the listed rate
- Request body shape:
  - `facility_id` — uuid
  - `start_time` — UTC datetime string
  - `hours` — integer (e.g., 2)
  - `max_budget` — decimal (at least the public quote total)
  - `caller_fingerprint` — string
  - `include_flexible_cancellation` — boolean (default false)
- Success response shape (status 200):
  - `status: "agreed"`
  - `agreed_rate` — decimal hourly rate
  - `agreed_rate_unit: "hourly"`
  - `total_price` — decimal
  - `hours`
  - `cancellation_policy` — `"non_refundable"` or `"flexible_24h"`
  - `expires_at` — ISO 8601 timestamp
  - `booking_id` — uuid
  - `status_url` — e.g., `/api/bookings/{id}/status`

```mermaid
sequenceDiagram
  participant C as "Client"
  participant A as "POST /api/negotiations"
  participant N as "NegotiationOffer.submit_offer"
  participant F as "Facility"
  participant O as "negotiation_offers"
  participant B as "bookings"

  C->>A: {"facility_id","start_time","hours","max_budget","caller_fingerprint","include_flexible_cancellation"}
  A->>N: validate + run
  N->>F: read quoted rate
  N->>O: claim attempt (conditional)
  N->>B: create pending Booking
  B-->>N: booking_id
  N-->>C: {status:"agreed", agreed_rate, total_price, ... , status_url}
```

#### POST `/api/negotiations` — rejected below floor
- Same request shape, with `max_budget` below the effective floor.
- Success response shape (status 200):
  - `status: "rejected"`
  - `reason: "budget_not_accepted"`
  - `message` — generic text (never leaks the floor)

#### POST `/api/negotiations` — probe limit reached
- Same request shape; caller already spent ≤ 3 probes for this fingerprint+facility within 24 hours.
- Response:
  - `status: "rejected"`
  - `reason: "offer_limit_reached"`
  - `message` — generic "Too many offer attempts..."

#### POST `/api/negotiations` — duplicate or conflict
- Duplicate identity:
  - Error response containing `Ash.Error.Invalid` with message matching the duplicate text.
- Slot conflict:
  - Error response containing `Ash.Error.Invalid` with message "That time slot is already booked for this facility."

**Section sources**
- [negotiation_offer_test.exs:40-200](file://test/ash_desk/negotiation_offer_test.exs#L40-L200)
- [negotiation_offer_test.exs:201-360](file://test/ash_desk/negotiation_offer_test.exs#L201-L360)
- [negotiation_offer_test.exs:500-700](file://test/ash_desk/negotiation_offer_test.exs#L500-L700)
- [booking_status_api_test.exs:1-102](file://test/ash_desk_web/booking_status_api_test.exs#L1-L102)

## Dependency Analysis
The arbiter depends on the Facility for pricing, on PostgreSQL extensions/constraints for overlap protection, and on its own unique identity for deduplication. The Booking resource depends on the btree_gist extension for the exclusion constraint and on an Oban trigger for expiry.

```mermaid
graph LR
  NO["NegotiationOffer"]
  FAC["Facility"]
  BK["Booking"]
  TW["TimeWindow"]
  IDX["unique_offer_attempt index"]
  CON["bookings_no_overlap exclusion"]
  EXP["Oban expire trigger"]

  NO --> FAC
  NO --> IDX
  NO --> BK
  NO --> TW
  BK --> CON
  BK --> EXP
```

**Diagram sources**
- [negotiation_offer.ex:1-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L140)
- [booking.ex:1-120](file://lib/ash_desk/booking_domain/booking.ex#L1-L120)
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

**Section sources**
- [20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Performance Considerations
- The probe guard is a single conditional SQL statement per claim, keeping round-trips constant.
- Advisory transaction locks serialize multi-connection traffic per `(fingerprint, facility)`, avoiding busy-polling retries that would defeat determinism.
- Field selection on Facility read restricts data to six columns, reducing network and parsing overhead.
- Booking creation invokes an Oban job enqueue; keep clients' timeout expectations consistent with the ~600s offer TTL.
- Avoid submitting many near-identical requests concurrently from the same fingerprint: the lock ensures correct accounting, but serializes work. Spread retries across fingerprints only if you control session identity carefully (see residual risk).

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

Common misuse scenarios and resolutions:

- **Malformed budget caps** — `max_budget` must be a decimal `>= 0`; invalid values produce `Ash.Error.Invalid` and consume no budget. Resolve by ensuring numeric formatting and non-negative values.
- **Overlapping timestamps** — the `bookings_no_overlap` exclusion rejects overlapping pending/confirmed slots. Errors are normalized to the generic message "That time slot is already booked for this facility." Resolve by selecting a non-overlapping slot or waiting for the earlier booking to cancel/expiry.
- **Repeat submissions with identical identity** — exact `(caller_fingerprint, facility_id, start_time, hours)` repeats raise the duplicate-attempt error; the probe flag `include_flexible_cancellation` is intentionally not part of the identity, so toggling it also returns the same duplicate. Treat this as a no-op for that slot.
- **Blank or whitespace-only fingerprint** — validation rejects with a clean error; resolve by passing a trimmed, non-empty string.
- **Overlong fingerprint (> 255 chars)** — validation rejects cleanly. Use a shorter canonical identifier.
- **Past or too-far start_time** — must be strictly in the future and within 365 days; both produce clean `Ash.Error.Invalid` errors and no state is recorded.
- **Probe budget exhaustion** — after 3 probe-consuming outcomes in 24 hours, future attempts return `reason: "offer_limit_reached"`; wait for the rolling window to expire or distinguish sessions with separate fingerprints.
- **Unknown facility** — query-not-found error is returned; verify `facility_id` exists.

Error-classification helpers:
- `duplicate_attempt?` maps `postgres.code: :unique_violation` and unique constraint variants to the generic duplicate error.
- `booking_conflict_error?` maps `postgres.code: :exclusion_violation` or the `bookings_no_overlap` constraint to a clean conflict error.
- `flatten_errors/1` walks nested `Ash.Error` structures to surface the relevant private variable.

**Section sources**
- [negotiation_offer.ex:300-470](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L470)
- [negotiation_offer_test.exs:201-360](file://test/ash_desk/negotiation_offer_test.exs#L201-L360)
- [negotiation_offer_test.exs:610-901](file://test/ash_desk/negotiation_offer_test.exs#L610-L901)

## Conclusion
The Deterministic Negotiation Arbiter provides a fully deterministic, testable negotiation protocol: fixed pricing formulas, a robust 24-hour rolling probe budget enforced by advisory locks and conditional SQL, strict identity-based deduplication, sanitized generic errors that reveal no hidden floor, and clear audit rows for every attempt. Clients should treat the API as idempotent per exact slot identity, monitor the probe counter through the stored rows, and handle the four rejection families consistently. The documented residual risk — arbitrary fingerprint rotation without edge/session limiting — should be monitored and gated at the network layer if needed.

[No sources needed since this section summarizes without analyzing specific files]