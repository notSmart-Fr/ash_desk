# Pricing Rules & Outcomes

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [test/ash_desk/negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
- [test/ash_desk_web/agentic_api_test.exs](file://test/ash_desk_web/agentic_api_test.exs)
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

`NegotiationOffer.submit_offer/6` is the deterministic pricing arbiter for negotiating a booking slot. It takes a caller’s slot request and facility selection, applies fixed pricing rules against an immutable listing price and the seller’s private floor, and returns exactly one outcome: an agreement, a probe-controlled rejection, or an invalid-input error. No language model participates in pricing.

The public function accepts six arguments, validates them through Ash arguments and constraints, looks up only the needed `Facility` columns, claims one atomic probe attempt under a transaction-scoped advisory lock, compares the budget against a premium-adjusted minimum acceptable rate, computes either the public quote or a budget-derived hourly rate, creates a pending `Booking`, and records the final outcome on the attempt row.

This document focuses on the contract, validation rules, pricing formulas, cancellation-policy gating, the secret floor threshold, all six outcomes, the JSON:API route, and practical troubleshooting guidance.

## Project Structure

The implementation lives under the `booking_domain` package alongside closely related resources:

```mermaid
graph TB
    Router["Phoenix Router<br/>/api scope"] --> JsonApiRouter["AshJsonApiRouter<br/>domains: BookingDomain"]
    JsonApiRouter --> NegotiationOffer["NegotiationOffer Resource<br/>submit_offer action"]
    NegotiationOffer --> Facility["Facility<br/>read selected columns"]
    NegotiationOffer --> TimeWindow["TimeWindow.now/latest_start"]
    NegotiationOffer --> Booking["Booking<br/>create pending booking"]
    NegotiationOffer --> DB[("negotiation_offers table")]
    Facility --> DB
    Booking --> DB
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:20-35](file://lib/ash_desk_web/router.ex#L20-L35)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:90-210](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L90-L210)
- [lib/ash_desk/booking_domain/facility.ex:9-10](file://lib/ash_desk/booking_domain/facility.ex#L9-L10)
- [lib/ash_desk/booking_domain/booking.ex:9-12](file://lib/ash_desk/booking_domain/booking.ex#L9-L12)

The router forwards `/api/` to `AshDeskWeb.AshJsonApiRouter`, which registers every action from `AshDesk.BookingDomain`. The negotiation endpoint originates inside that resource rather than in Phoenix controller code.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Core Components

### Public Function Contract

The public entry point is `submit_offer(facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation \\ false)`. It builds an action input map and runs the `submit_offer` action through Ash.

| Argument | Elixir Type | Required | Validation Rules | Notes |
| --- | --- | --- | --- | --- |
| `facility_id` | UUID | Yes | Not nil | Primary lookup key for the `Facility`; uniqueness and existence are checked during operation, not as an argument constraint. |
| `start_time` | `utc_datetime_usec` | Yes | Not nil; must be greater than `TimeWindow.now/0`; must be less than or equal to `TimeWindow.latest_start/0` | Runtime validation prevents past times and slots later than 365 days from now. |
| `hours` | integer | Yes | Not nil; range `1..720` | A zero-hour slot fails immediately; 720 is the upper boundary. |
| `max_budget` | decimal | Yes | Not nil; non-negative (`min: 0`) | Budget may equal zero; it still proceeds through floor comparison. |
| `caller_fingerprint` | string | Yes | Not nil; trimmed; `allow_empty? false`; length `1..255` | Blank or whitespace-only values are rejected. Inside processing, normalizing additionally lowercases the value so `"Agent-A"` and `"agent-a"` share identity. |
| `include_flexible_cancellation` | boolean | Yes | Not nil; default `false` | When true and the facility offers `:flexible_24h`, the flexible quote and flexible floor are used. Otherwise the standard non-refundable quote and base floor apply. |

Argument validation runs before any facility read or probe claim. Consequently, invalid arguments do not consume probe budget and create no attempt row.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:150-210](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L150-L210)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:300-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L345)
- [test/ash_desk/negotiation_offer_test.exs:520-600](file://test/ash_desk/negotiation_offer_test.exs#L520-L600)

### Time Window Helpers

`TimeWindow.now/0` returns the current UTC date time, and `TimeWindow.latest_start/0` returns that moment plus `365 * 86_400` seconds. These functions are passed as remote-function references into Ash `compare` validations so the boundary values are evaluated at call time rather than when the module compiles.

Compile-time evaluation would freeze the accepted window to whatever Unix timestamp existed while the resource compiled. That is insufficient because bookings must remain schedulable after server restart, hot reload, deployment, and clock changes, and every request should observe fresh boundaries. By capturing the runtime clock through these two functions, both the immediate “future” check and the 365-day horizon stay correct at invocation.

| Helper | Return Value | Used By |
| --- | --- | --- |
| `TimeWindow.now/0` | `DateTime.utc_now()` | `start_time > now` validation |
| `TimeWindow.latest_start/0` | `now + 365 days` | `start_time <= latest_start` validation |

**Section sources**
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:175-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L175-L200)

### Deterministic Pricing Rules

Two public quotes exist, both derived from `facility.listed_hourly_rate`:

| Policy path | Multiplier | Public hourly quote | Effective minimum hourly rate | When offered |
| --- | --- | --- | --- | --- |
| Non-refundable | `1` | `listed_hourly_rate` | `min_acceptable_rate` | Default; also used when `include_flexible_cancellation` is false; also used when the facility does not offer `:flexible_24h`. |
| Flexible 24-hour | `1 + cancellation_premium` | `listed_hourly_rate × (1 + cancellation_premium)` | `min_acceptable_rate × (1 + cancellation_premium)` | Only when `include_flexible_cancellation` is true **and** `facility.cancellation_policy == :flexible_24h`. |

If `cancellation_premium` is absent, `settle/4` treats it as zero, making the flexible multiplier exactly 1. In that situation, requesting flexibility produces the same public quote as the standard case but retains the `:flexible_24h` policy label when the facility advertises it.

#### Worked Example 1: Standard facility with listed rate $40.00/hour and premium 0.25 for 4 hours

Assume the facility has `listed_hourly_rate = 40.00` and `cancellation_premium = 0.25`.

- Request: `hours = 4`, `include_flexible_cancellation = false`.
- Multiplier: `1`.
- Non-refundable quote: `40.00 × 1 = 40.00` per hour.
- Minimum accepted total: `4 × min_acceptable_rate`.
- Budget `≥ 160.00` can afford the public quote.
- If the budget covers $160, the agreed rate is exactly $40.00 and `total_price = 40.00 × 4 = 160.00`.
- If the budget is lower but clears the floor, the hourly rate becomes `floor(max_budget / 4)` to cents, and `total_price` uses that rounded-down value.

#### Worked Example 2: Same facility requesting flexible cancellation

- Request: `hours = 4`, `include_flexible_cancellation = true`, facility policy `:flexible_24h`.
- Multiplier: `1 + 0.25 = 1.25`.
- Flexible quote: `40.00 × 1.25 = 50.00` per hour.
- Flexible total at public quote: `50.00 × 4 = 200.00`.
- Effective minimum hourly rate: `min_acceptable_rate × 1.25`.
- The caller’s effective minimum total is again `minimum × hours`, compared directly against `max_budget`.

If the same request were sent without flex, the quote remains $40.00/hour even though the facility technically supports flexible cancellation — the flag must explicitly opt in.

The important invariant: the flexible quote appears only for facilities whose `cancellation_policy` is `:flexible_24h`. All other facilities always use the non-refundable multiplier regardless of the caller’s flag.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:10-28](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L10-L28)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-580](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L580)
- [test/ash_desk/negotiation_offer_test.exs:240-315](file://test/ash_desk/negotiation_offer_test.exs#L240-L315)

### The Secret Floor

The facility’s `min_acceptable_rate` is a protected private field. During negotiation, the implementation multiplies it by the same premium multiplier applied to the public quote, then compares the resulting `effective_min_total` against `max_budget`.

The floor is used **only** to reject budgets that fall below it. Under no circumstances is the floor returned in an agreement, included in a rejection payload, exposed as a URL parameter, mentioned in an error message, or chosen as a default rate. The rejection reason is always `"budget_not_accepted"` with a single generic message.

This separation keeps the buyer’s negotiation surface stable while letting the seller adjust their internal minimum independently.

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:8-20](file://lib/ash_desk/booking_domain/facility.ex#L8-L20)
- [lib/ash_desk/booking_domain/facility.ex:120-133](file://lib/ash_desk/booking_domain/facility.ex#L120-L133)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-550](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L550)
- [test/ash_desk/negotiation_offer_test.exs:200-238](file://test/ash_desk/negotiation_offer_test.exs#L200-L238)

### Pricing Decision Flow

```mermaid
flowchart TD
    Start(["submit_offer call"]) --> Validate["Validate arguments and start_time window"]
    Validate --> Valid{"All arguments valid?"}
    Valid -->|No| InvalidError["Return {:error, %Ash.Error.Invalid{}}"]
    Valid -->|Yes| FetchFacility["Read facility id,<br/>listed_hourly_rate,<br/>cancellation_policy,<br/>cancellation_premium,<br/>min_acceptable_rate"]
    FetchFacility --> Found{"Facility exists?"}
    Found -->|No| NotFoundError["Return unique-offer-error-like<br/>invalid payload"]
    Found -->|Yes| Duplicate{"Existing identical attempt?"}
    Duplicate -->|Yes| DuplicateError["Return duplicate-attempt invalid error"]
    Duplicate -->|No| Claim["Conditional INSERT with advisory_xact_lock"]
    Claim --> Claimed{"Claim succeeded?"}
    Claimed -->|No| ProbeLimit["Return {:ok, %{reason: \"offer_limit_reached\",...}}"]
    Claimed -->|Yes| Settle["Settle pricing"]
    Settle --> Policy{"Flexible requested<br/>and facility is flexible_24h?"}
    Policy -->|Yes| FlexMulti["multiplier = 1 + cancellation_premium"]
    Policy -->|No| StdMulti["multiplier = 1"]
    FlexMulti --> FloorTest["Compare max_budget against<br/>effective_min_total"]
    StdMulti --> FloorTest
    FloorTest --> BelowFloor{"Budget below minimum total?"}
    BelowFloor -->|Yes| RejectProbe["Record rejected attempt<br/>counts_as_probe = true<br/>Return budget_not_accepted"]
    BelowFloor -->|No| Quote["Compute public_quote = listed_hourly_rate × multiplier"]
    Quote --> Covers{"max_budget ≥ public_quote?"}
    Covers -->|Yes| PublicRate["agreed_rate = public_quote"]
    Covers -->|No| BudgetRate["agreed_rate = floor(max_budget / hours)"]
    PublicRate --> Total["total_price = agreed_rate × hours"]
    BudgetRate --> Total
    Total --> CreateBooking["Create pending Booking"]
    CreateBooking --> Conflict{"Booking overlap?"}
    Conflict -->|Yes| ConflictError["Record conflict attempt<br/>Return clean invalid error"]
    Conflict -->|No| Agree["Record agreed attempt"]
    Agree --> Agreement["Return status_url"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:300-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L345)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:435-475](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L435-L475)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L618)

