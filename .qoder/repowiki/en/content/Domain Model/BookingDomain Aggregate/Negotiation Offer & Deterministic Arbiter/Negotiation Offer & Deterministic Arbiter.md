# Negotiation Offer & Deterministic Arbiter

<cite>
**Referenced Files in This Document **
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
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
The `NegotiationOffer` resource implements a deterministic booking-price arbiter. It does not consult any large language model, preference heuristic, or external negotiation agent. A client call to `submit_offer/6` is transformed through explicit input validation, facility pricing reads, anti-probing budget enforcement, an atomic database claim, and finally settlement into either an agreement or a rejection. The only secret numbers are the facility's minimum acceptable rate; that floor never appears in responses, query results, or error text.

The contract is deliberately minimal: supply a facility identifier, slot start time, duration, maximum budget, caller fingerprint, and an optional request for flexible 24-hour cancellation. The system then computes the public quote, applies the same multiplier to the hidden floor, compares the caller's hourly budget against the floor, and either books the slot at the public quote or at the budget-derived rate — without revealing whether any lower price would have been accepted.

## Project Structure
This feature lives in the booking domain under `lib/ash_desk/booking_domain`, with HTTP exposure through Ash's JSON API router registered by the Phoenix router.

```mermaid
graph TB
    Client["Client Application"]
    Router["Phoenix Router<br/>POST /api/negotiations"]
    JsonApi["AshJsonApiRouter"]
    Action["NegotiationOffer.submit_offer action"]
    Input["Ash.ActionInput validation"]
    Performer["perform_submit_offer"]
    Facility["Facility read"]
    Claim["Conditional INSERT ... SELECT<br/>plus advisory lock"]
    Settlement["settle"]
    Booking["Booking creation"]

    Client --> Router
    Router --> JsonApi
    JsonApi --> Action
    Action --> Input
    Input --> Performer
    Performer --> Facility
    Performer --> Claim
    Performer --> Settlement
    Settlement --> Booking
```

