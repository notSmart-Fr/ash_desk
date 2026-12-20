# Asynchronous Expiry Trigger (`Oban`)

<cite>
**Referenced Files in This Document **
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [config/config.exs](file://config/config.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/test.exs](file://config/test.exs)
- [priv/repo/migrations/20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [mix.exs](file://mix.exs)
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

This document explains the asynchronous expiry mechanism for bookings, which is wired up through the `oban` extension block on the `AshDesk.BookingDomain.Booking` resource. The mechanism has two cooperating parts:

1. **The expiry trigger (scheduler side)** — an Oban job definition configured inside an `oban do` block. It binds to the `update :expire` action, runs every minute via a cron expression, and only selects rows whose status is still `:pending` and whose `expires_at` timestamp has already passed. When it runs the trigger, Oban invokes the `:expire` action, which transitions the booking from `:pending` to `:expired`.
2. **The enqueue path (worker creation side)** — an `after_action` hook installed on `create :create` that builds an `AshOban` trigger using `AshOban.build_trigger(:expire, scheduled_at: booking.expires_at)` and immediately persists it into the Oban queue with `Oban.insert!()`.

Together these ensure that once the `expires_at` moment arrives, a background process discovers the row, verifies it is still eligible, and mutates it atomically into the `:expired` state. Because the job is inserted asynchronously off the request path, creating a booking returns to the caller synchronously and does not wait for expiration.

## Project Structure

The expiry mechanism touches three layers of the application:

- **Domain layer** — `lib/ash_desk/booking_domain/booking.ex` declares the `Booking` resource, its state machine, its actions, and the `oban` triggers configuration.
- **Infrastructure layer** — `config/config.exs` starts the Oban worker supervisor and supplies the engine/notifier/queue config; `lib/ash_desk/application.ex` registers `{Oban, ...}` as a supervised child; the migration `priv/repo/migrations/20261210052848_add_oban.exs` creates the `oban_jobs` table; `priv/repo/migrations/20261219081427_add_booking_domain.exs` creates the `bookings` table with `status` and `expires_at` columns.
- **Verification layer** — `test/ash_desk/booking_expiration_test.exs` asserts the enqueue behavior, the eligibility gating, and the eventual transition.

```mermaid
graph TB
    subgraph "Client Request"
        API["Phoenix / AshJsonApi create call"]
    end

    subgraph "Resource Layer"
        Resource["AshDesk.BookingDomain.Booking<br/>resource + oban triggers"]
        Actions["actions: create, confirm,<br/>cancel, expire, read"]
        SM["state_machine<br/>pending -> confirmed/cancelled/expired"]
    end

    subgraph "Background Layer"
        ObanSup["Oban supervisor"]
        Scheduler["ExpireScheduler (cron)"]
        Worker["ExpireWorker"]
    end

    subgraph "Persistence"
        ObanDB["oban_jobs"]
        BookingDB[("bookings")]
    end

    subgraph "Notification"
        PubSub["Phoenix.PubSub<br/>Ash.Notifier.PubSub"]
    end

    API --> Actions
    Actions --> Resource
    Resource --> ObanSup
    ObanSup --> Scheduler
    Scheduler --> Worker
    Worker --> BookingDB
    Scheduler --> ObanDB
    BookingDB --> PubSub
```

**Diagram sources **
- [lib/ash_desk/booking_domain/booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:1-200](file://lib/ash_desk/booking_domain/booking.ex#L1-L200)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [priv/repo/migrations/20261210052848_add_oban.exs:1-7](file://priv/repo/migrations/20261210052848_add_oban.exs#L1-L7)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)

## Core Components

### The `oban` Triggers Block on `Booking`

The `oban` extension is declared next to the `use Ash.Resource` form alongside `AshStateMachine`, `AshJsonApi.Resource`, and `AshOban`, along with `notifiers: [Ash.Notifier.PubSub]` so that state changes are broadcast over Phoenix.PubSub. Inside the block there is a single `trigger :expire` definition whose options determine exactly when and how rows are picked up and mutated.

| Option | Value | Effect |
| --- | --- | --- |
| `action :expire` | `update :expire` | Binds the trigger to the `update :expire` action, whose change is `transition_state(:expired)`. |
| `scheduler_cron "* * * * *"` | Cron minutely | Evaluates through Oban's scheduler module `AshDesk.BookingDomain.Booking.ExpireScheduler` once per minute. |
| `queue :default` | `:default` | Places jobs into the default Oban queue. |
| `max_attempts 1` | `1` | Each job is attempted at most once; no retries beyond the first failure. |
| `read_action :read` | `:read` | The read action used by the trigger to select candidate rows before mutating. |
| `worker_read_action :read` | `:read` | The read action invoked by the generated worker to fetch each individual booking by primary key. |
| `where expr(status == :pending and expires_at <= now())` | Expression | Database-level predicate limiting selection to pending bookings whose `expires_at` has already passed. |
| `default_actor %{admin: true}` | Map | Forces the actor context to `admin: true`, bypassing policy restrictions on the mutate path. |
| `worker_module_name AshDesk.BookingDomain.Booking.ExpireWorker` | Module | Names the generated worker module. |
| `scheduler_module_name AshDesk.BookingDomain.Booking.ExpireScheduler` | Module | Names the generated scheduler module evaluated by the cron engine. |

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:80-105](file://lib/ash_desk/booking_domain/booking.ex#L80-L105)

### The `create :create` Enqueue Hook

Inside the `actions do` block, `create :create` accepts the fields needed to construct a booking plus `expires_at`, validates timing constraints, and installs an `after_action` change. That change calls `AshOban.build_trigger(:expire, scheduled_at: booking.expires_at)` and pipes the resulting struct into `Oban.insert!()`, returning `{ok, booking}`.

Key behaviors of this hook:

- It runs **after** the booking row has been committed to the database, so `scheduled_at` can be safely read from the persisted `booking` record.
- `scheduled_at:` pins the job's execution time to the booking's `expires_at`; Oban will not run the job until the current clock reaches or passes that value.
- Because the call is made directly inside the action and the result returned, the HTTP handler for `create` does not block waiting for the job to execute.
- The built trigger records the booking's primary key (its `id`) in `args["primary_key"]`, which the generated `ExpireWorker` reads back to load the row later.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:135-188](file://lib/ash_desk/booking_domain/booking.ex#L135-L188)

### Supporting State Machine and Actions

The `state_machine do` block defines `status` as the state attribute with `initial_states [:pending]` and `default_initial_state :pending`. Three transitions exist: `confirm` (`:pending` → `:confirmed`), `cancel` (from either `:pending` or `:confirmed` → `:cancelled`), and `expire` (from `:pending` → `:expired`). The `update :expire` action exists solely to declare the transition contract; its body is the single-line `change transition_state(:expired)`.

Two additional validations on `create :create` gate bookings that would otherwise be expired at creation time:

- `start_time` must be greater than `TimeWindow.now/0` (must be in the future).
- `start_time` must be less than or equal to `TimeWindow.latest_start/0` (must fall within the next 365 days).
- A custom validator ensures `end_time == start_time + hours`.

There is also an `update :confirm` action whose validation rejects the mutation if `expires_at` is not greater than `TimeWindow.now/0`, meaning a caller cannot confirm a booking after its `expires_at` boundary has passed.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:45-70](file://lib/ash_desk/booking_domain/booking.ex#L45-L70)
- [lib/ash_desk/booking_domain/booking.ex:135-196](file://lib/ash_desk/booking_domain/booking.ex#L135-L196)

## Architecture Overview

The following sequence diagram shows the full lifecycle from booking creation through the asynchronous expiry transition and PubSub notification.

```mermaid
sequenceDiagram
    participant Client as "HTTP Client"
    participant API as "AshJsonApi create"
    participant Resource as "Booking.create"
    participant AfterHook as "after_action hook"
    participant Oban as "Oban.insert!()"
    participant Scheduler as "ExpireScheduler"
    participant Worker as "ExpireWorker"
    participant DB as "bookings table"
    participant PubSub as "Phoenix.PubSub"

    Client->>API: POST /bookings {expires_at, ...}
    API->>Resource: create(changeset)
    Resource->>DB: INSERT INTO bookings (status=pending, ...)
    Resource-->>AfterHook: booking persisted
    AfterHook->>Oban: build_trigger(:expire, scheduled_at=expires_at)
    Oban->>Oban: insert job with args.primary_key.id
    AfterHook-->>Resource: return {ok, booking}
    Resource-->>API: {ok, booking}
    API-->>Client: synchronous response

    Note over Scheduler: Next-minute tick (scheduler_cron "* * * * *")

    Scheduler->>DB: SELECT where status=:pending and expires_at<=now()
    DB-->>Scheduler: matching pending rows
    Scheduler->>Worker: enqueue ExpireWorker with primary_key
    Worker->>DB: read booking by id (worker_read_action :read)
    Worker->>Resource: update :expire(actor: admin:true)
    Resource->>DB: UPDATE bookings SET status=expired
    Resource->>PubSub: broadcast expiry event
```

**Diagram sources **
- [lib/ash_desk/booking_domain/booking.ex:135-188](file://lib/ash_desk/booking_domain/booking.ex#L135-L188)
- [lib/ash_desk/booking_domain/booking.ex:80-105](file://lib/ash_desk/booking_domain/booking.ex#L80-L105)
- [lib/ash_desk/application.ex:17-27](file://lib/ash_desk/application.ex#L17-L27)

### Timeline Diagram: Create → Insert Trigger → Cron Tick → Read → Expire → PubSub

```mermaid
timeline
    title Booking Creation to Expiry Timeline
    section T = 0ms : Request Path (Synchronous)
        T+0 : Client sends POST /bookings
        T+1 : Resource creates booking with status :pending
        T+2 : after_action builds trigger with scheduled_at = expires_at
        T+3 : Oban.insert!() persists job into oban_jobs
        T+4 : Response returns {ok, booking} immediately
    section T = expires_at : Job Eligibility Window
        T+X : Current clock >= booking.expires_at
        T+Y : Oban engine reads jobs where scheduled_at <= now()
    section T = next minute : Cron Tick
        T+Z : ExpireScheduler runs ("* * * * *")
        T+Z+1 : WHERE clause filters status == :pending AND expires_at <= now()
        T+Z+2 : ExpireWorker loads booking by id via read action
        T+Z+3 : update :expire runs transition_state(:expired)
        T+Z+4 : PubSub broadcasts expiry event to subscribers
    section Observability
        T+any : Status remains :pending until next eligible cron tick
```

[No sources needed since this diagram shows conceptual workflow, not actual code structure]

## Detailed Component Analysis

### Component A — The `oban` Trigger Configuration

The trigger configuration block is the central artifact that describes scheduling, qualification, and execution semantics. Its options map directly to generated types in the Oban pipeline.

#### Class-style View of Generated Components

```mermaid
classDiagram
    class Booking {
        +string id
        +datetime start_time
        +datetime end_time
        +bigint hours
        +decimal agreed_hourly_rate
        +decimal total_price
        +string cancellation_policy
        +text caller_fingerprint
        +datetime expires_at
        +text status
        +uuid facility_id
    }

    class ExpireTrigger {
        +string name
        +atom action
        +string scheduler_cron
        +atom queue
        +integer max_attempts
        +string where
        +map default_actor
        +module worker_module_name
        +module scheduler_module_name
    }

    class ExpireWorker {
        +perform(args) string
    }

    class ExpireScheduler {
        +schedule() list
    }

    class ExpireAction {
        +transition_state(target) void
    }

    Booking --> ExpireTrigger : "declares triggers on"
    ExpireTrigger --> ExpireWorker : "generates"
    ExpireTrigger --> ExpireScheduler : "generates"
    ExpireTrigger --> ExpireAction : "binds to"
    ExpireWorker --> ExpireAction : "invokes on perform"
```

**Diagram sources **
- [lib/ash_desk/booking_domain/booking.ex:80-105](file://lib/ash_desk/booking_domain/booking.ex#L80-L105)
- [lib/ash_desk/booking_domain/booking.ex:135-188](file://lib/ash_desk/booking_domain/booking.ex#L135-L188)

### Component B — The Enqueue Path (Create Action)

The `after_action` change on `create :create` is a small but critical piece of logic. It constructs a trigger, inserts it, and returns the persisted record. Its placement means the booking row itself is never part of the transactional scope of the trigger insertion — a misbehaving Oban system would not roll back a successful booking creation, which is the desired isolation.

The flowchart below models the exact decision path performed by the action.

```mermaid
flowchart TD
    Start(["create :create invoked"]) --> Accept["accept fields including expires_at"]
    Accept --> ValidateFuture{"start_time > now?"}
    ValidateFuture -->|No| Reject1["error: must be in the future"]
    ValidateFuture -->|Yes| ValidateRange{"start_time within 365 days?"}
    ValidateRange -->|No| Reject2["error: must be within the next 365 days"]
    ValidateRange -->|Yes| ValidateEnd{"end_time == start_time + hours?"}
    ValidateEnd -->|No| Reject3["error: must equal start_time plus hours"]
    ValidateEnd -->|Yes| Persist["INSERT booking status=pending"]
    Persist --> BuildTrigger["build_trigger(:expire, scheduled_at=expires_at)"]
    BuildTrigger --> InsertJob["Oban.insert!(job)"]
    InsertJob --> Return["return ok, booking"]
```

**Diagram sources **
- [lib/ash_desk/booking_domain/booking.ex:135-188](file://lib/ash_desk/booking_domain/booking.ex#L135-L188)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:135-188](file://lib/ash_desk/booking_domain/booking.ex#L135-L188)

### Component C — The `read` Selection Predicate Double-Gating

The `where` clause on the trigger is the safety net that prevents accidental mutation of non-expired rows. It reads `status == :pending and expires_at <= now()`. There are effectively two gates:

1. **Application-level gate** — the `update :confirm` action refuses confirmation when `expires_at` is not greater than `TimeWindow.now/0`.
2. **Database-level gate** — the trigger's `where` expression guarantees only eligible rows are selected at runtime, even if a booking was created without going through `create :create`, or if the `expires_at` column was modified externally.

Because the `where` uses `now()` rather than a fixed timestamp, both gates remain consistent regardless of clock skew between the enqueue moment and the cron tick.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:105-112](file://lib/ash_desk/booking_domain/booking.ex#L105-L112)
- [lib/ash_desk/booking_domain/booking.ex:170-179](file://lib/ash_desk/booking_domain/booking.ex#L170-L179)

### Component D — The Scheduler Cron and Module Naming

`scheduler_cron "* * * * *"` instructs Oban's cron engine to evaluate this trigger every minute. The generated scheduler module is named explicitly via `scheduler_module_name AshDesk.BookingDomain.Booking.ExpireScheduler`, which is what the cron subsystem resolves at schedule time. The corresponding worker module is `AshDesk.BookingDomain.Booking.ExpireWorker`, set via `worker_module_name`.

In `config/config.exs`, Oban's global configuration includes:

- `engine: Oban.Engines.Basic`
- `notifier: Oban.Notifiers.PG`
- `queues: [default: [limit: 5]]`
- `poll_interval: 45_000`
- `lifeline: [rescue_after: {2, :hours}]`
- `pruner: [max_age: {1, :day}]`
- `repo: AshDesk.Repo`
- `cron: [crontab: []]`

The top-level `{Oban, ...}` child registered in `lib/ash_desk/application.ex` supplies `AshOban.config(...)` with the domains list and the `Oban` keyword list, wiring the domain extensions into Oban's runtime.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:82-104](file://lib/ash_desk/booking_domain/booking.ex#L82-L104)
- [config/config.exs:13-22](file://config/config.exs#L13-L22)
- [lib/ash_desk/application.ex:17-21](file://lib/ash_desk/application.ex#L17-L21)

## Dependency Analysis

The expiry mechanism depends on several packages and runtime services. `mix.exs` pulls in `{:oban, "~> 2.0"}` and `{:ash_oban, "~> 0.10"}`, while the resource declares `extensions: [AshStateMachine, AshJsonApi.Resource, AshOban]` and the domain adds `AshDesk.BookingDomain.Booking` as a resource entry.

```mermaid
graph LR
    Mix["mix.exs deps"]
    ObanPkg["oban ~> 2.0"]
    AshObanPkg["ash_oban ~> 0.10"]
    Domain["BookingDomain"]
    Resource["Booking resource"]
    Migration["AddOban migration"]
    Config["config/config.exs Oban config"]
    App["application.ex Oban child"]
    Test["BookingExpirationTest"]

    Mix --> ObanPkg
    Mix --> AshObanPkg
    Resource --> Domain
    Domain --> Resource
    Migration --> ObanPkg
    Config --> App
    App --> ObanPkg
    Test --> ObanPkg
    Test --> AshObanPkg
```

**Diagram sources **
- [mix.exs:68-100](file://mix.exs#L68-L100)
- [lib/ash_desk/booking_domain/booking.ex:18-24](file://lib/ash_desk/booking_domain/booking.ex#L18-L24)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [config/config.exs:13-22](file://config/config.exs#L13-L22)
- [lib/ash_desk/application.ex:17-21](file://lib/ash_desk/application.ex#L17-L21)

**Section sources**
- [mix.exs:68-100](file://mix.exs#L68-L100)
- [lib/ash_desk/booking_domain/booking.ex:18-24](file://lib/ash_desk/booking_domain/booking.ex#L18-L24)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [config/config.exs:13-22](file://config/config.exs#L13-L22)

## Performance Considerations

- **Scheduling granularity** — `scheduler_cron "* * * * *"` ticks once per minute. Any job whose `scheduled_at` lags behind the current time is picked up only at the next tick, so the maximum observed delay between `expires_at` and the actual transition is roughly one minute. Tuning this cadence improves responsiveness at the cost of more frequent database scans.
- **Selectivity of the `where` predicate** — the `expr(status == :pending and expires_at <= now())` filter is applied on the server during `read_action :read`, avoiding loading rows that cannot transition. Indexes on `status` and `expires_at` should be considered if the booking table grows large.
- **Queue capacity** — `queues: [default: [limit: 5]]` caps concurrent work in the default queue. With `max_attempts 1` and no retries, failed expirations surface immediately as failures rather than retried entries.
- **Poll interval vs. cron** — `poll_interval: 45_000` governs how often the basic engine polls for due jobs, whereas `scheduler_cron` controls when the scheduler evaluates the trigger expression. These two timings operate independently and should be understood together.
- **Lifecycle pruner** — `pruner: [max_age: {1, :day}]` removes completed/failed jobs older than one day, preventing unbounded growth of `oban_jobs`.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Why does an expired booking still show `pending` right after creation?

The `create :create` action inserts an Oban job whose `scheduled_at` equals the booking's `expires_at`. The worker only executes when the current clock reaches or exceeds that timestamp, and the scheduler itself runs on the next minute boundary because of `scheduler_cron "* * * * *"`. Until both conditions are met, the row stays `:pending`. This is expected behavior, not a defect.

A practical check: query the job in the `oban_jobs` table for the booking's primary key and confirm that `scheduled_at` matches `expires_at` and that the job has not yet been executed.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:135-188](file://lib/ash_desk/booking_domain/booking.ex#L135-L188)
- [lib/ash_desk/booking_domain/booking.ex:82-83](file://lib/ash_desk/booking_domain/booking.ex#L82-L83)

### How to force-schedule a retry via `Oban.insert!/1`

If a job failed and you want to re-enqueue it manually, use `Oban.insert!/1` with the same shape produced by `AshOban.build_trigger`. Supply a primary key payload identifying the booking (the same `args["primary_key"]` convention the worker expects) and set `scheduled_at` to a past value so the immediate-next tick picks it up. Alternatively, adjust the existing record's `expires_at` to a past timestamp and let the scheduler pick it up on the next evaluation.

The test suite demonstrates the inspection utilities available: `all_enqueued(worker: ExpireWorker)` enumerates enqueued jobs for the worker, and `assert_would_schedule/2` / `refute_would_schedule/2` assert whether a particular booking is eligible for scheduling. `schedule_and_run_triggers({Booking, :expire}, with_scheduled: DateTime.utc_now())` forces evaluation of the trigger expression against a synthetic clock, and `perform_job(ExpireWorker, job.args)` executes a single job in-process.

**Section sources**
- [test/ash_desk/booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

### How to inspect failed attempts

Failures are limited because `max_attempts 1` disables retries entirely. A failed attempt therefore represents a single failure, not a retry backlog. Use the Oban dashboard or query the `oban_jobs` table directly to view failed entries. To narrow results, filter on `worker` equal to the fully qualified module name `AshDesk.BookingDomain.Booking.ExpireWorker`.

The assertion `assert job.max_attempts == 1` in the test confirms the constraint is enforced at construction time.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:88](file://lib/ash_desk/booking_domain/booking.ex#L88)
- [test/ash_desk/booking_expiration_test.exs:28-34](file://test/ash_desk/booking_expiration_test.exs#L28-L34)

### How to adjust `scheduler_cron` for testing

For development or tests where you need faster expiry turnover, override the cron expression to something shorter than one minute. Keep in mind the interaction with `poll_interval: 45_000`: if the scheduler ticks more frequently than the poll interval, the job may not be dequeued until the next poll pass. In the test environment, `config :ash_desk, Oban, testing: :manual` and `AshOban.Test.schedule_and_run_triggers/2` sidestep the real scheduler entirely by evaluating the trigger expression against a supplied clock.

**Section sources**
- [config/config.exs:13-22](file://config/config.exs#L13-L22)
- [config/test.exs:1-8](file://config/test.exs#L1-L8)
- [test/ash_desk/booking_expiration_test.exs:96-124](file://test/ash_desk/booking_expiration_test.exs#L96-L124)

## Conclusion

The asynchronous expiry mechanism is composed of a compact but well-separated pair of concerns: an `after_action` hook that schedules a job pinned to each booking's `expires_at`, and an `oban` trigger that evaluates a strict eligibility predicate once per minute and delegates the mutation to the `update :expire` action. The design keeps the request path short and synchronous, isolates scheduling from persistence, and applies dual gating — at the read/predicate level and at the confirmation-action level — so that only genuinely pending, overdue bookings transition to `:expired`. Operationally, the most common surprise is that `pending` persists until the next cron tick; understanding `scheduled_at` semantics, the `* * * * *` cadence, and `max_attempts 1` resolves nearly all operational questions around visibility, retries, and forced rescheduling.