## Detailed Component Analysis

### Argument Pipeline and Normalization

`perform_submit_offer/1` receives the validated action arguments, lowercases and trims `caller_fingerprint`, then executes this pipeline:

1. Fetch the minimal set of `Facility` fields using an admin actor.
2. Check for a previous attempt with the same `(caller_fingerprint, facility_id, start_time, hours)` tuple.
3. Conditionally claim one probe attempt under a PostgreSQL `pg_advisory_xact_lock`.
4. Hand control to `settle/4`.

Errors from steps 1–3 propagate unchanged except where a database-level duplicate constraint maps back to a friendly invalid-field error.

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Action as "submit_offer action"
    participant Handler as "perform_submit_offer"
    participant Facility as "Facility.read"
    participant Store as "negotiation_offers"
    participant Booking as "Booking.create"

    Caller->>Action: submit_offer(params)
    Action->>Handler: perform_submit_offer(input)
    Handler->>Handler: normalize_fingerprint()
    Handler->>Facility: select limited fields
    Facility-->>Handler: Facility or not-found error
    Handler->>Store: identify existing attempt
    Store-->>Handler: none or existing attempt
    alt Existing attempt found
        Handler-->>Caller: {:error, duplicate invalid error}
    else
        Handler->>Store: conditional INSERT under advisory lock
        Store-->>Handler: claim_id or refused
        alt Probe budget exhausted
            Handler-->>Caller: {:ok, reason: "offer_limit_reached"}
        else
            Handler->>Booking: create pending Booking
            Booking-->>Handler: booking or conflict error
            Handler-->>Caller: agreement or conflict invalid error
        end
    end
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:300-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L345)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:435-475](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L435-L475)

