# POST /negotiations Arbiter Endpoint (`submit_offer`)

<cite>
**Referenced Files in This Document **
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Endpoint Shapes and Route Mapping](#endpoint-shapes-and-route-mapping)
3. [Request Format](#request-format)
4. [Argument Validation Rules](#argument-validation-rules)
5. [Success Response](#success-response)
6. [Rejection and Error Responses](#rejection-and-error-responses)
7. [CURL Examples](#curl-examples)
8. [Downstream Booking Creation and Error Propagation](#downstream-booking-creation-and-error-propagation)
9. [Deterministic Pricing and Anti-Probing Semantics](#deterministic-pricing-and-anti-probing-semantics)
10. [Troubleshooting Guide](#troubleshooting-guide)

## Introduction

The `POST /negotiations` route is the public entry point for AshDesk's deterministic negotiation arbiter. It accepts a caller's offer for a facility time slot, compares the offer against that facility's published pricing, hidden floor rate, cancellation policy, and anti-probing budget rules, then either agrees to create a provisional booking or returns a generic rejection. The logic contains no LLM call and is fully deterministic.

The implementation lives in `NegotiationOffer`, an Ash resource configured with an inline `json_api.routes.do` block:

```elixir
json_api do
  type "negotiation_offer"

  routes do
    route :post, "/negotiations", :submit_offer
  end
end
```

That single line connects two URL shapes to the same action.

**Section sources**
- [negotiation_offer.ex:1-160](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L160)

## Endpoint Shapes and Route Mapping

| Public URL | Underlying path shape | Target | Method |
|---|---|---|---|
| `/api/json/negotiation_offers` | `/:resource_name` after `/api/json/` | `AshDesk.BookingDomain.NegotiationOffer.submit_offer` | `POST` |
| `/api/negotiations` | `/negotiations` under the default `/api` scope | Same action via `route :post, "/negotiations"` | `POST` |

### How the macro maps both URLs

1. `lib/ash_desk_web/router.ex` defines two `/api/*` scopes, each piped through `[:api]` and forwarding to `AshDeskWeb.AshJsonApiRouter`.
   - `/api/json` forwards `/` to the JSON API router.
   - `/api` also forwards `/` to the same JSON API router, so `/api/negotiations` is reachable without the `/json` segment.
2. `lib/ash_desk_web/ash_json_api_router.ex` creates a JSON API router for `AshDesk.BookingDomain`, where `NegotiationOffer` resides.
3. Inside `NegotiationOffer.json_api.do.routes`, the `route` macro registers `:submit_offer` at `/negotiations`.
4. For the longer URL, JSON API convention derives the resource name from the module path and pluralizes it to `negotiation_offers`. Therefore `/api/json/negotiation_offers` is also bound to `submit_offer`.

Both paths share the same request body schema and return values.

```mermaid
flowchart LR
    A["Client"] --> B["/api/json"]
    C["Client"] --> D["/api"]
    B --> E["AshJsonApiRouter"]
    D --> E
    E --> F["NegotiationOffer json_api routes"]
    F --> G["route post /negotiations submit_offer"]
    H["JSON API convention"] --> I["/api/json/negotiation_offers"]
    I --> F
    G --> J["submit_offer action"]
    F --> J
```

**Diagram sources**
- [router.ex:22-43](file://lib/ash_desk_web/router.ex#L22-L43)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:140-151](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L140-L151)

**Section sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:138-152](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L138-L152)

## Request Format

The endpoint accepts one JSON object at the top level of the POST body. Each key must correspond exactly to an action argument declared by `submit_offer`, which is declared with `:map` input and therefore reads those keys directly.

| Field | Input type | Required | Validation and constraints |
|---|---|---|---|
| `facility_id` | UUID string | Yes | Cannot be nil; must be a valid UUID associated with a facility. |
| `start_time` | UTC datetime with microsecond precision | Yes | Must be greater than the current UTC time and less than or equal to `now + 365 days`. |
| `hours` | Integer | Yes | `min: 1`, `max: 720`. Also validated downstream as a positive integer used to compute `end_time`. |
| `max_budget` | Numeric decimal value | Yes | `min: 0`; later compared against effective minimum total price and public quote totals. |
| `caller_fingerprint` | String | Yes | Trimmed before use; lowercased into canonical identity; cannot be empty; must be at least 1 character and at most 255 characters. |
| `include_flexible_cancellation` | Boolean | No; defaults to `false` | When `true`, only affects facilities whose cancellation policy is `flexible_24h`. Does not participate in duplicate-attempt deduplication. |

### Argument declaration summary

The action uses Ash argument declarations with explicit types and constraints rather than raw validation callbacks.

| Action argument | Ash type | Nil behavior | Key constraint |
|---|---|---|---|
| `facility_id` | `:uuid` | Forbidden | Required. |
| `start_time` | `:utc_datetime_usec` | Forbidden | Required. |
| `hours` | `:integer` | Forbidden | Range 1–720. |
| `max_budget` | `:decimal` | Forbidden | Non-negative. |
| `caller_fingerprint` | `:string` | Forbidden | Trimming enabled, empty strings rejected, length 1–255. |
| `include_flexible_cancellation` | `:boolean` | Forbidden at runtime because default is supplied | Default is `false`. |

Two remote-function validations are applied at runtime:

- `start_time` must be greater than `TimeWindow.now/0`.
- `start_time` must be less than or equal to `TimeWindow.latest_start/0`, which equals `now + 365 × 86400 seconds`.

The fingerprint is normalized before evaluation: binary inputs are trimmed and lowercased, while other inputs are passed through unchanged.

**Section sources**
- [negotiation_offer.ex:156-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L156-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Success Response

On agreement, the response wraps the result map in `{:ok, result}`. The success map is always constructed by the settlement step and contains:

| Key | Meaning | Derivation |
|---|---|---|
| `status` | Atom `:agreed` | Returned when the caller's budget meets the effective minimum and the booking is created. |
| `agreed_rate` | Decimal hourly rate | Public quote when `max_budget` covers it; otherwise `floor(max_budget / hours)` to cents. |
| `agreed_rate_unit` | Atom `:hourly` | Constant. |
| `total_price` | Decimal | `agreed_rate * hours`. |
| `cancellation_policy` | Atom `:non_refundable` or `:flexible_24h` | Flexible policy only when the flag is `true` and the facility supports it. |
| `expires_at` | Datetime | Current UTC time plus 600 seconds. |
| `booking_id` | UUID string | Identifier of the created provisional booking. |
| `hours` | Integer | Echoes the requested duration. |
| `status_url` | String | `/api/bookings/{booking_id}/status`. |

The successful response does not expose the facility floor rate or any database field names.

```mermaid
flowchart TD
    Start(["POST /negotiations"]) --> Validate["Validate arguments<br/>and time window"]
    Validate --> Valid{"Valid?"}
    Valid -->|"No"| Invalid["Return error"]
    Valid -->|"Yes"| Fetch["Load facility pricing fields"]
    Fetch --> Duplicate{"Already attempted<br/>this exact slot?"}
    Duplicate -->|"Yes"| Dup["Return duplicate attempt error"]
    Duplicate -->|"No"| Claim["Atomically claim probe slot"]
    Claim --> Claimed{"Slot claimed?"}
    Claimed -->|"No"| Limit["Reject with offer_limit_reached"]
    Claimed -->|"Yes"| Settle["Compare budget against<br/>effective minimum and public quote"]
    Settle --> Agree{"Budget sufficient?"}
    Agree -->|"No"| Budget["Reject with budget_not_accepted"]
    Agree -->|"Yes"| CreateBooking["Create pending booking"]
    CreateBooking --> Conflict{"Slot conflict?"}
    Conflict -->|"Yes"| ConflictError["Return generic conflict error"]
    Conflict -->|"No"| Agreed["Return agreed offer"]
    Agreed --> End(["Response"])
    Budget --> End
    ConflictError --> End
    Limit --> End
    Dup --> End
    Invalid --> End
```

**Diagram sources**
- [negotiation_offer.ex:228-241](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L228-L241)
- [negotiation_offer.ex:243-258](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L243-L258)
- [negotiation_offer.ex:349-423](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L349-L423)

**Section sources**
- [negotiation_offer.ex:228-258](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L228-L258)

## Rejection and Error Responses

### Guaranteed documented outcomes

The module documentation lists three documented `:ok` result shapes:

| Return value | Meaning |
|---|---|
| `{:ok, %{status: :agreed, agreed_rate: hourly_rate, total_price: total, cancellation_policy: policy, expires_at: dt, status_url: url}}` | Offer accepted; a `:pending` booking was created. Additional keys include `agreed_rate_unit`, `booking_id`, and `hours`. |
| `{:ok, %{status: :rejected, reason: "budget_not_accepted", message: "..."}}` | Budget below the applicable effective minimum. An attempt row is recorded; no booking is created. |
| `{:ok, %{status: :rejected, reason: "offer_limit_reached", message: "Too many offer attempts for this facility. Try again later."}}` | The caller already consumed the probing budget within the rolling 24-hour window. No new attempt row is created. |

### Error responses from argument validation

Invalid arguments produce:

- `{:error, %Ash.Error.Invalid{}}` containing change errors such as missing required attributes, out-of-range `hours`, non-positive `max_budget`, invalid UUID or datetime values, and empty or oversized `caller_fingerprint`.

These errors originate from Ash argument validation and the remote-time-window validations. They contain field-level messages but do not reveal internal floor rates, budgets, or database details.

### Generic constraint and conflict errors

Some conflicts are deliberately converted into clean client-facing errors instead of leaking internals:

- Duplicate identical slot parameters: `:caller_fingerprint` attribute error whose message identifies the existing attempt without exposing the original attempt payload.
- Overlapping booking slot: `:start_time` attribute error with a generic conflict message. Tests assert that messages never contain `bookings_no_overlap`, `exclusion`, `constraint`, `tsrange`, `Postgrex`, numeric floor values, or private field names.

### Probe-limited outcome details

When the rolling window prevents further attempts, the function returns `{:ok, %{status: :rejected, ...}}` rather than an exception. The refusal message is intentionally generic and is identical whether the underlying request would have been low-budget or high-budget.

```mermaid
stateDiagram-v2
    [*] --> Submitted
    Submitted --> Validating : "Parse JSON and coerce arguments"
    Validating --> Validated : "All arguments pass"
    Validating --> Invalid : "Missing or invalid field"
    Validated --> Duplicate : "Same fingerprint, facility, start_time, and hours already tried"
    Validated --> Claimed : "No previous attempt found"
    Claimed --> Refused : "Probe budget exhausted in window"
    Claimed --> Settled : "Attempt row inserted"
    Settled --> Agreed : "Booking created successfully"
    Settled --> Conflict : "Exclusion violation on overlapping slot"
    Duplicate --> Done
    Refused --> Done
    Agreed --> Done
    Conflict --> Done
    Invalid --> Done
```

**Diagram sources**
- [negotiation_offer.ex:156-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L156-L200)
- [negotiation_offer.ex:314-347](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L314-L347)
- [negotiation_offer_ex:349-423](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L349-L423)

**Section sources**
- [negotiation_offer.ex:20-52](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L20-L52)
- [negotiation_offer.ex:261-347](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L261-L347)

## CURL Examples

Use either public shape. These examples target `/api/negotiations`. Replace values as needed for your facility, timing, and caller identity.

### Agreed offer

The caller offers enough to cover the public hourly quote.

```bash
curl --location --request POST 'https://host.example/api/negotiations' \
--header 'Content-Type: application/json' \
--data '{
  "facility_id": "a3f2b901-0000-0000-0000-000000000000",
  "start_time": "2026-12-25T18:00:00Z",
  "hours": 2,
  "max_budget": "200.00",
  "caller_fingerprint": "agent-a",
  "include_flexible_cancellation": false
}'
```

Expected structure of the `:ok` body:

- `status`: `agreed`
- `agreed_rate_unit`: `hourly`
- `agreed_rate`: public hourly rate covering the budget
- `total_price`: `agreed_rate × hours`
- `cancellation_policy`: `non_refundable` for standard facilities or the quoted flexible policy when permitted
- `expires_at`: future timestamp around five to ten minutes ahead
- `booking_id`: provisional booking identifier
- `hours`: echoed request duration
- `status_url`: `/api/bookings/{id}/status`

### Budget-not-accepted rejection

The offered amount is below the effective minimum.

```bash
curl --location --request POST 'https://host.example/api/negotiations' \
--header 'Content-Type: application/json' \
--data '{
  "facility_id": "a3f2b901-0000-0000-0000-000000000000",
  "start_time": "2026-12-25T19:00:00Z",
  "hours": 1,
  "max_budget": "69.00",
  "caller_fingerprint": "agent-low",
  "include_flexible_cancellation": false
}'
```

Expected response shape:

- HTTP 200-style success wrapper
- `status`: `rejected`
- `reason`: `budget_not_accepted`
- `message`: generic text that does not mention the floor, minimum, or numeric private rate
- No `agreed_rate`, `booking_id`, `status_url`, or booking data

### Offer-limit-reached rejection

Three probe-consuming outcomes occurred for the same `(caller_fingerprint, facility_id)` within 24 hours.

```bash
curl --location --request POST 'https://host.example/api/negotiations' \
--header 'Content-Type: application/json' \
--data '{
  "facility_id": "a3f2b901-0000-0000-0000-000000000000",
  "start_time": "2026-12-25T20:00:00Z",
  "hours": 1,
  "max_budget": "500.00",
  "caller_fingerprint": "probe-budget",
  "include_flexible_cancellation": false
}'
```

Expected response shape:

- `status`: `rejected`
- `reason`: `offer_limit_reached`
- `message`: `Too many offer attempts for this facility. Try again later.`
- No booking created
- The message is independent of whether the hypothetical offer would have been approved or denied

### Duplicate-slot conflict

Another caller has already booked the same facility slot.

```bash
curl --location --request POST 'https://host.example/api/negotiations' \
--header 'Content-Type: application/json' \
--data '{
  "facility_id": "a3f2b901-0000-0000-0000-000000000000",
  "start_time": "2026-12-25T18:00:00Z",
  "hours": 1,
  "max_budget": "120.00",
  "caller_fingerprint": "latecomer",
  "include_flexible_cancellation": false
}'
```

Expected error shape:

- Wrapper is an error tuple
- Error value is `%Ash.Error.Invalid{}`
- The embedded change error references field `start_time`
- Message is a clean conflict notice
- No database constraint identifiers or Postgres details appear in the rendered message
- A failed attempt still records a probe-counting outcome; subsequent identical parameters from the same caller return the duplicate-attempt error

**Section sources**
- [negotiation_offer_test.exs:207-450](file://test/ash_desk/negotiation_offer_test.exs#L207-L450)
- [negotiation_offer.ex:261-347](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L261-L347)

## Downstream Booking Creation and Error Propagation

An agreed offer calls the `Booking` resource creator through `settle/3`. The settlement step builds a booking parameter map including `facility_id`, `start_time`, `end_time`, `hours`, `agreed_hourly_rate`, `total_price`, `cancellation_policy`, `caller_fingerprint`, and `expires_at`.

This creation is subject to the full `Booking` validation set:

- `start_time` must be in the future.
- `start_time` must fall within the next 365 days.
- `end_time` must equal `start_time + hours`.
- A PostgreSQL exclusion constraint rejects overlapping `pending` or `confirmed` bookings for the same facility time range.
- `expires_at` is used by the Oban expirer to expire pending bookings.

The function handles failures carefully:

1. **Database constraint errors are detected.** Both unique-violation and exclusion-violation cases are recognized through Postgrex and Ash change error inspection.
2. **Conflict errors are remapped.** A slot overlap produces `{:error, %Ash.Error.Invalid{}}` with the generic conflict message rather than exposing constraint names, tsrange syntax, or table internals.
3. **Non-conflict booking errors propagate unchanged.** If booking creation fails for reasons unrelated to overlap, the original error propagates without additional masking.
4. **Outcomes are always recorded when an attempt was claimed.** Rejected budgets record `:rejected` with no booking ID; conflicts record `:conflict` with no booking ID; successful agreements record `:agreed` with the booking ID and computed hourly rate.
5. **Probe counting is adjusted after settlement.** Successful agreement uses the public-quote comparison to decide whether the attempt counts as a probe. Attempts at or above the public quote do not consume probe budget; attempts below it do. Failed conflicts count as probes.

```mermaid
sequenceDiagram
    participant Client as "API Client"
    participant Router as "JSON API Router"
    participant Action as "submit_offer action"
    participant Worker as "perform_submit_offer"
    participant Facility as "Facility read"
    participant Attempt as "negotiation_offers"
    participant Booking as "Booking resource"
    
    Client->>Router: "POST /negotiations"
    Router->>Action: "Run submit_offer with map arguments"
    Action->>Worker: "Normalize fingerprint and dispatch"
    Worker->>Facility: "Select priced facility fields"
    Facility-->>Worker: "Facility struct"
    Worker->>Attempt: "Check duplicate slot attempt"
    Attempt-->>Worker: "Not found or found"
    Worker->>Attempt: "Claim attempt atomically"
    Attempt-->>Worker: "Claimed offer row"
    Worker->>Booking: "Create pending booking"
    alt "Booking succeeds"
        Booking-->>Worker: "Created booking"
        Worker-->>Client: "{:ok, agreed response}"
    else "Exclusion conflict"
        Booking-->>Worker: "Overlapping slot error"
        Worker->>Attempt: "Record conflict outcome"
        Worker-->>Client: "{:error, clean Invalid error}"
    else "Other failure"
        Booking-->>Worker: "Original error"
        Worker-->>Client: "{:error, propagated error}"
    end
```

**Diagram sources**
- [negotiation_offer.ex:228-258](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L228-L258)
- [negotiation_offer.ex:349-423](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L349-L423)
- [booking.ex:125-192](file://lib/ash_desk/booking_domain/booking.ex#L125-L192)

**Section sources**
- [negotiation_offer.ex:349-475](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L349-L475)
- [booking.ex:93-205](file://lib/ash_desk/booking_domain/booking.ex#L93-L205)

## Deterministic Pricing and Anti-Probing Semantics

### Pricing computation

The arbiter computes pricing entirely from the facility listing and request arguments:

- `non_refundable` quote = `listed_hourly_rate`.
- `flexible_24h` quote = `listed_hourly_rate × (1 + cancellation_premium)`, and only when `include_flexible_cancellation` is `true` and the facility allows that policy.
- Effective minimum is the corresponding multiplier applied to `min_acceptable_rate`.
- If `max_budget` is below the effective minimum, the offer is rejected.
- Otherwise, the agreed hourly rate is the public quote when the budget covers it; otherwise it is `floor(max_budget / hours)` rounded down to cents.
- Total price is agreed rate multiplied by requested hours.
- None of these intermediate values except the final agreed rate and total are exposed to the caller.

### Anti-probing budget

For each `(caller_fingerprint, facility_id)` pair, at most three probe-consuming outcomes are counted inside a rolling 24-hour window. Outcomes count as probes when they are rejected, conflicted, or agreed below the public quote.

A conditional `INSERT ... SELECT` enforces this budget atomically inside a transaction holding a transaction-scoped advisory lock keyed by the canonical fingerprint and facility UUID. Because this single statement remains correct even under contention, tests can share connection sandboxes safely. Once three probe events occur, further submissions for that caller and facility are refused regardless of time, hours, or flexible-cancellation choice. Duplicate parameter checks run before the budget check, so repeated slots continue returning the duplicate attempt error.

**Section sources**
- [negotiation_offer.ex:20-100](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L20-L100)
- [negotiation_offer.ex:314-423](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L314-L423)
- [negotiation_offer_test.exs:452-550](file://test/ash_desk/negotiation_offer_test.exs#L452-L550)

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
|---|---|---|
| Missing argument error for `facility_id` | `allow_nil? false` with no value in the request body | Include all required keys. |
| `hours` must be between 1 and 720 | Value outside declared range | Request a duration between 1 and 720 hours. |
| `start_time` must be in the future | Timestamp is now or earlier | Use a future UTC timestamp. |
| `start_time` must be within the next 365 days | Timestamp is too far ahead | Keep the slot within one year from now. |
| `caller_fingerprint` cannot be blank | Empty or whitespace-only string submitted | Submit at least one non-whitespace character up to 255 characters. |
| `budget_not_accepted` | Offer below the effective floor | Raise `max_budget` or choose a different time window and facility. |
| `offer_limit_reached` | Three probe-consuming events for the same caller and facility within 24 hours | Rotate fingerprints only if appropriate to your identity model, or wait for the rolling window. |
| Duplicate-attempt error for the same slot | Previous attempt exists for this fingerprint, facility, start time, and hours | Change at least one distinguishing parameter. Note that `include_flexible_cancellation` is excluded from the duplicate identity. |
| Conflict error mentioning an overlapping slot | Another booking occupies the same facility time range | Choose a different start time, hour duration, or facility. |
| Unexpected database detail in error output | Non-conflict database or validation error escaping upstream handling | Inspect server-side logs first; public error text should remain generic. |
| Booking created but shows `pending` | Offers create provisional bookings requiring expiration control | Treat `expires_at` and booking status as authoritative; confirm or cancel through the booking endpoints. |

**Section sources**
- [negotiation_offer.ex:156-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L156-L200)
- [negotiation_offer.ex:314-423](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L314-L423)
- [negotiation_offer_test.exs:207-550](file://test/ash_desk/negotiation_offer_test.exs#L207-L550)