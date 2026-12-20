# Application Bootstrap & Lifecycle

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [mix.exs](file://mix.exs)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [config/config.exs](file://config/config.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/prod.exs](file://config/prod.exs)
- [config/test.exs](file://config/test.exs)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex)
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

AshDesk is an Elixir OTP application backed by Phoenix, Ash Domain resources, and AshPostgres. Its runtime lifecycle is defined by the `AshDesk.Application` module, which starts a single supervisor tree ordered so that infrastructure services precede higher-level services such as queues and HTTP endpoints. This document explains how Mix wires the OTP entry point, how environment configuration controls connection parameters and startup behavior, how Repo initialization depends on environment configuration, how process supervision ordering influences failures and restarts, and how DNS cluster joining affects multi-node deployments.

The goal is to make the bootstrap sequence understandable without reading every dependency’s source code while still providing precise references to the repository files that define this behavior.

## Project Structure

The bootstrap-relevant code for this documentation lives in three areas:

- **Application and supervision**: `lib/ash_desk/application.ex` declares the OTP application entry point and supervisor tree.
- **Mix project wiring**: `mix.exs` identifies the OTP application name, application module, extra Erlang/Elixir applications, and permanent startup behavior.
- **Runtime and environment configuration**: `config/config.exs`, `config/dev.exs`, `config/test.exs`, `config/prod.exs`, and `config/runtime.exs` supply database, Oban, endpoint, and multi-node settings.
- **Data layer**: `lib/ash_desk/repo.ex` defines the AshPostgres-backed repo used by domains and Oban.

```mermaid
graph TB
  Mix["mix.exs<br/>OTP app name and entry"] --> Application["AshDesk.Application<br/>start/2"]
  Application --> Supervisor["AshDesk.Supervisor<br/>one_for_one"]
  Supervisor --> Telemetry["Telemetry Supervisor"]
  Supervisor --> Repo["AshDesk.Repo"]
  Supervisor --> Oban["Oban"]
  Supervisor --> DNS["DNSCluster"]
  Supervisor --> PubSub["Phoenix.PubSub"]
  Supervisor --> Endpoint["AshDeskWeb.Endpoint"]
  Repo --> Postgres["Postgres Database"]
  Oban --> Postgres
  Endpoint --> PubSub
```

**Diagram sources**
- [lib/ash_desk/application.ex:12-28](file://lib/ash_desk/application.ex#L12-L28)
- [mix.exs:5-18](file://mix.exs#L5-L18)
- [mix.exs:40-45](file://mix.exs#L40-L45)
- [config/config.exs:8-18](file://config/config.exs#L8-L18)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

**Section sources**
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [mix.exs:1-45](file://mix.exs#L1-L45)
- [config/config.exs:1-20](file://config/config.exs#L1-L20)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

## Core Components

### OTP Entry Point Wiring

`mix.exs` declares the OTP application identifier as `:ash_desk` and selects `{AshDesk.Application, []}` as the application module. It also registers `:logger` and `runtime_tools` as extra applications. During mix compilation and application boot, Mix uses this metadata to start `AshDesk.Application` under its own application process.

The same file sets `start_permanent` based on `Mix.env() == :prod`. In production builds, Mix marks the application as permanently started. In development, testing, or other environments, the behavior differs unless the release tooling explicitly overrides it.

**Section sources**
- [mix.exs:6-18](file://mix.exs#L6-L18)
- [mix.exs:40-45](file://mix.exs#L40-L45)

### Application Bootstrap Callback

`AshDesk.Application` implements `start/2` through the OTP `Application` callback. It creates a children list, attaches each child to `AshDesk.Supervisor`, and returns the supervisor result. It also forwards configuration changes to the Phoenix endpoint.

The child order is intentionally deliberate:

1. `AshDeskWeb.Telemetry`
2. `AshDesk.Repo`
3. `Oban`
4. `DNSCluster`
5. `Phoenix.PubSub`
6. `AshDeskWeb.Endpoint`

Because `Oban` appears after `AshDesk.Repo`, Oban can discover or rely on the configured AshPostgres repo when it initializes queue-related tables or connections. Because Phoenix PubSub appears before the Phoenix endpoint, endpoint processes generally have a PubSub registry available. Because `DNSCluster` is declared after telemetry and database services but before the HTTP endpoint, node discovery begins during application boot, while the request server itself is not necessarily fully reachable until the endpoint is online.

`extra_applications` registers core Erlang/Elixir applications that should be started alongside this project. The primary entries are `:logger` and `runtime_tools`. These do not replace the explicit children in `start/2`; instead they ensure standard Erlang/Elixir subsystems are present.

**Section sources**
- [lib/ash_desk/application.ex:9-39](file://lib/ash_desk/application.ex#L9-L39)
- [mix.exs:40-45](file://mix.exs#L40-L45)

### Repo Data Layer

`AshDesk.Repo` uses `AshPostgres.Repo` with `otp_app: :ash_desk`. It declares one installed extension, disables default transaction preference, and requires Postgres version 16.0.0 or newer. The actual connection parameters come from configuration rather than from the module itself.

In development, `config/dev.exs` prefers `DATABASE_URL` when present; otherwise it uses username, password, hostname, and database options. It enables stacktrace visibility and sensitive-data reporting during connection errors.

In test, `config/test.exs` supports a separate test database URL and configures the Ecto sandbox pool, scheduler tuning, and ownership timeout.

In production, `config/runtime.exs` raises an error if `DATABASE_URL` is missing. That failure occurs before normal application bootstrap reaches the supervisor, so a missing production database configuration fails loudly and early.

**Section sources**
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [config/dev.exs:6-24](file://config/dev.exs#L6-L24)
- [config/test.exs:15-36](file://config/test.exs#L15-L36)
- [config/runtime.exs:27-57](file://config/runtime.exs#L27-L57)

### Oban Queue Initialization

Oban configuration lives in `config/config.exs`. It selects the basic engine, PostgreSQL notifier, a default queue with limit five, periodic polling, lifeline rescue timing, PRUNE scheduling, and links the queue to `AshDesk.Repo`. This means queue jobs and related state depend on the Postgres instance and the repository identity used by the application.

Production-specific networking configuration and keyset signing secrets are handled in `config/runtime.exs`. Production DNS cluster lookup is set from `DNS_CLUSTER_QUERY`.

**Section sources**
- [config/config.exs:8-18](file://config/config.exs#L8-L18)
- [config/config.exs:19-38](file://config/config.exs#L19-L38)
- [config/runtime.exs:58-66](file://config/runtime.exs#L58-L66)

### DNS Cluster Join Behavior

`start/2` starts `DNSCluster` with the query obtained from `Application.get_env(:ash_desk, :dns_cluster_query)`, falling back to `:ignore`. When the environment does not provide `:dns_cluster_query`, DNS-based discovery is disabled and node joining falls back to non-DNS mechanisms or no automatic joining.

In production runtime configuration, `DNS_CLUSTER_QUERY` becomes the value read from the `DNS_CLUSTER_QUERY` environment variable. If that value is absent, the setting remains unset and the fallback applies. This makes DNS-based clustering optional and opt-in at runtime.

**Section sources**
- [lib/ash_desk/application.ex:22-25](file://lib/ash_desk/application.ex#L22-L25)
- [config/runtime.exs:62-64](file://config/runtime.exs#L62-L64)

### Phoenix Endpoint and PubSub

`AshDeskWeb.Endpoint` uses Phoenix Endpoint with `otp_app: :ash_desk`. It installs CORS handling, static file serving, LiveView sockets, Dev-only MCP support, RequestId, Parsers, Session, and the Phoenix router.

PubSub is registered in the application supervisor tree as `AshDesk.PubSub`. The endpoint’s shared registry comes from application-level configuration pointing `pubsub_server` to `AshDesk.PubSub`. In production, `force_ssl` and HTTPS endpoint defaults are configured outside runtime, while runtime supplies host and binding behavior.

**Section sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [config/config.exs:82-95](file://config/config.exs#L82-L95)
- [config/prod.exs:10-21](file://config/prod.exs#L10-L21)
- [config/runtime.exs:4-14](file://config/runtime.exs#L4-L14)
- [config/runtime.exs:67-93](file://config/runtime.exs#L67-L93)

## Architecture Overview

The following diagram shows the OTP-level bootstrap flow from Mix metadata into the running supervisor tree.

```mermaid
sequenceDiagram
  participant Mix as "Mix"
  participant OTP as "Elixir Application Supervisor"
  participant App as "AshDesk.Application"
  participant Supervisor as "AshDesk.Supervisor"
  participant Telemetry as "AshDeskWeb.Telemetry"
  participant Repo as "AshDesk.Repo"
  participant Oban as "Oban"
  participant DNS as "DNSCluster"
  participant PubSub as "Phoenix.PubSub"
  participant Endpoint as "AshDeskWeb.Endpoint"

  Mix->>OTP: Start :ash_desk application
  OTP->>App: start(type, args)
  App->>Supervisor: Supervisor.start_link(children, opts)
  Supervisor->>Telemetry: Start telemetry poller
  Supervisor->>Repo: Initialize AshPostgres repo
  Supervisor->>Oban: Initialize with ash_oban config
  Supervisor->>DNS: Start DNS cluster query
  Supervisor->>PubSub: Start named PubSub server
  Supervisor->>Endpoint: Start Phoenix request pipeline
```

**Diagram sources**
- [mix.exs:6-18](file://mix.exs#L6-L18)
- [mix.exs:40-45](file://mix.exs#L40-L45)
- [lib/ash_desk/application.ex:12-28](file://lib/ash_desk/application.ex#L12-L28)
- [lib/ash_desk_web/telemetry.ex:7-22](file://lib/ash_desk_web/telemetry.ex#L7-L22)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

## Detailed Component Analysis

### Application Supervision Hierarchy

The top-level supervisor is `AshDesk.Supervisor`. Its strategy is `:one_for_one`, meaning each child is restarted independently. If Repo stops, only Repo restarts. If the Phoenix endpoint crashes, only the endpoint children restart, assuming their own supervisors handle individual request processes.

Child ordering affects startup dependencies, not strict supervision restart guarantees. Elixir evaluates the children list sequentially during startup, so earlier children are initialized before later ones. The ordering documented here reflects expected runtime dependencies:

| Child | Role | Restart Strategy | Important Startup Dependency |
|---|---|---|---|
| `AshDeskWeb.Telemetry` | Periodic metrics supervision root | One-for-one inside its own supervisor | None |
| `AshDesk.Repo` | AshPostgres data-layer repository | One-for-one under `AshDesk.Supervisor` | Erlang VM, Logger, OTP registry |
| `Oban` | Job queue using AshPostgres and PostgreSQL notifier | Depends on Oban supervisor internals | Repository and Postgres availability |
| `DNSCluster` | Optional DNS-based node discovery | One-for-one under `AshDesk.Supervisor` | Environment `dns_cluster_query` |
| `Phoenix.PubSub` | Named in-process message broadcast registry | One-for-one under `AshDesk.Supervisor` | Erlang registry |
| `AshDeskWeb.Endpoint` | Phoenix HTTP server, router, sockets, and plugs | Depends on endpoint internal supervisors | PubSub and lower infrastructure services |

The diagram below maps the supervisor structure and the observed restart boundary.

```mermaid
graph TD
  Root["AshDesk.Supervisor<br/>strategy: one_for_one"]
  Telemetry["AshDeskWeb.Telemetry"]
  Repo["AshDesk.Repo"]
  Oban["Oban"]
  DNS["DNSCluster"]
  PubSub["Phoenix.PubSub"]
  Endpoint["AshDeskWeb.Endpoint"]
  EndpointChildren["Phoenix Endpoint Children<br/>Plug pipeline, Router, Sockets"]

  Root --> Telemetry
  Root --> Repo
  Root --> Oban
  Root --> DNS
  Root --> PubSub
  Root --> Endpoint
  Endpoint --> EndpointChildren
```

**Diagram sources**
- [lib/ash_desk/application.ex:12-28](file://lib/ash_desk/application.ex#L12-L28)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/telemetry.ex:7-22](file://lib/ash_desk_web/telemetry.ex#L7-L22)

#### Restart Implications

With `:one_for_one`, a failing child does not automatically kill its siblings. This improves resilience compared to `:one_for_all`, where one failure can take down every other child. However, because children are ordered, a slow or failed early child delays later initialization. For example, if Postgres cannot connect, `AshDesk.Repo` may fail before `Oban` and `Endpoint` complete startup.

Oban appears immediately after Repo specifically because Oban needs the configured repository context. If the repository initialization path has not resolved successfully, Oban may attempt work that depends on that context and surface errors during queue setup.

**Section sources**
- [lib/ash_desk/application.ex:12-31](file://lib/ash_desk/application.ex#L12-L31)

### Oban Configuration Flow

Oban reads its configuration from `Application.fetch_env!(:ash_desk, :ash_domains)` and `Application.fetch_env!(:ash_desk, Oban)`. That design keeps queue registration and domain linkage coupled to domain configuration and centralizes queue settings in `config/config.exs`.

The flow below shows how the application boots into the queue system.

```mermaid
flowchart TD
  Start(["Application startup"]) --> LoadConfig["Load Config via Config Module"]
  LoadConfig --> DefineOban["Configure :ash_desk Oban values"]
  DefineOban --> DefineDomains["Define :ash_desk ash_domains"]
  DefineDomains --> ApplicationStart["AshDesk.Application.start/2"]
  ApplicationStart --> FetchAshDomains["Fetch :ash_desk ash_domains"]
  FetchAshDomains --> FetchObanEnv["Fetch :ash_desk Oban map"]
  FetchObanEnv --> BuildConfig["Build Oban configuration"]
  BuildConfig --> StartOban["Supervisor starts Oban"]
  StartOban --> RepoReady{"Repo connected?"}
  RepoReady -->|No| QueueError["Queue initialization may fail"]
  RepoReady -->|Yes| Ready["Queue ready for job processing"]
```

**Diagram sources**
- [config/config.exs:8-18](file://config/config.exs#L8-L18)
- [config/config.exs:86-88](file://config/config.exs#L86-L88)
- [lib/ash_desk/application.ex:16-21](file://lib/ash_desk/application.ex#L16-L21)

### Environment Wiring of Permanent Startup

`mix.exs` sets `start_permanent: Mix.env() == :prod`. This means:

- Production builds treat the OTP application as permanently started.
- Development and testing build and load paths differently based on the current environment.
- Other tools or releases that respect `start_permanent` will not attempt to restart the application when the original application process exits unexpectedly.

This flag is independent of supervisor strategies. Supervisor restart policy governs child processes; `start_permanent` governs how the top-level application process is treated by Mix and OTP application semantics.

**Section sources**
- [mix.exs:6-11](file://mix.exs#L6-L11)
- [mix.exs:40-45](file://mix.exs#L40-L45)

### Repo Initialization and Connection Parameters

`AshDesk.Repo` defines only behavior and metadata. Connection details live in environment configuration:

| Environment | Source | Key Behavior |
|---|---|---|
| Dev | `config/dev.exs` | Uses `DATABASE_URL` when present, otherwise connects to local Postgres user, password, hostname, and database `ash_desk_dev`. Enables stacktrace and sensitive connection error information. |
| Test | `config/test.exs` | Uses `DATABASE_URL_TEST` when present, otherwise `ash_desk_test` plus test partition suffix. Uses `Ecto.Adapters.SQL.Sandbox` with tuned queue targets, intervals, and ownership timeout. |
| Prod | `config/runtime.exs` | Requires `DATABASE_URL`. Raises an explicit error when the variable is absent. Uses `POOL_SIZE` with default 10 and optional IPv6 socket options. |

The minimum supported Postgres version is 16.0.0, enforced by the repo override. Any deployment must satisfy that version requirement.

**Section sources**
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [config/dev.exs:6-24](file://config/dev.exs#L6-L24)
- [config/test.exs:15-36](file://config/test.exs#L15-L36)
- [config/runtime.exs:27-57](file://config/runtime.exs#L27-L57)

### Multi-Node DNS Cluster Joins

When a node joins a distributed system, `DNSCluster` uses the configured DNS query. In the application supervisor, `dns_cluster_query` falls back to `:ignore` when unset. In production runtime configuration, `:dns_cluster_query` is explicitly assigned from the `DNS_CLUSTER_QUERY` environment variable.

If `DNS_CLUSTER_QUERY` is not set, the application continues startup but does not perform DNS-based node discovery. Existing nodes must join through other mechanisms or be preconfigured for manual distribution.

**Section sources**
- [lib/ash_desk/application.ex:22-25](file://lib/ash_desk/application.ex#L22-L25)
- [config/runtime.exs:62-64](file://config/runtime.exs#L62-L64)

## Dependency Analysis

The following diagram shows high-level runtime dependencies across the bootstrap components.

```mermaid
graph LR
  MixExs["mix.exs"] --> ApplicationEx["AshDesk.Application"]
  ApplicationEx --> SupervisorTree["AshDesk.Supervisor Tree"]
  SupervisorTree --> TelemetryEx["AshDeskWeb.Telemetry"]
  SupervisorTree --> RepoEx["AshDesk.Repo"]
  SupervisorTree --> ObanEx["Oban"]
  SupervisorTree --> Dns["DNSCluster"]
  SupervisorTree --> PubSub["Phoenix.PubSub"]
  SupervisorTree --> EndpointEx["AshDeskWeb.Endpoint"]
  RepoEx --> Postgres["Postgres"]
  ObanEx --> RepoEx
  ObanEx --> Postgres
  EndpointEx --> PubSub
  EndpointEx --> Router["Phoenix Router"]
```

**Diagram sources**
- [mix.exs:6-18](file://mix.exs#L6-L18)
- [mix.exs:40-45](file://mix.exs#L40-L45)
- [lib/ash_desk/application.ex:12-28](file://lib/ash_desk/application.ex#L12-L28)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Direct Dependencies

| Module | Declared Dependency | Reason |
|---|---|---|
| `AshDesk.Application` | `AshDeskWeb.Telemetry` | Metrics collection roots |
| `AshDesk.Application` | `AshDesk.Repo` | Data persistence for domains and Queues |
| `AshDesk.Application` | `Oban` | Background job execution |
| `AshDesk.Application` | `DNSCluster` | Optional DNS-based node discovery |
| `AshDesk.Application` | `Phoenix.PubSub` | Shared pub/sub registry for Phoenix features |
| `AshDesk.Application` | `AshDeskWeb.Endpoint` | HTTP and WebSocket interface |
| `AshDesk.Repo` | `AshPostgres.Repo` | Postgres-backed persistence implementation |
| Oban config | `AshDesk.Repo` | Queue storage and Postgres notifier link |
| Production runtime config | `AshDesk.Repo` | `DATABASE_URL` and pool sizing |
| Production runtime config | `AshDeskWeb.Endpoint` | Host, port, SSL force mode, secret keys |

**Section sources**
- [lib/ash_desk/application.ex:12-28](file://lib/ash_desk/application.ex#L12-L28)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [config/config.exs:8-18](file://config/config.exs#L8-L18)
- [config/runtime.exs:27-57](file://config/runtime.exs#L27-L57)
- [config/prod.exs:10-21](file://config/prod.exs#L10-L21)

## Performance Considerations

Startup performance is largely determined by service ordering and external connectivity cost:

- Telemetry initialization is lightweight because its only child is a periodic measurement poller.
- Repo connection establishes network I/O. Keep pool size appropriate for the deployment environment rather than unreasonably large.
- Oban adds periodic queue scanning and notifier synchronization. The default limit of five concurrent jobs per queue limits contention, while the 45-second polling interval balances latency against backend load.
- DNS cluster discovery should resolve quickly in multi-node setups. A slow or unreachable DNS target can delay cluster formation without necessarily preventing startup because `dns_cluster_query` falls back to ignore.
- Phoenix Endpoint startup includes plug construction and route compilation. In production, code reloading is off and assets use digested static content.

Recommendations:

- Monitor Postgres connection wait times reported by telemetry.
- Scale `pool_size` based on measured query latency and CPU utilization.
- Avoid expensive custom telemetry polling logic during startup; keep `periodic_measurements` conservative.
- Validate DNS records before deploying multiple nodes.
- Use release-time `PHX_SERVER=true` or generated server scripts consistently for production deployment.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Missing Postgres Database

If Postgres is unavailable, `AshDesk.Repo` cannot connect. In production, `config/runtime.exs` raises an explicit error when `DATABASE_URL` is missing. That failure occurs before normal supervision completes, so operators should check environment variables first.

Checklist:

1. Verify `DATABASE_URL` is exported in the environment.
2. Confirm the database exists and accepts connections from the configured host and user.
3. Confirm the Postgres version satisfies the minimum 16.0.0 requirement.
4. For test runs, verify `DATABASE_URL_TEST` or confirm that `ash_desk_test` is accessible.
5. Enable stacktraces during development by keeping `stacktrace: true` and connection error logging enabled.

**Section sources**
- [lib/ash_desk/repo.ex:17-21](file://lib/ash_desk/repo.ex#L17-L21)
- [config/dev.exs:6-24](file://config/dev.exs#L6-L24)
- [config/test.exs:15-36](file://config/test.exs#L15-L36)
- [config/runtime.exs:27-57](file://config/runtime.exs#L27-L57)

### Failed DNS Cluster Handshake

`DNSCluster` uses `dns_cluster_query` from application configuration. If `DNS_CLUSTER_QUERY` is not set in production, the application sets `:dns_cluster_query` to that value, but the final child startup falls back to `:ignore` when fetching it fails. This can mean node discovery silently remains disabled instead of failing loudly.

Symptoms include:

- Nodes start individually.
- Cross-node state or clustered behaviors do not trigger.
- No DNS resolution errors appear in logs despite missing cluster topology.

Diagnosis steps:

1. Inspect the environment variable `DNS_CLUSTER_QUERY`.
2. Check whether `:dns_cluster_query` is applied before the supervisor starts.
3. Verify DNS records are resolvable from the host where the application runs.
4. Compare behavior when the value is removed versus set to an invalid record name.

**Section sources**
- [lib/ash_desk/application.ex:22-25](file://lib/ash_desk/application.ex#L22-L25)
- [config/runtime.exs:62-64](file://config/runtime.exs#L62-L64)

### Oban Queue Initialization Errors

Oban reads configuration through `AshOban.config` using `:ash_domains` and the full `Oban` configuration map. If Postgres is unavailable, the domain list is misconfigured, or the repository identity does not match expected configuration, Oban may fail during initialization.

Likely causes:

- Postgres not ready when Oban initializes.
- Incorrect or empty `ash_domains` configuration.
- Misaligned `repo:` reference between Oban config and `AshDesk.Repo`.
- Queue migration or required extensions not yet present.

Recommended diagnosis:

1. Confirm `AshDesk.Repo` connects before Oban attempts queue operations.
2. Confirm `:ash_desk ash_domains` contains the intended domain modules.
3. Confirm `:ash_desk Oban repo` points to `AshDesk.Repo`.
4. Review queue configuration for concurrency limits, polling, and lifeline settings.
5. Ensure Postgres schema migrations and resource snapshots have been applied for queue tables.

**Section sources**
- [config/config.exs:8-18](file://config/config.exs#L8-L18)
- [lib/ash_desk/application.ex:16-21](file://lib/ash_desk/application.ex#L16-L21)

### Endpoint Startup Issues After Infrastructure Is Healthy

If Repo and Oban start successfully but requests fail, inspect endpoint configuration separately from database configuration. Production forces SSL and binds to all interfaces when configured, while dev binds to loopback by default. Code reloading and LiveReloader plugs are active only in development.

Checklist:

1. Verify PORT is set for runtime environments.
2. Verify `PHX_HOST` when generating signed URLs or redirects.
3. Verify `SECRET_KEY_BASE` in production, because runtime configuration raises when it is missing.
4. Confirm `PHX_SERVER=true` when starting a released Phoenix server.
5. Check that `force_ssl` excludes health-check hosts appropriately.

**Section sources**
- [config/runtime.exs:4-14](file://config/runtime.exs#L4-L14)
- [config/runtime.exs:27-57](file://config/runtime.exs#L27-L57)
- [config/runtime.exs:67-93](file://config/runtime.exs#L67-L93)
- [config/prod.exs:10-21](file://config/prod.exs#L10-L21)
- [config/dev.exs:26-45](file://config/dev.exs#L26-L45)
- [config/test.exs:39-45](file://config/test.exs#L39-L45)

### Supervisor Recovery Expectations

Because `AshDesk.Supervisor` uses `:one_for_one`, the most important operational assumption is that children are resilient independently. However, restart boundaries are only as useful as their underlying dependency state. If Postgres stays down, Repo will continue restarting without eventually succeeding. If DNS cluster query is misconfigured, retry behavior depends on `DNSCluster` internals, not on `AshDesk.Supervisor`.

Operational guidance:

- Do not blame the supervisor strategy for systemic outages; investigate the failing child’s dependency graph.
- Prefer fast-fail configurations for required external services, such as the production `DATABASE_URL` validation.
- Use telemetry metrics from `AshDeskWeb.Telemetry` to observe query and Phoenix lifecycle timing.
- In production, prefer rolling restarts coordinated through the deployment tool rather than relying on the application to recover from infrastructure loss indefinitely.

**Section sources**
- [lib/ash_desk/application.ex:26-28](file://lib/ash_desk/application.ex#L26-L28)
- [lib/ash_desk_web/telemetry.ex:7-22](file://lib/ash_desk_web/telemetry.ex#L7-L22)

## Conclusion

AshDesk’s bootstrap combines simple OTP conventions with deliberate service ordering. Mix wires `:ash_desk` and `AshDesk.Application` as the OTP entry point, while `start_permanent` distinguishes production build behavior from other environments. The `AshDesk.Supervisor` tree starts Telemetry, Repo, Oban, DNS cluster, PubSub, and Phoenix Endpoint in a dependency-aware order. Repo delegates connection parameters to environment configuration, making the same module safe for development, testing, and production. Oban ties queues to the repository and domain configuration, and DNS cluster joins remain optional and controlled through `DNS_CLUSTER_QUERY`. Understanding these boundaries makes it easier to diagnose startup failures and to plan resilient production deployments.