### Room-Level Atomicity and Probe Accounting

The `@claim_sql` statement performs three jobs in one conditional insert:

- Records `outcome = :rejected` and `counts_as_probe = true` as provisional data.
- Counts earlier probe-consuming rows for the same caller and facility within the rolling 24-hour window.
- Proceeds only if that count is strictly less than `@probe_budget`, which equals `3`.

An external advisory transaction lock serializes concurrent submissions sharing the same fingerprint and facility. Because the lock is transaction-scoped, test sandboxes that reuse a single connection avoid cross-test interference while production connections remain ordered.

Probe accounting uses three categories:

| Outcome | Consumes probe budget? |
| --- | --- |
| Rejected below floor | Yes |
| Conflict due to booking overlap | Yes |
| Agreed below the applicable public quote | Yes |
| Agreed at or above the applicable public quote | No |

An agree above the public quote deliberately reveals nothing about the floor and preserves the caller’s remaining probe quota.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:45-89](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L45-L89)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:435-475](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L435-L475)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:600-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L600-L618)

### Pending Booking Generation

After computing `agreed_hourly_rate` and `total_price`, settlement computes `expires_at = now + @offer_ttl_seconds`, where the TTL is 600 seconds. It derives `end_time` from `start_time + hours × 3600` seconds and creates the Booking with matching `agreed_hourly_rate` and `total_price`.