**Diagram sources **
- [router.ex:26-37](file://lib/ash_desk_web/router.ex#L26-L37)
- [negotiation_offer.ex:108-118](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L108-L118)
- [negotiation_offer.ex:193-215](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L193-L215)
- [negotiation_offer.ex:282-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L282-L354)
- [negotiation_offer.ex:513-613](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L513-L613)

### Contract and Endpoint
| Aspect | Detail |
|---|---|
| Module | `AshDesk.BookingDomain.NegotiationOffer` |
| Public function | `submit_offer(facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation \\ false)` |
| JSON API route | `route :post, "/negotiations", :submit_offer` |
| Effective HTTP URL | `POST /api/negotiations` |
| Route registration location | Negotiation resource `json_api.routes` |
| Top-level scope | `scope "/api"` forwarded to `AshDeskWeb.AshJsonApiRouter` |

The raw create accept list includes the six negotiation inputs plus internal accounting fields: `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation`, `outcome`, `agreed_hourly_rate`, `booking_id`, and `counts_as_probe`.

**Section sources**
- [negotiation_offer.ex:108-118](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L108-L118)
- [negotiation_offer.ex:122-149](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L122-L149)
- [router.ex:26-37](file://lib/ash_desk_web/router.ex#L26-L37)

## Core Components
| Component | Responsibility | Key Evidence |
|---|---|---|
| `submit_offer/6` | Positional entry point that builds an Ash action input and runs it | Function definition at [negotiation_offer.ex:255-278](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L255-L278) |
| `perform_submit_offer/1` | Normalizes identity, validates inputs, checks duplicates, claims a row, settles | Entry callback at [negotiation_offer.ex:193-215](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L193-L215) |
| `fetch_facility/1` | Reads quoted facilities atomically as admin actors | Implementation at [negotiation_offer.ex:303-324](file://lib/ash_desk/booking_domain/facility.ex#L1-L151) |
| `check_duplicate/1` | Enforces the one-attempt-per-slot identity before probe budget | Implementation at [negotiation_offer.ex:326-345](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L326-L345) |
| `claim_attempt/1` | Claims exactly one attempt inside an advisory-locked transaction | Implementation at [negotiation_offer.ex:347-389](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L389) |
| `settle/3` | Computes quotes, floors, agreements, bookings, and probe flags | Implementation at [negotiation_offer.ex:513-613](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L513-L613) |
| `TimeWindow.now/0` and `latest_start/0` | Runtime clock values consumed by argument validations | Definitions at [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12) |

`@offer_ttl_seconds = 600`, `@probe_budget = 3`, and `@probe_window_seconds = 86_400` are constants used throughout this module for offer expiration, rolling probe counting, and window boundaries.

**Section sources**
- [negotiation_offer.ex:255-278](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L255-L278)
- [negotiation_offer.ex:193-215](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L193-L215)
- [negotiation_offer.ex:513-613](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L513-L613)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Architecture Overview
The flow separates cheap, reversible validation from expensive database coordination and booking settlement.

```mermaid
flowchart TD
    Start(["submit_offer/6"])
    BuildInput["Build Ash.ActionInput"]
    Validate["Run argument constraints<br/>and TimeWindow validations"]
    FailValidation{"Validation failed?"}
    Normalize["Normalize fingerprint<br/>trim + lowercase"]
    FetchFacility["Read Facility attributes"]
    UnknownFacility{"Facility found?"}
    DuplicateCheck["Check unique offer identity"]
    IsDuplicate{"Duplicate slot attempt?"}
    Claim["Conditional INSERT ... SELECT<br/>under advisory lock"]
    Refused{"Claim refused?"}
    Settle["Compute public quote,<br/>effective floor, agreed rate"]
    BelowFloor{"Budget below effective floor?"}
    Reject["Record rejected offer<br/>return generic message"]
    CreateBooking["Create pending Booking"]
    Conflict{"Booking conflict?"}
    ProbeFlag["Set counts_as_probe<br/>for below-quote outcomes"]
    Agree([Return status, rates, expiry, status_url])
    ErrorResponse([Return Ash.Error.Invalid])
    ProbeLimit([Return probe limit response])

    Start --> BuildInput
    BuildInput --> Validate
    Validate --> FailValidation
    FailValidation -->|"Yes"| ErrorResponse
    FailValidation -->|"No"| Normalize
    Normalize --> FetchFacility
    FetchFacility --> UnknownFacility
    UnknownFacility -->|"No"| ErrorResponse
    UnknownFacility -->|"Yes"| DuplicateCheck
    DuplicateCheck --> IsDuplicate
    IsDuplicate -->|"Yes"| ErrorResponse
    IsDuplicate -->|"No"| Claim
    Claim --> Refused
    Refused -->|"Yes"| ProbeLimit
    Refused -->|"No"| Settle
    Settle --> BelowFloor
    BelowFloor -->|"Yes"| Reject
    Reject --> ErrorResponse
    BelowFloor -->|"No"| CreateBooking
    CreateBooking --> Conflict
    Conflict -->|"Yes"| ProbeFlag
    ProbeFlag --> ErrorResponse
    Conflict -->|"No"| ProbeFlag
    ProbeFlag --> Agree
```

**Diagram sources **
- [negotiation_offer.ex:193-215](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L193-L215)
- [negotiation_offer.ex:282-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L282-L354)
- [negotiation_offer.ex:347-389](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L389)
- [negotiation_offer.ex:513-613](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L513-L613)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Detailed Component Analysis

### Arguments, Validation, and Input Semantics
`submit_offer/6` accepts positional arguments and converts them into a named map before running the Ash action. The action arguments are:

| Argument | Type | Nil Allowed | Constraints or Validations | Notes |
|---|---|---:|---|---|
| `facility_id` | UUID | No | None beyond type | Identifies the negotiating facility |
| `start_time` | UTC datetime with microsecond precision | No | Greater than `TimeWindow.now/0` | Must be in the future |
| `start_time` | UTC datetime with microsecond precision | No | Less than or equal to `TimeWindow.latest_start/0` | Must be within 365 days |
| `hours` | Integer | No | Minimum `1`, maximum `720` | Maximum daily capacity per attempt |
| `max_budget` | Decimal | No | Minimum `0` | Upper bound on total cost |
| `caller_fingerprint` | String | No | Trimmed, non-blank, minimum length `1`, maximum length `255` | Lowercased during processing but validated after trimming |
| `include_flexible_cancellation` | Boolean | No | Default `false` | Requests flexible 24-hour policy when offered |

Two runtime validations use remote function captures so they evaluate against the live clock rather than compiled timestamps. `TimeWindow.now/0` returns the current UTC instant, and `TimeWindow.latest_start/0` adds 365 days of seconds to that value. A past time produces a clean `Ash.Error.Invalid` with "must be in the future"; a start more than 365 days away produces "must be within the next 365 days".

Invalid argument failures occur before duplicate checking and before any probe-budget claim. Consequently, malformed input does not consume the caller's three-attempt budget for the affected `(caller_fingerprint, facility_id)` pair.

**Section sources**
- [negotiation_offer.ex:151-201](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L151-L201)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [negotiation_offer_test.exs:551-599](file://test/ash_desk/negotiation_offer_test.exs#L551-L599)

### Deterministic Pricing Rules
Two quoting paths exist. The first is the standard non-refundable quote, which equals the facility's `listed_hourly_rate`. The second is the flexible 24-hour quote, which multiplies `listed_hourly_rate` by `1 + cancellation_premium`. The flexible path is selected only when both `include_flexible_cancellation` is true and the facility's `cancellation_policy` is `flexible_24h`. Otherwise, the non-refundable quote applies regardless of the flag.

#### Numeric Example 1: Non-Refundable Facility
Assume `listed_hourly_rate = 100` and `cancellation_premium = 0.10`, with `cancellation_policy = :non_refundable`.

| Condition | Applied rule | Public quote (hourly) | Effective floor (hourly) | Budget decision for `max_budget = 110` and `hours = 1` |
|---|---|---:|---:|---|
| `include_flexible_cancellation = false` | Non-refundable | 100 | 70 | Budget covers quote; agree at 100/hr, total 100 |
| `include_flexible_cancellation = true` | Still non-refundable because policy is `:non_refundable` | 100 | 70 | Budget still covers quote; cancel flag alone does not activate the premium |

#### Numeric Example 2: Flexible 24-Hour Facility
Assume `listed_hourly_rate = 100`, `cancellation_premium = 0.10`, and `cancellation_policy = :flexible_24h`.

| Condition | Quote | Public quote (hourly) | Effective floor (hourly) | Result for `max_budget = 80`, `hours = 1` |
|---|---|---:|---:|---|
| `include_flexible_cancellation = false` | Non-refundable | 100 | 70 | 80 is above base floor 70 but below quote 100; agree at budget-derived 80/hr |
| `include_flexible_cancellation = true` | Flexible 24-hour | 110 | 77 | 80 exceeds flexible floor 77; agree at budget-derived 80/hr |
| Flexible request, `max_budget = 76`, `hours = 1` | Flexible 24-hour | 110 | 77 | 76 < 77; reject with "budget_not_accepted" |

The floor comparison uses `max_budget / hours` versus the facility's `min_acceptable_rate` multiplied by the same `1 + cancellation_premium` factor used for the public quote. Critically:

- The floor is computed only internally.
- It is never part of any returned structure.
- It is never shown in `:rejected` messages.
- It never becomes the agreed hourly rate.
- If the caller fails the floor check, the public quote is also never presented.

#### Agreed Rate Rule
When the caller's budget covers the full public quote, `agreed_rate` equals that public quote and `total_price = agreed_rate × hours`. When the caller's budget is lower, `agreed_rate` is `max_budget ÷ hours` rounded down to two decimal places; `total_price` is again the product of that agreed hourly rate and requested hours.

**Section sources**
- [negotiation_offer.ex:8-15](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L8-L15)
- [negotiation_offer.ex:513-598](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L513-L598)
- [negotiation_offer_test.exs:89-199](file://test/ash_desk/negotiation_offer_test.exs#L89-L199)
- [facility.ex:116-147](file://lib/ash_desk/booking_domain/facility.ex#L116-L147)

### Outcomes and Return Structures
There are four success outcomes and four error outcomes. Every success path returns an Elixir map wrapped in `{:ok, ...}`; every failure returns either another success map carrying rejection metadata or an `{:error, %Ash.Error.Invalid{}}` tuple.

#### Success Outcomes
| Outcome | Shape | Behavior |
|---|---|---|
| Agreement | `{:ok, %{status: :agreed, agreed_rate, agreed_rate_unit: :hourly, hours, total_price, cancellation_policy, expires_at, booking_id, status_url}}` | Creates a pending `Booking` and records the negotiated outcome |
| Rejection: budget not accepted | `{:ok, %{status: :rejected, reason: "budget_not_accepted", message}}` | Records a rejected attempt without creating a booking |
| Rejection: offer limit reached | `{:ok, %{status: :rejected, reason: "offer_limit_reached", message}}` | Declares the call spent its probe budget |
| Invalid arguments or other validation failures | `{:error, %Ash.Error.Invalid{}}` | No probe record is created before the input is rejected |

The canonical generic strings used by the resource are:

| Constant | Value | Used By |
|---|---|---|
| `@rejection_message` | "The proposed budget was not accepted for this request." | Budget-not-accepted rejection |
| `@probe_limit_reason` | `"offer_limit_reached"` | Probe-budget exhaustion reason |
| `@probe_limit_message` | "Too many offer attempts for this facility. Try again later." | Probe-budget exhaustion response |
| `@duplicate_message` | "An offer for these slot parameters has already been submitted by this caller." | Duplicate attempt error |
| `@conflict_message` | "That time slot is already booked for this facility." | Booking contention error |

The agreement response must expose `status`, `agreed_rate`, `total_price`, `cancellation_policy`, `expires_at`, and `status_url`. Test evidence also confirms the presence of `agreed_rate_unit`, `hours`, and `booking_id` in the returned map. The status URL is `/api/bookings/{booking_id}/status`.

#### Failure Outcomes
| Cause | Result |
|---|---|
| Same caller–facility–start-time–hours attempt already exists | `{:error, %Ash.Error.Invalid{...}}` containing `@duplicate_message` |
| Unknown facility UUID | `{:error, %Ash.Error.Query.NotFound{...}}` raised while resolving the facility |
| Invalid argument values or illegal `start_time` | `{:error, %Ash.Error.Invalid{}}` from Ash input validation |
| Another booking occupies the overlapping slot | `{:error, %Ash.Error.Invalid{...}}` containing `@conflict_message` |

Duplicate and conflict errors are intentionally stripped of database-specific detail. Their messages do not contain constraint names, exclusion-violation codes, schema references, or facility floor values.

**Section sources**
- [negotiation_offer.ex:16-47](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L16-L47)
- [negotiation_offer.ex:156-191](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L156-L191)
- [negotiation_offer.ex:282-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L282-L354)
- [negotiation_offer_test.exs:222-373](file://test/ash_desk/negotiation_offer_test.exs#L222-L373)

### Anti-Probing Rolling Budget
The probe counter is keyed by the normalized `(caller_fingerprint, facility_id)` pair. Within the most recent 86,400 seconds, at most three probe-consuming outcomes may be recorded.

An outcome consumes budget when it is:

1. A rejected offer because the budget fell below the effective floor.
2. A booking conflict outcome.
3. An agreement whose `agreed_rate` is strictly below the applicable public quote.

A rejected offer is always recorded immediately after the conditional claim succeeds. An agreement or conflict is recorded after `record_outcome/5` updates the previously inserted attempt row. An agreement at or above the public quote sets `counts_as_probe = false`, so it does not reduce the remaining budget.

Once the budget reaches zero, subsequent calls are refused with the generic "offer_limit_reached" response. This refusal is independent of `start_time`, `hours`, or `include_flexible_cancellation`, unless a duplicate identity check short-circuits the request earlier. Invalid input consumes no budget because input validation fails before the conditional claim executes.

#### Atomic Claim Path
Each eligible request performs one conditional statement:

```sql
INSERT INTO negotiation_offers
  (facility_id, start_time, hours, max_budget, caller_fingerprint,
   include_flexible_cancellation, outcome, counts_as_probe)
SELECT ...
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

Parameters include the dumped facility UUID, naive start time, duration, stringified budget, normalized fingerprint, flexible-flag default, rolling window start, and the probe budget constant `3`. Only one row can win even under concurrency for the same `(fingerprint, facility_id)` combination.

The entire statement executes inside a `Repo.transaction` block holding a Postgres transaction-scoped advisory lock obtained with `pg_advisory_xact_lock(hashtextextended($1, 0))`, where `$1` is the string `caller_fingerprint:facility_id`. This prevents multiple connections from racing on the same pair while still allowing unrelated fingerprints or facilities to proceed independently.

Provisional counting is therefore intentional. Every successful claim begins with `counts_as_probe = true`. After successful settlement, agreements at or above the public quote update the row to `counts_as_probe = false`.

#### Unique Identity Constraint
Before the probe budget is consulted, `check_duplicate/1` searches for an existing row matching `caller_fingerprint`, `facility_id`, `start_time`, and `hours`. The corresponding identity is named `unique_offer_attempt` and deliberately excludes `include_flexible_cancellation`. This ensures that changing the cancellation flag cannot be used to probe around the one-attempt-per-slot invariant.

If the uniqueness constraint fires directly through the resource layer, a `Postgrex.Error.unique_violation` is caught and converted to `@duplicate_message`. The advisory-lock claim path also detects `unique_violation` and normalizes it into the same generic error.

#### Residual Risk Note
The design protects probing only through fingerprints. Fingersprints can be rotated because there is no edge-level IP or session rate limiting in scope. A caller can generate new fingerprints, obtain a fresh facility ID, or continue until the 365-day booking window itself prevents abuse. The codebase documents this residual risk explicitly rather than pretending to provide transport-level protection.

**Section sources**
- [negotiation_offer.ex:347-444](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L444)
- [negotiation_offer.ex:282-354](file://lib/ash_desk/booking_domain/negotiation_offer_ex#L282-L354)
- [negotiation_offer_test.exs:375-511](file://test/ash_desk/negotiation_offer_test.exs#L375-L511)

### JSON API Registration and Payloads
The resource registers:

- JSON API resource type: `negotiation_offer`
- Route: `route :post, "/negotiations", :submit_offer`
- Action: `submit_offer`
- Authorization: the action allows all actors, whereas `read`, `create`, and `update` are restricted to admin actors

Phoenix forwards `POST /api/*` requests through the API scope into `AshJsonApiRouter`, making the endpoint reachable as `POST /api/negotiations`.

#### Representative Agreement Request
| Field | Example |
|---|---|
| `facility_id` | Existing facility UUID |
| `start_time` | UTC datetime at least 1 hour ahead and within 365 days |
| `hours` | `2` |
| `max_budget` | `"250.00"` |
| `caller_fingerprint` | `"Agent-A"` → normalized to `"agent-a"` |
| `include_flexible_cancellation` | `false` |

Expected response when the facility offers `:non_refundable` and the budget covers the published rate:

| Response field | Meaning |
|---|---|
| `status` | `:agreed` |
| `agreed_rate` | Published hourly rate |
| `agreed_rate_unit` | `:hourly` |
| `hours` | Requested hours |
| `total_price` | Hourly rate multiplied by hours |
| `cancellation_policy` | Original facility cancellation policy |
| `expires_at` | Current time plus 600 seconds |
| `booking_id` | Newly created pending booking |
| `status_url` | `/api/bookings/{booking_id}/status` |

#### Representative Rejection Request
| Field | Example |
|---|---|
| `facility_id` | Existing facility UUID |
| `start_time` | Valid future slot |
| `hours` | `1` |
| `max_budget` | Below the effective floor |
| `caller_fingerprint` | `"prober-one"` |
| `include_flexible_cancellation` | `true` for a `:flexible_24h` facility |

Expected rejection payload:

| Response field | Expected value |
|---|---|
| `status` | `:rejected` |
| `reason` | `"budget_not_accepted"` |
| `message` | Generic rejection message with no floor reference |

After probe exhaustion, the response retains only `status`, `reason`, and `message`:

| Response field | Expected value |
|---|---|
| `status` | `:rejected` |
| `reason` | `"offer_limit_reached"` |
| `message` | Generic probe-limit message |

**Section sources**
- [negotiation_offer.ex:108-149](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L108-L149)
- [negotiation_offer.ex:156-191](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L156-L191)
- [router.ex:26-37](file://lib/ash_desk_web/router.ex#L26-L37)
- [negotiation_offer_test.exs:14-63](file://test/ash_desk/negotiation_offer_test.exs#L14-L63)
- [negotiation_offer_test.exs:375-511](file://test/ash_desk/negotiation_offer_test.exs#L375-L511)

### Relationship with Facility and Pending Booking
The resource reads only six facility attributes:

- `id`
- `listed_hourly_rate`
- `cancellation_policy`
- `cancellation_premium`
- `min_acceptable_rate`

It does not select all facility columns. Although the resource defines a `belongs_to :facility` relationship, settlement currently reuses data already captured in memory. The important architectural implication is that the actual booking creation occurs in a separate `Booking` resource, using the calculated `agreed_hourly_rate`, `total_price`, computed `end_time`, cancellation policy, caller fingerprint, and TTL-based expiry timestamp.

After settlement, tests verify that the resulting booking has:

| Property | Required behavior |
|---|---|
| `status` | `:pending` |
| `facility_id` | Matches the requesting facility |
| `start_time` | Matches the validated `start_time` |
| `end_time` | Exactly `start_time + hours × 3600 seconds` |
| `hours` | Matches the requested hours |
| `agreed_hourly_rate` | Matches `agreed_rate` |
| `total_price` | Matches `total_price` |
| `cancellation_policy` | Matches the selected policy |
| `expires_at` | Matches the agreement response |
| `caller_fingerprint` | Normalized fingerprint |

The `end_time` is computed once in `settle/3` from `start_time` and integer seconds conversion, so the produced booking end remains consistent with the agreed hourly rate and duration.

**Section sources**
- [negotiation_offer.ex:303-324](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L303-L324)
- [negotiation_offer.ex:540-598](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L540-L598)
- [negotiation_offer_test.exs:89-144](file://test/ash_desk/negotiation_offer_test.exs#L89-L144)

### Counts-as-Probe Column
Migration `20261219093135_add_counts_as_probe.exs` alters the `negotiation_offers` table by adding a non-null boolean column named `counts_as_probe` with default `true`. Its purpose is to identify which historical attempts reduced the caller's remaining probe budget.

The column participates in three key decisions:

1. The `INSERT ... SELECT` statement counts only rows where `counts_as_probe = true` and `inserted_at >= window_start`.
2. New attempts are provisionally marked as probes.
3. Agreements at or above the public quote settle the row by setting `counts_as_probe = false`.

Reverting migration removes the column via `remove :counts_as_probe`, so application and database remain coordinated through the resource snapshot.

**Section sources**
- [20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [negotiation_offer.ex:124-138](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L124-L138)
- [negotiation_offer.ex:347-389](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L389)
- [negotiation_offer.ex:602-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L602-L618)

## Dependency Analysis

```mermaid
classDiagram
    class NegotiationOffer {
        +submit_offer(facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation)
        -perform_submit_offer(input)
        -fetch_facility(id)
        -check_duplicate(args)
        -claim_attempt(args)
        -settle(offer, facility, args)
        -agreed_rate(max_budget, hours, public_hourly_rate)
        -record_outcome(offer, outcome, rate, booking_id, probe_flag)
    }

    class Facility {
        +listed_hourly_rate
        +cancellation_policy
        +cancellation_premium
        +min_acceptable_rate
        -read_floor()
    }

    class TimeWindow {
        +now()
        +latest_start()
    }

    class Booking {
        +start_time
        +end_time
        +agreed_hourly_rate
        +total_price
        +expires_at
        +status
        +cancellation_policy
        +caller_fingerprint
    }

    NegotiationOffer --> Facility : "reads quoted pricing"
    NegotiationOffer --> TimeWindow : "validates start_time"
    NegotiationOffer --> Booking : "creates pending booking"
```

**Diagram sources **
- [negotiation_offer.ex:255-278](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L255-L278)
- [negotiation_offer.ex:303-324](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L303-L324)
- [negotiation_offer.ex:513-613](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L513-L613)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

The dependency direction is intentionally narrow. `NegotiationOffer` depends on `Facility` only for pricing attributes and on `Booking` only as a downstream settlement target. `TimeWindow` has no application dependencies and acts as a stable clock boundary.

**Section sources**
- [negotiation_offer.ex:255-278](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L255-L278)
- [facility.ex:32-56](file://lib/ash_desk/booking_domain/facility.ex#L32-L56)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Performance Considerations
Several behaviors affect throughput and correctness under load:

| Concern | Mechanism | Effect |
|---|---|---|
| Row claim contention | Conditional `INSERT ... SELECT` | Guarantees at most one claim per `(fingerprint, facility_id)` even if multiple callers issue identical slot parameters |
| Multi-statement race isolation | Transaction-scoped advisory lock | Prevents concurrent connections from bypassing the budget count across different SQL statements |
| Window scan cost | Count over `negotiation_offers` filtered by fingerprint, facility, `counts_as_probe = true`, and a timestamp range | Requires an index on those columns for production traffic |
| Facilitator selection overhead | Explicit attribute projection | Avoids loading unnecessary facility fields |
| Decimal arithmetic | Precise multiplication and division | Ensures rate rounding behaves deterministically rather than depending on floating-point representation |
| Expiration tracking | Fixed `@offer_ttl_seconds = 600` | Allows consumers to poll status while keeping negotiation state short-lived |

For high-volume deployments, add database support for the probe-counting query. Without such indexing, every claim could perform a sequential count over recent negotiation attempts. Advisory locks serialize only the conflicting key; unrelated callers proceed concurrently.

**Section sources**
- [negotiation_offer.ex:347-389](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L347-L389)
- [negotiation_offer.ex:303-324](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L303-L324)
- [negotiation_offer.ex:151-161](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L151-L161)

## Troubleshooting Guide

### Probe-Budget Exhaustion
**Symptom:** Repeated requests return `{:ok, %{status: :rejected, reason: "offer_limit_reached", message: ...}}`.

**Diagnosis:**
1. Confirm the fingerprint and facility are unchanged between calls.
2. Check how many rejected or below-quote attempts were recorded within the last 86,400 seconds.
3. Verify the existing rows show `counts_as_probe = true`.
4. Remember that agreeing at or above the public quote does not reduce the budget.
5. Changing `hours` or `include_flexible_cancellation` does not escape the limit; only waiting for the oldest counted row to age out helps.

The limit resets naturally when the rolling window slides past each counted attempt. It does not depend on the exact `start_time` supplied after exhaustion.

### Duplicate-Slot Errors
**Symptom:** `{:error, %Ash.Error.Invalid{...}}` whose message contains the duplicate message instead of a new offer.

**Diagnosis:**
1. Inspect existing rows for the normalized fingerprint, facility, start time, and hours.
2. Do not assume that toggling `include_flexible_cancellation` changes identity; that field is excluded from the unique offer attempt identity.
3. Be aware that the duplicate check runs before the probe budget, so repeated attempts after lockout still surface the duplicate error.
4. For PostgreSQL uniqueness violations routed through the resource action, the adapter error is converted into the same generic message.

### Budget Rounding to Cents
**Symptom:** Discrepancy between expected total and displayed amount when the budget is lower than the public quote.

**Explanation:**
`agreed_rate` divides `max_budget` by `hours` and rounds *down* to two decimals before multiplying by hours. Rounding down means the final `total_price` can be slightly less than the caller's original `max_budget`. This is deliberate and documented by the implementation; it avoids charging the caller above their budget while preserving deterministic cents alignment.

Testing verifies that single-hour budgets such as `80.00` produce an `agreed_rate` of exactly `80`, while multi-hour examples round correctly and produce the corresponding lower or equal total.

### End-Time Consistency After Settlement
**Symptom:** A confirmed booking's `end_time` does not match `start_time + hours`.

**Verification steps:**
1. Confirm that `start_time` is valid and not altered between submission and settlement.
2. Confirm that `hours` is treated consistently as an integer in both scheduling and end-time calculation.
3. Ensure the settlement path recalculates `end_time` as `start_time + hours × 3600 seconds`.
4. Check that the booking store reflects the same `end_time` and `hours` shown in the agreement response.

The resource performs the calculation in one place, so inconsistent end times usually indicate downstream mutation rather than the arbiter itself.

### Contention Under Concurrent Submissions
**Symptom:** Two simultaneous negotiations compete for the same facility or one caller races multiple attempts.

**Behavior to expect:**
- One caller–facility pair is serialized by the advisory lock.
- Only one attempt row is claimed for the winning connection within the rolling window.
- Other connections receive the probe-limit refusal instead of additional rows.
- If two bookings attempt the same slot, the first wins; the second receives the conflict error.
- Duplicates for identical slot parameters are detected before the budget and always raise the duplicate error.

If contention produces unexpected failures, inspect advisory-lock conflicts, transaction rollback behavior, and whether a missing database index causes the count query to exceed timeouts.

**Section sources**
- [negotiation_offer_test.exs:222-373](file://test/ash_desk/negotiation_offer_test.exs#L222-L373)
- [negotiation_offer_test.exs:375-511](file://test/ash_desk/negotiation_offer_test.exs#L375-L511)
- [negotiation_offer_test.exs:551-599](file://test/ash_desk/negotiation_offer_test.exs#L551-L599)
- [negotiation_offer.ex:326-444](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L326-L444)
- [negotiation_offer.ex:569-613](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L569-L613)

## Conclusion
The Negotiation Offer resource provides a transparent, LLM-free negotiation boundary. Clients submit a bounded offer; the arbiter applies fixed pricing rules, enforces privacy-preserving floor comparisons, prevents rapid probing through an atomic budget-and-identity mechanism, and settles only into deterministic agreements or generic rejections.

Its strongest properties are determinism, privacy of the minimum acceptable rate, defensive duplication checks, and precise budget rounding. Its main operational responsibilities fall to operators who should index the probe-counting query, treat fingerprints as durable identities, monitor advisory-lock contention, and remember that fingerprint rotation remains a residual capability outside this scope.