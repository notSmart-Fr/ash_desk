# Time Window Runtime Helpers

<cite>
**Referenced Files in This Document**
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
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
`AshDesk.BookingDomain.TimeWindow` is a small runtime clock module for the booking domain. Its purpose is to supply current time and future-boundary values through function references rather than evaluated scalars. This lets Ash validate closures capture a remote reference to the clock so that date comparisons run against the server’s actual clock during request processing instead of a value computed at compilation or module initialization.

The module contains:
- A horizon constant representing one year in seconds.
- `now/0`, which returns the current UTC instant.
- `latest_start/0`, which adds the one-year horizon to the current instant.

These helpers support two validation boundaries used by both `Booking.create` and `NegotiationOffer.submit_offer`:
- The start time must be greater than the current UTC time.
- The start time must be less than or equal to roughly one year from now.

## Project Structure
The time window logic lives under the booking domain, alongside the resources that consume it.

```mermaid
graph TB
  TimeWindow["TimeWindow<br/>Clock helper"] --> Booking["Booking.create<br/>Action validators"]
  TimeWindow --> NegotiationOffer["NegotiationOffer.submit_offer<br/>Argument validators"]
  Booking --> DateTime["Erlang OTP<br/>DateTime.utc_now()"]
  NegotiationOffer --> DateTime
  TimeWindow --> DateTime
```