The created Booking begins in the `:pending` state and carries its own `expires_at`. An Oban trigger scheduled at the expiry converts a still-pending booking into `:expired`. Confirmation requires `expires_at` to still be in the future relative to `TimeWindow.now/0`.

| Booking field | Produced From |
| --- | --- |
| `facility_id` | `args.facility_id` |
| `start_time` | `args.start_time` |
| `end_time` | `start_time + hours × 3600 seconds` |
| `hours` | `args.hours` |
| `agreed_hourly_rate` | Computed by `agreed_rate/3` |
| `total_price` | `agreed_rate × hours` |
| `cancellation_policy` | Selected by pricing policy branch |
| `caller_fingerprint` | Normalized fingerprint |
| `expires_at` | Agreement time + 600 seconds |

The booking creation itself participates in the same process, whereas the preceding attempt-row update uses a separate `update :update` change. This means the agreement succeeds only if the Booking insertion succeeds.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-600](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L600)

## Architecture Overview

```mermaid
graph LR
    Client["Client"] --> Api["POST /api/negotiations"]
    Api --> Action["NegotiationOffer.submit_offer"]
    Action --> Args["Ash argument validation"]
    Args --> Time["TimeWindow.now<br/>TimeWindow.latest_start"]
    Args --> Fac["Facility.read"]
    Args --> Id["Unique attempt identity"]
    Args --> Lock["Advisory xact lock"]
    Lock --> Sql["Conditional INSERT ... SELECT"]
    Sql --> Settler["settle"]
    Settler --> Price["Public quote vs flexible quote"]
    Settler --> Floor["Minimum acceptable rate threshold"]
    Settler --> Book["Pending Booking.create"]
    Settler --> Record["record_outcome"]
    Record --> Response["JSON:API response"]
    Book --> StatusUrl["status_url = /bookings/:id/status"]
```

