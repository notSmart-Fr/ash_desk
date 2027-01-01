# Deployment & Production Runbooks

<cite>
**Referenced Files in This Document**
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/config.exs](file://config/config.exs)
- [config/test.exs](file://config/test.exs)
- [mix.exs](file://mix.exs)
- [build.sh](file://build.sh)
- [render.yaml](file://render.yaml)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/release.ex](file://lib/ash_desk/release.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/controllers/health_controller.ex](file://lib/ash_desk_web/controllers/health_controller.ex)
- [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex)
- [rel/overlays/bin/server.bat](file://rel/overlays/bin/server.bat)
- [rel/overlays/bin/migrate.bat](file://rel/overlays/bin/migrate.bat)
- [priv/static/.well-known/nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)
- [test/ash_desk_web/health_controller_test.exs](file://test/ash_desk_web/health_controller_test.exs)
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
This document provides a complete, operational reference for deploying AshDesk to production. It covers how production configuration is shaped by `config/prod.exs` and `config/runtime.exs`, the exact build sequence produced by `build.sh` (which Render's bootstrapping relies on), the Render-specific `render.yaml` runtime descriptor, the overlay launchers shipped with the release, the built-in `/healthz` readiness probe, environment differences from development, container/Docker runtime guidance, a deployment checklist with rollback procedure, and diagnostic runbooks for validating logs, HTTP endpoints, and `.well-known` assets. Common failure modes such as SSL termination mismatches, stale digests, unapplied migrations, and memory growth caused by long-lived Loggers are catalogued with remediations.

## Project Structure Overview
AshDesk is a Phoenix application built on Elixir/OTP. The production surface is composed of:
- Compile-time and runtime configuration under `config/`.
- OTP application and supervision tree under `lib/ash_desk/`.
- Web endpoint and routing under `lib/ash_desk_web/`.
- Static assets and `.well-known` metadata under `priv/static/`.
- Mix tasks and aliases that drive builds under `mix.exs`, plus the root-level `build.sh` used by Render.
- A Render-specific deployment descriptor (`render.yaml`) that selects the `elixir` runtime, the `free` plan, and ties `buildCommand`/`startCommand`/`healthCheckPath` to the release artifacts built by `build.sh`.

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
    BS["build.sh"] --> A
    RY["render.yaml"] --> BS
    RY --> REL["_build/prod/rel/ash_desk/bin/{migrate,server}"]
```

**Diagram sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [build.sh:1-8](file://build.sh#L1-L8)
- [render.yaml:1-19](file://render.yaml#L1-L19)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [render.yaml:1-19](file://render.yaml#L1-L19)

## Core Components
This section summarizes the components relevant to production operation.

- **Mix project and release**: The project compiles in `:prod` and defines `start_permanent: true`, which causes all processes to run in a hardened mode suitable for long-running servers. Release assembly relies on OTP tooling and the standard Phoenix/Phoenix LiveView compiler chain.
- **Endpoint**: The endpoint binds to an IP address derived from runtime config, serves static assets including `.well-known` files, applies CORS, session, logging, telemetry, and forwards to the router. Code reloading is disabled in production.
- **Runtime environment resolution**: Runtime variables such as `PHX_SERVER`, `PORT`, `DATABASE_URL`, `POOL_SIZE`, `SECRET_KEY_BASE`, `RENDER_EXTERNAL_HOSTNAME`, `DNS_CLUSTER_QUERY`, and `NEGOTIATION_RATE_LIMIT` are read at startup from environment variables. Missing required values raise descriptive errors at start.
- **Release helpers**: `AshDesk.Release.migrate/0` and `AshDesk.Release.rollback/2` provide Mix-free DB administration inside the running release binary.
- **Telemetry**: Endpoint request lifecycle and database query timings are collected via Telemetry and exposed through metrics.
- **Render descriptor**: `render.yaml` describes the ash-desk web service: it uses the Elixir runtime on the free plan, runs `chmod +x build.sh && ./build.sh` as `buildCommand`, starts the generated release by chaining `_build/prod/rel/ash_desk/bin/migrate` then `_build/prod/rel/ash_desk/bin/server`, probes `GET /healthz`, and supplies `MIX_ENV=prod`, `SECRET_KEY_BASE`, `DATABASE_URL`, `NEGOTIATION_RATE_LIMIT=10`, and `NEGOTIATION_RATE_LIMIT_WINDOW_MS=60000`.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk/release.ex:1-30](file://lib/ash_desk/release.ex#L1-L30)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)
- [render.yaml:1-19](file://render.yaml#L1-L19)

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
        AP --> NLR["NegotiationRateLimit"]
        AP --> EP["Endpoint (Bandit)"]
        EP --> RO["Router"]
        EP --> PL1["Plugs<br/>Session, Parsers, Head, Id"]
        EP --> ST["Plug.Static"]
        ST --> WS["static/ (.well-known / assets)"]
        RO --> DEVROUTES{"dev_routes enabled?"}
        DEVROUTES -- "No" --> API["API Router"]
        RO --> HC["GET /healthz<br/>HealthController.show"]
    end

    R --> DB[(PostgreSQL)]
```

**Diagram sources**
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

## Detailed Component Analysis

### Production Configuration Surface

#### Endpoint hostname, port, and TLS considerations
- At runtime, the endpoint's URL host is derived from `RENDER_EXTERNAL_HOSTNAME` when set, otherwise defaults to `localhost`; the URL scheme is always `https` and the advertised port is 443, regardless of what the underlying Bandit server actually listens on.
- Production enables `force_ssl` with `rewrite_on: [:x_forwarded_proto]` and excludes localhost hosts from rewriting; `/healthz` is explicitly excluded from the redirect rules so orchestrators can probe it over plain HTTP. Reverse proxies terminating TLS must send `X-Forwarded-Proto: https`, otherwise HTTP responses will be rewritten or rejected.
- In dev, code reloading, debug errors, and verbose logger formatters are enabled. In prod, `logger level: :info` is used and `force_ssl` is applied.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)

#### Database URL and connection pool sizing
- `DATABASE_URL` is mandatory in production and raises a clear error when missing. Optional IPv6 socket options can be toggled via `ECTO_IPV6`.
- Pool size is controlled by `POOL_SIZE` (defaults to 10). For multi-core systems, consider multiple pools using `pool_count` (commented out in runtime config, but the pattern is documented).
- Postgres minimum version is declared by the Repo.

**Section sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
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
- The same secret feeds into the Ash keyset signing secret via `crypto.mac(:hmac, :sha256, ..., "ash keyset signing")`, ensuring consistent signing across Ash resources.
- The cookie signing salt is defined in endpoint module code; keep `SECRET_KEY_BASE` rotation procedures coordinated with session invalidation requirements.

**Section sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Render Runtime Descriptor (`render.yaml`)
`render.yaml` is a Render-specific runtime configuration file that describes the ash-desk web service so Render can provision and manage its lifecycle without platform-specific glue code. It lives at the repository root alongside `build.sh` and `mix.exs`.

Key attributes declared in the single `web` service entry:

| Attribute | Value | Purpose |
|---|---|---|
| `type` | `web` | Declares a long-running HTTP web process rather than a worker or cron job. |
| `name` | `ash-desk` | Human-readable service name shown in the Render dashboard. |
| `runtime` | `elixir` | Selects the Elixir runtime image so `mix` and `erl` are available during build and start phases. |
| `plan` | `free` | Uses Render's free tier for this service instance. |
| `buildCommand` | `chmod +x build.sh && ./build.sh` | Ensures the POSIX build script has execute permission, then delegates the entire prod build to `build.sh`. |
| `startCommand` | `_build/prod/rel/ash_desk/bin/migrate && _build/prod/rel/ash_desk/bin/server` | First runs pending migrations against the production database, then starts the release server in the foreground. |
| `healthCheckPath` | `/healthz` | Health probe target. Render pings this path every 60 seconds. |
| `envVars.key: MIX_ENV` | `prod` | Forces `:prod` for every step Render executes during build/start, making compile-time and runtime configs apply uniformly. |
| `envVars.key: SECRET_KEY_BASE` | (sync: false) | Must be injected manually in the Render dashboard; not committed. Required by `config/runtime.exs`. |
| `envVars.key: DATABASE_URL` | (sync: false) | Production PostgreSQL connection string supplied at runtime; required by `config/runtime.exs`. |
| `envVars.key: NEGOTIATION_RATE_LIMIT` | `10` | Default maximum requests per window for POST `/api/negotiations`, matching the parser fallback in `config/runtime.exs`. |
| `envVars.key: NEGOTIATION_RATE_LIMIT_WINDOW_MS` | `60000` | Default fixed window length for the negotiation rate limiter. |

Because `buildCommand` reuses the existing `build.sh`, the Render pipeline produces exactly the same `_build/prod/rel/ash_desk/` artifact as a manual CI build. Because `startCommand` chains `bin/migrate` before `bin/server`, a new deploy applies all outstanding schema changes before accepting traffic, and the health probe only becomes green once the release itself is healthy. If you add more env vars later, mirror them here alongside their `config/runtime.exs` readers — for example `PORT`, `POOL_SIZE`, or `DNS_CLUSTER_QUERY`.

**Section sources**
- [render.yaml:1-19](file://render.yaml#L1-L19)
- [build.sh:1-8](file://build.sh#L1-L8)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)

### Production Build Process
The production build produces digested, minified static assets and a hardened release artifact. The canonical entry point is `build.sh` at the repository root, which is invoked by Render during the build phase.

#### `build.sh`
```bash
#!/usr/bin/env bash
set -o errexit

mix deps.get --only prod
MIX_ENV=prod mix compile
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix phx.gen.release
MIX_ENV=prod mix release --overwrite
```

Key points:
- `mix deps.get --only prod` fetches only dependencies required by the `:prod` environment.
- `MIX_ENV=prod mix compile` recompiles the application with prod bytecode.
- `MIX_ENV=prod mix assets.deploy` runs minified Tailwind and esbuild bundles, then `phx.digest` generates the cache manifest consumed by `cache_static_manifest` in production config.
- `MIX_ENV=prod mix phx.gen.release` regenerates `bin/ash_desk`, the overlay launcher scripts, and the Erlang VM tuning templates.
- `MIX_ENV=prod mix release --overwrite` replaces any existing `_build` release artifact so CI/CD is idempotent.

```mermaid
flowchart TD
    Start(["Start build"]) --> Deps["mix deps.get --only prod"]
    Deps --> Compile["MIX_ENV=prod mix compile"]
    Compile --> Assets["MIX_ENV=prod mix assets.deploy<br/>(Tailwind + esbuild + phx.digest)"]
    Assets --> GenRel["MIX_ENV=prod mix phx.gen.release"]
    GenRel --> Release["MIX_ENV=prod mix release --overwrite"]
    Release --> End(["_build/prod/rel/ash_desk ready"])
```

Additional notes:
- The endpoint serves gzip-compressed files when code reloading is disabled.
- Releases require starting with `PHX_SERVER=true` (or use a generated bin script that sets it — see the next subsection).

**Section sources**
- [build.sh:1-8](file://build.sh#L1-L8)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Render Bootstrapping and Overlay Launchers
Render discovers a project's build command from the presence of `render.yaml` and `build.sh`; the YAML's `buildCommand` performs `chmod +x build.sh && ./build.sh`, and the `startCommand` chains `_build/prod/rel/ash_desk/bin/migrate && _build/prod/rel/ash_desk/bin/server`. The resulting artifact lives under `_build/prod/rel/ash_desk/` and includes the following overlays shipped by Phoenix:

| Script | Purpose | Behaviour |
|---|---|---|
| `rel/overlays/bin/server` | Foreground server entrypoint (POSIX mode `100755`) | Exports `PHX_SERVER=true` and execs `ash_desk start`, launching the OTP app in a supervised foreground loop for Render's process manager. |
| `rel/overlays/bin/migrate` | One-shot DB migration (POSIX mode `100755`) | Invokes `AshDesk.Release.migrate` inside the running release, applying all pending migrations. |
| `rel/overlays/bin/server.bat` | Windows variant | Sets `PHX_SERVER=true` and invokes the release with `start`. |
| `rel/overlays/bin/migrate.bat` | Windows variant | Invokes the release with `eval AshDesk.Release.migrate`. |

Because these scripts call the release binary directly, no Mix/Elixir install is required on the deployed container image. Set `RELEASE_DYN_PASSWORD=false` and rely on `SECRET_KEY_BASE`, `DATABASE_URL`, `RENDER_EXTERNAL_HOSTNAME` and `PORT` as environment variables supplied by the platform. When running Render, note that `MIX_ENV=prod` is already injected globally by `render.yaml`; on other platforms set `MIX_ENV=prod` yourself or pass it into the release start command.

**Section sources**
- [render.yaml:1-19](file://render.yaml#L1-L19)
- [build.sh:1-8](file://build.sh#L1-L8)
- [rel/overlays/bin/server.bat:1-2](file://rel/overlays/bin/server.bat#L1-L2)
- [rel/overlays/bin/migrate.bat:1-1](file://rel/overlays/bin/migrate.bat#L1-L1)

### Migrations Inside the Release (`AshDesk.Release`)
Run database schema changes without a Mix installation via `AshDesk.Release`:

- `migrate/0`: iterates every repo registered under `Application.fetch_env!(:ash_desk, :ecto_repos)` and calls `Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))`. This applies all pending migrations to each repo.
- `rollback/2`: takes a repo alias and target version, then calls `Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))`.
- Both public functions first invoke `load_app/0`, which starts the `:ssl` application and ensures `:ash_desk` is loaded. The comment in the source explains the intent: many managed PostgreSQL providers require SSL, and without this explicit start the `with_repo` call would fail before touching the schema.

Invoke them from your deploy step, e.g.:
```sh
rel/overlays/bin/migrate            # or: bin/ash_desk eval AshDesk.Release.migrate
bin/ash_desk eval "AshDesk.Release.rollback(AshDesk.Repo, <version>)"
```

Because the module reads `:ecto_repos` from application env, adding a second repo later automatically extends migration coverage without edits. On Render, `startCommand` already calls `_build/prod/rel/ash_desk/bin/migrate` before starting the server, so new deploys are pre-flight-safe by design.

**Section sources**
- [lib/ash_desk/release.ex:1-30](file://lib/ash_desk/release.ex#L1-L30)
- [render.yaml:1-19](file://render.yaml#L1-L19)

### Health Check Endpoint: `GET /healthz`
A lightweight readiness probe is mounted under the root scope in `AshDeskWeb.Router` (outside the rate-limited `/api` pipeline):

```elixir
scope "/", AshDeskWeb do
  get "/healthz", HealthController, :show
end
```

`HealthController.show/2` performs the following logic:

- Looks up an optional override function from `Application.get_env(:ash_desk, :database_health_check, &default_check/0)`. Tests supply a stub returning `:ok`/`true`/`false`; production leaves the default.
- The default checker runs `AshDesk.Repo.query("SELECT 1", [], timeout: 2_000)`. Any exception raised by the checker, any thrown catch, or any non-`:ok`/non-`true` result is treated as unhealthy.
- Healthy response: `200 OK` with JSON body `{"status":"ok"}` and `Content-Type: application/json`.
- Unhealthy response: `503 Service Unavailable` with JSON body `{"status":"unavailable"}`.
- Failure details are deliberately never returned. The controller documentation states this explicitly, and tests confirm that neither the error term, the SQL statement, nor exception messages leak into the body.

`/healthz` is registered in two places: it is served by the endpoint like any other route, and it is listed under `exclude.paths` in `force_ssl` in `config/prod.exs`, so probes issued over plain HTTP behind the proxy still succeed. Use it as the orchestrator/readiness probe target instead of hitting the root HTML page. Render consumes it natively through `healthCheckPath: /healthz`.

Recommended orchestration wiring:
- Liveness: `GET /healthz` (no auth, small payload, ~1–2 s worst case due to `@check_timeout`).
- Readiness for traffic: same endpoint — 200 means the Repo can execute a trivial round-trip query.

**Section sources**
- [lib/ash_desk_web/controllers/health_controller.ex:1-53](file://lib/ash_desk_web/controllers/health_controller.ex#L1-L53)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [render.yaml:1-19](file://render.yaml#L1-L19)
- [test/ash_desk_web/health_controller_test.exs:1-53](file://test/ash_desk_web/health_controller_test.exs#L1-L53)

### Environment Differences from Development

| Aspect | Development | Production |
|---|---|---|
| Compiler | Includes watchers and live reload | No watchers, no reload |
| Logger level | Custom short format | `:info`, full timestamp+metadata |
| Secrets | Hardcoded in dev config | `SECRET_KEY_BASE` env var |
| External hostname | `localhost` | `RENDER_EXTERNAL_HOSTNAME` (falls back to `localhost`) |
| HTTP binding | Loopback only | Public bind (`{0,0,0,0,0,0,0,0}`) with HTTPS URL host |
| SSL enforcement | Off | `force_ssl` enabled with `x_forwarded_proto`, excluding `/healthz` |
| Server mode | Usually starts via `mix phx.server` | Needs `PHX_SERVER=true` in releases |
| Email adapter | Local | Requires production adapter in runtime |
| Keyset signing | Dev hard-coded | Derived from `SECRET_KEY_BASE` |
| Rate limit policy | Inherited defaults | Render supplies `NEGOTIATION_RATE_LIMIT`/`NEGOTIATION_RATE_LIMIT_WINDOW_MS` unless overridden at runtime |

**Section sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [config/test.exs:1-62](file://config/test.exs#L1-L62)
- [render.yaml:1-19](file://render.yaml#L1-L19)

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
- `PHX_SERVER=true` — required for releases to spawn the HTTP server (already exported by `rel/overlays/bin/server`).
- `PORT` — TCP port Bandit listens on; defaults to 4000.
- `DATABASE_URL` — PostgreSQL connection URL. Required in production.
- `SECRET_KEY_BASE` — Cookie and signing secret. Required in production.
- `RENDER_EXTERNAL_HOSTNAME` — Logical host presented in URLs; used by `force_ssl` and link generation. On other platforms supply `PHX_HOST` semantics via the same variable or set the endpoint URL manually.
- `POOL_SIZE` — Connection pool size; defaults to 10.
- `ECTO_IPV6` — Enable IPv6 sockets if your provider requires it.
- `DNS_CLUSTER_QUERY` — SRV record used by the `dns_cluster` node joining strategy.
- `NEGOTIATION_RATE_LIMIT`, `NEGOTIATION_RATE_LIMIT_WINDOW_MS` — Optional overrides for the POST `/api/negotiations` per-IP rate limiter (defaults 10 req / 60 000 ms).

Observability flags:
- Use Erlang `ERL_AFLAGS` such as `+sbct 0.5 -heart` or `+erl_dispatch_tracers true` if you want additional VM introspection; these should be injected through the container/runtime environment rather than baked into the image. Keep `:runtime_tools` present in the release (`extra_applications`).

Horizontal scaling and node joining:
- Because `lib/ash_desk/application.ex` adds `{DNSCluster, query: ...}` with the value of `DNS_CLUSTER_QUERY`, horizontally scaled nodes join via DNS SRV when `:dns_cluster` dependency is available.
- Set `DATABASE_URL`, `SECRET_KEY_BASE`, and ensure each container has a unique node name (as managed by your orchestration layer) so DNS cluster can resolve peers correctly.

Release start command shape:
- `PHX_SERVER=true PORT=8080 DATABASE_URL=... SECRET_KEY_BASE=... ./bin/ash_desk start`
- Or simply `./rel/overlays/bin/server` — it exports `PHX_SERVER=true` itself.

**Section sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [mix.exs:1-139](file://mix.exs#L1-L139)

### Deployment Checklist
Before promoting a release:
- Apply migrations: run `rel/overlays/bin/migrate` (which calls `AshDesk.Release.migrate`) against the production database before starting new instances, ensuring zero-downtime strategies are handled if schema changes are backwards-incompatible. On Render this is automatic because `startCommand` runs `bin/migrate` before `bin/server`.
- Deploy assets: let `build.sh` run `mix assets.deploy` as part of the build pipeline so cache manifests and digested filenames are baked into the release. On Render, `buildCommand: chmod +x build.sh && ./build.sh` guarantees this step.
- Seeding: do not auto-run seeds in production. If seeding is required, execute it manually and idempotently using the existing seed script semantics.
- Secrets: confirm `SECRET_KEY_BASE`, `DATABASE_URL`, and any mailer or third-party secrets are injected at runtime. Rotate secrets only after rolling rollout.
- Firewall: ensure ingress allows only intended ports (typically TLS-terminated by a proxy), while the app listens on its internal `PORT`.
- Health checks: point orchestrator probes at `GET /healthz`. Because `/healthz` is excluded from `force_ssl` rewrite rules, it works even over plain HTTP behind an SSL-terminating proxy. On Render, `healthCheckPath: /healthz` is configured centrally.

### Rollback Procedure
1. Stop new instances first, leaving older healthy instances running.
2. Revert code binaries to the previous release without immediately applying down-migrations unless necessary. If a rollback is needed, invoke `AshDesk.Release.rollback/2` via `bin/ash_desk eval "AshDesk.Release.rollback(AshDesk.Repo, <version>)"` during a maintenance window.
3. Verify old assets serve correctly from the cached digest manifest.
4. Confirm `DATABASE_URL` and `SECRET_KEY_BASE` point back to valid values.
5. Restart older instances via `rel/overlays/bin/server` and monitor telemetry and logs.
6. If database downgrade is needed, perform it during a maintenance window with active health checks. On Render, a reverted `render.yaml` that still chains `bin/migrate` will safely re-apply any forward-only migrations that were skipped by the earlier rollback.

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
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Verifying `.well-known` Assets Are Reachable From the Internet
- Static files, including `.well-known`, are served by Plug.Static.
- Validate that a well-known JSON file responds successfully over HTTP(S) from outside the cluster.
- When behind a reverse proxy, ensure `force_ssl` rewrite logic does not redirect or reject these probes due to missing or mismatched `X-Forwarded-Proto`.

**Section sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [priv/static/.well-known/nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)

### Diagnosing Failure Categories
- Migrations: Confirm pending migrations before starting a service. A failing Repo initialization indicates connectivity or schema issues. Use `rel/overlays/bin/migrate` to apply them without Mix.
- Asset hashing: If HTML still references old filenames, regenerate assets and reassemble the release.
- DB connectivity: Inspect `DATABASE_URL`, `POOl_SIZE`, and TLS settings enforced by the database provider. Repo declares minimum Postgres version. Probe with `GET /healthz` — a `503 {"status":"unavailable"}` confirms the Repo cannot execute `SELECT 1`.
- Supervisor startup: Verify all children started. `dns_cluster` may be ignored if `DNS_CLUSTER_QUERY` is unset, which is safe.

**Section sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk_web/controllers/health_controller.ex:1-53](file://lib/ash_desk_web/controllers/health_controller.ex#L1-L53)

### Common Production Failures and Remediations

#### SSL Termination Mismatches
- Symptom: Infinite redirects or 4xx responses when behind a load balancer.
- Cause: Reverse proxy not setting `X-Forwarded-Proto: https`, combined with `force_ssl` rewrite.
- Fix: Configure proxy to send correct forwarded proto, or exclude health endpoints from rewrite as demonstrated in commented configuration.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)

#### Stale Digests
- Symptom: 404s or browser loading legacy CSS/JS after redeploy.
- Cause: Cache manifest pointing to digested filenames that were replaced by a partial deploy.
- Fix: Re-run `mix assets.deploy` (via `build.sh`) as part of CI/CD, then atomically swap the release and restart services. Invalidate reverse proxy caches for static assets.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [build.sh:1-8](file://build.sh#L1-L8)
- [mix.exs:1-139](file://mix.exs#L1-L139)

#### Unapplied Migrations on Deploy
- Symptom: Schema mismatch errors at Repo init or action execution.
- Fix: Apply migrations before switching traffic to the new release. Call `rel/overlays/bin/migrate` (wrapping `AshDesk.Release.migrate`) as an early pre-deploy hook, and roll forward first where schema changes are backwards-compatible. On Render this is enforced by `startCommand` chaining `bin/migrate` before `bin/server`, so a misconfigured `render.yaml` (e.g. omitting the migrate step) is usually the cause.

**Section sources**
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/release.ex:1-30](file://lib/ash_desk/release.ex#L1-L30)
- [rel/overlays/bin/migrate.bat:1-1](file://rel/overlays/bin/migrate.bat#L1-L1)
- [render.yaml:1-19](file://render.yaml#L1-L19)

#### Memory Growth From Long-Lived Loggers
- Symptom: Increasing memory usage over time despite low throughput.
- Fix: Reduce logger metadata or sampling, review custom log producers, and ensure Telemetry reporters are not retaining large histories.

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)

## Conclusion
A reliable production deployment of AshDesk hinges on strict separation between compile-time and runtime configuration, deterministic asset digests, hardened logger and privacy settings, and robust environment-driven secrets and DB connectivity. Following the `build.sh` build, `/healthz`-anchored deploy hooks (`rel/overlays/bin/migrate` + `AshDesk.Release`), checklist, and rollback steps here ensures deployments are repeatable, observable, and recoverable. On Render, the single `render.yaml` descriptor centralizes the runtime contract — `elixir` runtime, `free` plan, `buildCommand`, `startCommand`, `healthCheckPath`, and the required `MIX_ENV`/`SECRET_KEY_BASE`/`DATABASE_URL`/rate-limit env vars — so the deploy pipeline remains identical whether triggered from GitHub or another SCM integration. Use the diagnostic runbooks to quickly identify whether failures originate in migrations, assets, database connectivity, or supervisor startup, and remediate accordingly.

## Appendices

### Startup Sequence Diagram (Release Mode)
```mermaid
sequenceDiagram
    participant Env as "OS Env"
    participant Runner as "Release Runner"
    participant Migration as "bin/migrate"
    participant App as "Application Supervisor"
    participant EP as "Endpoint"
    participant DB as "PostgreSQL"

    Env->>Runner: "PHX_SERVER=true"
    Runner->>Migration: "Ecto.Migrator.run(:up, all: true)"
    Migration->>DB: "connect (url from DATABASE_URL)"
    DB-->>Migration: "schema applied"
    Migration->>App: "start_link()"
    App->>DB: "connect (url from DATABASE_URL)"
    App->>EP: "start (Bandit, ip/port)"
    EP-->>Env: "listening on PORT"
    EP-->>EP: "serve .well-known and assets"
    EP-->>Env: "GET /healthz -> {\"status\":\"ok\"}"
```

**Diagram sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [lib/ash_desk/release.ex:1-30](file://lib/ash_desk/release.ex#L1-L30)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/controllers/health_controller.ex:1-53](file://lib/ash_desk_web/controllers/health_controller.ex#L1-L53)
- [render.yaml:1-19](file://render.yaml#L1-L19)