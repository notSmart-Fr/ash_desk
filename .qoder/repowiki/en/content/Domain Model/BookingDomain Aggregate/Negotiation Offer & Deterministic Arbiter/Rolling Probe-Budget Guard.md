# Rolling Probe-Budget Guard

<cite>
**Referenced Files in This Document**   
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [20261219093136.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
</cite>

## Table of Contents
1. Introduction
2. Project Structure
3. Core Components
4. Architecture Overview
5. Detailed Component Analysis
6. Dependency Analysis
7. Performance Considerations
8. Troubleshooting Guide
9. Conclusion
10. Appendices

## Introduction
This document explains the rolling probe-budget guard implemented by `NegotiationOffer.submit_offer/6`. The guard protects facilities against probing attempts that attempt to discover the hidden minimum acceptable rate below the public quote.

The key properties are:
- Each caller is identified by a normalized `caller_fingerprint`, grouped per `facility_id`.
- At most three probe-consuming outcomes are allowed within a 24-hour rolling window per `(caller_fingerprint, facility_id)` pair.
- Outcomes can be rejected, conflict, or agreed at an hourly rate strictly below the applicable public quote. Agreements at or above the public quote do not consume budget because they reveal nothing useful about the floor.
- Once the budget is exhausted, further calls return the generic `offer_limit_reached` rejection regardless of slot parameters or flexible-cancellation flags.
- A unique identity check runs before the budget check to prevent duplicate submissions for the same slot parameters.
- The `counts_as_probe` column marks provisional rows so concurrent transactions can count themselves atomically without exceeding the limit; agreements at or above the quote clear this flag after settlement.

Because this guide focuses on guard semantics, transactional and advisory-lock internals are mentioned only where needed to explain ordering and exhaustion behavior.

## Project Structure
The implementation is a single Ash resource with a custom action, database migration, snapshot, and comprehensive tests.

```mermaid
graph TB
  subgraph "Domain Layer"
    Offer["AshDesk.BookingDomain.NegotiationOffer<br/>Resource and submit_offer action"]
    Facility["Facility<br/>quoted_rate, premium, min_acceptable_rate"]
    Booking["Booking<br/>created on agreement"]
  end

  subgraph "Persistence"
    Migration["Migration 20261219093135<br/>adds counts_as_probe"]
    Snapshot["Snapshot 20261219093136<br/>resource schema"]
    Table["negotiation_offers table"]
  end

  subgraph "Verification"
    Test["negotiation_offer_test.exs<br/>budget, limits, free agreements"]
  end

  Offer --> Facility
  Offer --> Booking
  Offer --> Table
  Migration --> Table
  Snapshot --> Table
  Test --> Offer
```

**Diagram sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [20261219093135_add_counts_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)

## Core Components
| Component | Purpose | Relevant Location |
|---|---|---|
| `@probe_budget = 3` | Maximum probe-consuming outcomes per `(caller_fingerprint, facility_id)` inside the rolling window. | Module documentation and constants |
| `@probe_window_seconds = 86_400` | Length of the rolling window in seconds, equivalent to 24 hours. | Constants used when computing `window_start` |
| Unique identity `unique_offer_attempt` | One attempt per `(caller_fingerprint, facility_id, start_time, hours)`; toggling `include_flexible_cancellation` cannot bypass it. | Identities block |
| `check_duplicate(args)` | Detects previous identical slot parameters before the budget is consumed. | Duplicate-check function |
| `claim_attempt(args)` | Atomic conditional INSERT that reserves one probe slot if fewer than three probe-consuming rows exist for the same caller and facility within the window. | Claim function and raw SQL constant |
| `settle(offer, facility, args)` | Determines rejection, agreement, or conflict; records outcome and whether the row consumes the probe budget. | Settlement function |
| `record_outcome(...)` | Updates `outcome`, `agreed_hourly_rate`, `booking_id`, and `counts_as_probe`. | Outcome updater |
| `probe_limit_response()` | Builds the generic `offer_limit_reached` rejection response. | Budget-limit helper |

The constants apply as follows:

- `@probe_budget = 3`: counted through `count(*) ... WHERE counts_as_probe = true AND inserted_at >= window_start` in the claim statement, and enforced by comparing the count against the budget value during the conditional insert.
- `@probe_window_seconds = 86_400`: used to compute `window_start` from current UTC time, so older rows fall out of the rolling window.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)

