# Deployment & Production Runbooks

<cite>
**Referenced Files in This Document**
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/config.exs](file://config/config.exs)
- [config/test.exs](file://config/test.exs)
- [mix.exs](file://mix.exs)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex)
- [priv/repo/seeds.exs](file://priv/repo/seeds.exs)
- [priv/static/.well-known/nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)
- [assets/js/app.js](file://assets/js/app.js)
- [README.md](file://README.md)
</cite>

## Table of Contents
1. Introduction
2. Project Structure Overview
3. Core Components
4. Architecture Overview
5. Detailed Component Analysis
6. Dependency Analysis
7. Performance Considerations
8. Troubleshooting Guide
9. Conclusion
10. Appendices

## Introduction
This document provides a complete, operational reference for deploying AshDesk to production. It covers how production configuration is shaped by `config/prod.exs` and `config/runtime.exs`, the exact build sequence that produces deployable artifacts, environment differences from development, container/Docker runtime guidance, a deployment checklist with rollback procedure, and diagnostic runbooks for validating logs, HTTP endpoints, and `.well-known` assets. It also documents common production failures such as SSL termination mismatches, stale digests, unapplied migrations, and memory growth caused by long-lived Loggers.

## Project Structure Overview
AshDesk is a Phoenix application built on Elixir/OTP. The production surface is composed of:
- Compile-time and runtime configuration under `config/`.
- OTP application and supervision tree under `lib/ash_desk/`.
- Web endpoint and routing under `lib/ash_desk_web/`.
- Static assets and `.well-known` metadata under `priv/static/`.
- Mix tasks and aliases that drive builds under `mix.exs`.

```mermaid
graph TB
    A["mix.exs"] --> B["config/config.exs"]
    B --> C["config/prod.exs"]
    B --> D["config/runtime.exs"]
    D --> E["lib/ash_desk/application.ex"]
    E --> F["lib/ash_desk_web/endpoint.ex"]
    F --> G["lib/ash_desk_web/router.ex"]
    C --> H["Ecto Repo"]
    F --> I["Plug.Static (priv/static)"]
    I --> J[".well-known/*"]
```

**Diagram sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

## Core Components
This section summarizes the components relevant to production operation.

- **Mix project and release**: The project compiles in `:prod` and defines `start_permanent: true`, which causes all processes to run in a hardened mode suitable for long-running servers. Release assembly relies on OTP tooling and the standard Phoenix/Phoenix LiveView compiler chain.
- **Endpoint**: The endpoint binds to an IP address derived from runtime config, serves static assets including `.well-known` files, applies CORS, session, logging, telemetry, and forwards to the router. Code reloading is disabled in production.
- **Runtime environment resolution**: Runtime variables such as `PHX_SERVER`, `PORT`, `DATABASE_URL`, `POOL_SIZE`, `SECRET_KEY_BASE`, `PHX_HOST`, and `DNS_CLUSTER_QUERY` are read at startup from environment variables. Missing required values raise descriptive errors at start.
- **Telemetry**: Endpoint request lifecycle and database query timings are collected via Telemetry and exposed through metrics.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)

## Architecture Overview
The runtime supervision tree and web stack are shown below. Note DNS clustering, Oban background jobs, PubSub, and Bandit-backed HTTP adapter.

```mermaid
graph TB
    subgraph "OTP Application"
        AP["Application Supervisor"] --> T["Telemetry"]
        AP --> R["Repo"]
        AP --> O["Oban"]
        AP --> DC["DNSCluster"]
        AP --> PS["PubSub"]
        AP --> EP["Endpoint (Bandit)"]
        EP --> RO["Router"]
        EP --> PL1["Plugs<br/>Session, Parsers, Head, Id"]
        EP --> ST["Plug.Static"]
        ST --> WS["static/ (.well-known / assets)"]
        RO --> DEVROUTES{"dev_routes enabled?"}
        DEVROUTES -- "No" --> API["API Router"]
    end

    R --> DB[(PostgreSQL)]
```

**Diagram sources**
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

## Detailed Component Analysis

### Production Configuration Surface

#### Endpoint hostname, port, and TLS considerations
- At runtime, the endpoint’s URL host defaults to `PHX_HOST` or `example.com`, port 443, and scheme `https`, regardless of what the underlying Bandit server actually listens on.
- Production enables `force_ssl` with `rewrite_on: [:x_forwarded_proto]` and excludes localhost hosts from rewriting. This means reverse proxies terminating TLS must send the `X-Forwarded-Proto: https` header; otherwise HTTP responses will be rewritten or rejected.
- In dev, code reloading, debug errors, and verbose logger formatters are enabled. In prod, `logger level: :info` is used and `force_ssl` is applied.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)

#### Database URL and connection pool sizing
- `DATABASE_URL` is mandatory in production and raises a clear error when missing. Optional IPv6 socket options can be toggled via `ECTO_IPV6`.
- Pool size is controlled by `POOL_SIZE` (defaults to 10). For multi-core systems, consider multiple pools using `pool_count` (commented out in runtime config, but the pattern is documented).
- Postgres minimum version is declared by the Repo.

**Section sources**
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

#### Logger levels and format
- Production uses `:info` level to avoid verbose output.
- The base formatter includes timestamp, metadata (including `request_id`), and level. Dev and test override the default formatter or increase verbosity selectively.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/test.exs:1-62](file://config/test.exs#L1-L62)

#### Secret env vars resolved at startup
- `SECRET_KEY_BASE` is required in production and raises if absent.
- The same secret feeds into the Ash keyset signing secret, ensuring consistent signing across Ash resources.
- The cookie signing salt is defined in endpoint module code; keep `SECRET_KEY_BASE` rotation procedures coordinated with session invalidation requirements.

**Section sources**
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Production Build Process
The production build produces digested, minified static assets and a hardened release artifact.

```mermaid
flowchart TD
    Start(["Start build"]) --> Deps["mix deps.get"]
    Deps --> AssetsSetup["Build prerequisites"]
    AssetsSetup --> Tailwind["tailwind ash_desk --minify"]
    Tailwind --> Esbuild["esbuild ash_desk --minify"]
    Esbuild --> Digest["phx.digest (cache manifest + digested filenames)"]
    Digest --> Compile["compile --env :prod"]
    Compile --> Release["mix release (or RELEASE_NAME mix release)"]
    Release --> End(["Artifacts ready"])
```

Key points:
- `mix assets.deploy` runs minified Tailwind and esbuild bundles, then `phx.digest` generates the cache manifest consumed by `cache_static_manifest` in production config.
- The endpoint serves gzip-compressed files when code reloading is disabled.
- Releases require starting with `PHX_SERVER=true` (or use a generated bin script that sets it).

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Environment Differences from Development

| Aspect | Development | Production |
|---|---|---|
| Compiler | Includes watchers and live reload | No watchers, no reload |
| Logger level | Custom short format | `:info`, full timestamp+metadata |
| Secrets | Hardcoded in dev config | `SECRET_KEY_BASE` env var |
| HTTP binding | Loopback only | Public bind (`{0,0,0,0,0,0,0,0}`) with HTTPS URL host |
| SSL enforcement | Off | `force_ssl` enabled with `x_forwarded_proto` |
| Server mode | Usually starts via `mix phx.server` | Needs `PHX_SERVER=true` in releases |
| Email adapter | Local | Requires production adapter in runtime |
| Keyset signing | Dev hard-coded | Derived from `SECRET_KEY_BASE` |

**Section sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/test.exs:1-62](file://config/test.exs#L1-L62)

### Effect of `start_permanent: true` in production
In `mix.exs`, `start_permanent: true` is set when the environment is `:prod`. This instructs OTP to run the application processes permanently so that restart policies behave like long-running services rather than transient scripts. Combined with a proper supervision tree, this ensures stable long-term operation.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

### Verifying the Generated Digest Is Served
After `mix assets.deploy`:
- Confirm the digested asset names appear in the HTML produced by the compiled views and that the cache manifest points to digested filenames.
- Inspect response headers for compression when code reloading is disabled (gzip enabled for static files).
- Validate that `priv/static/cache_manifest.json` exists and matches the served paths.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Container and Docker Guidance

Environment variables expected at runtime:
- `PHX_SERVER=true` — required for releases to spawn the HTTP server.
- `PORT` — TCP port Bandit listens on; defaults to 4000.
- `DATABASE_URL` — PostgreSQL connection URL. Required in production.
- `SECRET_KEY_BASE` — Cookie and signing secret. Required in production.
- `PHX_HOST` — Logical host presented in URLs; used by `force_ssl` and link generation.
- `POOL_SIZE` — Connection pool size; defaults to 10.
- `ECTO_IPV6` — Enable IPv6 sockets if your provider requires it.
- `DNS_CLUSTER_QUERY` — SRV record used by the `dns_cluster` node joining strategy.

Observability flags:
- Use Erlang `ERL_AFLAGS` such as `+sbct 0.5 -heart` or `+erl_dispatch_tracers true` if you want additional VM introspection; these should be injected through the container/runtime environment rather than baked into the image. Keep `:runtime_tools` present in the release (`extra_applications`).

Horizontal scaling and node joining:
- Because `lib/ash_desk/application.ex` adds `{DNSCluster, query: ...}` with the value of `DNS_CLUSTER_QUERY`, horizontally scaled nodes join via DNS SRV when `:dns_cluster` dependency is available.
- Set `DATABASE_URL`, `SECRET_KEY_BASE`, and ensure each container has a unique node name (as managed by your orchestration layer) so DNS cluster can resolve peers correctly.

Release start command shape:
- `PHX_SERVER=true PORT=8080 DATABASE_URL=... SECRET_KEY_BASE=... ./bin/ash_desk start`

**Section sources**
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [mix.exs:1-139](file://mix.exs#L1-L139)

### Deployment Checklist
Before promoting a release:
- Apply migrations: run the appropriate migration task against the production database before starting new instances (ensure zero-downtime strategies are handled if schema changes are backwards-incompatible).
- Deploy assets: run `mix assets.deploy` as part of the build pipeline so cache manifests and digested filenames are baked into the release.
- Seeding: do not auto-run seeds in production. If seeding is required, execute it manually and idempotently using the existing seed script semantics.
- Secrets: confirm `SECRET_KEY_BASE`, `DATABASE_URL`, and any mailer or third-party secrets are injected at runtime. Rotate secrets only after rolling rollout.
- Firewall: ensure ingress allows only intended ports (typically TLS-terminated by a proxy), while the app listens on its internal `PORT`.
- Health checks: if exposing a health check endpoint, exclude it from `force_ssl` rewrite rules as demonstrated in the commented exclusion list.

### Rollback Procedure
1. Stop new instances first, leaving older healthy instances running.
2. Revert code binaries to the previous release without immediately applying down-migrations unless necessary.
3. Verify old assets serve correctly from the cached digest manifest.
4. Confirm `DATABASE_URL` and `SECRET_KEY_BASE` point back to valid values.
5. Restart older instances with `PHX_SERVER=true` and monitor telemetry and logs.
6. If database downgrade is needed, perform it during a maintenance window with active health checks.

## Dependency Analysis
Production depends on OTP runtime tools, Phoenix ecosystem packages, Ash framework dependencies, Postgres, and optionally observability/reporters.

```mermaid
graph LR
    MIX["mix.exs deps"] --> PHX["phoenix"]
    MIX --> ELIXIRC["elixirc_paths, compilers"]
    MIX --> ASPEN["ash_* deps"]
    MIX --> LIVEVIEW["phoenix_live_view"]
    MIX --> POOL["postgrex, ecto_sql, phoenix_ecto"]
    MIX --> TELEM["telemetry_metrics, telemetry_poller"]
    MIX --> CLUSTER["dns_cluster"]
    MIX --> BANDIT["bandit"]
    MIX --> SWOOSH["swoosh"]
    MIX --> OPENAPI["open_api_spex"]
    MIX --> OBCRUD["oban, ash_oban"]
```

**Diagram sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

Key notes:
- `dns_cluster` and `bandit` are included and wired via runtime environment configuration.
- `runtime_tools` is included in `extra_applications`, enabling diagnostics such as `:observer.start()` inside containers.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Performance Considerations
- Pool sizing: Tune `POOL_SIZE` per CPU core and workload. Monitor `queue_time` and `idle_time` from telemetry to detect exhaustion.
- Asset delivery: Minification and digested caching reduce client payload and enable far-future cache headers. Ensure reverse proxies cache digested assets appropriately.
- Logger format: Avoid excessive metadata or heavy log formatting in production. Keep `level: :info`; sample or filter sensitive fields upstream.
- Long-lived processes: Use `start_permanent: true` behavior intentionally. Monitor memory growth from Loggers and long-lived processes with telemetry and VM metrics already defined.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Reading Logs
- Check the stdout/stderr stream of the release process. Production logs include timestamp, metadata (like `request_id`), and level due to the configured default formatter.
- Correlate requests using the `request_id` metadata to trace end-to-end latency through endpoint, router, and DB telemetry metrics.

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)

### Checking SwaggerUI and Status Endpoints
- Swagger UI is served under `/api/json/swaggerui` backed by the OpenAPI path.
- Additional discovery endpoints are mounted under root scopes.
- Ensure CORS plug and parsers are in place for API routes.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Verifying `.well-known` Assets Are Reachable From the Internet
- Static files, including `.well-known`, are served by Plug.Static.
- Validate that a well-known JSON file responds successfully over HTTP(S) from outside the cluster.
- When behind a reverse proxy, ensure `force_ssl` rewrite logic does not redirect or reject these probes due to missing or mismatched `X-Forwarded-Proto`.

**Section sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [priv/static/.well-known/nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)

### Diagnosing Failure Categories
- Migrations: Confirm pending migrations before starting a service. A failing Repo initialization indicates connectivity or schema issues.
- Asset hashing: If HTML still references old filenames, regenerate assets and reassemble the release.
- DB connectivity: Inspect `DATABASE_URL`, `POOl_SIZE`, and TLS settings enforced by the database provider. Repo declares minimum Postgres version.
- Supervisor startup: Verify all children started. `dns_cluster` may be ignored if `DNS_CLUSTER_QUERY` is unset, which is safe.

**Section sources**
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

### Common Production Failures and Remediations

#### SSL Termination Mismatches
- Symptom: Infinite redirects or 4xx responses when behind a load balancer.
- Cause: Reverse proxy not setting `X-Forwarded-Proto: https`, combined with `force_ssl` rewrite.
- Fix: Configure proxy to send correct forwarded proto, or exclude health endpoints from rewrite as demonstrated in commented configuration.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)

#### Stale Digests
- Symptom: 404s or browser loading legacy CSS/JS after redeploy.
- Cause: Cache manifest pointing to digested filenames that were replaced by a partial deploy.
- Fix: Re-run `mix assets.deploy` as part of CI/CD, then atomically swap the release and restart services. Invalidate reverse proxy caches for static assets.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [mix.exs:1-139](file://mix.exs#L1-L139)

#### Unapplied Migrations on Deploy
- Symptom: Schema mismatch errors at Repo init or action execution.
- Fix: Apply migrations before switching traffic to the new release. Use zero-downtime practices where schema changes are backwards-compatible and roll forward first.

**Section sources**
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

#### Memory Growth From Long-Lived Loggers
- Symptom: Increasing memory usage over time despite low throughput.
- Fix: Reduce logger metadata or sampling, review custom log producers, and ensure Telemetry reporters are not retaining large histories.

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)

## Conclusion
A reliable production deployment of AshDesk hinges on strict separation between compile-time and runtime configuration, deterministic asset digests, hardened logger and privacy settings, and robust environment-driven secrets and DB connectivity. Following the build, checklist, and rollback steps here ensures deployments are repeatable, observable, and recoverable. Use the diagnostic runbooks to quickly identify whether failures originate in migrations, assets, database connectivity, or supervisor startup, and remediate accordingly.

## Appendices

### Startup Sequence Diagram (Release Mode)
```mermaid
sequenceDiagram
    participant Env as "OS Env"
    participant Mix as "Release Runner"
    participant App as "Application Supervisor"
    participant EP as "Endpoint"
    participant DB as "PostgreSQL"

    Env->>Mix: "PHX_SERVER=true"
    Mix->>App: "start_link()"
    App->>DB: "connect (url from DATABASE_URL)"
    App->>EP: "start (Bandit, ip/port)"
    EP-->>Env: "listening on PORT"
    EP-->>EP: "serve .well-known and assets"
```

**Diagram sources**
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)