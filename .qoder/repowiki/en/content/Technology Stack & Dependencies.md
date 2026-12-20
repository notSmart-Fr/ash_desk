# Technology Stack & Dependencies

<cite>
**Referenced Files in This Document**
- [mix.exs](file://mix.exs)
- [mix.lock](file://mix.lock)
- [.formatter.exs](file://.formatter.exs)
- [assets/tsconfig.json](file://assets/tsconfig.json)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/mailer.ex](file://lib/ash_desk/mailer.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs)
- [priv/repo/migrations/20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)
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
10. [Appendices](#appendices)

## Introduction
This document is a reference for the AshDesk technology stack and its dependency configuration. It maps every declared dependency from `mix.exs` to its runtime or development-only role, assigns it to an application layer (web, domain/data, queuing, agent bridge, toolchain), and records the enforced runtime constraints. The project targets Elixir `~> 1.17`, Phoenix `~> 1.8.16`, and requires at least Postgres 16.0.0 with the `btree_gist` extension available.

The stack combines Phoenix LiveView for the user interface, Bandit as the underlying Plug server, Ash Framework for the domain model, Oban for background work, OpenAPI Spex for API documentation, Req and Req_LLM for HTTP and large-language-model calls, Swoosh for email, Telemetry for observability, plus DevOps-oriented tooling such as Igniter, Esbuild, Tailwind, Sourceror, LazyHTML, and Usage Rules. `mix.lock` captures the exact resolved versions so builds are reproducible even though most dependency specifications use flexible version constraints.

## Project Structure
The dependency surface is defined in one place: the Mix project configuration. Its important parts are:

- Application metadata, compiler setup, environment behavior, usage rules, and dependencies in `[project]`.
- Runtime supervision tree in `[application]`.
- Direct library requirements under `deps/`.
- Build aliases used by setup, testing, asset compilation, and the precommit pipeline.

```mermaid
flowchart TD
  A["mix.exs"] --> B["Phoenix + LiveView web layer"]
  A --> C["Bandit Plug server"]
  A --> D["Ash Framework domain stack"]
  A --> E["Postgres SQL layer"]
  A --> F["Oban queue + SimpleSat"]
  A --> G["OpenAPI / Swagger tooling"]
  A --> H["Req and Req_LLM"]
  A --> I["Swoosh email"]
  A --> J["Telemetry, Gettext, Jason, DnsCluster"]
  A --> K["Dev tooling and assets"]
```

**Diagram sources**
- [mix.exs:4-25](file://mix.exs#L4-L25)
- [mix.exs:27-40](file://mix.exs#L27-L40)
- [mix.exs:42-139](file://mix.exs#L42-L139)

The repository also includes configuration files that shape the build toolchain:

| File | Role |
|---|---|
| `.formatter.exs` | Shared Elixir formatter configuration, including imported dependencies, Spark and LiveView formatters, migration subdirectories, and input patterns. |
| `assets/tsconfig.json` | TypeScript/JavaScript editor guidance for LiveView APIs when there is no `node_modules`; it provides path resolution toward `deps/*`. |
| `priv/repo/migrations/*.exs` | Database migrations, including extensions initialization and Oban schema. |
| `priv/resource_snapshots/repo/extensions.json` | Recorded state of database extensions managed alongside resource snapshots. |

**Section sources**
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)
- [assets/tsconfig.json:1-32](file://assets/tsconfig.json#L1-L32)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs)
- [priv/repo/migrations/20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)

## Core Components
The Mix project itself defines the high-level runtime contract:

- OTP application module: `AshDesk.Application`.
- Extra applications: `:logger` and `:runtime_tools`.
- Compiler list adds Phoenix LiveView.
- Tests include `test/support`.
- Code reloading listens to `Phoenix.CodeReloader`.
- Protocol consolidation is disabled in `:dev`.
- Pre-commit alias maps to `:test`.

The runtime boundary is therefore centered on `AshDesk.Application`, while the actual servers, repos, observers, and workers start through the Erlang/OTP tree initialized by that module.

**Section sources**
- [mix.exs:42-52](file://mix.exs#L42-L52)
- [mix.exs:54-57](file://mix.exs#L54-L57)
- [mix.exs:59-62](file://mix.exs#L59-L62)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)

## Architecture Overview
The dependencies fall into five layers: web, domain/data, queuing, agent bridge, and toolchain.

```mermaid
graph TB
  Browser["Web browser"] --> Endpoint["Phoenix Endpoint<br/>and Router"]
  Endpoint --> LiveView["Phoenix LiveView controllers<br/>and LiveViews"]
  Endpoint --> JsonApi["Ash JSON API router"]
  Endpoint --> Discovery["Discovery controller"]
  Endpoint --> Bandit["Bandit Plug server"]
  LiveView --> Domain["Booking domain resources"]
  JsonApi --> Domain
  Domain --> Repo["Ecto SQL + Postgrex"]
  Domain --> StateMachine["ash_state_machine"]
  Domain --> ObanBridge["ash_oban"]
  ObanBridge --> Oban["Oban job queue"]
  Agent["Agent bridge<br/>and runtime JS"] --> Req["Req"]
  Agent --> LLM["Req_LLM"]
  Mailer["Swoosh mailer"] --> Transport["Email transport"]
  Domain --> OpenAPI["OpenAPI Spex"]
  Domain --> Telemetry["Telemetry"]
  Tooling["Igniter, Esbuild,<br/>Tailwind, Sourceror,<br/>Usage Rules"] --> Build["Build and generate artifacts"]
```

**Diagram sources**
- [mix.exs:64-139](file://mix.exs#L64-L139)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/mailer.ex](file://lib/ash_desk/mailer.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)

## Detailed Component Analysis

### Web layer
- **Phoenix (~> 1.8.16)** – Web framework providing routing, plugs, templates, and LiveView bootstrapping.
- **Phoenix LiveView (~> 1.2.0)** – Compiled HEEx UI component framework; explicitly listed in compilers so its code is compiled early.
- **Phoenix HTML (~> 4.1)** – HTML helpers and template support consumed by Phoenix pages.
- **Phoenix Ecto (~> 4.5)** – Bridges Phoenix request context to Ecto repositories.
- **Phoenix Live Dashboard (~> 0.8.3)** – Optional dashboard useful during development and inspection.
- **Phoenix Live Reload (~> 1.2, `:dev` only)** – Enables automatic reload of live endpoints during development.
- **Bandit (~> 1.5)** – High-performance Plug server that can serve both HTTP and WebSocket requests behind Phoenix.

These libraries together implement routing, HEEx templates, LiveView processes, asset serving, and the final HTTP socket boundary.

**Section sources**
- [mix.exs:76-110](file://mix.exs#L76-L110)

### Domain and data layer
- **Ash (~> 3.0)** – Declarative data and API framework used for domain modeling.
- **ash_postgres (~> 2.0)** – Ash adapter over Ecto SQL and Postgrex.
- **Ecto SQL (~> 3.13)** – Relational data-access abstraction over database drivers.
- **postgrex (>= 0.0.0)** – PostgreSQL driver pinned by the lock file rather than the direct specification.
- **Jason (~> 1.2)** – JSON encoding and decoding used across Ash, JSON API, and static manifests.
- **DnsCluster (~> 0.2.0)** – Distributed Node discovery based on DNS SRV records, useful for multi-node deployments.
- **Gettext (~> 1.0)** – Internationalization infrastructure under `priv/gettext`.

The database schema uses resource snapshots under `priv/resource_snapshots`, and extension state is tracked separately.

**Section sources**
- [mix.exs:76-126](file://mix.exs#L76-L126)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)

### Queuing layer
- **Oban (~> 2.0)** – Background job queue backed by Postgres.
- **ash_oban (~> 0.10)** – Integration between Ash actions and Oban jobs.
- **SimpleSat (~> 0.1)** – Boolean satisfiability solver used for constraint reasoning inside the agent scheduling logic.

Oban’s own table is created through its migration, while the main application keeps its own domain migrations separate.

**Section sources**
- [mix.exs:66-70](file://mix.exs#L66-L70)
- [priv/repo/migrations/20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)

### Agent bridge
- **ash_ai (~> 1.0)** – Agent-related functionality integrated with Ash resources.
- **Req (~> 0.5)** – Modern HTTP client used by the agent bridge and research helpers.
- **Req_LLM (~> 1.18)** – LLM-focused HTTP helpers layered on top of Req.
- **OpenAPI Spex (~> 3.0)** – API spec generation consumed by Ash JSON API and usable to drive generated documentation or clients.

This group sits between the Ash domain and external systems, including HTTP APIs and large-language-model services.

**Section sources**
- [mix.exs:65-75](file://mix.exs#L65-L75)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)

### Toolchain
- **Igniter (~> 0.6, `:dev, :test`)** – Code generation and scaffolding helper used during development and testing.
- **Esbuild (~> 0.10, dev runtime)** – JavaScript bundler used by the build alias chain.
- **Tailwind (~> 0.5, dev runtime)** – CSS utility builder used by the build alias chain.
- **Heroicons** – Optimized SVG icons pulled directly from the GitHub repository without being shipped as an OTP app.
- **DaisyUI** – Tailwind plugin UI components pulled from GitHub with `app: false` and `compile: false`.
- **Sourceror (~> 1.8, `:dev, :test`)** – Abstract syntax tree manipulation used by other code-generation utilities.
- **LazyHTML (~> 0.1.0, `:test` only)** – Test-time HTML comparison helper.
- **Usage Rules (`~> 1.0`, `:dev`)** – Developer-facing usage constraints declared in the project and consumed by AI tooling.
- **Tidewave (`~> 0.9`, `:dev`)** – Development-time debugging visualization tooling.

The formatter configuration imports several framework plugins and formatter definitions so that generated and domain code follows consistent style.

**Section sources**
- [mix.exs:65-133](file://mix.exs#L65-L133)
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)

### Observability and serialization
- **Telemetry (`~> 1.1`, via indirect dependencies such as Ecto SQL, DB Connection, Finch, and Thousand Island)** – Structured event dispatching.
- **telemetry_poller (~> 1.0)** – Metrics polling adapter commonly paired with Telemetry-based metrics libraries.
- **telemetry_metrics (~> 1.0)** – Telemetry-to-metrics rendering and publishing helpers.

Even though the top-level dependency list does not declare all three modules, telemetry propagation comes through Ecto SQL, postgrex, ash_postgres, Oban, and Bandit.

**Section sources**
- [mix.exs:113-123](file://mix.exs#L113-L123)
- [mix.lock:1-92](file://mix.lock#L1-L92)

### Messaging and distribution
- **Swoosh (~> 1.16)** – Email composing and delivery abstraction used by `AshDesk.Mailer`.
- **Jason (~> 1.2)** – Also used by Swoosh and other JSON payloads.
- **DnsCluster (~> 0.2.0)** – Provides cluster discovery when running more than one node.

**Section sources**
- [mix.exs:114-125](file://mix.exs#L114-L125)
- [lib/ash_desk/mailer.ex](file://lib/ash_desk/mailer.ex)

### Dependency Summary Table

| Dependency | Version constraint | Primary purpose | Runtime scope | Layer |
|---|---|---|---|---|
| phoenix | `~> 1.8.16` | Web framework, routing, LiveView bootstrap | Runtime | Web |
| phoenix_live_view | `~> 1.2.0` | Compiled HEEx live interfaces | Runtime | Web |
| phoenix_html | `~> 4.1` | HTML helpers and template support | Runtime | Web |
| phoenix_ecto | `~> 4.5` | Phoenix-to-Ecto integration | Runtime | Web, Domain/Data |
| phoenix_live_dashboard | `~> 0.8.3` | Embedded dashboard for runtime inspection | Runtime | Web |
| phoenix_live_reload | `~> 1.2` | Automatic live endpoint reload | Dev only | Web |
| bandit | `~> 1.5` | Plug HTTP/WebSocket server | Runtime | Web |
| ash | `~> 3.0` | Declarative domain model, policies, and actions | Runtime | Domain/Data |
| ash_postgres | `~> 2.0` | Ash Postgres repository adapter | Runtime | Domain/Data |
| ash_json_api | `~> 1.0` | OpenAPI-backed JSON API on Ash resources | Runtime | Domain/Data, Agent Bridge |
| ash_state_machine | `~> 0.3` | State machine behaviors for Ash resources | Runtime | Domain/Data |
| ash_oban | `~> 0.10` | Connect Ash actions to Oban jobs | Runtime | Queuing, Domain/Data |
| ash_ai | `~> 1.0` | Agent-oriented features built on Ash | Runtime | Agent Bridge |
| oban | `~> 2.0` | Postgres-backed background job queue | Runtime | Queuing |
| simple_sat | `~> 0.1` | Constraint solving used by scheduling research | Runtime | Queuing/Domain |
| ecto_sql | `~> 3.13` | Ecto relational layer | Runtime | Domain/Data |
| postgrex | `>= 0.0.0` | PostgreSQL database driver | Runtime | Domain/Data |
| open_api_spex | `~> 3.0` | OpenAPI specification and documentation generation | Runtime | Agent Bridge |
| req | `~> 0.5` | General HTTP client for outgoing calls | Runtime | Agent Bridge |
| req_llm | `~> 1.18` | Large-language-model calling layer on Req | Runtime | Agent Bridge |
| swoosh | `~> 1.16` | Email composition and transport abstraction | Runtime | Agent Bridge |
| telemetry_metrics | `~> 1.0` | Telemetry-based metrics publishing | Runtime | Observability |
| telemetry_poller | `~> 1.0` | Metrics polling adapter for Telemetry | Runtime | Observability |
| gettext | `~> 1.0` | Translations and error localization | Runtime | Web |
| jason | `~> 1.2` | JSON encoding and parsing | Runtime | Cross-cutting |
| dns_cluster | `~> 0.2.0` | Distributed node discovery | Runtime | Web, Observability |
| igniter | `~> 0.6` | Scaffolding and code generation | Dev/Test | Toolchain |
| esbuild | `~> 0.10` | JavaScript bundling in asset pipeline | Dev runtime | Toolchain |
| tailwind | `~> 0.5` | CSS utility pipeline | Dev runtime | Toolchain |
| sourceror | `~> 1.8` | AST analysis and code transformation | Dev/Test | Toolchain |
| lazy_html | `>= 0.1.0` | Test-time HTML assertion helpers | Test only | Toolchain |
| usage_rules | `~> 1.0` | Declared developer usage rules | Dev only | Toolchain |
| tidewave | `~> 0.9` | Development debugging visualizer | Dev only | Toolchain |
| heroicons | `v2.2.0` GitHub tag | Icon set for asset bundles | Dev/build only | Toolchain |
| daisyui | `v5.5.20` GitHub tag | Tailwind UI component theme | Dev/build only | Toolchain |

### Runtime Constraints
| Constraint | Value | Where it applies |
|---|---|---|
| Elixir | `~> 1.17` | Mix project `elixir` field. |
| Phoenix | `~> 1.8.16` | Top-level dependency constraint. |
| Phoenix LiveView | `~> 1.2.0` | LiveView and HEEx compilation. |
| Postgres minimum | 16.0.0 | Deployment requirement for index types used by the domain. |
| Postgres extension | `btree_gist` | Required before the domain can use GiST-style index strategies provided by Ash/Postgres. |

The initial extensions migration creates required extensions, while `priv/resource_snapshots/repo/extensions.json` records the resulting extension state.

**Section sources**
- [mix.exs:4-15](file://mix.exs#L4-L15)
- [mix.exs:76-126](file://mix.exs#L76-L126)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)

### Formatter Configuration
`.formatter.exs` centralizes Elixir formatting rules. Key decisions relevant to this stack are:

- Imported dependencies include `ash`, `ash_postgres`, `ash_json_api`, `ash_oban`, `ash_state_machine`, `ash_ai`, `ecto`, `ecto_sql`, `phoenix`, and `reactor`.
- Migrations under `priv/*/migrations` are included as input subdirectories.
- `Spark.Formatter` supports Ash-generated code style.
- `Phoenix.LiveView.HTMLFormatter` formats HEEx templates.
- Input patterns cover `.heex`, `.ex`, and `.exs` files inside `config`, `lib`, `test`, and selected seed files.

This ensures generated Ash, Oban, and LiveView code stays consistently formatted alongside hand-written files.

**Section sources**
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)

### Assets TypeScript Configuration
`assets/tsconfig.json` enables IDE auto-completion for LiveView JavaScript when no Node dependency graph exists. It:

- Treats the asset directory as the base URL.
- Maps any bare module path to `../deps/*` so editors can resolve Phoenix and LiveView JavaScript sources.
- Allows `.js` files.
- Disables output emission because asset compilation happens through `esbuild`.
- Includes `assets/js/**/*`.

This file is part of the developer experience rather than the production runtime.

**Section sources**
- [assets/tsconfig.json:1-32](file://assets/tsconfig.json#L1-L32)

### Version-Pinning Philosophy and `mix.lock`
Direct dependency specifications mostly use caret-style constraints so compatible upgrades remain available during development. However, production releases benefit from deterministic resolution:

- `mix.lock` records each dependency name, Hex package name, exact version, source hash, declared version range, repository, and lock hash.
- For example, the resolved `ash` package becomes `3.40.1`, `ash_json_api` becomes `1.8.0`, `ash_postgres` becomes `2.16.0`, `oban` is pulled via `ash_oban`'s constraints, `bandit` resolves to `1.15.0`, `jason` to `1.4.5`, `dns_cluster` to `0.2.0`, and `esbuild` to `0.10.1`.
- Git-pinned dependencies such as `heroicons` and `daisyui` record exact commit hashes rather than Hex version ranges.

Releases should be built against committed lock files so the same transitive dependencies compile everywhere. Upgrades require updating `mix.exs` and re-resolving `mix.lock`, then verifying tests and runtime behavior.

**Section sources**
- [mix.exs:64-133](file://mix.exs#L64-L133)
- [mix.lock:1-92](file://mix.lock#L1-L92)

### Unused-Dependency Checks in Precommit
The precommit alias performs four steps in sequence:

1. Compile with warnings treated as errors.
2. Run `deps.unlock --unused` to report dependencies declared but not referenced by current code paths.
3. Format all inputs according to `.formatter.exs`.
4. Run the test suite.

Because the alias runs tasks in a fixed order, unused declarations are surfaced before tests run, making cleanup cheap and visible during development. The precommit alias itself is mapped to the `:test` environment, so dependency detection behaves consistently with test compilation roots.

**Section sources**
- [mix.exs:54-57](file://mix.exs#L54-L57)
- [mix.exs:130-138](file://mix.exs#L130-L138)
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)

### Asset Pipeline Flow
The asset aliases install tooling, compile the project, build Tailwind styles, bundle JavaScript, optionally minify, and digest static files. The flow is:

```mermaid
flowchart TD
  Start(["Assets pipeline"]) --> Install["Install Tailwind and Esbuild"]
  Install --> Compile["Compile Elixir project"]
  Compile --> Tailwind["Run Tailwind build"]
  Tailwind --> Esbuild["Run Esbuild build"]
  Esbuild --> Minify{"Deployment?"}
  Minify -->|"Yes"| Digest["Digest and ship static assets"]
  Minify -->|"No"| DevOutput["Write development build artifacts"]
  Digest --> End(["Assets ready"])
  DevOutput --> End
```

**Diagram sources**
- [mix.exs:120-138](file://mix.exs#L120-L138)
- [assets/tsconfig.json:1-32](file://assets/tsconfig.json#L1-L32)

## Dependency Analysis
At the top level, the project depends on ten major subsystems. Deeper connections come from transitive dependencies captured in the lock file.

```mermaid
graph LR
  Phoenix["phoenix"] --> LiveView["phoenix_live_view"]
  Phoenix --> PhoenixHtml["phoenix_html"]
  Phoenix --> EctoEcto["phoenix_ecto"]
  LiveView --> LiveViewRuntime["LiveView runtime"]
  PhoenixHtml --> PhoenixHtmlRuntime["Phoenix.HTML"]
  EctoEcto --> EctoSQL["ecto_sql"]
  EctoSQL --> Postgrex["postgrex"]
  Postgrex --> Postgres[("PostgreSQL")]
  Ash["ash"] --> AshPostgres["ash_postgres"]
  AshPostgres --> AshSql["ash_sql"]
  AshJsonApi["ash_json_api"] --> OpenApi["open_api_spex"]
  AshJsonApi --> Phoenix
  AshOban["ash_oban"] --> Oban
  Oban --> Postgrex
  ReqLlm["req_llm"] --> Req
  Req --> Finch["finch"]
  AshAi["ash_ai"] --> Ash
  Bandit["bandit"] --> Plug["plug"]
  Telemetry["telemetry*"] --> Bandit
  Telemetry --> Postgrex
```

**Diagram sources**
- [mix.exs:64-133](file://mix.exs#L64-L133)
- [mix.lock:1-92](file://mix.lock#L1-L92)

Coupling observations:

- Phoenix depends on LiveView and Phoenix.HTML for compiled and templated routes.
- Domain data flows through Ecto SQL into Postgrex; Ash abstracts those details.
- Oban shares Postgrex and Ecto semantics through its own tables and transactions.
- OpenAPI Spex and Ash JSON API depend on Phoenix plug conventions but do not inject them at Mix-level compile time.
- Req_LLM builds directly on Req; neither is coupled to Phoenix.
- Telemetry appears indirectly through many libraries rather than as a single top-level dependency declaration, so runtime metrics depend on which libraries are active.

**Section sources**
- [mix.exs:64-133](file://mix.exs#L64-L133)
- [mix.lock:1-92](file://mix.lock#L1-L92)

## Performance Considerations
- Bandit replaces conventional Plug servers for improved HTTP concurrency.
- Phoenix LiveView compiles templates upfront, reducing request-time overhead.
- Ecto SQL and postgrex connection pools and query caching influence database throughput.
- Oban moves long-running scheduling work out of the request process.
- Esbuild and Tailwind minimize frontend payload size in production pipelines.
- Protocol consolidation is disabled in `:dev`, improving compile times; it can be enabled selectively for faster startup in other environments.

These characteristics make the stack suitable for a real-time booking scheduler that needs concurrent LiveView clients, background scheduling work, stable Postgres-backed persistence, and reliable external agent communication.

## Troubleshooting Guide
Common dependency and environment issues and how they relate to the configured stack:

| Symptom | Likely cause | Recommended check |
|---|---|---|
| Compilation fails because LiveView cannot be compiled early | Phoenix LiveView may not be in the compiler list | Verify `compilers:` in the project configuration. |
| Tests fail because LiveView HTML helpers are unavailable | Missing LiveView plugin formatter or formatter import | Confirm `.formatter.exs` imports and plugins. |
| Build fails because a CSS or JavaScript asset is missing | Tailwind or Esbuild tools were not installed | Use the `assets.setup` and `assets.build` aliases. |
| Release contains unexpected development code | Lock file drift or missing release-specific build step | Regenerate `mix.lock` from committed specifications and inspect `mix deps.tree`. |
| Background jobs are not persisted | Postgres schema or Oban table missing | Run migration `20261210052848_add_oban.exs` and confirm Postgres 16+. |
| Domain index strategies fail on Postgres | Missing `btree_gist` extension | Check `20261210052951_initialize_extensions_1.exs` and snapshot state. |
| Agent HTTP calls fail | Network access or invalid LLM credentials | Validate Req and Req_LLM configuration outside the Phoenix process. |
| Unexpected dependency changes after upgrade | Flexible caret constraints resolving newer minors | Compare `mix.lock` before and after upgrade; commit resolved versions. |

**Section sources**
- [mix.exs:10-15](file://mix.exs#L10-L15)
- [mix.exs:64-133](file://mix.exs#L64-L133)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs)
- [priv/repo/migrations/20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)

## Conclusion
AshDesk’s dependency stack is deliberately layered. Phoenix and LiveView form the interactive web surface, Bandit provides the underlying server, Ash plus Ecto and Postgrex define durable domain state, Oban and SimpleSat handle scheduling work, and OpenAPI Spex, Req, and Req_LLM connect that domain to external APIs and language models. Development and build tooling remains opt-in for development and test environments, keeping production footprint focused. Careful use of `mix.lock`, the precommit unused-dependency check, shared formatter rules, and the TypeScript asset configuration makes the stack predictable across developer machines and deployment runners.

## Appendices

### Complete Declaration Inventory
- Web: phoenix, phoenix_live_view, phoenix_html, phoenix_ecto, phoenix_live_dashboard, phoenix_live_reload, bandit.
- Domain/Data: ash, ash_postgres, ash_json_api, ash_state_machine, ash_oban, ecto_sql, postgrex, jason, gettext, dns_cluster.
- Queuing: oban, simple_sat.
- Agent Bridge: ash_ai, req, req_llm, open_api_spex.
- Observability: telemetry_metrics, telemetry_poller and transitive telemetry consumers.
- Toolchain: igniter, esbuild, tailwind, sourceror, lazy_html, usage_rules, tidewave, heroicons, daisyui, `.formatter.exs`, `assets/tsconfig.json`.
- Environment constraints: Elixir `~> 1.17`, Phoenix `~> 1.8.16`, Postgres ≥ 16.0.0 with `btree_gist`.

**Section sources**
- [mix.exs:4-139](file://mix.exs#L4-L139)
- [mix.lock:1-92](file://mix.lock#L1-L92)
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)
- [assets/tsconfig.json:1-32](file://assets/tsconfig.json#L1-L32)