## Architecture Overview
The guard is embedded inside the offer action pipeline. Identity validation and duplicate detection run first, followed by the atomic rolling-budget claim. Only when the claim succeeds does settlement evaluate pricing and decide the outcome.

```mermaid
flowchart TD
  Start(["submit_offer call"]) --> Normalize["Normalize fingerprint"]
  Normalize --> Validate["Validate arguments and input rules"]
  Validate --> Fetch["Load facility and pricing context"]
  Fetch --> DuplicateCheck["Check unique (caller, facility, start_time, hours)"]
  DuplicateCheck --> DuplicateFound{"Existing attempt?"}
  DuplicateFound -->|Yes| DuplicateError["Return duplicate-attempt error"]
  DuplicateFound -->|No| Claim["Conditional INSERT counting probe rows within rolling window"]
  Claim --> Claimed{"Claim succeeded?"}
  Claimed -->|No| LimitReached["Return offer_limit_reached rejection"]
  Claimed -->|Yes| Settle["Compute policy, quote, and budget-derived rate"]
  Settle --> BelowFloor{"Budget below effective floor?"}
  BelowFloor -->|Yes| Reject["Record rejected with counts_as_probe = true"]
  BelowFloor -->|No| Agree["Create booking and record agreed outcome"]
  Agree --> ProbeCheck{"Agreed rate strictly below public quote?"}
  ProbeCheck -->|Yes| CountProbe["Mark counts_as_probe = true"]
  ProbeCheck -->|No| FreeAgreement["Mark counts_as_probe = false"]
  Reject --> End(["Caller receives rejection"])
  CountProbe --> End
  FreeAgreement --> End
  DuplicateError --> End
  LimitReached --> End
```

**Diagram sources**
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)

## Detailed Component Analysis

### Rollinɡ budget constants and scope
- `@probe_budget = 3` is the hard cap for probe-consuming outcomes per caller-facility pair within the rolling window. It is passed into the conditional INSERT statement as the maximum allowable number of existing probe rows.
- `@probe_window_seconds = 86_400` defines the rolling 24-hour window used by the database-side count. Rows older than this are ignored when deciding whether to grant another probe slot.

These two values together mean that once a caller uses all three probe slots for a facility, no new probe-consuming outcome will be recorded until at least one qualifying row ages out of the window.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)

### What counts toward the budget
An outcome consumes the probe budget when any of the following applies:

1. The outcome is `:rejected`.
2. The outcome is `:conflict`.
3. The outcome is `:agreed` at an hourly rate strictly below the applicable public quote.

For flexible cancellation, the applicable public quote includes the cancellation premium when requested and offered; otherwise the standard non-refundable quote applies.

An agreement at or above the public quote does not consume budget because it does not leak information about the hidden floor. Invalid input also does not consume budget, since it never reaches the claim stage under normal validation.

| Caller situation | Resulting outcome type | Hourly comparison with applicable quote | Consumes probe budget? |
|---|---|---|---|
| Budget below effective floor | Rejected | Information withheld | Yes |
| Time slot already booked | Conflict | Not negotiated | Yes |
| Budget-derived rate below quote | Agreed below quote | Strictly below | Yes |
| Budget covers quote exactly | Agreed at quote | Equal to | No |
| Budget exceeds quote | Agreed above quote | Above | No |
| Argument missing or invalid | Error returned before settlement | N/A | No |
| Submitting identical slot parameters again | Duplicate-attempt error | N/A | No |

Three examples illustrate how the counter behaves during repeated attempts for the same `(caller_fingerprint, facility_id)`:

