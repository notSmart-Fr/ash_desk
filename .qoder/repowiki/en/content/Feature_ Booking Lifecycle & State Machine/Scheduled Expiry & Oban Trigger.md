# Scheduled Expiry & Oban Trigger

<cite>
**Referenced Files in This Document**
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [config.exs](file://config/config.exs)
- [runtime.exs](file://config/runtime.exs)
- [20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [mix.exs](file://mix.exs)
- [booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [fixtures.ex](file://test/support/fixtures.ex)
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

The booking domain uses a scheduled expiry mechanism so that unconfirmed bookings do not occupy facilities indefinitely. Creating a booking is intentionally kept fast and synchronous: the server writes the booking, computes `expires_at`, and enqueues a background job. The actual reaping work happens later through an Oban scheduler trigger driven by AshOban.

The important design property is determinism under time. Every datetime value is expressed as UTC `utc_datetime_usec`. Time-dependent validation goes through `AshDesk.BookingDomain.TimeWindow`, which exposes `now/0` and `latest_start/0`. Test code does not depend on wall-clock scheduling latency; it asserts on enqueued jobs, performs individual workers directly, or uses AshOban’s test helpers to schedule and run triggers with an explicit scheduled timestamp. This keeps expiry assertions predictable across machines and environments.

A booking begins in `pending`. It may transition to `confirmed` or `cancelled`, or, if `expires_at` has passed when the worker runs, to `expired`. Once confirmed or cancelled, the expiry logic no longer changes its state, but the database exclusion constraint still governs overlapping bookings while the row remains in `pending` or `confirmed`.

## Project Structure

The expiry feature crosses four layers:

- **Resource layer**: `Booking` declares state transitions, Postgres constraints, and the AshOban trigger definition.
- **Domain layer**: `BookingDomain` registers the resource and applies default authorization.
- **Configuration layer**: `config.exs` wires Oban engines, queues, pruning, and cron configuration for the application.
- **Test layer**: `booking_expiration_test.exs` and `fixtures.ex` provide deterministic fixtures and Oban verification helpers.

```mermaid
flowchart TB
    Request["Synchronous create request"] --> Booking["Booking.create"]
    Booking --> Validate["Validation using TimeWindow.now"]
    Validate --> SetExpiresAt["Set expires_at at creation time"]
    SetExpiresAt --> ObanEnqueue["AshOban.build_trigger(:expire) + Oban.insert!"]
    ObanEnqueue --> Cron["Oban scheduler at * * * * *"]
    Cron --> ReadQuery["Scan bookings where status = pending<br/>and expires_at <= now()"]
    ReadQuery --> Worker["ExpireWorker.execute"]
    Worker --> StateMachine["State machine expire transition"]
    StateMachine --> Expired["Row updated to status = expired"]
```

**Diagram sources**
- [booking.ex:94-173](file://lib/ash_desk/booking_domain/booking.ex#L94-L173)
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [config.exs:12-19](file://config/config.exs#L12-L19)

**Section sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [config.exs:1-145](file://config/config.exs#L1-L145)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Core Components

### Booking resource

The `Booking` resource is the center of this feature. Its lifecycle is described as:

```mermaid
stateDiagram-v2
    [*] --> pending
    pending --> confirmed : confirm
    pending --> cancelled : cancel
    pending --> expired : expire
    confirmed --> cancelled : cancel
```

**Diagram sources**
- [booking.ex:33-43](file://lib/ash_desk/booking_domain/booking.ex#L33-L43)

The `create` action accepts `expires_at`. It validates `start_time` relative to `TimeWindow.now/0` and `TimeWindow.latest_start/0`, verifies that `end_time` equals `start_time + hours`, and then enqueues an `:expire` trigger whose scheduled time is `expires_at`.

The update actions are small and explicit:

| Action | Target state | Input effect |
|---|---|---|
| `confirm` | `confirmed` | Validates `expires_at > now()` and fails with “booking has expired” otherwise. |
| `cancel` | `cancelled` | Allowed from `pending` or `confirmed`. |
| `expire` | `expired` | Allowed only from `pending`. |
| `destroy` | removed | Primary destroy action. |

Because `expire` is both a read-processed trigger target and an explicit update action, the same `transition_state(:expired)` change appears in two places. Tests call the update action directly and also exercise the trigger path; both paths should reach `status == :expired`.

**Section sources**
- [booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)

### Time window helpers

`AshDesk.BookingDomain.TimeWindow` isolates clock access:

| Function | Purpose | Return model |
|---|---|---|
| `now/0` | Current UTC time used by validations. | `DateTime` in UTC. |
| `latest_start/0` | Horizon 365 days ahead. | `DateTime` in UTC. |

These functions are called through module references in validation clauses rather than literal `DateTime.utc_now/0` calls. That makes them injectable for tests without changing validation expressions.

**Section sources**
- [time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)

### Domain registration

`BookingDomain` registers `Facility`, `Booking`, and `NegotiationOffer`. Its `authorization do authorize :always end` block authorizes every action by default. The domain itself does not define the trigger; the trigger is a per-resource AshOban extension.

**Section sources**
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Database schema

The migration creates `bookings` with `status`, `expires_at`, `start_time`, `end_time`, `facility_id`, and UTC timestamps. `inserted_at` and `updated_at` use `(now() AT TIME ZONE 'utc')`. The exclusion constraint `bookings_no_overlap` covers `(facility_id, tsrange(start_time, end_time))` only while `status IN ('pending', 'confirmed')`.

| Column | Type | Nullability | Default or role |
|---|---|---|---|
| `id` | `uuid` | not null | Generated primary key. |
| `facility_id` | `uuid` | not null | Foreign key to `facilities`. |
| `start_time` | `utc_datetime_usec` | not null | Booking start. |
| `end_time` | `utc_datetime_usec` | not null | Booking end. |
| `hours` | `bigint` | not null | Derived duration. |
| `agreed_hourly_rate` | `decimal` | not null | Pricing input. |
| `total_price` | `decimal` | not null | Pricing output. |
| `cancellation_policy` | `text` | not null | Default `non_refundable`. |
| `caller_fingerprint` | `text` | nullable | Client identifier. |
| `expires_at` | `utc_datetime_usec` | not null | Scheduling boundary for the expire trigger. |
| `status` | `text` | not null | Default `pending`. |
| `inserted_at` | `utc_datetime_usec` | not null | UTC insert time. |
| `updated_at` | `utc_datetime_usec` | not null | UTC update time. |

**Section sources**
- [20261219081427_add_booking_domain.exs:11-38](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L11-L38)
- [20261219081427_add_booking_domain.exs:47-71](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L47-L71)

## Architecture Overview

The complete flow combines the synchronous request path, the asynchronous trigger scan, and the state machine.

```mermaid
sequenceDiagram
    participant Client as "API client"
    participant Booking as "Booking.create"
    participant TimeWindow as "TimeWindow"
    participant Repo as "PostgreSQL"
    participant Oban as "Oban queue"
    participant Scheduler as "Cron scheduler"
    participant Worker as "ExpireWorker"
    participant StateMachine as "State machine"

    Client->>Booking: Create with facility_id,<br/>start_time, end_time, hours, expires_at
    Booking->>TimeWindow: now()/latest_start()
    TimeWindow-->>Booking: Current UTC DateTime
    Booking->>Repo: Insert booking with status = pending
    Booking->>Oban: Build and insert :expire trigger<br/>scheduled at expires_at
    Booking-->>Client: Created booking

    Scheduler->>Scheduler: Execute at * * * * *
    Scheduler->>Repo: Scan where status = pending<br/>and expires_at <= now()
    Repo-->>Scheduler: Matching rows
    Scheduler->>Worker: Execute ExpireWorker
    Worker->>StateMachine: Apply expire transition
    StateMachine-->>Worker: Status changed to expired
    Worker-->>Scheduler: Success or failure
```

**Diagram sources**
- [booking.ex:33-173](file://lib/ash_desk/booking_domain/booking.ex#L33-L173)
- [time_window.ex:7-12](file://lib/ash_desk/booking_domain/time_window.ex#L7-L12)
- [config.exs:12-19](file://config/config.exs#L12-L19)
- [booking_expiration_test.exs:63-115](file://test/ash_desk/booking_expiration_test.exs#L63-L115)

## Detailed Component Analysis

### Why expiry is not part of the synchronous path

Creating a booking must remain fast because the caller expects a prompt response. Moving background expiration work out of the request body avoids three problems:

1. **Latency risk**: If reaping ran synchronously, every booking insert could incur extra reads, scans, or transaction work unrelated to the user's intent.
2. **Atomicity mismatch**: The request is about ownership of a slot. Expiry is a maintenance sweep over rows that already exist.
3. **Deterministic control**: The server sets `expires_at` immediately, so the future decision point is stored data instead of runtime timing during insertion.

After insert, the `after_action` builds an Oban trigger for `:expire` and inserts it. Its `scheduled_at` is the booking's own `expires_at`. No blocking reaping occurs during creation.

```mermaid
flowchart TD
    Start(["Create entry"]) --> Accept["Accept create payload"]
    Accept --> ValidateTime["Validate start_time against TimeWindow"]
    ValidateTime --> ValidateEnd["Validate end_time === start_time + hours"]
    ValidateEnd --> Persist["Insert booking with status = pending"]
    Persist --> EnqueueTrigger["Build :expire trigger<br/>scheduled_at = expires_at"]
    EnqueueTrigger --> Return(["Return created booking"])
    Return --> Background["Background Oban scan"]
    Background --> ExpireRows{"Pending and<br/>expires_at <= now?"}
    ExpireRows -->|Yes| MarkExpired["Transition to expired"]
    ExpireRows -->|No| Idle(["No change"])
```

**Diagram sources**
- [booking.ex:94-173](file://lib/ash_desk/booking_domain/booking.ex#L94-L173)
- [time_window.ex:7-12](file://lib/ash_desk/booking_domain/time_window.ex#L7-L12)

**Section sources**
- [booking.ex:94-173](file://lib/ash_desk/booking_domain/booking.ex#L94-L173)

### Oban trigger and scheduler wiring

The trigger is declared inside the `oban do` section of the resource. Key parts:

| Setting | Value | Effect |
|---|---|---|
| `action` | `:expire` | Matches the update action named `expire`. |
| `scheduler_cron` | `* * * * *` | Runs every minute. |
| `queue` | `default` | Uses `default` with limit `5`. |
| `read_action` | `read` | Resource-level read query used by the scheduler. |
| `worker_read_action` | `read` | Row loading strategy for triggered workers. |
| `max_attempts` | `1` | One execution attempt. |
| `default_actor` | `%{admin: true}` | Background work uses admin context. |
| `where` | `status == :pending and expires_at <= now()` | Restricts selection to eligible pending rows. |
| `worker_module_name` | `AshDesk.BookingDomain.Booking.ExpireWorker` | Fully qualified worker module reference. |
| `scheduler_module_name` | `AshDesk.BookingDomain.Booking.ExpireScheduler` | Fully qualified scheduler module reference. |

There is no `read` action defined in the `actions` section beyond the explicitly named `read` with pagination and the `booking_status` helper. The `where` clause is evaluated by the Oban integration, and test coverage asserts eligibility through `assert_would_schedule` and `refute_would_schedule`.

Cron configuration lives in `config.exs`:

- `ash_oban pro?: false` disables production-only probe mode.
- `ash_desk Oban engine notifier queues poll_interval lifeline pruner repo cron` defines the full engine stack.
- `poll_interval` is `45_000` milliseconds.
- `cron.crontab` is initialized empty; the resource-level `scheduler_cron "* * * * *"` supplies the per-trigger schedule.
- `ash_domains` includes `[AshDesk.BookingDomain]`, so AshOban knows which domains register resources and their extensions.

**Section sources**
- [booking.ex:66-92](file://lib/ash_desk/booking_domain/booking.ex#L66-L92)
- [config.exs:12-19](file://config/config.exs#L12-L19)
- [config.exs:116-118](file://config/config.exs#L116-L118)

### What the worker does when fired

The worker component represents the bridge between the scan result and the state machine. In this project structure, the trigger refers to:

- Worker: `AshDesk.BookingDomain.Booking.ExpireWorker`
- Scheduler: `AshDesk.BookingDomain.Booking.ExpireScheduler`

The test file aliases and invokes that exact worker module, confirming the naming convention used by the resource declaration. When the scheduled scan produces a row, the worker receives the primary key argument `{"id" => booking.id}` and executes the configured worker type. Because the trigger maps to the `:expire` action, the effective business step is:

1. Load the row identified by primary key.
2. Apply the update action named `expire`.
3. Transition the state machine from `pending` to `expired`.
4. Persist the updated row.

The test performing a job asserts:

- The worker name equals the stringified `ExpireWorker`.
- The job stores `"primary_key"` with the booking ID.
- `max_attempts` is `1`.
- The job's `scheduled_at` differs from `expires_at` by at most one second.

These details make the worker invocation observable and deterministic.

**Section sources**
- [booking.ex:77-92](file://lib/ash_desk/booking_domain/booking.ex#L77-L92)
- [booking_expiration_test.exs:27-39](file://test/ash_desk/booking_expiration_test.exs#L27-L39)
- [fixtures.ex:38-71](file://test/support/fixtures.ex#L38-L71)

### Interaction with the state machine and other states

The `expire` transition is explicitly `from: :pending to: :expired`. This guards the operation:

- A `confirmed` booking cannot be expired back to `expired` by the transition.
- A `cancelled` booking cannot be expired by the transition.
- Only `pending` becomes `expired`.

However, the scheduler's `where` clause is also selective: `status == :pending and expires_at <= now()`. This means a confirmed or cancelled booking should not appear in the trigger's read results, and even if a row were present, the transition guard would reject the state change.

```mermaid
flowchart TD
    Query["Read eligible rows"] --> CheckPending{"status == pending"}
    CheckPending -->|No| Skip["Skip row"]
    CheckPending -->|Yes| CheckTime{"expires_at <= now()"}
    CheckTime -->|No| Skip
    CheckTime -->|Yes| TryExpire["Run ExpireWorker / expire action"]
    TryExpire --> TransitionCheck{"Current state == pending?"}
    TransitionCheck -->|Yes| ToExpired["Set status = expired"]
    TransitionCheck -->|No| Reject["Reject invalid transition"]
```

**Diagram sources**
- [booking.ex:33-43](file://lib/ash_desk/booking_domain/booking.ex#L33-L43)
- [booking.ex:66-92](file://lib/ash_desk/booking_domain/booking.ex#L66-L92)
- [booking_expiration_test.exs:63-115](file://test/ash_desk/booking_expiration_test.exs#L63-L115)

### Full timeline examples

#### Example 1: Normal pending-to-expired lifetime

| Step | Event | Result |
|---|---|---|
| 1 | Caller creates a booking. | `status = pending`; `expires_at` set. |
| 2 | `after_action` enqueues `:expire`. | Job scheduled near `expires_at`. |
| 3 | Next scheduler tick or job execution. | Worker loads booking by primary key. |
| 4 | Update action `expire` runs. | State changes to `expired`. |
| 5 | Re-read. | `status == :expired`; `expires_at` unchanged. |

The first test creates a booking with a future `expires_at` and asserts that exactly one `:expire` job was triggered. The second test inserts a booking whose `expires_at` is five seconds in the past, performs the worker job directly, reloads the record, and asserts `status == :expired`.

#### Example 2: Selectivity across states

The third test constructs four bookings:

1. Future `expires_at`, still `pending`.
2. Future `expires_at`, transitioned to `confirmed`.
3. Past `expires_at`, transitioned to `cancelled`.
4. Past `expires_at`, remaining `pending`.

It then verifies:

- Only the fourth row can schedule an `:expire` trigger.
- A direct scheduler run succeeds for matching rows.
- After the run, the fourth row is `expired`, while the first, second, and third rows retain their original statuses.

This is the strongest evidence that the combined filter and state-machine guard prevent confirmed and cancelled bookings from becoming expired.

**Section sources**
- [booking_expiration_test.exs:23-115](file://test/ash_desk/booking_expiration_test.exs#L23-L115)

### Test determinism and time handling

Expiry must not rely on real wall-clock delays. `BookingExpirationTest` opts into synchronous test behavior with `async: false`, includes `AshOban.Test`, and uses these strategies:

| Technique | Where it appears | Purpose |
|---|---|---|
| Fixture defaults | `Fixtures.booking_fixture/2` | Provides future-ish `start_time` and computed `end_time`. |
| Explicit `expires_at` | Multiple tests | Controls trigger timing deterministically. |
| `assert_triggered` | First expire test | Confirms enqueuing and worker metadata. |
| `all_enqueued(worker:)` | Second expire test | Retrieves the queued job. |
| `perform_job(worker, args)` | Second expire test | Executes the worker without waiting for the scheduler. |
| `assert_would_schedule` / `refute_would_schedule` | Third expire test | Verifies eligibility without running the full scheduler. |
| `schedule_and_run_triggers/2` | Third expire test | Runs triggers against an explicit scheduled timestamp. |

The fixture builds `start_time` as `DateTime.utc_now() + 3600` seconds and truncates to whole seconds. This keeps test bookings valid under `start_time > now()` without depending on milliseconds. All comparisons truncate to seconds, reducing microsecond scheduling jitter.

If additional determinism is required, the natural extension points are:

- Override or alias `TimeWindow.now/0` in test setup before creating records.
- Keep all comparison helpers in `TimeWindow` rather than scattered `DateTime.utc_now/0` calls.
- Prefer job-perform and trigger-schedule helpers over real sleep-based schedules.

The existing tests already show the preferred pattern: assert the job exists, then invoke the worker directly.

**Section sources**
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [fixtures.ex:38-71](file://test/support/fixtures.ex#L38-L71)
- [time_window.ex:7-12](file://lib/ash_desk/booking_domain/time_window.ex#L7-L12)

## Dependency Analysis

```mermaid
graph LR
    Mix["mix.exs dependencies"] --> Oban["oban ~&gt; 2.0"]
    Mix --> AshOban["ash_oban ~&gt; 0.10"]
    Mix --> AshStateMachine["ash_state_machine ~&gt; 0.3"]
    Mix --> AshPostgres["ash_postgres ~&gt; 2.0"]
    Mix --> Ash["ash ~&gt; 3.0"]

    Config["config.exs"] --> ObanConfig["Oban engine, notifier, queues,<br/>repo, cron"]
    Config --> Domains["ash_domains = [BookingDomain]"]

    Domain["BookingDomain"] --> Resource["Booking resource"]
    Resource --> StateMachine["AshStateMachine"]
    Resource --> ObanExtension["AshOban extension"]
    Resource --> TimeWindow["TimeWindow.now/latest_start"]

    Migration["AddOban migration"] --> Repo["Oban tables via Oban.Migration"]
    BookingMigration["AddBookingDomain migration"] --> Bookings["bookings table and exclusion constraint"]
```

**Diagram sources**
- [mix.exs:76-133](file://mix.exs#L76-L133)
- [config.exs:12-19](file://config/config.exs#L12-L19)
- [config.exs:116-118](file://config/config.exs#L116-L118)
- [booking.ex:12-92](file://lib/ash_desk/booking_domain/booking.ex#L12-L92)
- [20261210052848_add_oban.exs:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)
- [20261219081427_add_booking_domain.exs:11-71](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L11-L71)

Coupling summary:

- `Booking` depends directly on `AshOban` and `AshStateMachine` extensions.
- Validation depends on `TimeWindow`, not raw `DateTime`.
- Configuration connects `BookingDomain` to the shared `ash_desk Oban` configuration.
- Migrations supply both Oban tables and the booking schema.

Indirect responsibilities include:

- `BookingDomain.authorization` provides per-resource policy baseline.
- `mix.exs` dependency versions constrain runtime behavior.
- `runtime.exs` overrides environment-specific endpoints and database URL handling. It does not modify Oban or expiry behavior directly.

**Section sources**
- [mix.exs:76-133](file://mix.exs#L76-L133)
- [config.exs:12-19](file://config/config.exs#L12-L19)
- [config.exs:116-145](file://config/config.exs#L116-L145)
- [runtime.exs:1-147](file://config/runtime.exs#L1-L147)

## Performance Considerations

The current design favors simple correctness over aggressive batching:

| Concern | Current behavior | Implication |
|---|---|---|
| Request cost | Expiry work is enqueued, not executed synchronously. | Create requests stay bounded by one insert plus one Oban enqueue. |
| Scan frequency | `scheduler_cron "* * * * *"` plus `poll_interval: 45_000`. | Work runs approximately every minute after each poll. |
| Read scope | Trigger `where` limits rows to `pending` with past-due `expires_at`. | Non-expired and terminal rows are excluded. |
| Retry behavior | `max_attempts: 1`. | Failed expirations do not automatically retry. |
| Queue capacity | `default` queue limit `5`. | Moderate burst acceptance, with downstream queuing when full. |
| Pruning | `pruner.max_age: {1, :day}`. | Old completed or failed jobs age out within a day. |
| Lifeline rescue | `{2, :hours}`. | Long-running processes can survive restarts up to two hours. |

Optimization opportunities visible in the repository:

1. The worker currently operates per matched primary key. If many rows match the same trigger batch, consider whether batch updates can be performed atomically.
2. The resource-level `read` action should remain keyed by booking identity so the worker read path stays efficient.
3. `max_attempts: 1` means transient failures require manual intervention or an additional retry layer.
4. Indexing for the trigger condition matters. The condition filters on `status` and `expires_at`; an index on those columns would improve performance once volumes grow.
5. The cron expression and poll interval together introduce a small scheduling window. For strict compliance scenarios, document the maximum possible delay around one minute plus poll overhead.

[No sources needed since this section provides general guidance grounded in already-cited configuration and trigger settings]

## Troubleshooting Guide

### Jobs do not run locally

Common causes:

1. **No Oban process is started.** The application configures Oban, but the node must run the engine for jobs to execute.
2. **Crontab is empty at the top level.** `config.exs` sets `cron.crontab: []`; per-resource `scheduler_cron "* * * * *"` supplies the schedule. If the scheduler module is missing or misnamed, resource declarations will not produce usable schedules.
3. **Poll interval is 45 seconds.** Even correct configuration means jobs are checked roughly every 45 seconds. Do not expect immediate sub-second scheduling.
4. **Test code bypasses real scheduling.** The recommended approach is `assert_triggered`, `perform_job`, or `schedule_and_run_triggers`. Sleeping in tests is flaky.

Recommended checks:

- Verify Oban tables exist via the `20261210052848_add_oban.exs` migration.
- Confirm `ash_domains: [AshDesk.BookingDomain]` in `config.exs`.
- Run the expiry tests without sleeps; they cover triggering, eligibility, and result states.

### Timezone assumptions

All persistence types are `utc_datetime_usec`. Timestamp column defaults use `(now() AT TIME ZONE 'utc')`. Validations and latest-start calculations go through `TimeWindow.now/0`, which returns `DateTime.utc_now()`. The practical rule is:

- Treat every datetime as UTC.
- Do not compare `expires_at` against local wall time.
- Let `expires_at <= now()` use a UTC-aware comparison.
- Truncate to seconds in tests to remove microsecond drift.

### Retries and stranded pending bookings

Because `max_attempts: 1`, a failed `expire` action will not automatically retry. If the worker crashes between reading and persisting, the row may remain `pending` past `expires_at`. Possible resolution strategies:

1. Inspect failed or dead-letter Oban jobs for primary keys that should have expired.
2. Identify rows with `status = pending` and `expires_at < now()`.
3. Manually apply the `expire` update action or re-enqueue the trigger job.
4. Add retries only if the worker logic is idempotent.
5. Preserve observability by logging the booking ID associated with every failed transition.

Note also that `update: expire` transitions strictly from `pending` to `expired`. Calling it against a non-pending row will fail, which prevents accidental rewriting of confirmed or cancelled bookings.

### Confirmation rejected after expiry

The `confirm` update validates `expires_at > now()` and rejects older bookings with “booking has expired.” Combined with the fact that the worker can only mutate `pending` rows, confirmed or cancelled bookings are protected from expiry reassignment.

### Overlap and cancellation edge cases

The `bookings_no_overlap` exclusion constraint covers `('pending', 'confirmed')` only. An `expired` or `cancelled` booking cannot create a new overlap conflict through that constraint. A confirmed booking can still be cancelled, transitioning to `cancelled`.

**Section sources**
- [config.exs:12-19](file://config/config.exs#L12-L19)
- [20261210052848_add_oban.exs:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)
- [booking.ex:66-169](file://lib/ash_desk/booking_domain/booking.ex#L66-L169)
- [booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Conclusion

Scheduled expiry keeps the booking request path synchronous and predictable. Creation sets `expires_at` and enqueues one lightweight Oban trigger. The trigger scans for pending rows whose `expires_at` has passed, then uses the `expire` state transition to mark them `expired`. Confirmed and cancelled bookings are excluded both by the filter and by the state-machine guard.

Tests avoid flakiness by asserting on job metadata, calling the worker directly, or invoking AshOban trigger runners with an explicit scheduled time. Time is consistently expressed as UTC. Production operators should monitor the single-attempt worker and ensure that failed expirations are retried safely, either manually or through an idempotent retry implementation.