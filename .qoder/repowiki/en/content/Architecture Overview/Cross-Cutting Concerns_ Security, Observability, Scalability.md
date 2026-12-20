# Cross-Cutting Concerns: Security, Observability, Scalability

<cite>
**Referenced Files in This Document**
- [facilities.json](file://priv/resource_snapshots/repo/facilities/20261219081429.json)
- [negotiation_offers JSON snapshot](file://priv/resource_snapshots/repo/negotiation_offers/20261219081430.json)
- [Booking overlap test](file://test/ash_desk/booking_overlap_test.exs)
- [Application supervisor](file://lib/ash_desk/application.ex)
- [AgenticCors plug](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [Telemetry module](file://lib/ash_desk_web/telemetry.ex)
- [Root configuration](file://config/config.exs)
- [Runtime configuration](file://config/runtime.exs)
- [Facility resource](file://lib/ash_desk/booking_domain/facility.ex)
- [Booking resource](file://lib/ash_desk/booking_domain/booking.ex)
- [Negotiation offer resource](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [Time window helpers](file://lib/ash_desk/booking_domain/time_window.ex)
- [Domain root](file://lib/ash_desk/booking_domain.ex)
- [Router](file://lib/ash_desk_web/router.ex)
- [Discovery controller](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [Agentic generator task](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [Agentic generator](file://lib/ash_desk/agentic_web/generator.ex)
- [Migration adding booking domain tables](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [Migration adding probe tracking column](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [Negotiation offer test](file://test/ash_desk/negotiation_offer_test.exs)
- [Agent asset tests](file://test/ash_desk_web/agentic_assets_test.exs)
</cite>

## Table of Contents
1. Introduction
2. Project Structure Relevant to Cross-Cutting Concerns
3. Security
4. Observability
5. Scalability
6. Dependency Analysis
7. Performance Considerations
8. Troubleshooting Guide
9. Conclusion

## Introduction

AshDesk is a deterministic facility booking system built on Phoenix, Ash Framework, Ecto/PostgreSQL, and Oban. Its cross-cutting concerns are intentionally kept close to the resources and data layer so that security, observability, and scalability behave consistently whether a caller is a browser, an agent, a Phoenix LiveView, or a background worker.

This document focuses on three areas:

- **Security:** field policies guarding `min_acceptable_rate`, admin-only read actions, fingerprint normalization before probing, and the static `AgenticCors` allowlist.
- **Observability:** Telemetry registration, Logger formatting including request correlation, and where request-, query-, and job-related metrics surface.
- **Scalability:** statelessness behind Bandit, background work constrained by Oban, and the combination of Elixir-level validation with PostgreSQL `EXCLUDE USING gist` so workers scale horizontally without blocking each other.

For every concern, the document explains the trade-offs and gives operators practical guidance for extending it safely.

## Project Structure Relevant to Cross-Cutting Concerns

The relevant modules fall into four layers:

| Layer | Responsibility | Representative files |
|---|---|---|
| Web entry point | Endpoint adapter, router scope, error format, discovery routes | `lib/ash_desk_web/router.ex`, `lib/ash_desk_web/controllers/discovery_controller.ex` |
| Asset policy | Narrowed CORS preflight responses | `lib/ash_desk_web/plugs/agentic_cors.ex` |
| Domain model | Policies, field policies, validations, constraints, background triggers | `lib/ash_desk/booking_domain/*` |
| Infrastructure | Application supervision tree, configuration, migrations, telemetry | `lib/ash_desk/application.ex`, `config/*.exs`, `priv/repo/migrations/*`, `lib/ash_desk_web/telemetry.ex` |

```mermaid
graph TB
    Browser["Agent or browser client"]
    Bandit["Bandit adapter"]
    Router["AshDeskWeb.Router"]
    Cors["AgenticCors plug"]
    Discovery["DiscoveryController"]
    JsonApi["AshJsonApi router"]
    Facility["Facility resource"]
    Booking["Booking resource"]
    Negotiation["NegotiationOffer resource"]
    Repo["AshDesk.Repo"]
    PG["PostgreSQL"]
    Oban["Oban engine"]
    Cron["Cron trigger for expire"]
    Telemetry["Telemetry metrics"]

    Browser --> Bandit
    Bandit --> Router
    Router --> Cors
    Router --> Discovery
    Router --> JsonApi
    Cors --> Peer["Peer response path"]
    Discovery --> Repo
    JsonApi --> Negotiation
    JsonApi --> Booking
    JsonApi --> Facility
    Negotiation --> Repo
    Booking --> Repo
    Facility --> Repo
    Repo --> PG
    Oban --> Repo
    Cron --> Oban
    Browser --> Telemetry
    Repo --> Telemetry
```

The CORS plug answers only the documented agentic asset paths. All other routes reach the normal Ash and Phoenix pipelines, so expanding the plug does not affect business APIs unless the router also changes.

**Section sources**
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)

## Security

### Field policies protect private pricing

The facility domain describes `min_acceptable_rate` as the private seller floor. Three mechanisms cooperate to keep it out of public output:

1. The attribute is declared as non-public, not selected by default, and marked sensitive.
2. A field policy requires an actor with `admin: true`.
3. A separate strict policy gates the `read_floor` action itself.

```mermaid
flowchart TD
    Request["Actor calls read or read_floor"] --> Route{"Action and route?"}
    Route -->|Public read| SelectDefaults["Select default public fields"]
    SelectDefaults --> Policy{"Actor has admin: true?"}
    Policy -->|No| DenyMinAccept["Deny min_acceptable_rate selection"]
    Policy -->|Yes| AllowFloor["Allow min_acceptable_rate"]
    Route -->|read_floor| StrictCheck{"Actor has admin: true?"}
    StrictCheck -->|No| Reject["Reject action"]
    StrictCheck -->|Yes| BuildSelective["Build select for id and min_acceptable_rate"]
    BuildSelective --> Return["Return filtered result"]
    DenyMinAccept --> Return
    AllowFloor --> Return
```

The consequence is deliberate: field policies centralize who may see the price floor, while action policies control who may invoke the endpoint. Operators should avoid weakening either mechanism through custom reads because Ash evaluates field policies during attribute resolution regardless of how the actor reached the resource.

A useful extension rule is to add new sensitive attributes next to `min_acceptable_rate` and add matching `field_policy` clauses instead of changing defaults or action selects. The existing include-and-catch-all structure makes that explicit and easy to audit.

**Section sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [domain_root.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Admin-only `read_floor` is gated twice

The admin-only behavior comes from two distinct safeguards:

| Guard | Scope | Failure mode |
|---|---|---|
| Action policy with `access_type :strict` | Invocation of `read_floor` | Action rejection before execution |
| Attribute policy requiring `admin: true` | Attribute resolution | Forbidden field even if the action ran under privileged context |
| Explicit selective build | Columns sent to PostgreSQL | Only `id` and `min_acceptable_rate` are requested |

This layered design is important for operators because it prevents privilege bypass through unusual call styles, such as bulk reads, API overrides, or generated consumers that select fields explicitly.

**Section sources**
- [facility.ex:15-45](file://lib/ash_desk/booking_domain/facility.ex#L15-L45)
- [facility.ex:45-85](file://lib/ash_desk/booking_domain/facility.ex#L45-L85)
- [domain_policy_meta assertions](file://test/ash_desk/domain_policy_meta_test.exs:422-L455)

### Fingerprint normalization scopes identity before budget checks

Before any probe budget, duplicate-check, or conflict logic runs, the negotiation arbiter normalizes `caller_fingerprint`:

- Strings are trimmed.
- Trimming and lowering happen inside a function typed only for strings; non-string inputs pass through unchanged.
- Validation rejects empty or overlong values.
- Normalization happens inside the same sequence used by the public positional action interface.

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Interface as "submit_offer action interface"
    participant Input as "ActionInput"
    participant Arbiter as "perform_submit_offer"
    participant Validator as "Elixir argument validation"
    participant Storage as "PostgreSQL"

    Caller->>Interface: Submit offer with caller identifier
    Interface->>Input: Build input map
    Input->>Arbiter: Run submit_offer action
    Arbiter->>Arbiter: Normalize caller_fingerprint
    Arbiter->>Validator: Validate timestamps, hours, budget, fingerprint
    Validator-->>Arbiter: Validated or invalid
    Arbiter->>Storage: Check duplicate slot parameters
    Storage-->>Arbiter: Duplicate status
    Arbiter->>Storage: Claim attempt under advisory transaction lock
    Storage-->>Arbiter: Claimed, refused, or unique violation
    Arbiter->>Storage: Settle outcome and optional booking
    Arbiter-->>Caller: Agreed, rejected, or generic error
```

The operator-relevant insight is that normalization affects budget scoping. `"  Agent-A  "` and `"agent-a"` become the same identity, while blank inputs are rejected by the string constraint before normalization matters. Extenders must place normalization early, before the probe window calculation and the insert-or-refuse branch, because budget counts are applied afterward.

Normalization alone is not authentication. As the resource documentation records, arbitrary fingerprints remain possible, so edge-layer limits were intentionally deferred until session or IP context is available. Adding authentication would strengthen abuse protection but must not leak identifiers into assets or debug logs.

**Section sources**
- [negotiation_offer.ex:1-180](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L180)
- [negotiation_offer.ex:360-480](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L360-L480)
- [negotiation_offer_test.exs:630-L697](file://test/ash_desk/negotiation_offer_test.exs#L630-L697)

### AgenticCors allowlist covers public agent paths only

The `AgenticCors` plug responds to `OPTIONS` preflights using an exact list of static asset names, one pattern for per-name network descriptors, and a prefix check for `.well-known`. It attaches permissive origin headers and returns a `204` preflight response only on those paths.

Every other request continues through the connection unchanged. In particular:

- `/api/json/*` and `/api/*` receive no permissive cross-origin headers from this plug.
- The LiveView dashboard root remains unaffected.
- Routes registered directly by Phoenix or forwarded to Ash remain untouched.
- Non-`OPTIONS` verbs still proceed normally after headers are added on matched paths.

```mermaid
flowchart TD
    Incoming["HTTP request"] --> MatchPath{"Request path matches<br/>exact, .network.json,<br/>or /.well-known/ ?"}
    MatchPath -->|No| PassThrough["Leave conn untouched"]
    MatchPath -->|Yes| AddOrigin["Add access-control-allow-origin"]
    AddOrigin --> Method{"Method is OPTIONS?"}
    Method -->|Yes| Preflight["Add allowed methods,<br/>allowed headers,<br/>max-age and return 204"]
    Method -->|No| Continue["Continue normal pipeline"]
    PassThrough --> NextPlug["Next router or handler"]
    Preflight --> End(["Connection halted"])
    Continue --> NextPlug
```

Because the match depends only on `request_path`, proxies and reverse proxies that rewrite paths before reaching Phoenix should account for that change. If an asset moves, update both the allowlist and the corresponding generator or manifest consumer rather than broadening the allowlist to `*` or adding `/api`.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [generator.ex:1-40](file://lib/ash_desk/agentic_web/generator.ex#L1-L40)
- [discovery_controller.ex:1-24](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L24)

### Static generation avoids per-request LLM cost but adds a build dependency

The agentic web asset generator introspects public resources, public attributes, JSON:API routes, and tool definitions to produce deterministic assets. Private fields such as `caller_fingerprint` and `min_acceptable_rate` are excluded from public tools and outputs. Tests assert that generated JavaScript, JSON, metadata, and asset descriptions do not expose these values.

| Benefit | Cost |
|---|---|
| Consumers fetch deterministic, cacheable assets | Assets must be regenerated after domain or route changes |
| No live introspection or LLM call is required to serve agent assets | Deployments depend on Node tooling and generator compilation |
| Generated outputs can be diff-checked in CI | Regenerating too often causes noisy diffs |

Operators should run the generator once during artifact creation and add the `--check` variant to a pre-deploy step. Keeping the static scan assertion in CI preserves the contract that private fields never enter generated content.

**Section sources**
- [agentic_generator_task.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [agentic_assets_test.exs:12-L338](file://test/ash_desk_web/agentic_assets_test.exs#L12-L338)

## Observability

### Telemetry registration drives metric collection

The application supervisor starts `AshDeskWeb.Telemetry` as the first child. That module uses `Supervisor` and `Telemetry.Metrics`, registers a poller with a 10-second period, and defines the metrics collection function. Reporter implementations are intentionally left commented, allowing operators to enable console, Prometheus, OpenTelemetry, or another sink in deployment-specific configuration.

The registered metrics span three groups:

| Group | Example metrics | Meaning |
|---|---|---|
| Phoenix | `phoenix.endpoint.start.system_time`, `phoenix.router_dispatch.stop.duration`, channel lifecycle metrics | Request lifetime and Socket routing performance |
| Database | `ash_desk.repo.query.total_time`, `query_time`, `queue_time`, `idle_time`, `decode_time` | Query workload visible through the `AshDesk.Repo` name |
| VM | `vm.memory.total`, total run queue length splits by CPU and IO | Process scheduling pressure |

The periodic measurements callback is empty by design; it exists as the intended extension point for application-defined counters.

```mermaid
classDiagram
    class Telemetry {
        +start_link(arg) Supervisor process
        +init(arg) children and poller
        +metrics() metric_definitions
        -periodic_measurements() list
    }
    class Poller {
        +execute(period) measurements
    }
    class RepoMetrics {
        +total_time
        +query_time
        +queue_time
    }

    Telemetry --> Poller : "registers every 10 seconds"
    Telemetry --> RepoMetrics : "collects AshDesk.Repo measurements"
```

For operators adding observability, create new metrics under the existing grouping and add callers to `periodic_measurements` when writing custom application counters. Avoid naming conflicts with Phoenix or `AshDesk.Repo` because those events come from framework internals.

**Section sources**
- [telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)
- [application.ex:12-31](file://lib/ash_desk/application.ex#L12-L31)

### Logging captures request correlation

Logger formatting is configured to include timestamp, log level, metadata, and message. The metadata list includes `request_id`, which is commonly populated by Phoenix request processing. Configuration for `:phoenix`, `:logger`, `:mime`, `:ash`, `:spark`, and `:ash_oban` lives in the shared root configuration file, while environment-driven runtime settings go into the runtime file.

This arrangement has two consequences:

1. Per-request logs can be correlated by appending the same request identifier to structured log metadata.
2. Sensitive value redaction is enabled through Ash configuration rather than manual scrubbing, reducing duplication across resources.

The production runtime raises when critical environment variables such as the database URL and secret key base are absent, which makes missing secrets a startup failure instead of a later runtime surprise.

**Section sources**
- [config.exs:10-145](file://config/config.exs#L10-L145)
- [runtime.exs:1-147](file://config/runtime.exs#L1-L147)

### Metrics surface across requests and background jobs

Request-time visibility comes mainly from Phoenix and repository events:

- Endpoint start time and stop duration measure full request handling.
- Router dispatch duration is tagged by route, helping distinguish slow controllers from slow downstream handlers.
- Query breakdown distinguishes decode time, actual execution time, pool queue wait, idle connection time, and total.

Background work exposes additional boundaries:

- Oban consumes jobs from queues limited to five concurrent jobs on the default queue.
- The cron scanner runs every minute, scanning for pending bookings whose `expires_at` has passed.
- Expired bookings transition to the expired state using a scheduled background action with retries bounded to one attempt.

```mermaid
flowchart TD
    Request["Incoming HTTP request"] --> PhoenixStart["endpoint.start event"]
    PhoenixStart --> Dispatch["router_dispatch event"]
    Dispatch --> Handler["Controller or AshJsonApi handler"]
    Handler --> Query["Repo query event"]
    Query --> Response["Phoenix endpoint.stop event"]
    Response --> Metric["Telemetry metrics"]

    Cron["Cron scan"] --> ObanJob["Oban expire job"]
    ObanJob --> BookingRead["Read pending expired bookings"]
    BookingRead --> StateTransition["Transition to expired"]
    StateTransition --> Metric
```

An operator auditing end-to-end latency should correlate router route tags with query totals and Oban job completion logs. A long query time with low endpoint duration suggests a slow backend; a long endpoint duration with short query time usually means computation outside the repository is dominant.

**Section sources**
- [telemetry.ex:25-90](file://lib/ash_desk_web/telemetry.ex#L25-L90)
- [booking.ex:90-130](file://lib/ash_desk/booking_domain/booking.ex#L90-L130)
- [config.exs:12-22](file://config/config.exs#L12-L22)

## Scalability

### Stateless Phoenix web layer behind Bandit

The endpoint uses `Bandit.PhoenixAdapter`, which replaces older adapter implementations and enables running Phoenix endpoints concurrently without the earlier Plug Cowboy limitations. Development sets local URL host, rendering options for HTML and JSON errors, PubSub, and LiveView signing salt. Production optionally enables the server when the container passes `PHX_SERVER=true` and derives port from `PORT`.

Key scalability characteristics:

| Characteristic | Behavior |
|---|---|
| Concurrency model | Process-based BEAM processes managed by Bandit |
| Worker isolation | Each request runs independently |
| Connection pooling | Pool size is set through `POOL_SIZE` for the Postgres repo |
| Address binding | Production binds to all interfaces with IPv6 support when requested |
| Secret management | `SECRET_KEY_BASE` is required at runtime |

Horizontal scaling therefore involves running multiple Phoenix instances behind a load balancer rather than increasing a single instance’s thread pool. Because sessions are signed rather than stored server-side by default, stateless scaling works without a shared session store unless the implementation begins storing volatile session data.

**Section sources**
- [config.exs:64-80](file://config/config.exs#L64-L80)
- [runtime.exs:20-100](file://config/runtime.exs#L20-L100)

### Background work is constrained but not globally serial

Oban provides three scalability controls:

1. Queue concurrency: the default queue allows five concurrent jobs.
2. Poll interval: scans for work every 45 seconds.
3. Lifeline and pruner: recover interrupted lifelines after two hours and prune jobs after one day.

The `expire` trigger uses the default queue, reads affected bookings, and transitions them when `status = :pending` and `expires_at` is in the past. This keeps expiry out of the request path while remaining predictable under load.

Extending workloads should choose the narrowest queue and concurrency needed. A high-volume probe-log job would be unsuitable for the default queue shared with expiration. Creating dedicated queues separates tail latency from functional deadlines.

**Section sources**
- [config.exs:12-22](file://config/config.exs#L12-L22)
- [booking.ex:90-130](file://lib/ash_desk/booking_domain/booking.ex#L90-L130)
- [application.ex:15-23](file://lib/ash_desk/application.ex#L15-L23)

### Concurrency safety balances Elixir validation and PostgreSQL constraints

Two different problems are solved separately:

| Problem | Primary enforcement | Why it scales horizontally |
|---|---|---|
| Overlapping active facility bookings | PostgreSQL `EXCLUDE USING gist` on facility and time range | The index and constraint live in one database node and block conflicting rows at commit time |
| Probing attempts for the same caller and facility | Advisory transaction lock plus conditional `INSERT ... SELECT` | Lock key is caller and facility scoped, so unrelated callers proceed independently |
| Duplicate slot submission | Unique index over caller, facility, start time, and hours | Constraint prevents duplicates without locking unrelated slots |
| Time bounds and arithmetic consistency | Elixir validations and Decimal calculations | Fast failure before database contention |

```mermaid
stateDiagram-v2
    [*] --> Pending
    Pending --> Confirmed : confirm before expires_at
    Pending --> Cancelled : cancel
    Pending --> Expired : cron trigger after expires_at
    Confirmed --> Cancelled : cancel
    Cancelled --> [*]
    Expired --> [*]
```

The exclusion constraint applies only to `pending` and `confirmed` bookings, leaving cancelled bookings free for reuse of the same timeslot. Tests cover overlapping rejection, half-open adjacent allowance, confirmed blocking, cancelled release, and per-facility scoping. The negotiator uses a transaction-scoped advisory lock only around the claim phase, which is important for horizontal scaling: multiple nodes share one logical lock key but otherwise process independent callers in parallel.

The trade-off is real. Elixir validation is fast and cheap but can race with another worker. PostgreSQL constraints cannot be bypassed, so they act as the final boundary. Together they prevent silent double-booking while letting many workers run concurrently against different facilities, callers, or disjoint time ranges.

**Section sources**
- [booking.ex:70-130](file://lib/ash_desk/booking_domain/booking.ex#L70-L130)
- [booking_test.exs:1-L143](file://test/ash_desk/booking_overlap_test.exs#L1-L143)
- [negotiation_offer.ex:1-90](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L90)
- [negotiation_offer.ex:480-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L480-L618)
- [migration.add_booking_domain.exs:20-100](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L20-L100)
- [migration.add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

## Dependency Analysis

Cross-cutting concerns depend on each other more than feature domains often do:

```mermaid
graph LR
    Config["Configuration"]
    Application["Application supervisor"]
    Endpoint["Phoenix endpoint"]
    Router["Router"]
    Cors["AgenticCors"]
    Telemetry["Telemetry"]
    Repo["AshDesk.Repo"]
    Oban["Oban"]
    Resources["Booking domain resources"]
    PG["PostgreSQL"]
    Generator["Agentic asset generator"]

    Config --> Application
    Application --> Telemetry
    Application --> Repo
    Application --> Oban
    Application --> Endpoint
    Endpoint --> Router
    Router --> Cors
    Telemetry --> Metrics["Telemetry metrics"]
    Repo --> PG
    Oban --> Repo
    Resources --> Repo
    Resources --> PG
    Generator --> Metrics
```

The most important dependencies for safe extension are:

1. Telemetry metrics use the `AshDesk.Repo` module name. Renaming it breaks query metric grouping unless all metric selectors are updated.
2. CORS depends on literal `request_path` values. Moving an agent asset requires updating both the plug and its consumers.
3. Oban configuration depends on `ash_domains` and the named Oban environment key. Changing either name requires updates in the root and runtime configuration.
4. Exclusion constraints require `btree_gist` and `gist` functionality. Migrations install and drop the extension alongside the constraint.
5. The generator depends on public attributes and routes. Removing or renaming a public action or attribute without regenerating produces stale assets or a generator failure.

**Section sources**
- [application.ex:12-31](file://lib/ash_desk/application.ex#L12-L31)
- [config.exs:12-22](file://config/config.exs#L12-L22)
- [agentic_cors.ex:15-60](file://lib/ash_desk_web/plugs/agentic_cors.ex#L15-L60)
- [migration.add_booking_domain.exs:50-100](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L50-L100)
- [generator.ex:1-40](file://lib/ash_desk/agentic_web/generator.ex#L1-L40)

## Performance Considerations

These considerations apply generally because they reflect how the concerns interact rather than a single implementation path.

- Prefer Elixir validation failures over database round-trips for invalid fingerprints, past timestamps, or invalid hour ranges.
- Keep CORS matching purely on path prefixes and constants; avoid regex backtracking or expensive body inspection.
- Tag metrics with stable dimensions such as route and event name. Avoid including request bodies or raw caller identifiers.
- Separate heavy background work onto dedicated queues with independent concurrency limits so a spike in probing logs does not delay booking expiration.
- Use PostgreSQL constraints as the authoritative limit for uniqueness and overlap. Do not rely solely on application counters for financial or booking-state decisions.
- Treat advisory locks as coarse-grain serialization points. Limit their held region to the minimal claim statement so other transactions proceed freely.
- Regenerate agentic assets in build stages, then verify determinism with `--check` so deployments contain only approved bytes.

[No sources needed since this section provides general guidance based on previously analyzed components]

## Troubleshooting Guide

| Symptom | Likely cause | Safe investigation |
|---|---|---|
| `OPTIONS` returns unexpected CORS headers | Path does not match the documented allowlist | Compare `request_path` against exact names, the `.network.json` pattern, and `/.well-known/` |
| Agent assets fail JSON parse | Missing regeneration or stale disk file | Run the generator and repeat with `--check` |
| `min_acceptable_rate` appears in unexpected output | Custom selector or policy override included the attribute | Inspect the action build and `select` clause |
| Probe budget blocks legitimate callers | Case or whitespace differences were not normalized before counting | Confirm normalization happens before claim and window calculation |
| Overlapping bookings are accepted | Constraint missing, extension unavailable, or query bypasses Repo | Inspect the exclusion constraint and migration history |
| Query metrics show high queue time but low query time | Connection pool exhaustion or slow checkout | Increase pool size and monitor `pool_time` and `idle_time` |
| Expiration stalls | Oban not started, queue full, cron misconfigured, or polling disabled | Check `oban.cron`, queue limit, poll interval, and lifeline rescue timeout |

Common remediation principles:

- Never disable or weaken a database constraint to fix a performance complaint. Reproduce with the test harness first.
- Do not broaden CORS to permit all origins when diagnosing agent assets. Add the specific missing path temporarily and immediately add a regression test.
- When adding logging for fingerprints, redact or omit values from logs and error messages. The domain marks related attributes sensitive for a reason.
- Change only one cross-cutting concern at a time in a feature branch: authorization, telemetry dimension, queue concurrency, or constraint.

**Section sources**
- [agentic_cors.ex:15-60](file://lib/ash_desk_web/plugs/agentic_cors.ex#L15-L60)
- [telemetry.ex:25-90](file://lib/ash_desk_web/telemetry.ex#L25-L90)
- [booking.ex:70-130](file://lib/ash_desk/booking_domain/booking.ex#L70-L130)
- [negotiation_offer.ex:480-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L480-L618)

## Conclusion

AshDesk’s cross-cutting concerns are designed so that security stays closest to the attributes, observability attaches to already-emitted events, and scalability relies on stateless processes plus durable database guarantees.

The main trade-offs worth remembering are:

- Field policies centralize access decisions, improving auditability at the cost of making unauthorized reads fail during attribute resolution rather than at the router.
- Admin-only reads benefit from layered guards even though they introduce more configuration; they prevent accidental bypass through unusual read paths.
- Fingerprint normalization improves anti-probing effectiveness without authentication but deliberately stops short of identifying users, preserving horizontal scaling simplicity.
- Static agent asset generation eliminates live LLM or server-side profiling costs at the expense of a build-time step and a deterministic checksum expectation.
- A narrowly scoped CORS plug leaves all non-agent routes untouched, trading slightly more code ownership for stronger default security.
- Elixir validation provides fast failure, while PostgreSQL exclusion and unique constraints provide the irreversible safety net required for booking inventory.
- Telemetry collects useful request, query, and VM metrics without enforcing a specific reporting backend, giving operators freedom while keeping defaults harmless.

For operators extending AshDesk, the safest approach is to add constraints first, validate in Elixir second, gate access with explicit policies third, and instrument fourth. This order lets failures appear quickly, preserve correctness under concurrency, and remain observable without exposing sensitive data.

[No sources needed since this section summarizes without analyzing specific files]