- Attempt 1: Sub-quote request results in rejection. Row stored with `counts_as_probe = true`. Remaining budget: two.
- Attempt 2: Second sub-quote rejection. Row stored with `counts_as_probe = true`. Remaining budget: one.
- Attempt 3: Third sub-quote rejection. Row stored with `counts_as_probe = true`. Remaining budget: zero.
- Attempt 4: Even though parameters could still be valid, the claim step refuses because fewer than three probe-consuming rows remain. The call returns the generic `offer_limit_reached` rejection without creating an attempt row.

By contrast, if an above-quote agreement occurred instead of a rejection, its `counts_as_probe` flag would be false. That means an earlier agreement at or above the quote would not count toward the limit, allowing subsequent sub-quote attempts to continue until three genuine probes are recorded.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)
- [negotiation_offer_test.exs:100-150](file://test/ash_desk/negotiation_offer_test.exs#L100-L150)

### Ordering of checks
Call evaluation follows this order:

1. Fingerprint normalization.
2. Input validation and timestamp constraints.
3. Facility lookup.
4. Unique identity check for the same `(caller_fingerprint, facility_id, start_time, hours)`.
5. Rolling probe-budget claim.
6. Settlement and outcome recording.

Because the duplicate check precedes `claim_attempt(args)`, a caller whose budget is already exhausted still receives the duplicate-attempt error rather than the probe-limit rejection when resubmitting exact slot parameters. Conversely, a different slot parameter bypasses the duplicate check and hits the rolling budget check.

This ordering is deliberate: it prevents resubmissions of the same slot from being counted as fresh probing activity while preserving the guarantee that genuine repeated probing is capped.

```mermaid
sequenceDiagram
  participant Client as "Caller"
  participant Action as "submit_offer action"
  participant Identity as "Unique identity check"
  participant Budget as "Rolling budget claim"
  participant Settlement as "Settlement logic"

  Client->>Action: Submit offer parameters
  Action->>Identity: Check same (fingerprint, facility, start_time, hours)
  Identity-->>Action: Duplicate or proceed
  Action->>Budget: Conditional INSERT with rolling count < 3
  alt Budget spent
    Budget-->>Client: Generic offer_limit_reached rejection
  else Slot claimed
    Budget-->>Settlement: Attempt row
    Settlement->>Settlement: Compute policy and quote
    Settlement-->>Client: Agreement, sub-quote rejection, or conflict
  end
```

**Diagram sources**
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)

**Section sources**
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)
- [negotiation_offer_test.exs:340-370](file://test/ash_desk/negotiation_offer_test.exs#L340-L370)

### Residual risk and fingerprint rotation
There is no edge-level IP or session rate limiting in scope. A caller can rotate fingerprints, so the per-callering fingerprint bound is a defense in depth rather than a strict cryptographic identity guarantee. Operators should treat the guard as protection against repeated probing from a persistent logical client, not as an absolute per-network-client throttle.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)

### Role of the `counts_as_probe` column
The `counts_as_probe` column was introduced by the `20261219093135_add_counts_as_probe` migration. Its behavior has three parts:

- Default value: The snapshot shows the default is `true`.
- Initial accounting: Every row initially reserves one probe slot. The conditional INSERT counts `TRUE` rows inside the window and refuses when the count already equals the budget.
- Post-settlement release: After settlement determines whether the outcome is genuinely probing, the update path writes either `true` or `false`. An agreement at or above the public quote sets the flag to `false`, effectively refunding the probe slot for future requests.

This makes the database’s running count self-correcting under concurrent access: provisional rows are counted immediately, but above-quote agreements no longer count toward later callers.

```mermaid
erDiagram
  NEGOTIATION_OFFERS {
    uuid id PK
    uuid facility_id FK
    timestamp start_time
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
  }

  FACILITIES ||--o{ NEGOTIATION_OFFERS : "has negotiation attempts"
```

**Diagram sources**
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)

**Section sources**
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)

### Outcome decision flow
The final decision distinguishes between budget-based rejection, successful agreement, and slot conflict. Only the rejected and conflicted paths, plus sub-quote agreements, mark the attempt as a probe.

