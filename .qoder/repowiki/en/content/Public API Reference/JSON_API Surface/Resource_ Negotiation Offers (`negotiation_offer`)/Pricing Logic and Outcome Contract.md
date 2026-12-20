# Pricing Logic and Outcome Contract

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Pricing Contract in `submit_offer` Isolation](#pricing-contract-in-submit_offer-isolation)
3. [Agreed-Rate Resolution](#agreed-rate-resolution)
4. [Outcome Model and Rejection Reasons](#outcome-model-and-rejection-reasons)
5. [Flexible Quote Eligibility and Non-Refundable Default](#flexible-quote-eligibility-and-non-refundable-default)
6. [Deterministic Call Flow](#deterministic-call-flow)
7. [Response-Shape Branching Guide](#response-shape-branching-guide)
8. [Hidden Minimum Rate Behavior](#hidden-minimum-rate-behavior)
9. [Probe Budget Impact on Outcomes](#probe-budget-impact-on-outcomes)
10. [Implementation Reference](#implementation-reference)

## Introduction
`NegotiationOffer.submit_offer` is the deterministic pricing arbiter for booking negotiations. It evaluates a caller's proposed budget against a facility's public pricing and private minimum rate, then returns an agreed agreement or a rejection. All pricing logic is described here without referencing HTTP routing: callers receive one of three contract shapes — an agreed result, a structured rejection with a machine-readable reason, or an error describing invalid input, duplicate submission, or slot conflict.

The module documents its entire contract through module-level documentation, function specs, argument constraints, and unit tests. The pricing rules are intentionally observable but do not reveal internal floor details.

**Section sources**
- [negotiation_offer.ex:1-115](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L115)
- [negotiation_offer_test.exs:1-40](file://test/ash_desk/negotiation_offer_test.exs#L1-L40)

## Pricing Contract in `submit_offer` Isolation
`submit_offer/6` accepts exactly six arguments:

| Argument | Required type | Deterministic role |
|---|---|---|
| `facility_id` | UUID | Identifies the facility whose pricing determines the public quote. |
| `start_time` | UTC datetime | Must be in the future and within 365 days; used to compute duration and slot identity. |
| `hours` | Integer 1–720 | Multiplier between hourly price and total price. |
| `max_budget` | Decimal ≥ 0 | Upper bound used for public-quote comparison and fallback budget derivation. |
| `caller_fingerprint` | String trimmed and lowercased, length 1–255 | Canonicalizes caller identity for duplicate checks and probe counting. |
| `include_flexible_cancellation` | Boolean defaulting to `false` | Selects flexible pricing only when the facility offers it. |

The action normalizes the fingerprint before reaching pricing logic and forwards validated parameters to the settlement routine. Invalid argument values produce a validation error rather than an offer attempt.

```mermaid
flowchart TD
    Entry["submit_offer entry"] --> ValidateArgs["Validate required fields<br/>and input ranges"]
    ValidateArgs --> Valid{"Arguments valid?"}
    Valid -->|No| InputError["Return Ash.Error.Invalid"]
    Valid -->|Yes| Normalize["Normalize caller fingerprint"]
    Normalize --> Fetch["Fetch facility pricing columns"]
    Fetch --> Duplicate{"Duplicate attempt?"}
    Duplicate -->|Yes| DupError["Return generic duplicate error"]
    Duplicate -->|No| Claim["Claim probe attempt atomically"]
    Claim --> Settled{"Attempt claimed?"}
    Settled -->|No| OfferLimit["Return offer_limit_reached rejection"]
    Settled -->|Yes| Settle["Compute quotes, min, and agreement"]
```

**Diagram sources**
- [negotiation_offer.ex:347-388](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L388)
- [negotiation_offer.ex:390-446](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L390-L446)

**Section sources**
- [negotiation_offer.ex:287-388](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L287-L388)
- [negotiation_offer_test.exs:42-72](file://test/ash_desk/negotiation_offer_test.exs#L42-L72)

## Agreed-Rate Resolution
When a request clears all checks and is below the effective hidden floor, the call is rejected immediately. When the budget clears the hidden floor, the agreed hourly rate is determined as follows:

1. Compute the applicable public hourly quote using the non-refundable base when flexibility is unavailable or declined.
2. Compare `max_budget` to `public_hourly_rate × hours`.
3. If the budget covers the public total, use the public hourly rate as the agreed rate.
4. Otherwise, derive the agreed rate from the caller's own budget: divide `max_budget` by `hours`, then round down to two decimal places.
5. Multiply the resulting agreed hourly rate by `hours` to obtain `total_price`.

The documented rule is explicit: the public quote wins when the budget covers it; otherwise the floor-derived value comes solely from `max_budget / hours`. No rounding method other than downward rounding to cents is applied to the fallback.

| Scenario | `max_budget` relation | Agreed rate source | Total price formula |
|---|---|---|---|
| Budget covers public quote | `≥ public_hourly_rate × hours` | Public quoted hourly rate | Public hourly rate × `hours` |
| Budget is sufficient but below public quote | `< public_hourly_rate × hours` | Floor-rounded `max_budget / hours` | Rounded hourly rate × `hours` |
| Below effective hidden floor | Not evaluated further | None | Rejected before agreement |
| Flexible policy applies and facility offers it | Applies premium multiplier | Premium-adjusted public quote or rounded budget split | Same multiplied resolution |

The test suite asserts both paths: agreement at the public quoted rate and agreement at the budget-derived rate obtained by flooring `max_budget / hours`.

```mermaid
flowchart TD
    Start(["Budget cleared"]) --> ComputePublic["Compute public_quote = listed_hourly_rate × multiplier × hours"]
    ComputePublic --> Compare{"max_budget >= public_quote_total?"}
    Compare -->|Yes| UsePublic["agreed_rate = public_hourly_rate"]
    Compare -->|No| Derive["agreed_rate = floor(max_budget / hours, 2 decimals)"]
    UsePublic --> Total["total_price = agreed_rate × hours"]
    Derive --> Total
    Total --> Return(["Return agreed shape"])
```

**Diagram sources**
- [negotiation_offer.ex:562-577](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L562-L577)

**Section sources**
- [negotiation_offer.ex:562-577](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L562-L577)
- [negotiation_offer_test.exs:73-126](file://test/ash_desk/negotiation_offer_test.exs#L73-L126)

## Outcome Model and Rejection Reasons
`submit_offer/6` resolves into three observable outcomes. Implementers should branch deterministically on these response shapes rather than parsing messages.

| Outer value | Meaning | Response shape | Branch key |
|---|---|---|---|
| `{ok, agreement}` | Booking created | Map containing `status`, `agreed_rate`, `agreed_rate_unit`, `hours`, `total_price`, `cancellation_policy`, `expires_at`, `booking_id`, `status_url` | `status == :agreed` |
| `{ok, rejection}` | Attempt recorded under probe budget | Map containing `status == :rejected`, `reason`, and a sanitized `message` | `status == :rejected` plus `reason` |
| `{error, %Ash.Error.Invalid{}}` | Invalid input, duplicate attempt, missing facility, or slot conflict | Error struct carrying attribute errors | Pattern-match on error type and contained message |

### Rejection reasons returned inside rejected results
- `budget_not_accepted`: the caller's budget is strictly less than the effective hidden floor derived from `min_acceptable_rate` and the selected premium multiplier.
- `offer_limit_reached`: more than the allowed number of probe-consuming attempts have been consumed for this caller and facility within the rolling window.

The duplicated-attempt and slot-conflict cases return the outer `error` shape rather than a rejection map. The complete set of named reasons exposed through the outcome contracts is therefore `budget_not_accepted` and `offer_limit_reached`; the remaining conflict cases are expressed as `error` responses.

### Sanitized generic messages
| Reason or case | Sanitized message | Internal detail omitted |
|---|---|---|
| `budget_not_accepted` | "The proposed budget was not accepted for this request." | Exact `min_acceptable_rate`, multiplier, premium, and computed floor. |
| `offer_limit_reached` | "Too many offer attempts for this facility. Try again later." | Remaining budget count, window timestamps, and floor data. |
| Duplicate attempt | "An offer for these slot parameters has already been submitted by this caller." | Constraint names, database identity fields, or prior attempt contents. |
| Slot conflict | "That time slot is already booked for this facility." | Exclusion constraint names, overlapping row identifiers, or Postgres error codes. |

Tests verify that none of these messages contain numeric floor values, the word `floor`, the word `minimum`, `min_acceptable_rate`, `exclusion`, constraint keywords, or PostgreSQL internals.

**Section sources**
- [negotiation_offer.ex:102-109](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L102-L109)
- [negotiation_offer.ex:453-504](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L453-L504)
- [negotiation_offer_test.exs:205-327](file://test/ash_desk/negotiation_offer_test.exs#L205-L327)

## Flexible Quote Eligibility and Non-Refundable Default
The public hourly quote depends on two independent conditions:

1. The caller must explicitly request flexible cancellation via `include_flexible_cancellation`.
2. The facility's `cancellation_policy` must equal `:flexible_24h`.

When both hold, the multiplier becomes `1 + cancellation_premium`, and the resulting policy name is `:flexible_24h`. Otherwise, the multiplier is `1` and the resulting policy name is `:non_refundable`. The premium is read directly from the facility's `cancellation_premium` field, including the zero-case behavior verified by tests.

| Condition | Policy | Multiplier | Applied to public quote |
|---|---|---|---|
| Requested and facility offers `:flexible_24h` | `:flexible_24h` | `1 + cancellation_premium` | Yes |
| Not requested | `:non_refundable` | `1` | No |
| Requested but facility offers `:non_refundable` | `:non_refundable` | `1` | No |
| Both flags absent from input | `:non_refundable` | `1` | No |

The flexible premium also multiplies the hidden floor. A budget above the non-flexible floor can still be rejected when the flexible path raises the floor above the offered amount. Tests assert both successful flexible agreements and a clean rejection when the flexible minimum is crossed.

**Section sources**
- [negotiation_offer.ex:1-19](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L19)
- [negotiation_offer.ex:535-560](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L535-L560)
- [negotiation_offer_test.exs:128-195](file://test/ash_desk/negotiation_offer_test.exs#L128-L195)

## Deterministic Call Flow
The isolated decision order is designed to be deterministic and replay-safe:

1. Normalize the fingerprint by trimming whitespace and lowercasing.
2. Fetch the facility's pricing columns: `listed_hourly_rate`, `cancellation_policy`, `cancellation_premium`, and the hidden floor.
3. Detect duplicate slot parameters before the probe counter is incremented.
4. Claim one attempt row under a transaction-scoped advisory lock keyed by fingerprint and facility.
5. Reject early with `offer_limit_reached` when no claim could be inserted.
6. Compute public quote and effective floor under the selected policy.
7. Reject below the effective floor with `budget_not_accepted`.
8. Resolve the agreed rate and create the provisional booking.
9. Mark the attempt as probe-consuming only if the final agreed rate is below the public hourly quote.
10. Translate booking exclusions into the generic conflict error.

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Action as "submit_offer"
    participant Validator as "Argument validation"
    participant Facade as "perform_submit_offer"
    participant Facility as "Facility lookup"
    participant Database as "NegotiationOffers + Advisory lock"
    participant Settlement as "settle + agreed_rate"
    participant Booking as "Booking creation"

    Caller->>Action: submit_offer(facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation)
    Action->>Validator: run action input with typed arguments
    Validator-->>Action: validated map
    Action->>Facade: perform_submit_offer(map)
    Facade->>Facility: select pricing fields
    Facility-->>Facade: facility record or not found
    Facade->>Facility: check_duplicate()
    Facade->>Database: conditional INSERT with probe count guard
    Database-->>Facade: claimed attempt or refuse
    Facade->>Settlement: settle(offer, facility, args)
    Settlement->>Settlement: compute public quote, effective floor
    alt Budget below floor
        Settlement-->>Caller: status: rejected, reason: budget_not_accepted
    else Agreement possible
        Settlement->>Settlement: agreed_rate(max_budget, hours, public_rate)
        Settlement->>Booking: create provisional booking
        Booking-->>Settlement: booking id or exclusion error
        Settlement-->>Caller: status: agreed OR conflict error
    end
```

**Diagram sources**
- [negotiation_offer.ex:363-446](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L363-L446)
- [negotiation_offer.ex:505-577](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L505-L577)

**Section sources**
- [negotiation_offer.ex:363-446](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L363-L446)
- [negotiation_offer.ex:505-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L505-L618)

## Response-Shape Branching Guide
Callers should implement deterministic branching using the following ordered logic.

| Step | Condition | Recommended caller action |
|---|---|---|
| 1 | Result is `{error, %Ash.Error.Invalid{}}` | Treat as non-negotiable failure. Inspect contained attributes to distinguish invalid input, missing facility, duplicate attempt, or slot conflict. Do not retry the same exact parameters after a duplicate. |
| 2 | Result is `{ok, map}` and `map.status == :agreed` | Read `agreed_rate`, `total_price`, `cancellation_policy`, `expires_at`, `booking_id`, and `status_url`. Create the booking resource pointed to by `status_url`. |
| 3 | Result is `{ok, map}` and `map.status == :rejected` with `reason == "budget_not_accepted"` | Communicate the provided generic message. Do not surface any internal floor, premium, or `min_acceptable_rate` value. Consider raising `max_budget`, selecting another facility, adjusting `hours`, or changing `include_flexible_cancellation`. |
| 4 | Result is `{ok, map}` and `reason == "offer_limit_reached"` | Stop retrying within the current rolling window. The refusal occurs regardless of budget size or cancellation mode. Wait for the 24-hour probe window or rotate caller identity outside the system's intended usage. |
| 5 | Result is `{ok, map}` with any other structure | Treat as unexpected; log the full map for diagnostics. |

Tests verify the exact keys produced by each path, ensuring stable branching points:

- Accepted result: `agreed_rate`, `agreed_rate_unit`, `booking_id`, `cancellation_policy`, `expires_at`, `hours`, `status`, `status_url`, `total_price`.
- Rejected result: `message`, `reason`, `status`.
- Conflict result: `Ash.Error.Invalid` wrapping an `InvalidAttribute` carrying the sanitized conflict message.

**Section sources**
- [negotiation_offer_test.exs:73-126](file://test/ash_desk/negotiation_offer_test.exs#L73-L126)
- [negotiation_offer_test.exs:205-327](file://test/ash_desk/negotiation_offer_test.exs#L205-L327)
- [negotiation_offer_test.exs:328-508](file://test/ash_desk/negotiation_offer_test.exs#L328-L508)

## Hidden Minimum Rate Behavior
`facility.min_acceptable_rate` participates only in the hidden rejection threshold. Its role is:

- The effective hidden hourly minimum equals `min_acceptable_rate × (1 + cancellation_premium)` when the flexible policy applies.
- The effective hidden total equals that hourly minimum multiplied by `hours`.
- If `max_budget < effective_min_total`, the settlement step records a `rejected` attempt and returns `budget_not_accepted`.
- The resolved `agreed_rate` never uses `min_acceptable_rate`.
- The value is never returned, quoted, formatted, compared publicly, or mentioned in a message.

The facility resource enforces admin-only read access for the hidden column and marks it sensitive and excluded by default. Any caller-visible response contains only the negotiated hourly rate and total price, not the private floor.

**Section sources**
- [facility.ex:1-23](file://lib/ash_desk/booking_domain/facility.ex#L1-L23)
- [facility.ex:27-50](file://lib/ash_desk/booking_domain/facility.ex#L27-L50)
- [facility.ex:118-130](file://lib/ash_desk/booking_domain/facility.ex#L118-L130)
- [negotiation_offer.ex:9-19](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L9-L19)
- [negotiation_offer.ex:538-552](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L538-L552)
- [negotiation_offer_test.exs:205-242](file://test/ash_desk/negotiation_offer_test.exs#L205-L242)

## Probe Budget Impact on Outcomes
Three distinct mechanisms protect deterministic budget accounting:

| Mechanism | Scope | Effect |
|---|---|---|
| Duplicate-check identity | `(caller_fingerprint, facility_id, start_time, hours)` | Returns a clean duplicate error before probing. Toggling flexibility does not create a new identity. |
| Conditional claim | Transaction-scoped advisory lock plus single `INSERT ... SELECT` | Prevents concurrent overconsumption of the probe budget. |
| Probe counter | `(caller_fingerprint, facility_id)` within 24 hours | Counts up to three probe-consuming attempts per facility. |

An attempt counts toward the probe budget when its outcome is `:rejected`, `:conflict`, or `:agreed` at an hourly rate strictly below the applicable public hourly rate. An agreement at or above the public quote releases its probe flag after settlement and does not consume the budget. Validation failures and failed claim attempts do not increment the counter. Once the counter reaches three, subsequent submissions return `offer_limit_reached` without examining the budget or floor beyond the initial refusal.

**Section sources**
- [negotiation_offer.ex:58-101](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L58-L101)
- [negotiation_offer.ex:448-504](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L448-L504)
- [negotiation_offer_test.exs:328-508](file://test/ash_desk/negotiation_offer_test.exs#L328-L508)

## Implementation Reference
The referenced implementation is organized around a small number of focused responsibilities:

| File | Responsibility relevant to this contract |
|---|---|
| `negotiation_offer.ex` | Typed action arguments, fingerprint normalization, duplicate detection, atomic claim, quote computation, hidden-floor rejection, agreed-rate resolution, probe flagging, and sanitized errors. |
| `facility.ex` | Facility attributes, available cancellation policies, premium value, and protection of `min_acceptable_rate` behind an admin-only read. |
| `negotiation_offer_test.exs` | Verbatim assertions on status branches, exact response keys, floor non-disclosure, flexible eligibility, budget-derived flooring, duplicate behavior, conflict messages, and probe budget accounting. |

Implementers should treat the module documentation, the `submit_offer/6` specification, the `agreed_rate` helper semantics, and the associated test matrix as the authoritative contract.

**Section sources**
- [negotiation_offer.ex:1-115](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L115)
- [negotiation_offer.ex:347-388](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L388)
- [negotiation_offer.ex:505-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L505-L618)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)