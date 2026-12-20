# Negotiation Submission (POST /api/negotiations)

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Endpoint Overview](#endpoint-overview)
3. [Request Body Schema](#request-body-schema)
4. [Field Validation Rules](#field-validation-rules)
5. [Pricing and Quote Computation](#pricing-and-quote-computation)
6. [Outcome Structures](#outcome-structures)
7. [Rejection Scenarios](#rejection-scenarios)
8. [Fingerprint Normalization and Idempotency](#fingerprint-normalization-and-idempotency)
9. [Concurrency and Advisory Locking](#concurrency-and-advisory-locking)
10. [Booking State Transitions](#booking-state-transitions)
11. [curl Examples](#curl-examples)
12. [Cross-References](#cross-references)

## Introduction

The negotiation endpoint is the entry point of a deterministic "arbiter" service that lets an autonomous agent submit a booking offer for a specific facility and time slot. Instead of exposing raw pricing math or database internals to the caller, the server normalizes inputs, enforces policy constraints, applies published facility pricing with a hidden seller floor, records the attempt atomically, and returns either an agreed booking or a generic rejection.

All business logic lives in `AshDesk.BookingDomain.NegotiationOffer` as the Ash action `submit_offer/6`, which the JSON:API router exposes at `POST /api/negotiations`. The domain also owns the `Facility` resource (public listing plus hidden minimum acceptable rate) and the `Booking` resource (state machine driven by `pending → confirmed/cancelled/expired`).

**Section sources**
- [negotiation_offer.ex:1-60](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L60)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Endpoint Overview

| Item | Value |
| --- | --- |
| Method | `POST` |
| Path | `/api/negotiations` |
| Content-Type | `application/vnd.api+json` |
| Action function | `AshDesk.BookingDomain.NegotiationOffer.submit_offer/6` |
| Resource action | `NegotiationOffer.submit_offer` (action type `:map`) |
| Owner domain | `AshDesk.BookingDomain` |
| Auth | `authorize_if always()` on this action; no session required |
| Return shape | JSON:API document with a single object under `data.attributes` |

The JSON:API router wires the action to the route, and the Phoenix router forwards `/api/*` into it.

```mermaid
graph TB
    Client["Caller / API client"]
    Router["Phoenix Router<br/>scope /api"]
    JsonApiRouter["AshJsonApiRouter<br/>domains: BookingDomain"]
    Action["NegotiationOffer.submit_offer/6"]
    FacilityRes["Facility resource<br/>read only public fields"]
    OfferTable[("negotiation_offers")]
    BookingRes["Booking resource<br/>create + state machine"]

    Client --> Router
    Router --> JsonApiRouter
    JsonApiRouter --> Action
    Action --> FacilityRes
    Action --> OfferTable
    Action --> BookingRes
```

**Diagram sources**
- [router.ex:24-31](file://lib/ash_desk_web/router.ex#L24-L31)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:143-149](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L143-L149)

**Section sources**
- [router.ex:24-31](file://lib/ash_desk_web/router.ex#L24-L31)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Request Body Schema

The request body is a JSON:API document. Only six fields are accepted for the `submit_offer` action; all others are ignored or rejected during argument parsing.

| Field | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `facility_id` | UUID string | Yes | none | The bookable facility this offer targets. Look up available facilities via `GET /api/facilities` or the domain tool `list_facilities`. |
| `start_time` | ISO-8601 UTC datetime (`utc_datetime_usec`) | Yes | none | Exclusive start of the requested slot. Must be strictly in the future and within 365 days from now. |
| `hours` | Integer | Yes | none | Duration of the slot in hours. Valid range `1..720`. |
| `max_budget` | Decimal number | Yes | none | Maximum total amount the caller is willing to pay for the full slot. Must be non-negative. |
| `caller_fingerprint` | String | Yes | none | Caller identity token. Trimmed and lowercased; must be non-blank and ≤ 255 characters. Values like `"Agent-A"` and `"agent-a"` resolve to the same identity and share a probe budget. |
| `include_flexible_cancellation` | Boolean | No | `false` | When `true` and the facility offers `flexible_24h`, the flexible quote and effective floor apply instead of the standard non-refundable quote. |

A minimal valid payload looks like:

```json
{
  "data": {
    "type": "negotiation_offer",
    "attributes": {
      "facility_id": "...",
      "start_time": "2026-12-22T14:00:00Z",
      "hours": 2,
      "max_budget": 200,
      "caller_fingerprint": "agent-a",
      "include_flexible_cancellation": false
    }
  }
}
```

Missing required arguments or invalid types are rejected by Ash's argument validator before any pricing logic runs, yielding a `400 Bad Request` JSON:API error response.

**Section sources**
- [negotiation_offer.ex:155-203](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L155-L203)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

## Field Validation Rules

Validation is declarative in the action arguments and in `validate` blocks. Constraints are checked in order, so malformed input short-circuits before the facility lookup or pricing logic.

| Constraint | Applied To | Behavior on Failure |
| --- | --- | --- |
| `allow_nil? false` | All arguments except `include_flexible_cancellation` | `400` – missing or nil value |
| `constraints min: 1, max: 720` | `hours` | `400` – out-of-range integer count |
| `constraints min: 0` | `max_budget` | `400` – negative budget |
| `constraints trim?: true, allow_empty?: false, min_length: 1, max_length: 255` | `caller_fingerprint` | `400` – blank, whitespace-only, or over-long fingerprint |
| `greater_than: TimeWindow.now/0` | `start_time` | `400` – message "must be in the future" |
| `less_than_or_equal_to: TimeWindow.latest_start/0` | `start_time` | `400` – message "must be within the next 365 days" |

The `TimeWindow` helpers simply return `DateTime.utc_now()` and a date 365 days ahead, evaluated at runtime inside Ash validations.

```mermaid
flowchart TD
    Start(["POST /api/negotiations"]) --> Parse["Parse JSON:API document"]
    Parse --> ValidateArgs{"Arguments valid?"}
    ValidateArgs -->|No| Err400["Return 400 with validation errors"]
    ValidateArgs -->|Yes| CompareStart{"start_time > now?"}
    CompareStart -->|No| ErrFuture["Return 400 'must be in the future'"]
    CompareStart -->|Yes| Latest{"start_time <= latest_start?"}
    Latest -->|No| ErrRange["Return 400 'must be within the next 365 days'"]
    Latest -->|Yes| Proceed["Proceed to pricing and outcome"]
    Proceed --> End(["Response"])
    Err400 --> End
    ErrFuture --> End
    ErrRange --> End
```

**Diagram sources**
- [negotiation_offer.ex:155-203](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L155-L203)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [negotiation_offer.ex:155-203](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L155-L203)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Pricing and Quote Computation

Two pricing paths exist, selected by `include_flexible_cancellation` combined with the facility's cancellation policy.

- **Non-refundable path** (`include_flexible_cancellation = false`, or the facility's policy is not `flexible_24h`):
  - Public hourly quote = `facility.listed_hourly_rate`.
  - Policy reported as `:non_refundable`.
- **Flexible 24-hour path** (`include_flexible_cancellation = true` AND facility's `cancellation_policy == :flexible_24h`):
  - Public hourly quote = `facility.listed_hourly_rate * (1 + facility.cancellation_premium)`.
  - Policy reported as `:flexible_24h`.
  - The same multiplier is applied to the hidden floor `min_acceptable_rate` to compute the effective minimum total.

The effective minimum total is computed as `min_acceptable_rate * multiplier * hours`. If the caller's `max_budget` is less than this effective minimum, the offer is rejected immediately — without ever revealing the floor or premium numerically, since only the generic rejection message is returned.

When the budget clears the floor but does not cover the public quote, the agreed hourly rate is derived purely from the caller's budget: `agreed_hourly_rate = floor(max_budget / hours)` rounded down to cents (`Decimal.round(2, :down)`), and `total_price = agreed_hourly_rate * hours`. This budget-derived rate is always below the public quote, so such agreements are marked `counts_as_probe: true` and consume one unit of the rolling probe budget. Agreements at or above the public quote do not consume probe budget and reveal nothing about the floor.

```mermaid
flowchart TD
    Begin(["Settle offer"]) --> CheckFlex{"include_flexible_cancellation<br/>and facility policy = flexible_24h?"}
    CheckFlex -->|Yes| FlexQuote["public_hourly = listed * (1 + premium)<br/>policy = flexible_24h"]
    CheckFlex -->|No| BaseQuote["public_hourly = listed<br/>policy = non_refundable"]
    FlexQuote --> Effective["effective_min_total = min_acceptable * multiplier * hours"]
    BaseQuote --> Effective
    Effective --> FloorCheck{"budget >= effective_min_total?"}
    FloorCheck -->|No| Reject["Record rejected probe<br/>return {status: :rejected, reason: budget_not_accepted}"]
    FloorCheck -->|Yes| RateCalc{"budget >= public_total ?"}
    RateCalc -->|Yes| UsePublic["agreed_rate = public_hourly<br/>probe = false"]
    RateCalc -->|No| BudgetRate["agreed_rate = floor(budget / hours)<br/>probe = true"]
    UsePublic --> CreateBooking["Create Booking (pending)<br/>record outcome"]
    BudgetRate --> CreateBooking
    CreateBooking --> Respond["Return {status: :agreed, ...}"]
    Reject --> Respond
```

**Diagram sources**
- [negotiation_offer.ex:490-575](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L490-L575)

**Section sources**
- [negotiation_offer.ex:6-45](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L6-L45)
- [negotiation_offer.ex:490-575](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L490-L575)

## Outcome Structures

### Agreement Response

On success the arbiter returns `{status: :agreed}` carrying the negotiated terms and the resulting booking reference:

| Field | Type | Meaning |
| --- | --- | --- |
| `status` | Atom | `:agreed` |
| `agreed_rate` | Decimal | Hourly rate used for the booking (public quote or budget-derived). |
| `agreed_rate_unit` | Atom | `:hourly` |
| `total_price` | Decimal | `agreed_rate * hours` |
| `booking_id` | UUID | Primary key of the newly created pending booking. |
| `cancellation_policy` | Atom | `:non_refundable` or `:flexible_24h` |
| `expires_at` | ISO-8601 UTC datetime | Roughly 600 seconds from now when the pending booking may expire. |
| `status_url` | String | Always `"/api/bookings/{id}/status"`, where `{id}` is `booking_id`. |
| `hours` | Integer | Echoed back from the request. |

The booking is inserted with `status: :pending` and an `expires_at` within approximately 600 seconds. An Oban cron trigger expires pending bookings once `expires_at` passes.

### Rejection Response

A successful evaluation can still yield a rejection result:

| Field | Type | Meaning |
| --- | --- | --- |
| `status` | Atom | `:rejected` |
| `reason` | String | `budget_not_accepted` or `offer_limit_reached` |
| `message` | String | Generic human-friendly text. Never reveals the floor, premium, or internal counts. |

For `budget_not_accepted` an attempt row is recorded with `outcome: :rejected` and `counts_as_probe: true`. For `offer_limit_reached` no attempt row or booking is created.

**Section sources**
- [negotiation_offer.ex:28-45](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L28-L45)
- [negotiation_offer.ex:490-575](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L490-L575)

## Rejection Scenarios

Every rejection scenario is documented here.

| Scenario | Condition | Response Shape | Notes |
| --- | --- | --- | --- |
| Budget below effective floor | `max_budget < effective_min_total` | `{status: :rejected, reason: budget_not_accepted, message: "The proposed budget was not accepted for this request."}` | An attempt row is recorded; the attempt consumes probe budget because the agreed rate would have been below the public quote. |
| Offer limit reached | More than 3 probe-consuming outcomes for `(caller_fingerprint, facility_id)` within 24 hours | `{status: :rejected, reason: offer_limit_reached, message: "Too many offer attempts for this facility. Try again later."}` | No attempt row or booking is created. Refusal happens even after lockout and regardless of slot parameters. |
| Duplicate attempt | Identical `(caller_fingerprint, facility_id, start_time, hours)` already exists | `Ash.Error.Invalid` on `caller_fingerprint` with message "An offer for these slot parameters has already been submitted by this caller." | Checked before the probe budget, so repeats after lockout are still duplicates. |
| Conflict (already booked) | The facility/time range overlaps another pending or confirmed booking | `Ash.Error.Invalid` on `start_time` with message "That time slot is already booked for this facility." | Records the attempt with `outcome: :conflict` and `counts_as_probe: true`. |
| Invalid input | Missing/nil/invalid argument values | Standard Ash JSON:API validation error | Occurs before pricing or any attempt recording. |
| Server/DB error | Any other Postgres or network failure | `{:error, error}` propagated upward, rendered by `ErrorJSON` as `errors.detail` | May surface as `500`. |

Both duplicate and conflict errors are deliberately constructed as clean `Ash.Error.Invalid` exceptions; they never expose database constraint names, SQL, or column details to the caller.

**Section sources**
- [negotiation_offer.ex:28-45](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L28-L45)
- [negotiation_offer.ex:385-488](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L385-L488)

## Fingerprint Normalization and Idempotency

The caller identifier is normalized deterministically before anything else: strings are trimmed of leading/trailing whitespace and converted to lowercase. A fallback clause preserves non-string callers unchanged, keeping the interface tolerant while treating canonical string fingerprints identically.

This means `"Agent-A"` and `"agent-a"` share the same identity and budget pool. Because the unique identity on `NegotiationOffer` groups by `[caller_fingerprint, facility_id, start_time, hours]`, repeated calls with the same slot parameters always produce the duplicate-attempt error, including retries that arrive after a lockout. Notably, the identity deliberately excludes `include_flexible_cancellation` so toggling that flag cannot be used to probe floors across two separate slots.

Idempotency is therefore partial: identical slot-parameter requests de-duplicate, but changing `max_budget` or `include_flexible_cancellation` produces a new attempt subject to the normal flow.

**Section sources**
- [negotiation_offer.ex:28-45](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L28-L45)
- [negotiation_offer.ex:260-290](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L260-L290)
- [negotiation_offer.ex:314-328](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L314-L328)

## Concurrency and Advisory Locking

Concurrent claims are made atomic through three cooperating mechanisms.

1. **Conditional INSERT with WHERE count guard.** A single `INSERT ... SELECT ... WHERE (...) < $8` statement inserts an attempt row only if fewer than three probe-consuming rows exist for that `(caller_fingerprint, facility_id)` pair within the 24-hour window. The statement also sets `outcome = rejected` and `counts_as_probe = true` on the provisional insert.
2. **Transaction-scoped advisory lock.** Inside the transaction, `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))` locks on a key derived from `caller_fingerprint:facility_id`. This serializes real multi-connection traffic. Tests sharing a sandbox connection remain correct because a single statement stays idempotent.
3. **Provisional counter.** Because the row is inserted conditionally rather than checked then inserted, concurrent submissions cannot exceed the budget. Once settlement completes and the agreed rate is at or above the public quote, `counts_as_probe` is released via the update step, turning the provisional record into a free agreement.

The rolling window uses a constant of 86,400 seconds (24 hours) and a budget of 3, both defined as module constants. Residual risk exists because arbitrary fingerprint rotation is possible in this scope; edge IP/session rate limiting is deferred.

```mermaid
sequenceDiagram
    participant Client as "Caller"
    participant Action as "submit_offer/6"
    participant Repo as "Postgres"
    participant Book as "Booking"

    Client->>Action: POST /api/negotiations
    Action->>Action: normalize_fingerprint()
    Action->>Repo: Facility.read_one()
    Repo-->>Action: Facility attributes
    Action->>Action: check_duplicate()
    Action->>Repo: Conditional INSERT ... SELECT ... WHERE count < 3
    Repo-->>Action: {claimed, id} or refused
    Action->>Book: create(pending, expires_at ~ 600s)
    Book-->>Action: Booking row
    Action->>Repo: update outcome + counts_as_probe
    Action-->>Client: {status: :agreed, ...}
```

**Diagram sources**
- [negotiation_offer.ex:88-110](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L88-L110)
- [negotiation_offer.ex:330-380](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L330-L380)

**Section sources**
- [negotiation_offer.ex:88-110](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L88-L110)
- [negotiation_offer.ex:330-380](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L330-L380)
- [add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Booking State Transitions

A successful agreement creates a `Booking` whose lifecycle is governed by `AshStateMachine`:

- Initial state: `:pending`
- `confirm` transition: `pending → confirmed`, guarded by `expires_at > now()`
- `cancel` transition: `pending → cancelled` or `confirmed → cancelled`
- `expire` transition: `pending → expired`

Overlapping `pending` or `confirmed` bookings for the same facility are rejected at the data layer by a PostgreSQL exclusion constraint named `bookings_no_overlap`, which uses a gist index over `(facility_id, tsrange(start_time, end_time))` restricted to those two states. A pending booking's `expires_at` is registered as an Oban job scheduled at exactly that moment; when the cron fires, the `expire` worker transitions the booking to `expired`.

```mermaid
stateDiagram-v2
    [*] --> pending
    pending --> confirmed : confirm (expires_at > now())
    pending --> cancelled : cancel
    confirmed --> cancelled : cancel
    pending --> expired : expire (expires_at passed)
```

**Diagram sources**
- [booking.ex:36-52](file://lib/ash_desk/booking_domain/booking.ex#L36-L52)
- [booking.ex:54-88](file://lib/ash_desk/booking_domain/booking.ex#L54-L88)

**Section sources**
- [booking.ex:1-52](file://lib/ash_desk/booking_domain/booking.ex#L1-L52)
- [booking.ex:54-88](file://lib/ash_desk/booking_domain/booking.ex#L54-L88)

## curl Examples

### Agreement Example

A budget of 230 for a 2-hour slot at a facility listing 100/hr clears the public quote. The server returns `agreed_rate = 100`, `total_price = 200`, and `status_url` pointing at the booking status endpoint.

```bash
curl -X POST https://your-host/api/negotiations \
  --header "Content-Type: application/vnd.api+json" \
  --data '{
    "data": {
      "type": "negotiation_offer",
      "attributes": {
        "facility_id": "<uuid>",
        "start_time": "2026-12-22T14:00:00Z",
        "hours": 2,
        "max_budget": 230,
        "caller_fingerprint": "agent-a",
        "include_flexible_cancellation": false
      }
    }
  }'
```

Expected response: HTTP `200` with `status: :agreed`, `agreed_rate_unit: :hourly`, `total_price: 200`, a `booking_id`, `status_url: "/api/bookings/<id>/status"`, and `expires_at` roughly 600 s away.

### Rejected Offer Example (budget below floor)

A budget below the facility's effective minimum is rejected without revealing the floor.

```bash
curl -X POST https://your-host/api/negotiations \
  --header "Content-Type: application/vnd.api+json" \
  --data '{
    "data": {
      "type": "negotiation_offer",
      "attributes": {
        "facility_id": "<uuid>",
        "start_time": "2026-12-22T14:00:00Z",
        "hours": 1,
        "max_budget": 1,
        "caller_fingerprint": "agent-b",
        "include_flexible_cancellation": false
      }
    }
  }'
```

Expected response: HTTP `200` with `status: :rejected`, `reason: budget_not_accepted`, and a generic message.

### Overlapping Conflict Example

Submitting for a slot already occupied by another pending or confirmed booking yields a conflict error.

```bash
curl -X POST https://your-host/api/negotiations \
  --header "Content-Type: application/vnd.api+json" \
  --data '{
    "data": {
      "type": "negotiation_offer",
      "attributes": {
        "facility_id": "<uuid>",
        "start_time": "2026-12-22T14:00:00Z",
        "hours": 2,
        "max_budget": 200,
        "caller_fingerprint": "agent-c",
        "include_flexible_cancellation": false
      }
    }
  }'
```

Expected response: HTTP `400`/`422`-class `Ash.Error.Invalid` with a clean message that does not expose the exclusion constraint name.

### Additional Status Codes

| Status | Trigger | Details |
| --- | --- | --- |
| `200` | Valid negotiation result (agreed or rejected) | JSON:API document; rejection payloads carry `status`, `reason`, and `message`. |
| `400` | Argument validation failure (missing fields, out-of-range, blank fingerprint) | JSON:API validation errors. Also returned by invalid content-type or parse failures. |
| `422` | Business-rule conflict (duplicate attempt, booking overlap) | Clean `Ash.Error.Invalid`; database internals are redacted. |
| `500` | Unexpected database or server error | Rendered by `ErrorJSON` as `{ "errors": { "detail": "<message>" } }`. |

**Section sources**
- [negotiation_offer_test.exs:45-140](file://test/ash_desk/negotiation_offer_test.exs#L45-L140)
- [error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)

## Cross-References

- **Booking Lifecycle & State Machine** — describes the `pending → confirmed/cancelled/expired` state machine, the expiration Oban job, and the `expires_at` semantics behind `POST /api/negotiations`.
- **Concurrency & Consistency Guarantees** — details the conditional `INSERT ... SELECT` guard, the transaction-scoped advisory lock keyed on `caller_fingerprint:facility_id`, and how the provisional probe counter prevents concurrent budget overspend.
- **Facilities Listing** — covers `GET /api/facilities` and the domain tool `list_facilities`, which supply the `listed_hourly_rate`, `cancellation_policy`, `cancellation_premium`, and `capacity` values consumed by the pricing logic.

**Section sources**
- [booking_domain.ex:9-31](file://lib/ash_desk/booking_domain.ex#L9-L31)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)