**Diagram sources**
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk_web/router.ex:20-35](file://lib/ash_desk_web/router.ex#L20-L35)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:90-210](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L90-L210)
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [lib/ash_desk/booking_domain/booking.ex:100-200](file://lib/ash_desk/booking_domain/booking.ex#L100-L200)

## Detailed Component Analysis

### Argument Specification

The action defines each argument with its type, nil behavior, and constraint:

| Field | Type | Allow nil | Constraints |
| --- | --- | --- | --- |
| `facility_id` | `uuid` | No | None beyond type and non-nil |
| `start_time` | `utc_datetime_usec` | No | Custom validators compare against `TimeWindow.now/0` and `TimeWindow.latest_start/0` |
| `hours` | `integer` | No | `min: 1, max: 720` |
| `max_budget` | `decimal` | No | `min: 0` |
| `caller_fingerprint` | `string` | No | `trim?: true, allow_empty?: false, min_length: 1, max_length: 255` |
| `include_flexible_cancellation` | `boolean` | No | `default false` |

Zero-valued `max_budget` is accepted by the schema and reaches floor comparison. A budget smaller than the minimum total is rejected as `"budget_not_accepted"`.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:150-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L150-L200)

### Six Canonical Outcomes

| Case | Return structure | Generic message constant | Meaning |
| --- | --- | --- | --- |
| Agreement | `{:ok, %{status: :agreed, agreed_rate, total_price, cancellation_policy, expires_at, booking_id, hours, agreed_rate_unit, status_url}}` | None | Slot approved and pending Booking created. |
| Budget rejected | `{:ok, %{status: :rejected, reason: "budget_not_accepted", message}}` | `@rejection_message` | Budget cleared inputs and probe limit, but fell below the premium-adjusted minimum total. Probe consumed. |
| Probe limit reached | `{:ok, %{status: :rejected, reason: "offer_limit_reached", message}}` | `@probe_limit_message` | Three probe-consuming outcomes already occurred for this caller and facility within the rolling 24-hour window. No new attempt row is created. |
| Duplicate attempt | `{:error, %Ash.Error.Invalid{errors: [...]}}` | `@duplicate_message` | Identical `(caller_fingerprint, facility_id, start_time, hours)` already exists. Identity excludes `include_flexible_cancellation`, so toggling the flag cannot escape or amplify the repeat. |
| Unknown facility | `{:error, %Ash.Error.Query.NotFound{resource: Facility, primary_key: [id: facility_id]}}` | N/A | Returned as a query-not-found error because no `Facility` matched the supplied ID. |
| Already-booked slot | `{:error, %Ash.Error.Invalid{errors: [...]}}` | `@conflict_message` | Database exclusion constraint rejects the overlap. Error contains no database detail. |

The four invalid cases all wrap a single `InvalidAttribute` error carrying one of the four constants. The conflict case attaches the message to `field: :start_time`; the duplicate case attaches it to `field: :caller_fingerprint`.

Only two paths return the success-looking `{ok, %{status: :rejected, ...}}` structure. Both reveal the same short `message` value and neither exposes the floor or public quote.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:45-89](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L45-L89)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:475-520](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L475-L520)
- [test/ash_desk/negotiation_offer_test.exs:200-399](file://test/ash_desk/negotiation_offer_test.exs#L200-L399)

### Rate Determination Logic

`agreed_rate/3` computes:

- `public_total = public_hourly_rate × hours`.
- If `max_budget < public_total`, compute `floor(max_budget / hours)` to two decimals.
- Otherwise, return `public_hourly_rate`.

The negotiated hourly rate is therefore bounded above by the applicable public quote but never computed from `min_acceptable_rate`. The hidden floor acts solely as a yes-or-no gate applied to the entire budget against `effective_min_total`.

Rounding down protects the buyer from receiving a higher per-hour rate than their budget spread justifies. Because `total_price = agreed_rate × hours`, a floor-divided rate can produce a total slightly below the raw `max_budget`, which is expected and documented by tests covering budget rounding.

```mermaid
flowchart TD
    Input["max_budget, hours, public_hourly_rate"] --> Compare{"max_budget >= public_total?"}
    Compare -->|Yes| UsePublic["Use public_hourly_rate"]
    Compare -->|No| Divide["Divide max_budget by hours"]
    Divide --> Round["Round down to 2 decimals"]
    Round --> RoundedRate["Budget-derived hourly rate"]
    UsePublic --> Final["Final agreed_rate"]
    RoundedRate --> Final
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:580-600](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L580-L600)

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:560-600](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L600)

### Cancellation-Policy Gating

The decision is explicit:

- If `include_flexible_cancellation == true` **and** `facility.cancellation_policy == :flexible_24h`, use multiplier `1 + cancellation_premium`.
- Otherwise, use multiplier `1`.

Toggling `include_flexible_cancellation` on a standard facility has no pricing effect, and testing verifies that such requests settle as `:non_refundable` at the standard public quote. Toggling it on a `:flexible_24h` facility switches both the quote and the minimum floor, but still does not expose either number.

| Facility policy | Request flag | Applied multiplier | Quoted policy |
| --- | --- | --- | --- |
| `:non_refundable` | `false` | `1` | `:non_refundable` |
| `:non_refundable` | `true` | `1` | `:non_refundable` |
| `:flexible_24h` | `false` | `1` | `:non_refundable` |
| `:flexible_24h` | `true` | `1 + cancellation_premium` | `:flexible_24h` |

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-550](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L550)
- [test/ash_desk/negotiation_offer_test.exs:240-315](file://test/ash_desk/negotiation_offer_test.exs#L240-L315)

### JSON:API Registration and Wire Contract

The resource declares:

- `json_api.type "negotiation_offer"`.
- `routes do route :post, "/negotiations", :submit_offer end`.
- `data_layer: AshPostgres.DataLayer`.
- Extension `[AshJsonApi.Resource]`.

The `create :create` action accept list is intentionally wider than the public arguments:

```
facility_id, start_time, hours, max_budget, caller_fingerprint,
include_flexible_cancellation, outcome, agreed_hourly_rate, booking_id, counts_as_probe
```

The extra fields exist because server-side settlement updates `outcome`, `agreed_hourly_rate`, `booking_id`, and `counts_as_probe`. They are not part of the client-facing `submit_offer` contract.

#### Endpoint

Request path:

```
POST /api/negotiations
Content-Type: application/vnd.api+json
```

Representative agreement request:

```json
{
  "data": {
    "type": "negotiation_offer",
    "attributes": {
      "facility_id": "<uuid>",
      "start_time": "<ISO-8601 UTC>",
      "hours": 4,
      "max_budget": "160.00",
      "caller_fingerprint": "agent-alice",
      "include_flexible_cancellation": false
    }
  }
}
```

Representative agreement response with status URL:

```json
{
  "status": "agreed",
  "agreed_rate": "40.00",
  "agreed_rate_unit": "hourly",
  "hours": 4,
  "total_price": "160.00",
  "cancellation_policy": "non_refundable",
  "expires_at": "<ISO-8601 UTC>",
  "booking_id": "<uuid>",
  "status_url": "/api/bookings/<uuid>/status"
}
```

Representative budget-rejection response:

```json
{
  "status": "rejected",
  "reason": "budget_not_accepted",
  "message": "The proposed budget was not accepted for this request."
}
```

Representative probe-limit response:

```json
{
  "status": "rejected",
  "reason": "offer_limit_reached",
  "message": "Too many offer attempts for this facility. Try again later."
}
```

Representative invalid-input error response shape:

```json
{
  "errors": [
    {
      "field": "...",
      "message": "..."
    }
  ]
}
```

The agreement and budget-rejection responses both respond with HTTP 201 according to tests. Invalid validation errors respond with a JSON object containing an `errors` array and an HTTP status of 400 or 422.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:90-210](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L90-L210)
- [lib/ash_desk_web/router.ex:20-35](file://lib/ash_desk_web/router.ex#L20-L35)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [test/ash_desk_web/agentic_api_test.exs:55-145](file://test/ash_desk_web/agentic_api_test.exs#L55-L145)

### Relationship With Facility Reads

`fetch_facility/1` reads only five columns: `id`, `listed_hourly_rate`, `cancellation_policy`, `cancellation_premium`, and `min_acceptable_rate`. It selects these explicitly rather than loading the full `Facility`, which includes public attributes such as name, category, capacity, required tier, and timestamps.

The read uses an admin actor so that `min_acceptable_rate` passes its field policy even though the public API caller is unauthenticated for submission. Public listings and other read paths do not expose the floor unless they use the dedicated admin-only `read_floor` action.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:345-375](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L345-L375)
- [lib/ash_desk/booking_domain/facility.ex:30-60](file://lib/ash_desk/booking_domain/facility.ex#L30-L60)
- [lib/ash_desk/booking_domain/facility.ex:120-133](file://lib/ash_desk/booking_domain/facility.ex#L120-L133)

## Dependency Analysis

```mermaid
graph TD
    NegotiationOffer["NegotiationOffer.submit_offer"] --> TimeWindow["TimeWindow.now / latest_start"]
    NegotiationOffer --> Facility["Facility.selected columns"]
    NegotiationOffer --> Booking["Booking.create"]
    NegotiationOffer --> OfferResource["negotiation_offers update"]
    NegotiationOffer --> Postgres[("Exclusion constraint<br/>bookings_no_overlap")]
    Facility --> Postgres
    NegotiationOffer --> Advisory[("pg_advisory_xact_lock")]
    Postgres --> Exclusion[("PostgreSQL exclusion index")]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:435-475](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L435-L475)
