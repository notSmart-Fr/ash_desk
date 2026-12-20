# Domain Test Suite

<cite>
**Referenced Files in This Document**
- [booking_lifecycle_test.exs](file://test/ash_desk/booking_lifecycle_test.exs)
- [booking_overlap_test.exs](file://test/ash_desk/booking_overlap_test.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
- [domain_policy_meta_test.exs](file://test/ash_desk/domain_policy_meta_test.exs)
- [data_case.ex](file://test/support/data_case.ex)
- [fixtures.ex](file://test/support/fixtures.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [test.exs](file://config/test.exs)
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
This document explains the domain test suite under `test/ash_desk/`. These specs exercise the AshDesk booking domain — facilities, bookings, and the deterministic negotiation offer arbiter — directly through its domain resources rather than through the HTTP layer. They assert validation rules, state-machine transitions, database-level overlap constraints, time-dependent expiry scheduling, pricing and probe-budget policy behavior, and metadata about which fields and actions are public or admin-only.

All specs use `AshDesk.DataCase`, which enables Ecto’s SQL sandbox so each test runs inside a transaction that is rolled back at the end of the test. No manual `DELETE` calls are required: fixtures insert records into the Postgres-backed Repo while `async: false` guarantees isolation. Tests therefore verify real persistence-layer behavior without leaving artifacts behind.

## Project Structure
The five domain spec files target one shared domain module and three domain resources:

- `BookingDomain` registers `Facility`, `Booking`, and `NegotiationOffer`.
- `Booking` defines lifecycle transitions, time-window validations, an Oban expire trigger, and the PostgreSQL exclusion constraint on `(facility_id, tsrange(start_time, end_time))` for active bookings.
- `Facility` declares public listing attributes and hides `min_acceptable_rate`.
- `NegotiationOffer.submit_offer/6` implements non-refundable and flexible-24h quote calculation, budget-versus-floor comparison, duplicate-attempt prevention, and a bounded probe budget.
- `TimeWindow.now/0` and `latest_start/0` are runtime captures used by both create paths and offer validation.

```mermaid
graph TB
  subgraph "Test Layer"
    LC["booking_lifecycle_test.exs"]
    OL["booking_overlap_test.exs"]
    EX["booking_expiration_test.exs"]
    NO["negotiation_offer_test.exs"]
    PM["domain_policy_meta_test.exs"]
    SU["fixtures.ex"]
    DC["data_case.ex"]
  end

  subgraph "Domain Layer"
    BD["booking_domain.ex"]
    FAC["facility.ex"]
    BK["booking.ex"]
    OFF["negotiation_offer.ex"]
    TW["time_window.ex"]
  end

  LC --> BD
  OL --> BD
  EX --> BD
  NO --> BD
  PM --> BD
  LC --> SU
  OL --> SU
  EX --> SU
  NO --> SU
  PM --> SU
  LC --> DC
  OL --> DC
  EX --> DC
  NO --> DC
  PM --> DC
  BD --> FAC
  BD --> BK
  BD --> OFF
  BK --> TW
  OFF --> TW
```

**Diagram sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Core Components
The tests share three concerns:

| Concern | How it is implemented | Why it matters in the specs |
|---|---|---|
| Persistence sandbox | `use AshDesk.DataCase` enables `Ecto.Adapters.SQL.Sandbox.start_owner!` and stops ownership on test exit. | Every fixture write is isolated and automatically rolled back; no cleanup helper is needed. |
| Record builders | `setup do facility_fixture()` plus `booking_fixture(facility, overrides)` return managed domain structs created with an admin actor. | Specs avoid raw attribute duplication and keep failure output meaningful. |
| Deterministic time | Future slots are built from `DateTime.add(DateTime.utc_now(), offset, :second)` and truncated to seconds. Validation compares against `TimeWindow.now/0`. | Tests remain stable when clock drift would otherwise break assertions. |

**Section sources**
- [data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [test.exs:1-62](file://config/test.exs#L1-L62)

## Architecture Overview
Each spec file exercises one responsibility of the domain. The diagram below maps a typical spec → mutation → repository boundary interaction.

```mermaid
sequenceDiagram
  participant Spec as "ExUnit Spec"
  participant Fixture as "Fixtures"
  participant Resource as "Ash.Resource Action"
  participant Repo as "AshPostgres/DataLayer"
  participant PG as "PostgreSQL Storage"

  Spec->>Fixture: facility_fixture() / booking_fixture(attrs)
  Fixture->>Resource: Ash.create(...)
  Resource->>Repo: validate + persist
  Repo->>PG: INSERT + constraint check
  PG-->>Repo: success or constraint error
  Repo-->>Resource: {:ok, resource} or changeset errors
  Spec->>Resource: .for_update(action, params, actor:)
  Resource->>Repo: action policy + transition + update
  Repo->>PG: UPDATE status
  PG-->>Spec: updated Booking struct
```

**Diagram sources**
- [booking.ex:100-200](file://lib/ash_desk/booking_domain/booking.ex#L100-L200)
- [negotiation_offer.ex:150-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L150-L200)
- [fixtures.ex:15-71](file://test/support/fixtures.ex#L15-L71)

## Detailed Component Analysis

### `booking_lifecycle_test.exs`
This file verifies booking creation bounds, `end_time` consistency, expiration, cancellation, and the confirm-expiry guard. It uses the private `update_booking/3` helper to invoke `Ash.Changeset.for_update(action, %{}, actor: actor)` followed by `Ash.update`.

Key assertion styles:

| Scenario | Assertion style |
|---|---|
| Past `start_time` | `assert {:error, error} = Ash.create(Booking, ..., actor: admin_actor())` and check `Exception.message(error)` contains `"must be in the future"`. |
| More than 365 days ahead | Same pattern, message must contain `"must be within the next 365 days"`. |
| Incorrect `end_time` | Message must match `"must equal start_time plus hours"`; subsequent `bookings_for_facility(facility) == []` proves no partial row. |
| Valid near-future slot | `assert {:ok, %Booking{status: :pending}} = ...`. |
| Exceeds 720-hour maximum | Message must contain `"720"`. |
| Admin can expire past-due pending booking | `backdate_start/2` performs `Repo.update_all` then reloads; assertion expects `{:ok, expired}` with `status == :expired`. |
| Confirmed booking after start can cancel | `update_booking(..., :cancel, nil)` returns `{:ok, cancelled}`. |
| Cannot confirm past `expires_at` | `assert {:error, error} = update_booking(booking, :confirm, nil)` and message includes `"booking has expired"`. |
| Cancel remains allowed after expiry | Call `update_booking(..., :cancel, nil)` after the denied confirm. |
| Confirm succeeds before expiry | `DateTime.compare(booking.expires_at, DateTime.utc_now()) == :gt` and `status == :confirmed`. |

The `backdate_start/2` helper intentionally bypasses `create` validations by writing `start_time` and `end_time` directly through the Repo, then reloading the Booking struct.

```mermaid
flowchart TD
  Start(["Booking creation"]) --> ValidateStart["Compare start_time with TimeWindow"]
  ValidateStart --> StartOk{"Within<br/>future window?"}
  StartOk -->|No| ErrorFuture["Error: must be in the future"]
  StartOk --> CheckRange{"Within 365 days?"}
  CheckRange -->|No| ErrorRange["Error: must be within the next 365 days"]
  CheckRange -->|Yes| EndCheck["Verify end_time equals start_time + hours"]
  EndCheck --> EndOk{"Consistent?"}
  EndOk -->|No| ErrorEnd["Error: must equal start_time plus hours"]
  EndOk --> Ok([Create pending booking])
```

**Diagram sources**
- [booking_lifecycle_test.exs:29-88](file://test/ash_desk/booking_lifecycle_test.exs#L29-L88)
- [booking.ex:142-195](file://lib/ash_desk/booking_domain/booking.ex#L142-L195)
- [time_window.ex:6-12](file://lib/ash_desk/booking_domain/time_window.ex#L6-L12)

**Section sources**
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)
- [booking.ex:130-200](file://lib/ash_desk/booking_domain/booking.ex#L130-L200)
- [fixtures.ex:31-71](file://test/support/fixtures.ex#L31-L71)

### `booking_overlap_test.exs`
This spec asserts that the PostgreSQL `bookings_no_overlap` constraint rejects concurrent `(facility_id, tsrange(start_time, end_time, '[)'))` overlaps among `pending` and `confirmed` bookings, while allowing half-open adjacent ranges.

Assertion patterns:

| Scenario | Expected outcome |
|---|---|
| Overlapping pending booking | `assert {:error, error} = Ash.create(...)` and message includes `"that time slot is already booked for this facility"`; `bookings_for_facility` length stays `1`. |
| Adjacent half-open range | `assert {:ok, %Booking{}} = ...` and two bookings exist afterward. |
| Confirmed booking blocks overlap | Confirm first, then attempt creation; message must still contain the slot-conflict text. |
| Cancelled booking frees the slot | Transition to `cancelled`; subsequent create returns a new `pending` booking. |
| Different facilities may overlap | Two facilities can host identical time ranges. |

Because every call goes through Ash and the data layer, the exclusion constraint is exercised end-to-end rather than being mocked.

```mermaid
flowchart TD
  Create(["Create or update Booking"]) --> Active{"Status is pending or confirmed"}
  Active -->|No| Accept(["Accept without exclusion check"])
  Active -->|Yes| Constraint["PostgreSQL EXCLUDE USING gist<br/>check (facility_id, tsrange)"]
  Constraint --> Conflict{"Overlaps existing range?"}
  Conflict -->|Yes| Reject["Reject with clean conflict message"]
  Conflict -->|No| Store(["Store active slot"])
```

**Diagram sources**
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [booking.ex:73-101](file://lib/ash_desk/booking_domain/booking.ex#L73-L101)

**Section sources**
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [booking.ex:73-101](file://lib/ash_desk/booking_domain/booking.ex#L73-L101)

### `booking_expiration_test.exs`
These specs verify that creating a pending booking enqueues the Oban expire job at `expires_at`, and that scheduling logic only targets past-due pending bookings.

Notable helpers and assertions:

- `assert_triggered(booking, :expire)` validates the enqueued job worker name, `primary_key.args.id`, `max_attempts == 1`, and `scheduled_at` within ±1 second of `expires_at`.
- `all_enqueued(worker: ExpireWorker)` collects jobs for explicit execution.
- `perform_job(ExpireWorker, job.args)` applies the expire action and asserts the reloaded booking reaches `:expired` while preserving the original `expires_at`.
- `assert_would_schedule/2` and `refute_would_schedule/2` declare scheduling eligibility without mutating production scheduling.
- `schedule_and_run_triggers({Booking, :expire}, with_scheduled: DateTime.utc_now())` returns `{success, failure}` counts; the suite asserts `result.failure == 0` and `result.success >= 1`, plus per-booking state stability.

In-memory repos are unaffected by these scenarios because all work happens inside the DataCase transaction. When real Postgres scheduling semantics are asserted, the tests advance deterministically rather than waiting for the wall clock.

```mermaid
stateDiagram-v2
  [*] --> pending : "create"
  pending --> confirmed : "confirm before expires_at"
  pending --> cancelled : "cancel"
  pending --> expired : "oban expire job runs"
  confirmed --> cancelled : "cancel after start"
  expired --> [*]
```

**Diagram sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [booking.ex:80-98](file://lib/ash_desk/booking_domain/booking.ex#L80-L98)

**Section sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [booking.ex:80-98](file://lib/ash_desk/booking_domain/booking.ex#L80-L98)

### `negotiation_offer_test.exs`
This is the largest spec and covers deterministic pricing, rejection privacy, duplicate attempts, slot conflicts, probe budgets, identity scoping, input validation, and off-path booking side effects.

Pricing rules verified:

| Rule | Test assertion pattern |
|---|---|
| Non-refundable quote equals `listed_hourly_rate` | Budget above quote produces `agreed_rate == 100`, `total_price == hours × 100`, `cancellation_policy == :non_refundable`. |
| Budget-derived rate between floor and quote | `agreed_rate == max_budget / hours` rounded down; `total_price == agreed_rate × hours`. |
| Flexible-24h quote adds premium | With `flexible: true`, price becomes `100 × (1 + 0.10) = 110`. |
| Effective flexible floor | A budget clearing the base floor but not the flexible floor is rejected. |
| Fallback pricing | Without `include_flexible_cancellation`, standard non-refundable pricing applies even on a flexible facility. |
| Probe-consumed outcomes | Rejected offers record `outcome: :rejected`, `counts_as_probe == true`, and `booking_id == nil`. |
| Probe limit | After three probe-consuming attempts, subsequent calls return `reason: "offer_limit_reached"` and generic message. |
| Agreed-offer behavior | Offers at or above public quote do not consume probe budget. |
| Identity scoping | Different fingerprints or slot parameters have separate budgets. |
| Duplicate attempt | Exact slot reuse by the same fingerprint raises an error including the duplicate-message text. |
| Slot conflict | Another caller booking the same slot raises an `Ash.Error.Invalid` whose rendered message does not expose Postgres internals. |

Input-validation scenarios use `%Ash.Error.Invalid{}` type assertions and check messages such as `"must be in the future"` and `"must be within the next 365 days"`. The `submit/3` helper centralizes call structure so every scenario passes the same fixed keyword shape.

```mermaid
flowchart TD
  Input(["submit_offer"]) --> Valid{"Arguments valid<br/>and in time window?"}
  Valid -->|No| InvalidErr["Return Ash.Error.Invalid"]
  Valid -->|Yes| Duplicate{"Exact slot reuse<br/>by caller?"}
  Duplicate -->|Yes| DupErr["Return duplicate-attempt error"]
  Duplicate -->|No| Limit{"Probe budget available?"}
  Limit -->|No| ProbeLimit["Return offer_limit_reached rejection"]
  Limit --> Quote{"Budget covers<br/>public quote?"}
  Quote -->|Yes| Agree["Create pending booking<br/>at public or derived hourly rate"]
  Quote -->|No| Floor{"Above effective floor?"}
  Floor -->|No| Rej["Record rejected attempt<br/>no booking"]
  Floor -->|Yes| Agree
```

**Diagram sources**
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)
- [negotiation_offer_test.exs:200-609](file://test/ash_desk/negotiation_offer_test.exs#L200-L609)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)

**Section sources**
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)
- [negotiation_offer_test.exs:200-609](file://test/ash_desk/negotiation_offer_test.exs#L200-L609)
- [negotiation_offer.ex:1-200](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L200)

### `domain_policy_meta_test.exs`
This spec treats the domain itself as the subject under test. Rather than asserting individual API responses, it inspects `Ash.Domain.Info`, `Ash.Resource.Info`, and policy metadata.

What it verifies:

- `BookingDomain` exposes exactly `Booking`, `Facility`, and `NegotiationOffer`.
- Every resource uses `Ash.Policy.Authorizer` and defines at least one policy.
- No resource or field policy sets `bypass? == true`.
- Every action outside the public allowlist requires an admin actor.
- Public actions (`:read`, `:booking_status`, `:confirm`, `:cancel`, Facility `:read`, and NegotiationOffer `:submit_offer`) are callable by anonymous actors.
- Non-admin calls to protected actions raise `%Ash.Error.Forbidden{}`.
- Non-public attributes are neither selected nor included by default, are marked sensitive, and are covered by admin-only field policies.

Runtime examples include failing updates, destroy calls, read attempts, expire transitions, and NegotiationOffer reads or updates when `actor: nil`. Attribute checks explicitly exclude framework-managed `inserted_at` and `updated_at` values.

```mermaid
classDiagram
  class BookingDomain {
    +resources()
    +authorization()
  }
  class Facility
  class Booking
  class NegotiationOffer

  BookingDomain --> Facility : "exposes"
  BookingDomain --> Booking : "exposes"
  BookingDomain --> NegotiationOffer : "exposes"

  class PolicyAuthorizer {
    +can?(action, actor)
    +field_policies(resource)
  }

  BookingDomain --> PolicyAuthorizer : "authorizes"
```

**Diagram sources**
- [domain_policy_meta_test.exs:1-200](file://test/ash_desk/domain_policy_meta_test.exs#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [facility.ex:31-60](file://lib/ash_desk/booking_domain/facility.ex#L31-L60)
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)

**Section sources**
- [domain_policy_meta_test.exs:1-200](file://test/ash_desk/domain_policy_meta_test.exs#L1-L200)

### TimeWindow and Clock Consistency Across Specs
`TimeWindow.now/0` and `latest_start/0` are remote functions captured by Ash validation at runtime. All specs build timestamps using `DateTime.utc_now()` plus deterministic offsets and truncate to seconds so rounding or scheduling tolerances do not interfere. The suite prefers:

- Explicit `start_time` and `end_time` overrides instead of relying solely on defaults.
- Negative or small-positive delta offsets for “expired” or “past-due” assertions.
- `~N[seconds]`-level tolerance in Oban timing assertions, such as allowing a ±1-second difference between `job.scheduled_at` and `expires_at`.

When validating `TimeWindow`-driven behavior, there is no mock module for `TimeWindow`; instead tests supply fixed UTC datetimes and use Oban’s test helpers for scheduling. This keeps the behavior closest to the running implementation while remaining deterministic.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [booking_lifecycle_test.exs:12-20](file://test/ash_desk/booking_lifecycle_test.exs#L12-L20)
- [booking_expiration_test.exs:24-60](file://test/ash_desk/booking_expiration_test.exs#L24-L60)
- [negotiation_offer_test.exs:29-56](file://test/ash_desk/negotiation_offer_test.exs#L29-L56)

## Dependency Analysis
The following diagram shows how the spec modules depend on fixtures and the domain resources they validate.

```mermaid
graph LR
  LC["booking_lifecycle_test.exs"] --> FIX["fixtures.ex"]
  OL["booking_overlap_test.exs"] --> FIX
  EX["booking_expiration_test.exs"] --> FIX
  NO["negotiation_offer_test.exs"] --> FIX
  PM["domain_policy_meta_test.exs"] --> FIX

  LC --> RES["booking.ex"]
  OL --> RES
  EX --> RES
  NO --> OFF["negotiation_offer.ex"]
  PM --> BD["booking_domain.ex"]

  FIX --> FAC["facility.ex"]
  FIX --> RES
  FIX --> OFF

  EX --> OBAN["Oban.Test helpers"]
```

**Diagram sources**
- [booking_lifecycle_test.exs:1-10](file://test/ash_desk/booking_lifecycle_test.exs#L1-L10)
- [booking_overlap_test.exs:1-13](file://test/ash_desk/booking_overlap_test.exs#L1-L13)
- [booking_expiration_test.exs:1-20](file://test/ash_desk/booking_expiration_test.exs#L1-L20)
- [negotiation_offer_test.exs:1-20](file://test/ash_desk/negotiation_offer_test.exs#L1-L20)
- [domain_policy_meta_test.exs:1-22](file://test/ash_desk/domain_policy_meta_test.exs#L1-L22)
- [fixtures.ex:1-71](file://test/support/fixtures.ex#L1-L71)

| Test file | Domain module(s) exercised | Primary business rule verified |
|---|---|---|
| `booking_lifecycle_test.exs` | `Booking` | Creation bounds, `end_time = start_time + hours`, expiration after window, cancellation eligibility, and cannot-confirm-after-expiry guard. |
| `booking_overlap_test.exs` | `Booking` storage layer | `bookings_no_overlap` excludes overlapping active `(facility_id, tsrange)` ranges. |
| `booking_expiration_test.exs` | `Booking` Oban expire trigger | Pending past-due bookings receive and execute the expire job; other statuses are not scheduled. |
| `negotiation_offer_test.exs` | `NegotiationOffer` | Non-refundable quote, flexible-24h premium, floor comparison, duplicate attempts, slot conflicts, and bounded probe budget. |
| `domain_policy_meta_test.exs` | `BookingDomain`, `Facility`, `Booking`, `NegotiationOffer` | Authorizer presence, public-action allowlist, admin-only protections, and field sensitivity/select defaults. |

**Section sources**
- [booking_lifecycle_test.exs:1-198](file://test/ash_desk/booking_lifecycle_test.exs#L1-L198)
- [booking_overlap_test.exs:1-143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [negotiation_offer_test.exs:1-200](file://test/ash_desk/negotiation_offer_test.exs#L1-L200)
- [domain_policy_meta_test.exs:1-200](file://test/ash_desk/domain_policy_meta_test.exs#L1-L200)

## Performance Considerations
- All domain specs set `async: false` because they touch the Postgres-backed Repo through shared-sandbox ownership. This serializes them and guarantees predictable rollbacks.
- Fixtures prefer minimal attributes and exact-time overrides so validations fail fast instead of loading additional relationships.
- Oban tests use the test-mode worker collection APIs; they do not start real workers or wait for cron cycles.
- Avoiding the web layer removes request/response serialization and router middleware costs.
- For new specs, precompute repeated timestamps locally instead of calling time functions inside tight loops or large nested setup blocks.

## Troubleshooting Guide

Common problems and their likely causes:

| Symptom | Likely cause | Resolution |
|---|---|---|
| Transaction rollback failures in parallel tests | Sandbox ownership conflict caused by `async: true` on Repo-backed specs. | Add `async: false` via `use AshDesk.DataCase, async: false`. |
| Constraint message differs between databases | Hardcoded Postgres exclusion message expectation. | Match the configured `exclusion_constraint_names` message and avoid inspecting backend types. |
| Expiry job assertion fails due to timing | Wall-clock precision compared against `expires_at`. | Use Oban's test helpers and tolerate the ≤1-second difference checked in the expiration spec. |
| Probe budget test flakiness | Multiple calls sharing random fingerprints. | Ensure unique fingerprints per call; the suite currently uses `System.unique_integer([:positive])`. |
| Field-policy assertions miss newer attributes | Non-public attribute added without matching metadata. | Keep `select_by_default?` and `sensitive?` consistent with the admin-only field policy. |
| Booking count unchanged after error | Validation failed before insert. | Assert `bookings_for_facility(facility) == []` alongside the error message. |

Best practices when debugging:

1. Read the underlying resource definition to identify which validation produced the failure.
2. Check whether the failure occurs in input validation, domain policy, state transition, or the exclusion constraint.
3. Isolate the scenario by constructing the smallest possible attributes using `booking_fixture` or `Facility` fixture defaults.
4. Inspect `Exception.message(error)` and, where relevant, the error struct type such as `Ash.Error.Invalid` or `Ash.Error.Forbidden`.

**Section sources**
- [data_case.ex:20-58](file://test/support/data_case.ex#L20-L58)
- [booking.ex:73-101](file://lib/ash_desk/booking_domain/booking.ex#L73-L101)
- [booking_expiration_test.exs:20-60](file://test/ash_desk/booking_expiration_test.exs#L20-L60)
- [domain_policy_meta_test.exs:90-150](file://test/ash_desk/domain_policy_meta_test.exs#L90-L150)

## Conclusion
The domain test suite provides comprehensive coverage across creation bounds, state-machine transitions, Postgres overlap constraints, time-triggered expiry, deterministic pricing, anti-probing policy, and authorization metadata. Its strengths are clarity of intent, direct domain-layer interaction, deterministic timestamps, and automatic transactional cleanup. When adding new mutations or policy cases, follow the existing patterns: use `DataCase` for persistence-backed scenarios, prefer computed future windows over hard-coded dates, assert both successful outcomes and expected denials, and keep HTTP routing out of domain specs.