**Diagram sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:95-147](file://lib/ash_desk/booking_domain/booking.ex#L95-L147)
- [negotiation_offer.ex:170-232](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L170-L232)

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:95-147](file://lib/ash_desk/booking_domain/booking.ex#L95-L147)
- [negotiation_offer.ex:170-232](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L170-L232)

## Core Components
`TimeWindow` exports two public functions.

| Function | Return type | Behavior |
|---|---|---|
| `now/0` | `DateTime.t()` | Returns the current instant using `DateTime.utc_now()`. |
| `latest_start/0` | `DateTime.t()` | Adds the module’s one-year horizon in seconds to `now/0`. |

The constant behind the horizon is calculated once when the module is loaded. It equals one calendar year expressed as seconds:

| Constant | Value calculation | Semantics |
|---|---|---|
| `@horizon_seconds` | `365 * 86_400` | Number of seconds in 365 days, used as the upper boundary for accepted booking slots. |

Consumers compare their input times against these values:
- `validate compare(:start_time, greater_than: &AshDesk.BookingDomain.TimeWindow.now/0)`
- `validate compare(:start_time, less_than_or_equal_to: &AshDesk.BookingDomain.TimeWindow.latest_start/0)`

Both patterns are present in `Booking.create` and `NegotiationOffer.submit_offer`. The validator messages are:
- “must be in the future”
- “must be within the next 365 days”

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:124-141](file://lib/ash_desk/booking_domain/booking.ex#L124-L141)
- [negotiation_offer.ex:186-201](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L201)

## Architecture Overview
The relevant validation flow passes a captured function reference to Ash’s `compare/2` validator. Ash stores the closure and invokes it for each input while evaluating the changeset. The call sequence is:

```mermaid
sequenceDiagram
    participant Client as "Request"
    participant Action as "Booking.create / submit_offer"
    participant Validator as "Ash compare/2 validator"
    participant Window as "TimeWindow"
    participant Clock as "DateTime.utc_now()"

    Client->>Action: "Submit slot with start_time"
    Action->>Validator: "Start validation"
    Validator->>Window: "Call now/0"
    Window->>Clock: "Get current UTC instant"
    Clock-->>Window: "Current DateTime"
    Window-->>Validator: "Future boundary DateTime"
    Validator->>Validator: "Compare input against captured bound"
    Validator-->>Action: "Pass or add error"
    Action-->>Client: "Updated booking or error"
```

**Diagram sources**
- [time_window.ex:6-12](file://lib/ash_desk/booking_domain/time_window.ex#L6-L12)
- [booking.ex:124-141](file://lib/ash_desk/booking_domain/booking.ex#L124-L141)
- [negotiation_offer.ex:186-201](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L201)

## Detailed Component Analysis

### TimeWindow module design
The module documents that its helpers should remain remote captures so that Ash can evaluate them at runtime. That documentation drives the decision to pass function references into `compare/2` rather than precomputed values.

Key characteristics:
- No state outside the module.
- No explicit timezone parameter; everything flows through `DateTime.utc_now()`.
- Horizon arithmetic uses plain integer seconds, avoiding repeated multiplication per validation call.

```mermaid
flowchart TD
    Start["Module loaded"] --> ComputeHorizon["Compute @horizon_seconds<br/>as 365 × 86400"]
    ComputeHorizon --> NowReference["Export now/0<br/>calls utc_now()"]
    ComputeHorizon --> LatestReference["Export latest_start/0<br/>adds horizon to now()"]
    NowReference --> Consumers["Validation closures"]
    LatestReference --> Consumers
```

**Diagram sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Consumption in Booking.create
`Booking.create` accepts booking fields and then validates the start-time boundary:

1. Compare `start_time` to `TimeWindow.now/0` with `greater_than:`.
2. Compare `start_time` to `TimeWindow.latest_start/0` with `less_than_or_equal_to:`.
3. Apply additional business rules after both time checks succeed.

```mermaid
flowchart TD
    Entry["Booking.create validation"] --> FutureCheck{"start_time > TimeWindow.now?"}
    FutureCheck -->|No| FutureError["Reject with 'must be in the future'"]
    FutureCheck -->|Yes| HorizonCheck{"start_time ≤ TimeWindow.latest_start?"}
    HorizonCheck -->|No| HorizonError["Reject with 'must be within the next 365 days'"]
    HorizonCheck -->|Yes| BusinessRules["Run remaining change validations"]
    BusinessRules --> Result["Create or return errors"]
```

**Diagram sources**
- [booking.ex:124-147](file://lib/ash_desk/booking_domain/booking.ex#L124-L147)

**Section sources**
- [booking.ex:116-147](file://lib/ash_desk/booking_domain/booking.ex#L116-L147)

### Consumption in NegotiationOffer.submit_offer
`submit_offer` declares arguments first and then applies the same two boundary validations on `:start_time`:

1. Validate `start_time` is strictly greater than `TimeWindow.now/0`.
2. Validate `start_time` is less than or equal to `TimeWindow.latest_start/0`.
3. Continue into pricing, probing, conflict, and booking creation logic only after both bounds pass.

```mermaid
flowchart TD
    Entry["submit_offer argument validation"] --> ArgumentChecks["Validate UUID, datetime, integer, decimal, string, boolean inputs"]
    ArgumentChecks --> StartFuture{"start_time > now?"}
    StartFuture -->|No| StartFutureError["Return invalid-argument error"]
    StartFuture -->|Yes| StartHorizon{"start_time ≤ latest_start?"}
    StartHorizon -->|No| StartHorizonError["Return invalid-argument error"]
    StartHorizon -->|Yes| PricingFlow["Evaluate quote, probe budget, and booking creation"]
```

**Diagram sources**
- [negotiation_offer.ex:170-232](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L170-L232)

**Section sources**
- [negotiation_offer.ex:170-232](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L170-L232)

### Why the function-reference form matters
The captured form `&TimeWindow.now/0` is essential because it delays evaluation until the comparison runs inside Ash’s validation context. If callers passed an evaluated result such as the value returned by `now/0`, the boundary would be fixed at the moment the caller computed it. In Elixir, passing an already-evaluated scalar into `compare/2` does not keep the closure alive, so the boundary becomes a stale snapshot.

Consequences of passing the evaluated result instead of the function reference:
- Precompilation or module load timing could lock the boundary far before request processing.
- Concurrency between requests would share a single precomputed timestamp if evaluated outside the validation call.
- Tests that span midnight or UTC rollover would fail because the captured boundary would no longer reflect the current server time.
- The intended rule “start time must be in the future relative to the running server” would degrade to a compile-time invariant.

The correct contract is therefore:
- Pass `&AshDesk.BookingDomain.TimeWindow.now/0` where a closure is required.
- Do not call `now()` yourself unless you want a deliberately frozen timestamp for a controlled test scenario.

**Section sources**
- [time_window.ex:6-12](file://lib/ash_desk/booking_domain/time_window.ex#L6-L12)
- [booking.ex:124-141](file://lib/ash_desk/booking_domain/booking.ex#L124-L141)
- [negotiation_offer.ex:186-201](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L201)

### Time-zone implications
`now/0` explicitly uses `DateTime.utc_now()`. Every comparison downstream therefore compares UTC values:

- Validation inputs should arrive as UTC `utc_datetime_usec`.
- Boundaries returned by `TimeWindow` are UTC.
- Database columns holding `start_time` and related timestamps must consistently store UTC instances.
- Presentation code may render local time, but internal validation and persistence must stay in UTC.

If another layer converts `start_time` to a naive local datetime before validation, the comparison can produce incorrect results because the offset is lost. Keep `DateTime.utc_*` functions consistent across tests, fixtures, actions, and migrations.

**Section sources**
- [time_window.ex:6-12](file://lib/ash_desk/booking_domain/time_window.ex#L6-L12)
- [negotiation_offer.ex:218-232](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L218-L232)

### Adding a new future or horizon boundary
To add another temporal constraint without changing existing business semantics:

1. Add a descriptive constant near `@horizon_seconds` only when the value represents multiple calls or reusable math. For a single expression, compute it directly in the consumer.
2. Add a new exported helper to `TimeWindow` if the boundary is reused beyond one action.
3. Add a new `validate compare(...)` block to the target action.
4. Keep the new check after the existing future/horizon checks so that earlier failures are reported first.
5. Add a focused test asserting both the positive range and rejection near the new boundary.
6. Do not replace existing `now/0` or `latest_start/0` usage merely to introduce a different horizon; preserve those meanings so other validations continue to work.

This preserves backward compatibility because existing consumers still compare against the original future boundary and one-year ceiling.

[No sources needed since this section gives general guidance]

## Dependency Analysis
The dependency relationship is intentionally shallow.

```mermaid
graph LR
  B["Booking.create"] --> T["TimeWindow.now/0"]
  N["NegotiationOffer.submit_offer"] --> T
  C["NogotiationOffer.submit_offer"] --> H["TimeWindow.latest_start/0"]
  T --> U["DateTime.utc_now()"]
  H --> U
```

**Diagram sources**
- [time_window.ex:6-12](file://lib/ash_desk/booking_domain/time_window.ex#L6-L12)
- [booking.ex:124-141](file://lib/ash_desk/booking_domain/booking.ex#L124-L141)
- [negotiation_offer.ex:186-201](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L201)

There is no circular dependency:
- `TimeWindow` has no knowledge of `Booking` or `NegotiationOffer`.
- `Booking` and `NegotiationOffer` depend only on `TimeWindow` for clock access.
- `TimeWindow` depends only on Erlang’s standard `DateTime`.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking.ex:116-147](file://lib/ash_desk/booking_domain/booking.ex#L116-L147)
- [negotiation_offer.ex:170-232](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L170-L232)

## Performance Considerations
The module itself performs minimal work:
- `@horizon_seconds` is computed once when the module loads.
- `now/0` delegates directly to `DateTime.utc_now()`.
- `latest_start/0` performs one addition using that constant.

The cost introduced by calling these functions at runtime is negligible compared to database work. Because the closures are invoked per validation, avoid adding heavy computation inside `now/0` or `latest_start/0`. If a more expensive boundary ever becomes necessary, cache its value inside the module only when it is safe and deterministic with respect to the desired time granularity.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Tests fail around midnight or UTC rollover
Symptoms:
- A boundary assertion passes in one test run and fails shortly after midnight.
- A test asserts a specific `DateTime` range that shifts unexpectedly.

Likely causes:
- An assertion assumes a fixed local midnight instead of comparing against a UTC-based boundary.
- A test computes a horizon value once and reuses it across assertions that should use fresh current time.
- `DateTime.utc_now()` moves forward while the test expects a static value.

Recommended fixes:
- Compare test datetimes with `DateTime.compare/2` rather than assuming string ordering.
- Use `DateTime.add(DateTime.utc_now(), duration, :second)` for both fixtures and expected ranges.
- Truncate or round only where the database schema or job scheduling actually truncates, such as `DateTime.truncate(:second)`.
- Keep every assertion that depends on current time relative to `DateTime.utc_now()`.

Relevant evidence comes from expiration and offer tests that construct future base times from `DateTime.utc_now()` and assert bounded differences for expiry windows.

**Section sources**
- [booking_expiration_test.exs:14-28](file://test/ash_desk/booking_expiration_test.exs#L14-L28)
- [booking_expiration_test.exs:35-51](file://test/ash_desk/booking_expiration_test.exs#L35-L51)
- [booking_expiration_test.exs:53-124](file://test/ash_desk/booking_expiration_test.exs#L53-L124)
- [negotiation_offer_test.exs:34-50](file://test/ash_desk/negotiation_offer_test.exs#L34-L50)
- [negotiation_offer_test.exs:67-125](file://test/ash_desk/negotiation_offer_test.exs#L67-L125)

### Assertions expect a specific datetime range
Use tolerance ranges instead of exact instants when the value includes the current time. For example, confirm that a generated expiry interval is approximately the intended number of seconds wide, allowing small drift caused by validation and scheduling overhead.

**Section sources**
- [negotiation_offer_test.exs:114-125](file://test/ash_desk/negotiation_offer_test.exs#L114-L125)

### Rejected start-time validation
If a submission is rejected with “must be in the future” or “must be within the next 365 days,” verify:
- The input is a UTC datetime.
- The value is not already in the past.
- The value does not exceed one year from the current server time.
- The client did not freeze or reuse a precomputed timestamp across retries.
- Local-to-UTC conversion happened before the API receives `start_time`.

**Section sources**
- [booking.ex:124-141](file://lib/ash_desk/booking_domain/booking.ex#L124-L141)
- [negotiation_offer.ex:186-201](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L201)

## Conclusion
`TimeWindow` exists to make a future clock boundary explicit, durable, and correctly captured by Ash. By exporting `now/0` and `latest_start/0` as closures, `Booking.create` and `NegotiationOffer.submit_offer` compare inputs against a server-time boundary evaluated at validation time. Keeping these values in UTC avoids ambiguity across time zones. New boundaries can be added by extending `TimeWindow` and appending additional `compare/2` checks while preserving the current “future and within one year” semantics. When writing or debugging tests, always derive expected dates from `DateTime.utc_now()` and tolerate small real-world drift.