```mermaid
flowchart TD
  Entered(["settle invoked"]) --> Compute["Compute policy,<br/>public quote, and effective floor"]
  Compute --> BudgetTooLow{"max_budget below effective total?"}
  BudgetTooLow -->|Yes| RecordRejected["Record rejected<br/>counts_as_probe = true"]
  BudgetTooLow -->|No| Rate["Derive agreed hourly rate"]
  Rate --> CreateBooking["Create pending booking"]
  CreateBooking --> Confirmed{"Booking succeeded?"}
  Confirmed -->|No| RecordConflict["Record conflict<br/>counts_as_probe = true"]
  Confirmed -->|Yes| PublicRate{"agreed rate strictly below<br/>public hourly rate?"}
  PublicRate -->|Yes| MarkProbe["Update counts_as_probe = true"]
  PublicRate -->|No| MarkFree["Update counts_as_probe = false"]
```

**Diagram sources**
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)

## Dependency Analysis
The rolling budget depends on several tightly coupled elements:

| Dependency | Responsibility | Interaction with the guard |
|---|---|---|
| Fingerprint normalization | Trims and lowercases input | Ensures case variations share identity and budget |
| `fetch_facility` | Loads quoted pricing and min rate | Determines the public quote and effective floor |
| `check_duplicate` | Enforces one attempt per identical slot | Runs before budget and prevents repeat attempts |
| `claim_attempt` | Performs the conditional probe-slot reservation | Applies `@probe_budget` over the 24-hour rolling window |
| `settle` | Evaluates pricing and creates bookings | Decides whether the row stays as a probe or becomes free |
| `record_outcome` | Writes outcome and probe flag | Finalizes which outcomes count |
| Migration and snapshot | Define schema and default probe status | Allow both consumption and post-settlement release |
| Tests | Verify limits, free agreements, and residual probe counting | Confirm expected budget transitions |

```mermaid
graph LR
  Normalize["Fingerprint normalization"] --> Pipeline["Action pipeline"]
  Fetch["Facility fetch"] --> Pipeline
  Duplicate["Duplicate identity check"] --> Pipeline
  Claim["Rolling budget claim"] --> Pipeline
  Settle["Settlement"] --> Pipeline
  Record["Outcome recorder"] --> Settle
  Schema["Schema + counts_as_probe"] --> Claim
  Schema --> Record
  Tests["Test coverage"] --> Pipeline
```

