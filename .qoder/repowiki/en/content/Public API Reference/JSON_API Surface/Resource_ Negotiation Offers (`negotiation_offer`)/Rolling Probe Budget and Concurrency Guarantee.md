# Rolling Probe Budget and Concurrency Guarantee

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [20261219093136.json](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json)
- [agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
- [agentic_actions_test.exs](file://test/ash_desk_web/agentic_actions_test.exs)
- [agentic_actions_harness.mjs](file://test/support/agentic_actions_harness.mjs)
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
This document explains how the negotiation offer subsystem enforces a rolling probe budget: at most three probe-consuming outcomes are counted per `(caller_fingerprint, facility_id)` pair within a 24-hour sliding window. It describes the observable contract returned to callers, the `counts_as_probe` column added by migration `20261219093135_add_counts_as_probe.exs`, the atomic SQL claim guarded by a transaction-scoped advisory lock, and the documented residual risk that fingerprint rotation can bypass edge IP/session limits because no additional IP-based session guard exists in this scope. It also clarifies idempotency expectations, safe retry guidance, and the testing coverage under `test/ash_desk_web/agentic_api_test.exs` and `test/support/agentic_actions_harness.mjs`.

## Project Structure
The enforcement lives in a single domain resource plus supporting tests and migrations:

- `lib/ash_desk/booking_domain/negotiation_offer.ex` — the deterministic arbiter containing the budget constants, the conditional SQL claim, the advisory lock, duplicate-slot check, settling logic, and error classification.
- `priv/repo/migrations/20261219093135_add_counts_as_probe.exs` — adds the `counts_as_probe` boolean column defaulting to `true`.
- `priv/resource_snapshots/repo/negotiation_offers/20261219093136.json` — the authoritative snapshot of the table schema used for diff-driven migrations.
- `test/ash_desk_web/agentic_api_test.exs` — integration tests over the JSON:API routes (`POST /api/negotiations`).
- `test/ash_desk_web/agentic_actions_test.exs` — runs the Node harness from `test/support/agentic_actions_harness.mjs`.
- `test/support/agentic_actions_harness.mjs` — exercises `priv/static/actions.js` and the copied browser runtime with stubbed fetch/localStorage, asserting correct headers, payload keys (including `caller_fingerprint`), and read-before-write guards.
- `test/ash_desk/negotiation_offer_test.exs` — unit-level arbiter tests covering budget accounting, window expiry, concurrency, and error classification.

```mermaid
graph TB
    subgraph "Domain Resource"
        NO["NegotiationOffer<br/>submit_offer/6"]
        SQL["Conditional INSERT...SELECT<br/>claim_attempt() + @claim_sql"]
        LOCK["pg_advisory_xact_lock<br/>fingerprint:facility_id"]
        DB[("PostgreSQL<br/>negotiation_offers")]
    end

    subgraph "Tests"
        API["agentic_api_test.exs<br/>JSON:API routes"]
        HARNESS["agentic_actions_harness.mjs<br/>Node harness"]
        UNIT["negotiation_offer_test.exs<br/>arbiter unit tests"]
    end

    NO --> SQL
    SQL --> LOCK
    LOCK --> DB
    API --> NO
    HARNESS --> API
    UNIT --> NO
```

**Diagram sources**
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [agentic_api_test.exs:1-50](file://test/ash_desk_web/agentic_api_test.exs#L1-L50)
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [agentic_actions_harness.mjs:1-60](file://test/support/agentic_actions_harness.mjs#L1-L60)
- [negotiation_offer_test.exs:824-901](file://test/ash_desk/negotiation_offer_test.exs#L824-L901)

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Core Components
The budget is declared as module-level constants in the resource: a budget cap of `@probe_budget = 3` and a window of `@probe_window_seconds = 86_400` (one day). The outcome enum includes `:agreed`, `:rejected`, and `:conflict`, all of which are treated as probe-consuming when they are recorded with `counts_as_probe = true`. Agreements at or above the public quote deliberately set `counts_as_probe = false`, so they never consume budget.

Key attributes:
- `outcome` — atom constrained to the three outcomes; defaults to `:rejected`.
- `counts_as_probe` — non-null boolean; defaults to `true` via both the migration and the resource definition.
- `caller_fingerprint`, `facility_id`, `start_time`, `hours` — the dimensions of the per-caller per-facility budget bucket and the duplicate-slot identity.

The action input accepts `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, and `include_flexible_cancellation`, then delegates to `perform_submit_offer/1`, which normalizes the fingerprint, validates inputs, checks duplicates, claims a slot, and settles the offer.

**Section sources**
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [negotiation_offer.ex:200-330](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L330)

## Architecture Overview
The request flow for `POST /api/negotiations` proceeds through four stages: normalization and validation, a cheap duplicate-slot pre-check, an atomic probe-slot claim, and settlement. The critical stage is the claim, which bundles the advisory lock and the conditional insert into one transaction.

```mermaid
sequenceDiagram
    participant C as "Caller (agent)"
    participant R as "Router<br/>POST /api/negotiations"
    participant A as "NegotiationOffer.submit_offer"
    participant P as "perform_submit_offer"
    participant CL as "claim_attempt"
    participant TX as "Repo.transaction"
    participant AL as "pg_advisory_xact_lock"
    participant Q as "@claim_sql"
    participant S as "settle"

    C->>R: POST /api/negotiations {data}
    R->>A: run action :submit_offer
    A->>P: normalize fingerprint + build params
    P->>P: check_duplicate(slot)
    P->>CL: claim_attempt(args)
    CL->>TX: open transaction
    TX->>AL: SELECT pg_advisory_xact_lock(hashtextextended(lock_key, 0))
    TX->>Q: INSERT ... SELECT ... WHERE count(*) < 3
    Q-->>TX: [[offer_id]] or []
    TX-->>CL: {:claimed, offer_id} or :refused
    CL->>S: settle(offer, facility, args)
    S-->>P: outcome map or error
    P-->>A: response
    A-->>R: JSON:API body
    R-->>C: status + reason + message
```

**Diagram sources**
- [negotiation_offer.ex:330-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L330-L520)
- [negotiation_offer.ex:520-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L618)

## Detailed Component Analysis

### Rolling probe budget mechanics
The budget is defined as three probe-consuming outcomes within a rolling 24-hour window keyed by `(caller_fingerprint, facility_id)`. An outcome consumes budget when it is `:rejected`, `:conflict`, or `:agreed` at a rate below the applicable public quote (listed hourly rate adjusted by the flexible-cancellation premium when requested and offered). Agreements at or above the public quote reveal nothing and do not consume budget. Once spent, further `submit_offer/6` calls are refused regardless of `start_time`, `hours`, or `include_flexible_cancellation`; invalid input and pre-budget duplicate detection consume no budget. Different fingerprints or facilities are unaffected; identical slot parameters still return the duplicate-attempt error (checked before the budget).

The `@claim_sql` constant expresses the entire constraint as a single statement: it attempts an `INSERT ... SELECT` where the selected row is only produced if the count of existing rows matching the same fingerprint, facility, `counts_as_probe = true`, and `inserted_at >= window_start` is less than `@probe_budget`. The `RETURNING id::text` yields either one row (the slot won) or zero rows (the budget was exhausted), turning the whole operation into an atomic decision point.

Observable behavior summary:
- Within budget: one attempt row inserted with provisional `counts_as_probe = true`; settled outcome recorded afterwards, flipping the flag to `false` if the agreed rate is at or above the public quote.
- Beyond budget: the `INSERT` produces zero rows; the caller receives `{status: :rejected, reason: "offer_limit_reached", message: "......"}` with no attempt row created.
- Duplicate slot: checked before the budget via a unique identity over `caller_fingerprint`, `facility_id`, `start_time`, `hours`; returns a clean generic error.
- Booking conflict: after the booking creation step fails, the attempt is recorded with outcome `:conflict` and `counts_as_probe = true`.

```mermaid
flowchart TD
    Start(["submit_offer(args)"]) --> Norm["normalize caller_fingerprint<br/>trim + lowercase"]
    Norm --> Validate["validate timestamps, hours, budget"]
    Validate --> Dup{"duplicate slot<br/>same caller/facility/start/hours?"}
    Dup -->|Yes| ErrDup["return duplicate-attempt error"]
    Dup -->|No| Claim["claim_attempt()<br/>transaction + advisory lock"]
    Claim --> Win{"INSERT ... SELECT WHERE count < 3"}
    Win -->|No rows| Refuse["{reason: offer_limit_reached}"]
    Win -->|Row| Settle["settle(offer, facility, args)"]
    Settle --> BudgetCheck{"max_budget < effective floor?"}
    BudgetCheck -->|Yes| Reject["record outcome rejected<br/>counts_as_probe = true"]
    BudgetCheck -->|No| Compute["compute agreed_rate<br/>at/above public quote => free"]
    Compute --> Booking{"create booking OK?"}
    Booking -->|Yes| Agree["record agreed + flip counts_as_probe"]
    Booking -->|Exclusion conflict| Conflict["record outcome conflict<br/>counts_as_probe = true"]
    Agree --> End(["response"])
    Conflict --> End
    Reject --> End
    Refuse --> End
    ErrDup --> End
```

**Diagram sources**
- [negotiation_offer.ex:330-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L330-L520)
- [negotiation_offer.ex:520-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L618)

### The `counts_as_probe` column and its migration
Migration `20261219093135_add_counts_as_probe.exs` adds a non-null `counts_as_probe` boolean column to `negotiation_offers` with default `true`; the inverse `down` removes it. The resource snapshot in `20261219093136.json` declares the same attribute, defaulting to `true`, alongside the other columns and the `unique_offer_attempt` identity. This column is what the `count(*)` aggregation filters on, so a `false` value effectively exempts that row from the budget. Settlement computes `probe? = Decimal.compare(agreed_hourly_rate, public_hourly_rate) == :lt` and persists it via `record_outcome`.

Practical implication: once a budget is fully consumed, any subsequent successful agreement that sets `counts_as_probe = false` does **not** reopen the budget. Only rows with `counts_as_probe = true` participate in the rolling `count(*)` predicate.

**Section sources**
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)
- [negotiation_offer.ex:520-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L618)

### Concurrency guarantee: conditional SQL claim + advisory lock
Concurrency safety rests on two cooperating mechanisms:

1. **Transaction-scoped advisory lock** — inside `claim_attempt`, each attempt first executes `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))` with `$1 = "#{fingerprint}:#{facility_id}"`. Because the lock is acquired inside `Repo.transaction`, it is released automatically when the transaction commits or rolls back. This serializes real multi-connection traffic for the same key so only one process evaluates the budget at a time.

2. **Conditional `INSERT ... SELECT`** — the lock prevents two processes from simultaneously observing the same `count(*)` and both inserting. The `WHERE (SELECT count(...) FROM negotiation_offers WHERE ... ) < 3` clause is evaluated atomically by PostgreSQL as part of the statement, so even without the lock the query itself is well-defined; the lock guarantees deterministic ordering in concurrent multi-process deployments.

When another concurrent submission wins the lock first, it sees the count, inserts its own row, and returns the new `offer_id`. The losing call's `INSERT` finds the `count >= 3` condition unmet, returns `[]`, and the caller receives the `offer_limit_reached` refusal. No extra attempt row is created for the loser, and no booking is made. Note that duplicate-slot uniqueness is enforced separately (see next subsection) rather than by this query, so two simultaneous submissions targeting different slots can both win up to the budget cap.

```mermaid
flowchart LR
    subgraph ProcessA["Process A"]
        LA["acquire lock fingerprint:facility_id"]
        AA["evaluate count(*) < 3"]
        IA["attempt INSERT"]
    end
    subgraph ProcessB["Process B"]
        LB["acquire lock (blocked)"]
    end
    LA --> AA --> IA
    LB -.waits.-> IA
```

**Diagram sources**
- [negotiation_offer.ex:330-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L330-L520)

### Idempotency expectations and safe retry guidance
Idempotency in this subsystem has two independent levels:

- **Slot-level idempotency**: the `unique_offer_attempt` identity covers `caller_fingerprint`, `facility_id`, `start_time`, and `hours`. Re-submitting the same slot always returns the duplicate-attempt error *before* the budget is consulted. This makes retries for a given slot safe: repeating them never consumes additional budget and never creates duplicate rows.

- **Budget-level idempotency**: the budget is measured by `count(*)` of rows with `counts_as_probe = true` inside the window. If a client retries a submission that already claimed a slot and is currently settling, the row already exists (and will be updated with the settled outcome), so a second admission is impossible. Retries after the budget has been fully consumed correctly receive `offer_limit_reached` and create no rows.

Safe retry guidance:
- Retry on transient failures (network, 5xx) using bounded backoff; duplicate payloads land on the same slot identity and therefore fail fast instead of reusing budget.
- Do not treat `offer_limit_reasured` as retry-worthy for the same `(fingerprint, facility_id)`; it indicates the window is still active. Only retry after waiting until older probe-consuming rows age out of the 24-hour window.
- If a write appears to have "disappeared" because the process died mid-settlement, note that the provisional row is inserted first and the outcome update happens afterwards; in such an edge case the row remains with outcome `:rejected` and `counts_as_probe = true`, consuming one budget slot. Exposing stale rows would require explicit cleanup of incomplete attempts, which is outside the current scope.

### Error handling and duplicate/conflict resolution
Error classification helpers distinguish duplicate slot attempts, booking exclusion conflicts, and generic errors. `duplicate_attempt?/1` matches `:unique_violation` Postgres codes or Ash change errors carrying a `:unique` constraint type or the human-readable "has already been taken" message. `booking_conflict_error?/1` similarly targets `:exclusion_violation` and the `bookings_no_overlap` constraint. Both return normalized, human-friendly messages that deliberately do not leak database internals (`bookings_no_overlap`, `exclusion`, `tsrange`, `constraint`, `Postgrex`) to callers.

**Section sources**
- [negotiation_offer.ex:520-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L618)

### Residual risk: fingerprint rotation bypasses IP/session limits
The module doc explicitly documents a residual risk: because there is no edge IP/session rate limiting in this scope (deferred), a caller holding many distinct fingerprints can rotate identity to keep each fingerprint under the three-per-day quota. The guard is strictly per `(caller_fingerprint, facility_id)`; it is not aggregated across sessions, IPs, or cookies. Callers must assume that fingerprint rotation can circumvent budget caps unless an upstream layer provides cross-fingerprint throttling.

**Section sources**
- [negotiation_offer.ex:1-60](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L60)

### Testing coverage of aggregation and advisory-lock semantics
Several tests verify the budget mechanics end-to-end:

- **Agreement at quote vs below quote**: one test asserts an agreement at the listed rate has `counts_as_probe == false`, while below-quote agreements assert every attempt row has `counts_as_probe == true`.
- **Probe budget exhaustion**: repeated low-budget submissions for the same `(caller, facility)` produce exactly three `budget_not_accepted` outcomes and then `offer_limit_reached` refusals, with the attempt count pinned to three.
- **Duplicate after budget spend**: identical-parameter repeats still return the duplicate-attempt error after the budget is spent.
- **Per-callers per-facility scoping**: spending budget against one facility does not affect another facility.
- **Free agreements**: agreed offers at or above the public quote do not consume budget, leaving the full budget available for subsequent rejected probes.
- **Validation errors do not consume budget**: invalid start times and malformed budgets skip the budget entirely.
- **Rolling window expiry**: rows older than 24 hours drop out of the `count(*)` predicate, allowing fresh attempts, with the attempt count growing past the initial three.
- **Concurrent probe claims**: spawning eight concurrent submissions for the same caller/assertion asserts exactly three budget-rejections and five `offer_limit_reached` refusals, confirming the lock-plus-SQL claim prevents exceeding the cap.

The Node harness in `agentic_actions_harness.mjs` independently verifies that the client-side `actions.js` submits the correct JSON:API `Content-Type`, `Accept`, the exact `caller_fingerprint` key shape, and that reads precede writes (read-before-write guard for confirm/cancel). These checks validate that the caller side constructs requests consistent with the server's expected contract, indirectly reinforcing the fingerprint-scoped budget's integrity.

**Section sources**
- [negotiation_offer_test.exs:100-145](file://test/ash_desk/negotiation_offer_test.exs#L100-L145)
- [negotiation_offer_test.exs:245-330](file://test/ash_desk/negotiation_offer_test.exs#L245-L330)
- [negotiation_offer_test.exs:320-486](file://test/ash_desk/negotiation_offer_test.exs#L320-L486)
- [negotiation_offer_test.exs:777-820](file://test/ash_desk/negotiation_offer_test.exs#L777-L820)
- [negotiation_offer_test.exs:824-901](file://test/ash_desk/negotiation_offer_test.exs#L824-L901)
- [agentic_actions_harness.mjs:300-380](file://test/support/agentic_actions_harness.mjs#L300-L380)
- [agentic_api_test.exs:1-50](file://test/ash_desk_web/agentic_api_test.exs#L1-L50)

## Dependency Analysis
The following diagram traces dependencies between the runtime layers, focusing on the budget-related surface.

```mermaid
graph TB
    HARNESS["agentic_actions_harness.mjs"]
    CLIENT["priv/static/actions.js"]
    RUNTIME["priv/static/runtime/*"]
    ROUTER["ash_json_api_router.ex"]
    ACTION["NegotiationOffer.submit_offer"]
    PERFORM["perform_submit_offer"]
    CLAIM["claim_attempt + @claim_sql"]
    SETTL["settle + record_outcome"]
    MIG["migration 20261219093135_add_counts_as_probe"]
    SNAPSHOT["resource snapshot 20261219093136.json"]

    HARNESS --> CLIENT
    CLIENT --> RUNTIME
    ROUTER --> ACTION
    ACTION --> PERFORM
    PERFORM --> CLAIM
    PERFORM --> SETTL
    MIG --> SNAPSHOT
    SNAPSHOT --> SETTL
    CLAIM --> SNAPSHOT
```

**Diagram sources**
- [agentic_actions_harness.mjs:1-60](file://test/support/agentic_actions_harness.mjs#L1-L60)
- [negotiation_offer.ex:330-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L330-L520)
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [20261219093136.json:1-225](file://priv/resource_snapshots/repo/negotiation_offers/20261219093136.json#L1-L225)

**Section sources**
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

## Performance Considerations
The design keeps the hot path efficient:
- The duplicate-slot check is a targeted read limited to one row before any write.
- The advisory lock is short-lived and scoped to the transaction, minimizing lock contention time.
- The `count(*)` filter is executed inside PostgreSQL alongside the insert, avoiding a separate round trip and a race between read-and-insert.
- Adding an index on `(caller_fingerprint, facility_id, counts_as_probe, inserted_at)` would make the rolling count predicate selective. Currently the scan depends on the size of recent rows for the key pair; growth beyond a few hundred rows could increase latency as the window accumulates data.
- The `max_concurrency: 8` used in the concurrency test demonstrates that the lock serializes work, so horizontal scale-up increases throughput only up to the number of parallel claim writers and is capped by the DB backend's ability to serve the advisory locks.

## Troubleshooting Guide
When a caller sees unexpected `offer_limit_reached` responses, follow these steps grounded in the implementation:

1. **Confirm the budget key.** Normalize casing and trimming: the fingerprint is lowered and trimmed, so `"Agent-A"` and `" agent-a "` share a budget bucket. Verify the client sends the canonical key exactly.
2. **Count historical rows.** Query `negotiation_offers` for the `(caller_fingerprint, facility_id)` pair filtered by `counts_as_probe = true` and `inserted_at >= 24h_ago`. Any non-zero count means the window still has budget left; exactly three means the budget is exhausted.
3. **Distinguish rejection types.** `budget_not_accepted` is a genuine low-budget rejection that *does* consume a budget slot and increments the count. `offer_limit_reached` means the budget is fully spent — retries for the same key will keep returning it until entries age out.
4. **Check for duplicate slots.** If the client retries the identical `(caller_fingerprint, facility_id, start_time, hours)`, it receives the duplicate-attempt error before the budget is consulted. A spike in duplicate errors often masks an actual budget exhaustion problem.
5. **Inspect `counts_as_probe`.** Agreements at or above the public quote intentionally set `counts_as_probe = false`. If a caller expects more budget than intended, check whether prior high-rate agreements are exempting themselves from counting.
6. **Account for concurrent races.** In concurrent environments, multiple writers compete for the advisory lock. If you observe fewer than the expected number of accepted attempts across concurrent workers, inspect the log for `offer_limit_reached`; the lock guarantees no more than three probe-consuming rows exist per key at any moment.
7. **Validate the network contract.** The Node harness asserts JSON:API content type, header, payload keys, and that failed writes remain marked as `unknown` receipt status without retried POST. If a client retries aggressively on 5xx, receipts are not replayed, but server-side uniqueness still protects against double-counting.

**Section sources**
- [negotiation_offer_test.exs:320-486](file://test/ash_desk/negotiation_offer_test.exs#L320-L486)
- [agentic_actions_harness.mjs:300-380](file://test/support/agentic_actions_harness.mjs#L300-L380)
- [agentic_api_test.exs:1-50](file://test/ash_desk_web/agentic_api_test.exs#L1-L50)

## Conclusion
The rolling probe budget is implemented as a single atomic `INSERT ... SELECT ... WHERE count(*) < 3` guarded by a transaction-scoped advisory lock keyed on `fingerprint:facility_id`. The `counts_as_probe` column, introduced by migration `20261219093135_add_counts_as_probe.exs`, is the filter that determines which rows contribute to the rolling window. The observable contract is strict: at most three probe-consuming outcomes per `(caller_fingerprint, facility_id)` in a 24-hour sliding window, with clear distinctions between `budget_not_accepted`, `offer_limit_reached`, and the duplicate-attempt error. Concurrent claims cannot exceed the budget because only one process holds the advisory lock at a time. The documented residual risk remains that fingerprint rotation evades any IP/session-level gating since no such guard exists in this scope. Tests under `negotiation_offer_test.exs`, `agentic_api_test.exs`, and `agentic_actions_harness.mjs` verify the aggregation, locking semantics, and the client/server contract together. For callers, the safest pattern is bounded, idempotent retries keyed on the full slot identity and patient waiting across the 24-hour rolling window when `offer_limit_reached` is observed.