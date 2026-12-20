# Background Processing & Queues

<cite>
**Referenced Files in This Document**
- [mix.exs](file://mix.exs)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [config/config.exs](file://config/config.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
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

AshDesk uses Oban and AshOban to move the potentially slow, time-sensitive task of expiring pending bookings out of request handling. A booking is created through a normal API call; its expiration job is then enqueued once for each `expires_at` boundary. An asynchronous worker can run later inside the Phoenix process or separately. The state machine prevents repeated mutation once a booking has left the pending state, which keeps the trigger model safe against repeat schedule runs.

This document focuses on how Oban is configured, how AshOban triggers are registered, what scheduling contract the expiry feature provides, and how to operate and troubleshoot it reliably in development and production.

## Project Structure

Background processing touches application startup, domain configuration, resource declaration, database configuration, runtime environment values, and tests that validate the behavior.

```mermaid
flowchart LR
  MixConfig["mix.exs<br/>Dependencies"] --> ConfigExs["config/config.exs<br/>Oban base configuration"]
  ConfigExs --> DevConf["config/dev.exs"]
  ConfigExs --> ProdConf["config/prod.exs"]
  ConfigExs --> RuntimeExs["config/runtime.exs<br/>Runtime values"]
  ConfigExs --> ApplicationEx["lib/ash_desk/application.ex"]
  ApplicationEx --> ObanSupervisor["Oban supervisor under ash_domains"]
  Domain["lib/ash_desk/booking_domain.ex"] --> BookingResource["lib/ash_desk/booking_domain/booking.ex"]
  BookingResource --> ExpiryJob["ExpireWorker and scheduler"]
  TimeWindow["lib/ash_desk/booking_domain/time_window.ex"] --> BookingResource
  Repo["lib/ash_desk/repo.ex"] --> ObanSupervisor
  Repo --> ExpiryJob
  Test["test/ash_desk/booking_expiration_test.exs"] --> BookingResource
```

**Diagram sources**
- [mix.exs:74-84](file://mix.exs#L74-L84)
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)
- [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/booking_domain/booking.ex:10-35](file://lib/ash_desk/booking_domain/booking.ex#L10-L35)
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [test/ash_desk/booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

The project enables Oban by declaring it in dependencies and wiring AshOban into `AshDesk.Application`. Base queue behavior is declared at the bottom of the centralized configuration file, while dev-only endpoint behavior and production database settings live in their respective environment files.

**Section sources**
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)

## Core Components

| Component | Responsibility | Location |
|---|---|---|
| `MixProject` | Declares `oban`, `ash_oban`, `ash_state_machine`, `ash_postgres`, and other runtime dependencies | [mix.exs:98-107](file://mix.exs#L98-L107) |
| `AshDesk.Application` | Starts `AshDesk.Repo`, Oban, cluster services, PubSub, and the Phoenix endpoint | [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29) |
| `AshDesk.Repo` | Postgres repository with extensions and minimum version requirements | [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22) |
| `AshDesk.BookingDomain` | Registers booking resources, JSON:API routing, and tool surface | [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32) |
| `AshDesk.BookingDomain.Booking` | Holds attributes, state machine, PostgreSQL overlap constraint, actions, and Oban trigger | [lib/ash_desk/booking_domain/booking.ex:10-180](file://lib/ash_desk/booking_domain/booking.ex#L10-L180) |
| `TimeWindow` | Supplies deterministic clock captures for validation | [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12) |
| Expiration test | Validates trigger registration, payload shape, scheduling eligibility, one-time attempts, and result transitions | [test/ash_desk/booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124) |

Key behaviors visible in these files:

- `ash_oban` and `oban` are explicit runtime dependencies rather than optional compile-time features.
- Base Oban configuration sets a basic engine, PostgreSQL notifier, `default` queue with five concurrent jobs, 45-second poll interval, lifeline rescue after two hours, and daily pruner age.
- The `ash_domains` key names `AshDesk.BookingDomain`, which is consumed when constructing the Oban supervisor.
- Booking uses `AshStateMachine` and `AshOban` together with `AshPostgres.DataLayer`.
- Creation enqueues exactly one expiration trigger per booking using `scheduled_at: booking.expires_at`.
- The trigger reads past-due, pending bookings every minute.
- Repeated schedule runs only transition records still in the pending state.

**Section sources**
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)
- [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/booking_domain/booking.ex:10-180](file://lib/ash_desk/booking_domain/booking.ex#L10-L180)
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [test/ash_desk/booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)

## Architecture Overview

Oban is registered as part of `AshDesk.Supervisor`. Configuration flows from `ash_desk` into both `ash_oban` and `oban`. The domain declares an Oban extension and trigger; the trigger schedules work that mutates only rows matching its database expression.

```mermaid
graph TB
  MixEx["mix.exs<br/>application and deps"] --> ConfigBase["config/config.exs"]
  ConfigBase --> EnvDev["config/dev.exs"]
  ConfigBase --> EnvProd["config/prod.exs"]
  EnvProd --> RuntimeExs["config/runtime.exs"]
  RuntimeExs --> ConfigBase
  ConfigBase --> AppStart["AshDesk.Application"]
  AppStart --> Repo["AshDesk.Repo"]
  AppStart --> ObanNode["Oban process under Supervisor"]
  ObanNode --> DefaultQueue["Queue: default<br/>Limit: 5"]
  ObanNode --> CronPoll["Scheduler poll"]
  DefaultQueue --> ExpiryWorker["ExpireWorker via AshOban"]
  ExpiryWorker --> Repo
  Repo --> BookingsTable["Bookings table"]
  ExpiryTrigger["Booking expire trigger<br/>Cron: * * * * *"] --> DefaultQueue
```

**Diagram sources**
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)

## Detailed Component Analysis

### Oban Configuration and Supervisor Wiring

Base configuration sets several important properties:

| Setting | Value or Behavior | Meaning |
|---|---|---|
| Engine | Basic | Scheduler runs in-process without a separate distributed scheduler app |
| Notifier | PostgreSQL | Queue notifications use the Postgres listener |
| Queues | `default` with limit 5 | One queue allows up to five simultaneous `ExpireWorker` executions |
| Poll interval | 45,000 ms | Scheduler checks for scheduled work every 45 seconds |
| Lifeline rescue | After two hours | Long-running workers may be rescued after two hours |
| Pruner max age | One day | Completed or failed older jobs are cleaned up after a day |
| Repo | `AshDesk.Repo` | Jobs share the application’s Postgres connection |
| Cron tab | Empty list | Global crontab is empty; cron-like execution is delivered through per-resource triggers |

The `ash_domains` value names `AshDesk.BookingDomain`, so AshOban generates scheduler and worker modules from the `oban` section inside that domain’s resources. The application starts Oban explicitly through `AshOban.config`, passing both domain information and the Oban environment map from `Application.fetch_env!/ :ash_desk, Oban`.

Because `cron.crontab` is empty, global scheduling does not add additional runners; expiration comes exclusively from the trigger generated by `Booking`.

```mermaid
flowchart TD
  Start["Process start"] --> LoadEnv["Load config/config.exs"]
  LoadEnv --> BaseConfig["Store Oban base config under ash_desk"]
  BaseConfig --> ApplyEnv["Apply env-specific config"]
  ApplyEnv --> StartApp["Start AshDesk.Application"]
  StartApp --> FetchDomains["Fetch ash_desk:ash_domains"]
  FetchDomains --> FetchOban["Fetch ash_desk:Oban"]
  FetchOban --> StartOban["Start Oban with AshOban.config"]
  StartOban --> Ready["Default queue and trigger scheduling ready"]
```

**Diagram sources**
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)
- [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29)

**Section sources**
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)
- [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29)

### Trigger Registration and Worker Namespacing

The `Booking` resource registers an Oban trigger named `expire`. It specifies:

- Action name: `expire`
- Cron expression: `* * * * *`
- Queue: `default`
- Read action used for discovery: `read`
- Worker read action: `read`
- Maximum attempts: `1`
- Default actor: `%{admin: true}`
- Worker module: `AshDesk.BookingDomain.Booking.ExpireWorker`
- Scheduler module: `AshDesk.BookingDomain.Booking.ExpireScheduler`
- Expression: status must be `pending` and `expires_at <= now()`

Every create action also enqueues a trigger with `scheduled_at: booking.expires_at`. The test confirms that the generated job maps to this worker, carries `primary_key.id`, limits retries to one attempt, and targets a scheduled time within one second of the booking’s `expires_at`.

The scheduling contract differs slightly between immediate scheduling and periodic scans. The create hook enqueues a single future job. The minute-level trigger performs a read-action-based scan under the same expression. In practice, that means a booking whose `expires_at` has already passed remains eligible until the next successful trigger scan.

```mermaid
sequenceDiagram
  participant Client as "Client"
  participant Api as "Booking create action"
  participant Oban as "Oban default queue"
  participant Scheduler as "ExpireScheduler"
  participant Worker as "ExpireWorker"
  participant DB as "PostgreSQL"

  Client->>Api: Create booking with expires_at
  Api->>Api: Validate times and policy
  Api->>Oban: Enqueue trigger with primary_key.id and scheduled_at
  Api-->>Client: Return created booking
  Scheduler->>DB: Find rows where status is pending<br/>and expires_at is now or earlier
  DB-->>Scheduler: Matching booking rows
  Scheduler->>Oban: Insert expired worker jobs
  Oban->>Worker: Dequeue job if capacity exists
  Worker->>DB: Transition booking to expired
  Worker-->>Scheduler: Job completes once
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [lib/ash_desk/booking_domain/booking.ex:127-179](file://lib/ash_desk/booking_domain/booking.ex#L127-L179)
- [test/ash_desk/booking_expiration_test.exs:30-49](file://test/ash_desk/booking_expiration_test.exs#L30-L49)
- [test/ash_desk/booking_expiration_test.exs:51-78](file://test/ash_desk/booking_expiration_test.exs#L51-L78)
- [test/ash_desk/booking_expiration_test.exs:80-124](file://test/ash_desk/booking_expiration_test.exs#L80-L124)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [lib/ash_desk/booking_domain/booking.ex:127-179](file://lib/ash_desk/booking_domain/booking.ex#L127-L179)
- [test/ash_desk/booking_expiration_test.exs:30-49](file://test/ash_desk/booking_expiration_test.exs#L30-L49)

### Scheduling Contract

#### Qualifying bookings

A booking qualifies for the trigger when:

1. Its `status` is exactly `pending`.
2. Its `expires_at` value is less than or equal to the current time evaluated by the database function referenced in the trigger expression.
3. A row with that primary key still exists in the `bookings` table.

Confirmed, cancelled, and already-expired bookings are excluded by the state filter. Future `expires_at` bookings do not qualify until time advances past their expiry.

#### Idempotency

The state machine treats `expire` as a transition from `pending` to `expired`. Once a booking leaves the pending state, subsequent runs skip it because the trigger expression no longer matches. The maximum-attempts value is also set to `1`, so a failing job is not retried by default.

```mermaid
stateDiagram-v2
  [*] --> Pending
  Pending --> Confirmed : confirm succeeds before expires_at
  Pending --> Cancelled : cancel
  Pending --> Expired : ExpireWorker execute or trigger scan
  Confirmed --> Cancelled : cancel
  Expired --> [*] : lifecycle end
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:24-40](file://lib/ash_desk/booking_domain/booking.ex#L24-L40)
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [lib/ash_desk/booking_domain/booking.ex:170-179](file://lib/ash_desk/booking_domain/booking.ex#L170-L179)
- [test/ash_desk/booking_expiration_test.exs:80-124](file://test/ash_desk/booking_expiration_test.exs#L80-L124)

#### Retries and backoff

Maximum attempts are limited to `1`. If the worker fails, no automatic retry occurs. Therefore, any transient failure during expiry is not self-recovering by default. If the underlying transaction or Postgres operation fails, the booking stays in its prior state until a later trigger scan finds it again—or until an operator reprocesses or reschedules the record. The test verifies `max_attempts` equals one.

#### Work blocking behavior

Request handlers do not wait for background execution. The create action calls `Oban.insert!` for the trigger and returns immediately. Actual mutation happens later when Oban dequeues the job. Only database access, transaction rollback, and worker logic duration matter for the background side; request latency should remain dominated by normal API processing.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [lib/ash_desk/booking_domain/booking.ex:170-179](file://lib/ash_desk/booking_domain/booking.ex#L170-L179)
- [test/ash_desk/booking_expiration_test.exs:30-49](file://test/ash_desk/booking_expiration_test.exs#L30-L49)
- [test/ash_desk/booking_expiration_test.exs:51-78](file://test/ash_desk/booking_expiration_test.exs#L51-L78)
- [test/ash_desk/booking_expiration_test.exs:80-124](file://test/ash_desk/booking_expiration_test.exs#L80-L124)

### ExpireWorker Public Interface and Payload

The generated worker is namespaced as `AshDesk.BookingDomain.Booking.ExpireWorker`. Its public interface follows AshOban conventions:

| Aspect | Description |
|---|---|
| Module | Generated under `AshDesk.BookingDomain.Booking` |
| Name string | Equal to `Oban.Worker.to_string(ExpireWorker)` |
| Input payload | Map carrying a `primary_key` object containing `id` |
| Execution scope | Runs the resource’s `expire` action |
| Actor | Defaults to `%{admin: true}` unless overridden by the caller |
| Return value | Result type expected by the Ash action layer |
| Retry limit | One attempt due to trigger metadata |

The test reads the stored job, executes it, reloads the booking by ID through the booking resource, and asserts the final state is `expired` while the `expires_at` attribute remains unchanged. That establishes the effective input and outcome boundary of the worker invocation.

```mermaid
flowchart LR
  Job["Enqueued Oban job"] --> Args["primary_key.id"]
  Args --> RunAction["Run Booking expire action"]
  RunAction --> StateCheck{"Status is still pending?"}
  StateCheck -->|Yes| SetExpired["Set status to expired"]
  StateCheck -->|No| Noop["Skip transition"]
  SetExpired --> Done["Return success"]
  Noop --> Done
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [lib/ash_desk/booking_domain/booking.ex:170-179](file://lib/ash_desk/booking_domain/booking.ex#L170-L179)
- [test/ash_desk/booking_expiration_test.exs:30-49](file://test/ash_desk/booking_expiration_test.exs#L30-L49)
- [test/ash_desk/booking_expiration_test.exs:51-78](file://test/ash_desk/booking_expiration_test.exs#L51-L78)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [test/ash_desk/booking_expiration_test.exs:30-78](file://test/ash_desk/booking_expiration_test.exs#L30-L78)

### Time Window Semantics and Remote Captures

`TimeWindow.now` returns `DateTime.utc_now()`. Because validations accept remote function captures such as `&AshDesk.BookingDomain.TimeWindow.now/0`, they are evaluated at runtime rather than compile time. This supports testing with fixed clocks and avoids stale timestamps in compiled code.

For deployments running multiple nodes, the relevant rule is consistency with UTC: all servers should agree on the wall-clock value that reaches Postgres. There is no timezone-specific offset logic currently defined in the time-window module; comparisons compare directly with UTC dates and times. Production deployments should therefore ensure their server environment uses UTC or otherwise guarantees that local time, Postgres `timestamptz` values, and Oban scheduling time agree.

**Section sources**
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [lib/ash_desk/booking_domain/booking.ex:148-156](file://lib/ash_desk/booking_domain/booking.ex#L148-L156)

## Dependency Analysis

AshDesk depends on Oban and AshOban as explicit runtime dependencies. The resource layers them onto a Postgres-backed Ash resource with `AshStateMachine`. Tests depend on `AshOban.Test`.

```mermaid
graph LR
  MixProject["MixProject"] --> ObanDeps[":oban ~> 2.0"]
  MixProject --> AshObanDeps[":ash_oban ~> 0.10"]
  MixProject --> AshStateDeps[":ash_state_machine ~> 0.3"]
  MixProject --> AshPostgresDeps[":ash_postgres ~> 2.0"]
  ObanDeps --> ObanSupervisor["Oban processes"]
  AshObanDeps --> TriggerCode["Per-resource trigger generation"]
  TriggerCode --> ExpiryWorker["ExpireWorker"]
  ExpiryWorker --> Postgres["PostgreSQL via AshDesk.Repo"]
  Postgres --> OverlapConstraint["Bookings overlap constraint"]
```

**Diagram sources**
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/booking_domain/booking.ex:42-100](file://lib/ash_desk/booking_domain/booking.ex#L42-L100)

**Section sources**
- [mix.exs:98-107](file://mix.exs#L98-L107)
- [lib/ash_desk/booking_domain/booking.ex:42-100](file://lib/ash_desk/booking_domain/booking.ex#L42-L100)

## Performance Considerations

| Concern | Current Behavior | Operational Implication |
|---|---|---|
| Concurrency | `default` queue limit is 5 | At most five expired-worker jobs run concurrently |
| Scheduling frequency | 45-second poll interval | Schedule lookups occur periodically rather than instantly |
| Worker lifespan | Rescue after two hours | Very long workloads risk being interrupted and retried outside `max_attempts = 1` semantics |
| Cleanup | Pruner removes older jobs after one day | Historical job data is retained briefly for diagnostics |
| Request latency | Oban insertion is async | Request path inserts a job instead of waiting |
| Database locking | Postgres exclusion constraint protects overlapping facilities | Concurrent pending/confirmed window creation is rejected at the storage layer |

Recommendations:

1. Monitor `default` queue depth. Persistent growth suggests workers cannot keep pace.
2. Keep reservation durations short. Two-hour lifeline rescue is designed to protect long-running work, but current trigger logic should complete near instantly.
3. Verify UTC alignment before scaling horizontally across time zones.
4. Treat a failed trigger run as a missed opportunity, not a permanent state, since the next schedule pass repeats the qualifying-row search.

[No sources needed since this section provides general guidance derived from existing configuration and trigger behavior]

## Troubleshooting Guide

### Missing expirations

Check these conditions in order:

1. Is `Oban` started? It is registered alongside `AshDesk.Repo` and other application children.
2. Is `ash_domains` present in the `ash_desk` environment map under `[ash_desk, :ash_domains]`? The Oban supervisor fetches it with a strict environment accessor.
3. Does the `default` queue exist in `Oban` config under `ash_desk`?
4. Are workers enabled? Base configuration disables the Pro flag; check whether the deployed mix lock includes a Pro-capable `ash_oban` and `oban` build if advanced features are expected.
5. Does the booking still have `status = 'pending'` and a matching `expires_at` timestamp?

If the server restarted, verify that the process that owns Oban is still alive, since the base configuration uses PostgreSQL notifier notification rather than external scheduler processes.

**Section sources**
- [lib/ash_desk/application.ex:14-29](file://lib/ash_desk/application.ex#L14-L29)
- [config/config.exs:11-22](file://config/config.exs#L11-L22)
- [config/config.exs:116-120](file://config/config.exs#L116-L120)
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)

### Duplicate job runs

Exact duplicates should be unlikely because `max_attempts` is `1` and the trigger expression excludes non-pending rows. Still, investigate:

- Whether the create action was called more than once per booking.
- Whether an external tool inserted duplicate rows.
- Whether a previous deploy ran a migration that left stale trigger definitions.
- Whether a different code path bypassed Oban and mutated `expires_at` or `status`.

The recommended diagnostic is to query rows with `status = 'pending'` near their `expires_at` values, inspect the jobs table for matching `primary_key.id`, and verify only one successful worker run corresponds to each booking ID.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [lib/ash_desk/booking_domain/booking.ex:127-179](file://lib/ash_desk/booking_domain/booking.ex#L127-L179)
- [test/ash_desk/booking_expiration_test.exs:30-49](file://test/ash_desk/booking_expiration_test.exs#L30-L49)

### Misconfigured timezone offsets

Current clock helpers return UTC timestamps. Any discrepancy usually comes from:

- A server running with a non-UTC system clock.
- A database session setting `timezone` differently from application expectations.
- A client inserting `expires_at` in local time without conversion.

Confirm that `TimeWindow.now`, the database column type, and Postgres session timezone agree. Avoid changing `TimeWindow.now` to local time unless every consumer understands the resulting semantic difference.

**Section sources**
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [lib/ash_desk/booking_domain/booking.ex:148-156](file://lib/ash_desk/booking_domain/booking.ex#L148-L156)

### Diagnosing stuck pending bookings

Use this sequence:

1. Confirm the row is still `pending`.
2. Check whether `expires_at` is earlier than the current UTC time.
3. Inspect the `default` Oban queue for jobs with `primary_key.id` equal to the booking ID.
4. Confirm the worker module name in the queued job matches the namespaced `ExpireWorker`.
5. Confirm `max_attempts` is `1`; failures will not auto-retry.
6. Re-run the expiration through the test helper pattern or an equivalent job invocation and verify that the row transitions to `expired` without altering `expires_at`.

```mermaid
flowchart TD
  Start["Stuck pending booking"] --> Status["Check status"]
  Status --> Pending{"Status pending?"}
  Pending -->|No| NonPending["Expiration already skipped"]
  Pending -->|Yes| ExpiresAt{"expires_at before now?"}
  ExpiresAt -->|No| Wait["Future expiry; worker will act later"]
  ExpiresAt -->|Yes| JobExists{"Oban job for booking id?"}
  JobExists -->|No| Reschedule["Create fresh booking or fix upstream enqueue"]
  JobExists -->|Yes| JobFailed{"Max attempts exceeded?"}
  JobFailed -->|Yes| Reinsert["Recreate trigger or manually invoke expiration"]
  JobFailed -->|No| DiagnoseWorker["Inspect worker log and database transaction"]
  DiagnoseWorker --> Success["Booking becomes expired"]
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [test/ash_desk/booking_expiration_test.exs:51-124](file://test/ash_desk/booking_expiration_test.exs#L51-L124)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:106-126](file://lib/ash_desk/booking_domain/booking.ex#L106-L126)
- [test/ash_desk/booking_expiration_test.exs:51-124](file://test/ash_desk/booking_expiration_test.exs#L51-L124)

## Conclusion

AshDesk’s background expiration workflow relies on a small, deliberate chain: Oban and AshOban are declared explicitly, wired into the application supervisor, and bound to the `ash_domains` environment value. The `Booking` resource defines a minute-level trigger that scans for past-due, pending bookings and dispatches exactly one namespaced worker per matched record. Creation enqueues one future job per `expires_at`, and the state machine prevents double mutation. Maximum attempts are one, so transient failures do not retry automatically and rely on later schedule passes or explicit recovery.

Deployment reliability depends on keeping UTC consistent across processes, allowing sufficient queue capacity for bursty booking creation, and monitoring the `default` queue and worker logs. When troubleshooting, check queue membership, job payloads, status filters, time-zone assumptions, and whether the process actually owns the Oban supervisor.