**Diagram sources**
- [negotiation_offer.ex:201-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L618)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [negotiation_offer_test.exs:330-870](file://test/ash_desk/negotiation_offer_test.exs#L330-L870)

**Section sources**
- [negotiation_offer.ex:201-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L618)

## Performance Considerations
The guard avoids repeated expensive computation by:

- Using a single conditional INSERT with an inline count, so budget evaluation happens in the database where the data lives.
- Holding a transaction-scoped advisory lock keyed on `caller_fingerprint:facility_id` to serialize concurrent attempts for the same logical client and facility.
- Capping probe counting to the rolling window, so the count query only inspects recent rows rather than every historical attempt.
- Releasing probe status immediately after settlement for above-quote agreements, preventing legitimate high-budget clients from permanently consuming the probe budget.

Because each exhausted caller fails even before full offer computation, expensive facility and booking work is short-circuited once the budget is spent.

## Troubleshooting Guide

### Diagnosing `offer_limit_reached`
If responses contain `reason: "offer_limit_reached"`:

1. Identify the canonical fingerprint produced after trimming and lowercasing.
2. Confirm the facility identifier.
3. Inspect recent `negotiation_offers` rows for that pair.
4. Filter to rows with `counts_as_probe = true` inside the last 24 hours.
5. If exactly three such rows exist, the budget is legitimately exhausted.
6. Wait until a qualifying row ages out, change the fingerprint carefully knowing it increases risk profile, or reduce repeated probing intent.

Important note: a fourth probe attempt does not create a new attempt row. Therefore, seeing four equal-looking failed calls does not always mean there are four `counts_as_probe = true` rows; only the first three may have been recorded.

### Why a seemingly valid request still consumes the budget
A request appears “valid” when inputs parse and the facility exists, yet it still spends a probe slot if:

- The budget is below the effective floor, producing `budget_not_accepted`.
- The slot is already booked, producing a conflict.
- The calculated agreed rate is strictly below the applicable public quote.

Do not assume that a clean response body implies the budget was untouched. Only the explicit agreement-at-or-above-quote condition frees the budget.

### Interpreting the interaction between the unique identity check and the rolling window
- Identical `(caller_fingerprint, facility_id, start_time, hours)` returns the duplicate-attempt error even when the probe budget is exhausted.
- Changing `hours` or `start_time` bypasses the duplicate check and enters the rolling budget check.
- Toggling `include_flexible_cancellation` does not create a separate slot because it is deliberately excluded from the uniqueness constraint.
- Different fingerprints or facilities remain independent; exhaustion is not shared across them.

### Unexpected spending patterns to investigate
- Multiple rapid retries against the same slot can produce conflicts, each costing one probe slot.
- Flexible cancellation flags affect the applicable public quote; what looks like a normal negotiation may actually be below the flexible quote.
- A previously successful above-quote agreement leaves `counts_as_probe = false`, which should allow further probing; if that did not happen, inspect whether settlement reached the post-settlement update or whether an unrelated booking or database error prevented it.

### Recommended diagnostic queries and observations
| Symptom | What to verify | Expected result under correct behavior |
|---|---|---|
| Constant `offer_limit_reached` | Recent probe-counting rows for the caller and facility | Exactly three `counts_as_probe = true` rows within 24 hours |
| Duplicate error despite fresh slot | Exact `start_time` and `hours` match | Present row blocks resubmission before budget check |
| High-budget client blocked unexpectedly | Whether an above-quote agreement cleared `counts_as_probe` | Should be `false`; otherwise examine settlement errors |
| Budget not advancing | Whether all failing outcomes are actually rejected or conflicted | Each real probe must map to `counts_as_probe = true` |

**Section sources**
- [negotiation_offer.ex:201-360](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L360)
- [negotiation_offer.ex:360-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L618)
- [negotiation_offer_test.exs:330-870](file://test/ash_desk/negotiation_offer_test.exs#L330-L870)

## Conclusion
The rolling probe-budget guard is a focused defense that permits controlled discovery while capping informational leakage. Its core guarantees are:

- At most three probe-consuming outcomes per caller-facility pair in 24 hours.
- Rejection, conflict, and sub-quote agreements consume budget; at-or-above-quote agreements do not.
- Exhaustion produces a generic rejection before offer computation.
- Duplicate identity checking occurs before budget accounting.
- The `counts_as_probe` column makes the database count provisional yet self-correcting after settlement.

It is intentionally lightweight and caller-id based, leaving cross-request fingerprint rotation as an acknowledged residual risk rather than attempting IP or session throttling.

## Appendices

### Concrete sequence example
The following describes sequential behavior for one `(caller_fingerprint, facility_id)` pair, with the same facility and 24-hour window:

| Call | Intent | Outcome | `counts_as_probe` | Remaining probe budget |
|---|---|---|---|---|
| 1 | Sub-quote request | Rejected | `true` | Two |
| 2 | Sub-quote request | Rejected | `true` | One |
| 3 | Sub-quote request | Rejected | `true` | Zero |
| 4 | Same or different slot | `offer_limit_reached` | None | Already zero |
| 5 | New call after oldest probe ages out | Can reclaim a slot depending on remaining count | Depends on outcome | Restored according to result |

A contrasting scenario replaces attempts one through three with an agreement at or above the public quote:

- Agreement at or above the quote records `counts_as_probe = false`.
- Probe budget remains fully available.
- Subsequent sub-quote attempts continue normally until three genuine probes are recorded.

[No sources needed since this section summarizes observed guard semantics demonstrated by documented implementation and tests]