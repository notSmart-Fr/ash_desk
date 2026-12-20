# Resource: Negotiation Offers (`negotiation_offer`)

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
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
The `negotiation_offer` resource implements a deterministic negotiation arbiter for booking facilities. It exposes both a JsonApi-backed standard CRUD surface and a special POST route that drives the negotiation flow described below. The module declares its own JsonApi configuration, registers itself as a resource of `AshDesk.BookingDomain`, and wires a `:post, "/negotiations"` action named `submit_offer` — which is mapped by AshJsonApi to `/api/json/negotiation_offers`. Because the same resource also defines default `read`, `create`, and `update` actions, an equivalent `/api` namespace is served automatically by the router.

This document focuses on the endpoints exposed through that JsonApi surface and, most importantly, on the contract of `POST /api/json/negotiation_offers` via `:submit_offer`, including every documented return value, the deterministic pricing logic, probe budget behavior, concurrency guarantees, and downstream side effects.

**Section sources**
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Project Structure
The resource lives under the `BookingDomain` domain and is registered alongside `Facility` and `Booking`:

- `lib/ash_desk/booking_domain/negotiation_offer.ex` — the resource module, JSON:API config, arguments, policies, attributes, identities, and the implementation functions.
- `lib/ash_desk/booking_domain.ex` — the domain that enables the `AshJsonApi.Domain` extension and registers the resource (plus policy defaults).
- `lib/ash_desk_web/ash_json_api_router.ex` — mounts the JsonApi router over `AshDesk.BookingDomain`, which produces `/api/json/*` and `/api/*` paths.

```mermaid
graph TB
  Router["AshJsonApiRouter<br/>mounts domains"] --> Domain["BookingDomain<br/>resource register"]
  Domain --> Offer["NegotiationOffer resource"]
  Domain --> Facility["Facility resource"]
  Domain --> Booking["Booking resource"]
  Offer --> Postgres["PostgreSQL table<br/>negotiation_offers"]
  Offer --> FacilityRel["belongs_to :facility"]
```

