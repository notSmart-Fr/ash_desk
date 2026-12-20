# TimeWindow Entity

<cite>
**Referenced Files in This Document**
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [facilty.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
</cite>

## Table of Contents

1. Introduction
2. Project Structure Context
3. TimeWindow Role and Contract
4. Capture Function Details
5. Booking Validation Consumption
6. Negotiation Offer Consumption
7. Test Override and Mock Strategy
8. Compile-Time vs Remote Capture vs Oban Worker Evaluation
9. Edge Cases for `latest_start()`
10. Troubleshooting Guide
11. Conclusion

## Introduction

`AshDesk.BookingDomain.TimeWindow` is a small but important entity that abstracts access to the current time used by booking-related validations. Instead of hardcoding clock references into Ash resource rules, it exposes functions that evaluate time at runtime. This keeps bookings deterministic when validation runs inside tests or background workers while remaining correct against real production clocks.

The primary purpose is to provide:

- A single point representing “now”.
- A derived boundary representing the latest allowable booking start time.
- Functions that can be referenced from Ash validation closures rather than captured literals.
- Deterministic control for tests without relying on the operating system wall-clock.

This document focuses on those capture functions, their return types, intended callers, how Booking consumes them, and safe testing practices.

## Project Structure Context

The relevant code sits under `lib/ash_desk/booking_domain`. The domain resources are:

| Module | Responsibility |
|---|---|
| `TimeWindow` | Runtime clock helper providing `now()` and `latest_start()`. |
| `Booking` | Facility slot reservation with create-time and expiry validation and an expiration worker trigger. |
| `NegotiationOffer` | Deterministic offer evaluation that also validates proposed start times. |
| `Facility` | Bookable space description; does not depend on `TimeWindow` directly. |

The test suite under `test/ash_desk` contains expiration and lifecycle scenarios that exercise these validations through actual data operations.

```mermaid
graph TB
  TimeWindow["TimeWindow<br/>remote clock captures"]
  Booking["Booking<br/>slot reservation"]
  NegotiationOffer["NegotiationOffer<br/>offer evaluation"]
  BookingExpireWorker["Oban ExpireWorker<br/>scheduled at expires_at"]
  Postgres["PostgreSQL<br/>bookings table"]

  TimeWindow --> Booking
  TimeWindow --> NegotiationOffer
  Booking --> Postgres
  Booking --> BookingExpireWorker
  NegotiationOffer --> Booking
```

**Diagram sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

## TimeWindow Role and Contract

`TimeWindow` exists to separate three concerns:

1. Where time originates.
2. How time is converted into validation boundaries.
3. When those boundaries are evaluated.

By using module-function closures, Ash evaluates `TimeWindow.now/0` and `TimeWindow.latest_start/0` at validation time instead of during module compilation. This prevents a validation rule from comparing input values against a timestamp frozen when the application server started.

The module defines:

| Function | Return type | Description |
|---|---|---|
| `now/0` | `DateTime.t()` in UTC | Evaluates the current moment immediately before running the enclosing validation. |
| `latest_start/0` | `DateTime.t()` in UTC | Adds a fixed horizon of one year to `now()/0`, producing the maximum allowed booking start time. |

There are no stored attributes or external services behind `TimeWindow`. It is intentionally simple so that tests can override, replace, or alias its functions deterministically.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Capture Function Details

### `now/0`

- Returns the current UTC time as a `DateTime.t()` value.
- Called at runtime whenever an Ash validation closure executes.
- Used by creation-time and expiry-check validations to decide whether a time is already past or still future.

Example usage points:

| Call site | Reason |
|---|---|
| Booking create `start_time greater_than` rule | Reject bookings whose start is in the past. |
| Booking update `expires_at greater_than` rule | Prevent confirmation of bookings that have already expired. |
| Negotiation offer create `start_time greater_than` rule | Reject offers proposing already-past slots. |

Because `now/0` is called from a closure argument to `compare`, the value changes between each validation call rather than being cached when the resource module is loaded.

### `latest_start/0`

- Returns the current UTC time plus one year.
- Is derived from `now()/0`, so it shares the same runtime behavior.
- Used to cap proposed booking start times within a fixed rolling window around “now”.

The horizon constant is expressed in seconds internally, but the public contract should be understood as “the next 365 days.” This makes the rule readable from consumer code even though the implementation uses a raw second offset.

```mermaid
flowchart TD
  Start["Validation calls latest_start/0"] --> Now["Evaluate now()/0"]
  Now --> Horizon["Add 365 days in seconds"]
  Horizon --> Boundary["Return latest DateTime boundary"]
  Boundary --> Compare{"Proposed start_time<br/>is less than or equal to boundary?"}
  Compare -->|Yes| Accept["Pass date-range check"]
  Compare -->|No| Reject["Fail with 365-day limit message"]
```

**Diagram sources**
- [time_window.ex:8-12](file://lib/ash_desk/booking_domain/time_window.ex#L8-L12)

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Booking Validation Consumption

`Booking.create` accepts several fields, then applies two time-based comparisons and one arithmetic consistency check:

1. `start_time > now()`
2. `start_time ≤ latest_start()`
3. `end_time == start_time + hours`

After successful validation, the create action schedules an `expire` trigger at `expires_at`.

```mermaid
sequenceDiagram
  participant Caller as "API or worker"
  participant Booking as "Booking.create"
  participant Now as "TimeWindow.now/0"
  participant Latest as "TimeWindow.latest_start/0"
  participant Repo as "PostgreSQL"
  participant Oban as "Expiry trigger job"

  Caller->>Booking: submit facility_id, start_time, end_time, hours
  Booking->>Now: evaluate creation-time reference
  Now-->>Booking: current UTC datetime
  Booking->>Latest: evaluate range boundary
  Latest-->>Booking: current UTC datetime plus one year
  Booking->>Repo: insert booking if validations pass
  Booking->>Oban: enqueue expire trigger at expires_at
  Oban-->>Caller: scheduled work completes after expires_at
```

**Diagram sources**
- [booking.ex:77-198](file://lib/ash_desk/booking_domain/booking.ex#L77-L198)

Important behaviors:

| Validation | Trigger condition | Result |
|---|---|---|
| Create `start_time greater_than now` | Start is present and earlier than the moment of validation | Rejected with “must be in the future”. |
| Create `start_time less_than_or_equal_to latest_start` | Start is more than one year ahead | Rejected with “must be within the next 365 days”. |
| Create `end_time equals start_time plus hours` | Calculated end does not match `end_time` | Rejected with an end-time mismatch message. |
| Update confirm `expires_at greater_than now` | Confirming a booking whose `expires_at` has passed | Rejected with “booking has expired”. |

The database layer also enforces overlap rejection through a PostgreSQL exclusion constraint for pending and confirmed bookings. `TimeWindow` is therefore focused on temporal validity rather than concurrency or overlap enforcement.

**Section sources**
- [booking.ex:63-210](file://lib/ash_desk/booking_domain/booking.ex#L63-L210)

## Negotiation Offer Consumption

`NegotiationOffer.submit_offer` also validates `start_time` against `TimeWindow.now/0` and `TimeWindow.latest_start/0`. This keeps the negotiation flow consistent with direct booking creation. Even though the function performs additional pricing, budget, deduplication, and anti-probing logic, its time constraints reuse the same capture functions.

This shared dependency matters because a caller can reach either path with the same proposed slot parameters. If one path used compile-time timestamps and the other used runtime timestamps, they could disagree about what “future” means. Using `TimeWindow` guarantees identical behavior regardless of entry point.

Key shared invariants:

- A start time must be strictly in the future.
- A start time must fall within one year from now.
- These checks occur during validation, before the rest of the offer processing pipeline.

**Section sources**
- [negotiation_offer.ex:272-300](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L272-L300)
- [negotiation_offer.ex:1-15](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L15)

## Test Override and Mock Strategy

Tests should never assert against the process's implicit `DateTime.utc_now()` when the assertion concerns time-based validation. Instead, use `TimeWindow.now()` or provide a controlled replacement.

Recommended strategy:

| Goal | Technique | Notes |
|---|---|---|
| Make all `TimeWindow` calls refer to a fake clock | Alias `TimeWindow` to a module under test or support | Use `Mix.Config` or `Application.put_env` only if explicitly designed. |
| Replace one function at a time | Wrap calls in a thin local adapter | Keeps Ash closures stable while changing test inputs. |
| Advance time deterministically | Store a base timestamp per test and add offsets | Use this base for both `start_time` and `end_time`. |
| Assert a booking did not expire | Compare against `TimeWindow.now()` instead of the live clock | Avoid `assert_in_delta` around real wall-clock differences. |
| Assert a scheduling difference | Compare job `scheduled_at` with the provided `expires_at` | Tolerate small scheduler execution latency. |

The existing expiration tests follow part of this approach by building fixtures from computed datetimes. However, the scenario file also calls `DateTime.utc_now()` directly. Those assertions remain meaningful for end-to-end scheduling behavior, but they should not be used to reason about validation rules unless the real clock is deliberately trusted.

For true deterministic validation, tests should assert relationships such as:

- `start_time > TimeWindow.now()`.
- `start_time <= TimeWindow.latest_start()`.
- `end_time` equals `start_time + hours`.
- Expired bookings fail confirmation because `expires_at <= TimeWindow.now()`.

```mermaid
stateDiagram-v2
  [*] --> Pending
  Pending --> Confirmed : "expires_at > now()"
  Pending --> Cancelled : "cancel"
  Pending --> Expired : "expires_at <= now()"
  Confirmed --> Cancelled : "cancel"
  Expired --> Cancelled : "cancel"
```

**Diagram sources**
- [booking.ex:31-55](file://lib/ash_desk/booking_domain/booking.ex#L31-L55)

**Section sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Compile-Time vs Remote Capture vs Oban Worker Evaluation

Understanding when time is evaluated clarifies why `TimeWindow` is needed.

| Context | Time source | Determinism | Recommended practice |
|---|---|---|---|
| Mix/Elixir compile | Module attribute and literal code | Fixed for that build | Do not place business deadlines here. |
| Application startup | Application initialization | Stable until restart | Suitable for configuration, not for booking boundaries. |
| Ash validation closure | Runtime function call | Changes per validation invocation | Use `TimeWindow.now/0` or `TimeWindow.latest_start/0`. |
| PostgreSQL statement evaluation | Database server clock | Depends on `now()` semantics in SQL | Keep deterministic application-side checks first. |
| Oban worker executed later | Process runtime | Changes at worker start | Treat it like a new runtime evaluation. |

The crucial distinction is:

- **Compile-time values** become constants in compiled bytecode.
- **Captured closures** defer evaluation until the enclosing validation runs.
- **Background workers** execute outside the HTTP request lifecycle, so their runtime can be significantly later than the request time.

Booking’s expiration mechanism demonstrates the worker context. The `where` clause compares `status == :pending and expires_at <= now()`, where `now()` is evaluated by the database row selector. When the Oban scheduler selects jobs, the worker receives the affected rows, and ExipreWorker transitions them to expired if the selected record satisfies the condition.

Therefore:

- Validation rules need runtime function calls.
- Database triggers need database-native time.
- Test logic needs explicit control over which clock is visible.
- Worker logic must assume it may run long after the original request.

A common mistake is assuming `TimeWindow.now()` will be frozen inside a worker simply because it was captured once. A worker invoked minutes or hours later evaluates fresh functions unless the test environment replaces the module behavior.

**Section sources**
- [booking.ex:67-105](file://lib/ash_desk/booking_domain/booking.ex#L67-L105)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

## Edge Cases for `latest_start()`

`latest_start()` always returns a `DateTime.t()`, not `nil`, because it adds a fixed positive horizon to `now()`. However, consumers should still treat its meaning carefully.

Possible situations:

| Situation | Expected behavior | Correct response |
|---|---|---|
| Normal call | One year ahead of current UTC time | Use as maximum start boundary. |
| Very large offset overflow | Internal addition uses seconds; unexpected results can appear for dates near Erlang/OTP limits | Restrict user input before calling; keep the one-year horizon documented. |
| Local versus UTC mixing | `now()` returns UTC; invalid comparison with non-UTC datetimes can produce confusing errors | Always normalize datetimes to UTC before comparison. |
| Clock skew between application and database | Application validations and database triggers may see slightly different moments | Rely on application validation first, and tolerate small database-side differences. |
| Future date slightly beyond one year | Validation fails | Reject with the existing range error. |
| Request time far in the future because the machine clock is wrong | Entire validation becomes unreliable | Prefer test-controlled clocks and NTP monitoring in production. |

Another subtle edge case occurs when developers write comparisons against a locally created `NaiveDateTime` without timezone normalization. `TimeWindow.now()` returns `DateTime` with the UTC timezone; comparing it to a naive timestamp often produces surprising results or validation confusion. Always convert candidate values explicitly to UTC.

The most important practical guidance is that the horizon is a design decision exposed through the public API. Any change to one year affects every Booking and NegotiationOffer validation simultaneously.

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
|---|---|---|
| Booking rejects a plausible future start time | Validation compared against compile-time data or stale clock | Ensure `TimeWindow.now()` is used through the defined module closure. |
| Assertion passes in development but fails under CI | Real wall-clock changed between runs | Compare relative timestamps with `TimeWindow.now()`, not absolute expectations. |
| Expiry tests flake across retries | Scheduler or worker timing variance | Allow small diff tolerances and assert status changes rather than exact microsecond equality. |
| Worker did not mark a booking expired | `expires_at` was greater than the database `now()` at selection time | Inspect `expires_at`, job `scheduled_at`, and database clock skew. |
| `latest_start()` appears too restrictive | Input was constructed far ahead of now | Normalize to current UTC and verify calendar arithmetic. |
| Timezone error during comparison | Mixed `NaiveDateTime` and `DateTime` values | Convert all datetimes to UTC before passing them to `TimeWindow`-based rules. |
| Tests cannot simulate a future clock | Hard-coded `DateTime.utc_now()` assertions | Replace direct clock references in test helpers with an injectable `TimeWindow` mock. |
| Production validation differs from test validation | Test did not replace the actual `TimeWindow` module | Use a test adapter that provides controlled `now()` and `latest_start()` values. |

When adding a new time-based validation, prefer adding another call through `TimeWindow` rather than inserting `DateTime.utc_now()` directly. This preserves consistency across Booking, NegotiationOffer, tests, and future contexts.

**Section sources**
- [booking.ex:77-198](file://lib/ash_desk/booking_domain/booking.ex#L77-L198)
- [booking_expiration_test.exs:15-124](file://test/ash_desk/booking_expiration_test.exs#L15-L124)

## Conclusion

`TimeWindow.now()` and `TimeWindow.latest_start()` exist to make booking time rules deterministic at every possible evaluation point. They convert what would otherwise be hidden wall-clock dependencies into explicit, testable runtime calls.

Booking consume these captures for:

- Ensuring creation start times are in the future.
- Keeping proposed starts within one year.
- Rejecting confirmation of bookings whose `expires_at` has already passed.

Negotiation Offer uses the same captures to keep its proposal validation consistent with direct booking creation. Background workers operate in a distinct runtime context and should not be assumed to share a frozen request-time clock.

The safest pattern is to always let time-based rules call `TimeWindow`, normalize all datetimes to UTC, assert validation outcomes with injected or relative clocks, and reserve real wall-clock assertions only for integration scenarios where scheduler behavior must reflect actual process time.