- [lib/ash_desk/booking_domain/booking.ex:40-80](file://lib/ash_desk/booking_domain/booking.ex#L40-L80)
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

The strongest coupling is between `NegotiationOffer` and the `negotiation_offers` row, which owns probe accounting, the attempted outcome, the recorded agreed hourly rate, the final booking link, and the probe flag. Secondary dependencies are the `Facility` listing fields and the `Bookings.bookings_no_overlap` exclusion constraint.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:45-89](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L45-L89)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-600](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L600)
- [lib/ash_desk/booking_domain/booking.ex:40-80](file://lib/ash_desk/booking_domain/booking.ex#L40-L80)

## Performance Considerations

- **Column projection.** The facility read explicitly selects only five columns, avoiding unnecessary payload from the full `Facility` resource.
- **Single conditional insert.** Probe counting and attempt insertion occur in one SQL statement, so concurrent callers cannot fabricate attempts beyond the budget.
- **Transaction-scoped advisory lock.** Concurrency is serialized by fingerprint-plus-facility, not by the database session alone, reducing contention compared to a row-level lock over a static table row.
- **Probe budget limits repeated probing.** Each facility is capped at three probe-consuming outcomes per 24-hour rolling window, bounding worst-case CPU and I/O work for adversarial call patterns.
- **Fixed TTL.** The 600-second offer expiration bounds cleanup exposure and reduces the long-lived stale-request search space.
- **Decimal arithmetic.** Pricing uses exact `Decimal` operations, avoiding IEEE float accumulation across rate multiplication, division, and cent rounding.
- **Idempotent identity scoping.** Attempt duplication checks prevent retries from creating duplicate rows, so retry storms remain cheap once the first attempt is known.

The main residual risk identified in the module itself is that fingerprints can be rotated freely; there is no IP- or session-level throttle in this scope.

## Troubleshooting Guide

### Budget Rounds to Cents Instead of Matching Exact Hours Exactly

When the budget does not cover the public quote, the agreed hourly rate is `floor(max_budget / hours)`. For example, a $100 budget for 3 hours yields `$33.33/hr`, producing `$99.99` instead of `$100.00`. This is intentional; clients expecting `total_price == max_budget` should account for downward rounding.

A budget exactly covering the public quote uses the public hourly rate with no rounding truncation.

### End-Time Consistency After Settlement

Settlement computes `end_time = start_time + hours × 3600`. The created Booking stores both `start_time`, `hours`, and the calculated `end_time`. If a downstream process recomputes the end time, it must use the original `start_time` and stored `hours` rather than reading only the stored `end_time`. This avoids drift caused by timezone adjustments or separate calculation paths.

### Zero-Hour Slots

The argument constraint requires `hours >= 1`. Calling `submit_offer` with zero hours returns an `Ash.Error.Invalid{}` immediately and consumes no probe budget. There is no special-zero-rate path.

### Hour Counts Near the 720 Boundary

Hours up to and including 720 pass validation. Values above 720 are rejected as invalid input. Clients requiring half-hour precision must express it as a fractional hour, and the rounding rule still applies once the public quote is not covered.

### Facilities Without a Defined `cancellation_premium`

When the premium field is absent, settlement defaults to zero. The flexible multiplier becomes `1 + 0 = 1`, so the quoted flexible rate equals the standard `listed_hourly_rate`. If the facility advertises `:flexible_24h`, the resulting agreement uses the `:flexible_24h` policy label despite the zero premium. If it advertises `:non_refundable`, the standard non-refundable rule applies regardless of the flag.

### Duplicate-Attempt versus Probe Limit

Identical slot parameters return the duplicate-invalid error immediately, even after the probe budget is spent. The duplicate check happens before the conditional probe claim. Different slot parameters, different facilities, and different fingerprints remain independent scopes.

### Clean Conflict Messages

When another caller holds an overlapping pending or confirmed booking, the database raises an `exclusion_violation`. `settle/4` converts this into a user-friendly invalid error carrying `@conflict_message`. Raw database keywords such as `exclusion`, `constraint`, `tsrange`, or `bookings_no_overlap` must never appear in error output.

### Floor Leakage Prevention

Verify that error strings contain neither the numeric floor nor words like `floor`, `minimum`, or `min_acceptable_rate`. Verification belongs in contract tests, as demonstrated by assertions that inspect both decoded messages and fully encoded JSON payloads.

### Probe Budget Stuck After Failure

Probe accounting only increments when an attempt row is successfully inserted. Failed argument validation and failed facility lookup do not increment the counter. A previously refused probe claim therefore does not leave a phantom counted row.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:520-600](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L520-L600)
- [lib/ash_desk/booking_domain/booking.ex:100-160](file://lib/ash_desk/booking_domain/booking.ex#L100-L160)
- [test/ash_desk/negotiation_offer_test.exs:350-520](file://test/ash_desk/negotiation_offer_test.exs#L350-L520)
- [test/ash_desk_web/agentic_api_test.exs:100-160](file://test/ash_desk_web/agentic_api_test.exs#L100-L160)

## Conclusion

`submit_offer/6` provides a closed, deterministic pricing contract. Input validation occurs first; successful inputs reach a single atomic probe claim; the premium-adjusted minimum acceptable rate decides eligibility; and the resulting agreement either charges the public quote or derives a lower cent-rounded hourly rate from the buyer’s own budget.

The flexible 24-hour quote appears only for facilities advertising `:flexible_24h`. The `min_acceptable_rate` floor controls rejection but is never returned, quoted, mentioned in messages, or selected as a default. Six canonical outcomes describe every legitimate path, while three public message constants ensure uniform, non-leaking consumer messaging. The generated `POST /api/negotiations` endpoint exposes the same logic through JSON:API, returning a `status_url` pointing to `/api/bookings/:id/status` for each agreement.