**Diagram sources**
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [booking_domain.ex:17-31](file://lib/ash_desk/booking_domain.ex#L17-L31)
- [negotiation_offer.ex:120-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L120-L140)

**Section sources**
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain/ex#L1-L32)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Core Components
The `negotiation_offer` resource combines several concerns:

- **JsonApi declaration**: sets `type "negotiation_offer"`, maps `route :post, "/negotiations", :submit_offer`, and declares `postgres` table `negotiation_offers`.
- **Action `submit_offer`**: accepts a map-shaped argument set (`:map`) with validated input fields.
- **Default actions**: `read :read` (primary), `create :create` (primary), `update :update` (primary), each with explicit `accept` lists.
- **Policies**: `submit_offer` is always authorized; `read` and `[create, update]` require an actor attribute `admin == true`.
- **Identity**: a unique constraint over `(caller_fingerprint, facility_id, start_time, hours)` enforces duplicate detection.
- **Implementation helpers**: `perform_submit_offer/1`, `fetch_facility/1`, `check_duplicate/1`, `claim_attempt/1`, `settle/3`, `agreed_rate/3`, `record_outcome/5`, and fingerprint normalization.

Key constants:
- `@offer_ttl_seconds = 600`
- `@probe_budget = 3`
- `@probe_window_seconds = 86_400` (24 hours)
- `@rejection_message`, `@probe_limit_reason`, `@probe_limit_message`, `@duplicate_message`, `@conflict_message`

**Section sources**
- [negotiation_offer.ex:120-230](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L120-L230)
- [negotiation_offer.ex:231-300](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L231-L300)
- [negotiation_offer.ex:300-380](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L380)

## Architecture Overview
The negotiation flow proceeds through a well-defined sequence: validation → facility resolution → duplicate check → atomic claim → settlement → downstream booking creation.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant JsonApi as "AshJsonApi Router"
    participant Action as ":submit_offer action"
    participant Impl as "perform_submit_offer"
    participant Claim as "claim_attempt"
    participant DB as "PostgreSQL"
    participant Settle as "settle"
    participant Booking as "Booking resource"

    Client->>JsonApi: POST /api/json/negotiation_offers
    JsonApi->>Action: run submit_offer(map)
    Action->>Impl: perform_submit_offer(args)
    Impl->>Impl: normalize_fingerprint
    Impl->>DB: read Facility by id
    Impl->>Impl: check_duplicate()
    Impl->>Claim: claim_attempt(args)
    Claim->>DB: advisory_xact_lock + conditional INSERT ... SELECT
    DB-->>Claim: offer id or empty
    Claim-->>Impl: {:claimed, id} or :refused
    Impl->>Settle: settle(offer, facility, args)
    Settle->>Booking: create booking record
    Booking-->>Settle: {:ok, booking} or error
    Settle-->>Action: outcome payload
    Action-->>JsonApi: ok result
    JsonApi-->>Client: JSON response
```

**Diagram sources**
- [negotiation_offer.ex:200-210](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L200-L210)
- [negotiation_offer.ex:380-470](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L380-L470)
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)

## Detailed Component Analysis

### Endpoint Reference

The following endpoints are exposed by this resource's JsonApi configuration.

| Method | Path | Purpose | Returns |
| --- | --- | --- | --- |
| GET | `/api/json/negotiation_offers` | List offers via the primary `read` action | `{:ok, results}` from the default read query |
| GET | `/api/negotiation_offers` | Same list endpoint under the `/api` namespace | Equivalent to the `/api/json` variant |
| POST | `/api/json/negotiation_offers` | Either the `:submit_offer` route OR the default `create` action | Varies — see below |
| POST | `/api/negotiation_offers` | Same as above under `/api` namespace | Equivalent to the `/api/json` variant |
| PUT/PATCH | `/api/json/negotiation_offers/:id` | Update a negotiation offer via the `:update` action | Updated offer payload |
| PUT/PATCH | `/api/negotiation_offers/:id` | Same update endpoint under `/api` namespace | Equivalent to the `/api/json` variant |

Notes:
- The `:submit_offer` route is explicitly mapped as `route :post, "/negotiations", :submit_offer`, so a direct POST to `/api/json/negotiations` targets the `submit_offer` action. However, the module also registers a default `create :create` action, meaning a generic `POST /api/json/negotiation_offers` can match the default `create` action path on some dispatch paths; callers should use the documented routes precisely.
- Authorization: `submit_offer` is always authorized (`authorize_if always()`). `read` and `[create, update]` require `actor.admin == true`.

**Section sources**
- [negotiation_offer.ex:145-190](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L145-L190)
- [negotiation_offer.ex:191-230](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L191-L230)
- [booking_domain.ex:9-12](file://lib/ash_desk/booking_domain.ex#L9-L12)

### POST `submit_offer` Contract

**Request format**: A JSON body containing the map-shaped arguments declared on `action :submit_offer, :map`.

#### Argument Schema

| Argument | Type | Required | Constraints / Notes |
| --- | --- | --- | --- |
| `facility_id` | uuid | Yes | Identifies the target facility |
| `start_time` | utc_datetime_usec | Yes | Must be strictly greater than `now`; must be within the next 365 days |
| `hours` | integer | Yes | `min: 1`, `max: 720` |
| `max_budget` | decimal | Yes | `min: 0` |
| `caller_fingerprint` | string | Yes | `trim?: true`, `allow_empty?: false`, `min_length: 1`, `max_length: 255`. Trimmed and lowercased internally, producing a canonical caller id |
| `include_flexible_cancellation` | boolean | No (defaults `false`) | When `true` and the facility offers flexible cancellation, the flexible quote applies |

#### Validation Rules
- `start_time` must be strictly greater than the current UTC time (`&TimeWindow.now/0`).
- `start_time` must be less than or equal to `&TimeWindow.latest_start/0` (365 days into the future).
- Arguments failing these rules produce a `{:error, %Ash.Error.Invalid{}}` response.

#### Return Values
Every successful flow returns a map-shaped tuple as documented:

- **Agreed offer**:
  ```elixir
  {:ok, %{status: :agreed, agreed_rate: hourly_rate, total_price: total, cancellation_policy: policy, expires_at: dt, status_url: url}}
  ```
  A `:pending` booking is created for the slot, and `booking_id` plus `status_url` are included.

- **Budget rejected**:
  ```elixir
  {:ok, %{status: :rejected, reason: "budget_not_accepted", message: "..."}}
  ```
  The attempt is recorded; the response is generic and reveals nothing about the floor rate.

- **Probe limit reached**:
  ```elixir
  {:ok, %{status: :rejected, reason: "offer_limit_reached", message: "Too many offer attempts for this facility. Try again later."}}
  ```
  The caller already spent the probe budget for this facility inside the rolling window; no attempt row or booking is created and the response is generic.

- **Error**:
  ```elixir
  {:error, %Ash.Error.Invalid{}}
  ```
  Returned when the caller already submitted an offer for the same slot parameters (anti-probing, enforced by a unique identity), when the facility does not exist, when the arguments are invalid, or when the slot is already booked. Slot conflicts return a clean generic message that never exposes database constraint details.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:191-230](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L191-L230)

### JsonApi-Driven `create` and `update` Actions

Beyond the special `submit_offer` route, the resource exposes standard JsonApi endpoints driven by its default `create` and `update` actions.

#### `create :create` Accept List
- `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation`, `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe`

These fields may be supplied when creating an offer through the default `create` action path.

#### `update :update` Accept List
- `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe`

Only these four fields are writable via the update action.

#### Request/Response Summary

| Route | Method | Accepts | Notes |
| --- | --- | --- | --- |
| `/api/json/negotiation_offers` | POST | Default `create` accept list (or `submit_offer` via `/negotiations`) | Use `/negotiations` for the negotiation flow |
| `/api/negotiation_offers` | POST | Same as above | `/api` namespace equivalent |
| `/api/json/negotiation_offers/:id` | PUT/PATCH | `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe` | Partial update only |
| `/api/negotiation_offers/:id` | PUT/PATCH | Same as above | `/api` namespace equivalent |

Authorization requires `actor.admin == true` for both `create` and `update`.

**Section sources**
- [negotiation_offer.ex:145-165](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L145-L165)
- [negotiation_offer.ex:165-175](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L165-L175)
- [booking_domain.ex:9-12](file://lib/ash_desk/booking_domain/ex#L9-L12)

### Deterministic Pricing Logic

Pricing is fully deterministic with no LLM involvement. Two quote tiers apply:

- **Non-refundable quote** equals `facility.listed_hourly_rate`.
- **Flexible 24-hour quote** equals `facility.listed_hourly_rate * (1 + facility.cancellation_premium)`, but is only considered when the facility offers `:flexible_24h`; otherwise the non-refundable quote is used.

The hidden minimum derived from `min_acceptable_rate` (with the same premium multiplier) is compared against `max_budget / hours`, but is **never surfaced, quoted, or mentioned in any error message**.

**Agreed rate rule**:
- If `max_budget` covers the public quote, the agreed hourly rate is the public quote.
- Otherwise it is `floor(max_budget / hours)` rounded down to cents, derived only from the caller's own budget.
- `total_price = agreed_rate * hours`.

```mermaid
flowchart TD
    Start(["Settle Called"]) --> Policy{"include_flexible_cancellation<br/>and facility offers flexible_24h?"}
    Policy -->|Yes| FlexQuote["public_hourly_rate = listed * (1 + premium)<br/>policy = :flexible_24h"]
    Policy -->|No| NonRef["public_hourly_rate = listed<br/>policy = :non_refundable"]
    FlexQuote --> Compare{"max_budget >= min_total?"}
    NonRef --> Compare
    Compare -->|No| Reject["Record :rejected<br/>return reason: budget_not_accepted"]
    Compare -->|Yes| RateCalc{"max_budget >= public_quote_total?"}
    RateCalc -->|Yes| PublicRate["agreed_hourly_rate = public_hourly_rate"]
    RateCalc -->|No| BudgetRate["agreed_hourly_rate = floor(max_budget / hours)"]
    PublicRate --> Price["total_price = agreed_rate * hours"]
    BudgetRate --> Price
    Price --> Booking["Create Booking (:pending)"]
    Booking --> ProbeCheck{"rate < public_quote?"}
    ProbeCheck -->|Yes| RecordProbe["record_outcome(:agreed, probe=true)"]
    ProbeCheck -->|No| RecordFree["record_outcome(:agreed, probe=false)"]
    RecordProbe --> Response(["Return {:ok, %{status: :agreed, ...}}"])
    RecordFree --> Response
    Reject --> End([Exit])
```

**Diagram sources**
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)

### Rolling Probe Budget

The anti-probing budget is per `(caller_fingerprint, facility_id)` pair: at most three **probe-consuming outcomes** are counted within a rolling 24-hour window. An outcome consumes budget when it is `:rejected`, `:conflict`, or `:agreed` at an hourly rate **below** the applicable public quote (`listed_hourly_rate`, including the flexible-cancellation premium when that policy is requested and offered). Agreed offers at or above the public quote reveal nothing and do not consume budget.

Once the budget is spent, further `submit_offer/6` calls for that caller and facility are refused regardless of `start_time`, `hours`, or `include_flexible_cancellation`; the refusal does not depend on the budget or the floor. Different fingerprints or facilities are unaffected; identical slot parameters still return the duplicate-attempt error (checked before the budget); invalid input consumes no budget.

Observed rejection reasons:
- `budget_not_accepted` — sanitized generic message, never reveals floor details.
- `offer_limit_reached` — documented exact message: `"Too many offer attempts for this facility. Try again later."`
- Duplicate-conflict cases — returned as `%Ash.Error.Invalid{}` with a generic message that never exposes database constraint details.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:500-535](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L500-L535)

### Concurrency Guarantee

Concurrent claims are enforced atomically: each attempt is inserted with a single conditional `INSERT ... SELECT ... WHERE (count of probe-consuming rows for this caller and facility in the window) < 3`, inside a transaction holding a transaction-scoped advisory lock keyed on `caller_fingerprint:facility_id`. Attempts are provisionally counted as probes; an agreed-at-or-above-quote outcome releases its probe flag after settlement. This keeps concurrent submissions from exceeding the budget.

A residual risk exists: a caller can rotate arbitrary fingerprints because there is no edge IP/session rate limiting in this scope (deferred).

```mermaid
flowchart TD
    Submit(["Submit Offer"]) --> Lock["Advisory xact lock<br/>hashtextextended(fingerprint:facility_id)"]
    Lock --> InsertSel["Conditional INSERT ... SELECT<br/>WHERE count(probe rows) < 3"]
    InsertSel --> Result{"Row inserted?"}
    Result -->|Yes| Claimed["Get row by id"]
    Result -->|No| Refuse["Return :refused"]
    Claimed --> Settle["settle(...)"]
    Settle --> Outcome{"outcome"}
    Outcome --> Probe["Counts as probe if accepted_below_public"]
    Outcome --> Free["Free if at_or_above_public"]
    Probe --> Done(["Done"])
    Free --> Done
    Refuse --> Done
```

**Diagram sources**
- [negotiation_offer.ex:110-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L110-L140)
- [negotiation_offer.ex:380-470](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L380-L470)

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:380-470](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L380-L470)

### Downstream `Booking` Creation

`submit_offer` may create a downstream `Booking` record with status `:pending`, carrying facility, slot timing, rates, cancellation policy, caller fingerprint, and expiry timestamp. The `Booking` record has its own validations. Failures propagate back without leaking database detail: a booking conflict is detected by checking for PostgreSQL exclusion violations (including the `bookings_no_overlap` constraint), and `{:error, conflict_error()}` is returned with a generic message. Invalid input errors also surface as `%Ash.Error.Invalid{}` without exposing database constraint names.

**Section sources**
- [negotiation_offer.ex:560-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L560-L618)
- [negotiation_offer.ex:480-540](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L480-L540)

### CURL-Style Examples

Below are illustrative cURL-style requests matching the documented contracts. Replace placeholders with real values.

- **Agreed offer**
  ```bash
  curl -X POST /api/json/negotiations \
    -H "Content-Type: application/json" \
    -d '{"facility_id":"<uuid>","start_time":"2026-12-20T10:00:00Z","hours":2,"max_budget":200,"caller_fingerprint":"agent-alpha","include_flexible_cancellation":false}'
  ```

- **Budget-not-accepted rejection**
  ```bash
  curl -X POST /api/json/negotiations \
    -H "Content-Type: application/json" \
    -d '{"facility_id":"<uuid>","start_time":"2026-12-20T10:00:00Z","hours":2,"max_budget":10,"caller_fingerprint":"agent-beta","include_flexible_cancellation":false}'
  ```
  Expects `{:ok, %{status: :rejected, reason: "budget_not_accepted", message: "..."}}`.

- **Offer-limit-reached rejection**
  After exhausting the probe budget, subsequent requests receive:
  ```bash
  curl -X POST /api/json/negotiations \
    -H "Content-Type: application/json" \
    -d '{"facility_id":"<uuid>","start_time":"2026-12-21T10:00:00Z","hours":2,"max_budget":50,"caller_fingerprint":"agent-gamma","include_flexible_cancellation":false}'
  ```
  Expects `{:ok, %{status: :rejected, reason: "offer_limit_reached", message: "Too many offer attempts for this facility. Try again later."}}`.

- **Duplicate-slot conflict**
  Repeating the exact slot parameters (caller fingerprint, facility, start time, hours) yields `{:error, %Ash.Error.Invalid{}}` with a generic duplicate message.

**Idempotency and Retries**
- Retry semantics must treat the three possible states distinctly:
  - `:agreed` is terminal — the booking is created and confirmed; retrying is a no-op from the client perspective once the `:agreed` result is observed.
  - `:rejected` with `reason: "budget_not_accepted"` is final for that `max_budget`; retries will continue to fail unless `max_budget` or other inputs change.
  - `:rejected` with `reason: "offer_limit_reached"` indicates the 24-hour rolling window is exhausted; retries must wait out the window or rotate the fingerprint (bearing in mind the residual risk noted earlier).
- Because the unique identity is checked before the probe budget, repeated identical slot requests consistently return the duplicate error rather than consuming budget.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:380-470](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L380-L470)

## Dependency Analysis

The resource depends on:
- The `BookingDomain` domain (which enables the JsonApi extension and authorizes access).
- The `Facility` resource, fetched by `id` with selected columns (`id`, `listed_hourly_rate`, `cancellation_policy`, `cancellation_premium`, `min_acceptable_rate`).
- The `Booking` resource, created with `actor: %{admin: true}` during settlement.
- The PostgreSQL backend via `AshPostgres.DataLayer` and the custom `INSERT ... SELECT` claim SQL.

```mermaid
graph LR
  NO["NegotiationOffer"] --> D["BookingDomain"]
  NO --> F["Facility"]
  NO --> B["Booking"]
  NO --> PG["PostgreSQL"]
  D --> Router["AshJsonApi Router"]
  NO -->|"unique_offer_attempt"| Identity["Unique Identity<br/>fingerprint+facility+time+hours"]
```

**Diagram sources**
- [booking_domain.ex:17-31](file://lib/ash_desk/booking_domain.ex#L17-L31)
- [negotiation_offer.ex:110-140](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L110-L140)
- [negotiation_offer.ex:300-380](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L380)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain/ex#L1-L32)
- [negotiation_offer.ex:300-380](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L300-L380)

## Performance Considerations
- The claim operation is a single conditional `INSERT ... SELECT` inside a transaction scoped advisory lock, avoiding N+1 checks and keeping the budget check O(1) relative to the number of connection-level contenders while still being correct across shared sandbox connections in tests.
- Attribute constraints (`hours: 1..720`, `max_budget >= 0`, `caller_fingerprint` length and trim) reject bad input early, preventing unnecessary downstream work.
- The hidden minimum rate is computed but never returned, minimizing response size and leakage.
- The probe window is bounded (24 hours) and the maximum probe count is fixed at 3, ensuring the counting subquery remains small and predictable.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

Common issues and their mappings:

| Symptom | Likely Cause | Resolution |
| --- | --- | --- |
| `{:error, %Ash.Error.Invalid{}}` with a duplicate message | Same `(caller_fingerprint, facility_id, start_time, hours)` already submitted | Change inputs or wait; the error deliberately omits DB constraint details |
| `{:error, %Ash.Error.Invalid{}}` with a conflict message | Time slot already booked (`bookings_no_overlap` exclusion violation) | Choose a different slot |
| `{:ok, %{status: :rejected, reason: "budget_not_accepted"}}` | `max_budget` below the effective minimum total | Increase `max_budget` or reduce `hours` |
| `{:ok, %{status: :rejected, reason: "offer_limit_reached"}}` | Probe budget exhausted in the rolling 24h window | Wait out the window or rotate fingerprint (see residual risk) |
| `{:ok, %{status: :rejected, reason: "..."}}` with a generic message | Any rejection case where floor-rate details are intentionally hidden | Inspect `reason` only; messages sanitize internal state |

Diagnostic tips:
- Verify `start_time` falls in the future and within 365 days.
- Confirm `caller_fingerprint` is non-blank and ≤ 255 characters; it is trimmed and lowercased.
- Check that the facility exists; a missing facility returns a `NotFound`-style error wrapped in `{:error, %Ash.Error.Invalid{}}`.

**Section sources**
- [negotiation_offer.ex:1-120](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L120)
- [negotiation_offer.ex:480-540](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L480-L540)

## Conclusion
The `negotiation_offer` resource provides a secure, deterministic negotiation surface over the `BookingDomain`. Its POST route via `submit_offer` exposes a precise contract: validated map-shaped input, deterministic pricing based on the facility's published rates, a rolling 24-hour probe budget limited to three attempts per `(caller_fingerprint, facility_id)`, and an atomic concurrency guarantee backed by a transaction-scoped advisory lock and a conditional insert. It creates downstream `Booking` records with `:pending` status and sanitizes all error responses to avoid leaking internal rate floors or database constraint details. Callers should implement distinct handling for the documented outcomes and treat retries conservatively given the rolling budget and the documented residual fingerprint-rotation risk.

[No sources needed since this section summarizes without analyzing specific files]