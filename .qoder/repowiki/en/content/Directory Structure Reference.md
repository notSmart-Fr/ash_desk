# Directory Structure Reference

<cite>
**Referenced Files in This Document **
- [mix.exs](file://mix.exs)
- [config/config.exs](file://config/config.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/test.exs](file://config/test.exs)
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [assets/js/app.js](file://assets/js/app.js)
- [assets/tsconfig.json](file://assets/tsconfig.json)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/mailer.ex](file://lib/ash_desk/mailer.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [lib/ash_desk/agentic_web/ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex)
- [lib/ash_desk_web/gettext.ex](file://lib/ash_desk_web/gettext.ex)
- [lib/ash_desk_web/components/layouts.ex](file://lib/ash_desk_web/components/layouts.ex)
- [lib/mix/tasks/ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [priv/repo/seeds.exs](file://priv/repo/seeds.exs)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)
- [docs/universal-bridge.md](file://docs/universal-bridge.md)
- [docs/test-report.md](file://docs/test-report.md)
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

AshDesk is an Elixir/Phoenix application that combines the Ash Domain framework with Phoenix LiveView to power a booking hub. The project layout follows standard Phoenix conventions but layers several additional concerns on top: an Ash `BookingDomain` aggregate, Agentic web asset generation, static discovery assets served under `.well-known/`, and a runtime JavaScript engine/sandbox.

This document explains the top-level layout of the repository, the ownership and naming conventions of each primary directory, and where new files should be placed when adding features. It also cross-references the `elixirc_paths` compilation behavior and the `assets.deploy` build pipeline defined in the Mix project configuration.

[No sources needed since this section provides a high-level overview without analyzing specific files]

## Project Structure

The repository root contains the Mix project manifest, documentation, source code, and compiled/static artifacts organized into four main trees:

| Top-level entry | Purpose | Ownership |
| --- | --- | --- |
| `assets/` | Frontend inputs consumed by esbuild and Tailwind (`css/app.css`, `js/app.js`) | Frontend (JS/CSS) |
| `config/` | Application, endpoint, mailer, Logger, esbuild, Tailwind, and env-specific overrides | Ops / Platform |
| `docs/` | Human-readable guides and test evidence traces | Documentation / QA |
| `lib/` | Elixir source, split into the OTP app (`ash_desk`) and the web layer (`ash_desk_web`) plus the agentic generator task | Core domain + web |
| `priv/` | Repo migrations/seeds, Ash resource snapshots, and publicly served static assets | Persistence + static assets |
| `test/` | Domain specs, web specs, and support fixtures/harnesses | Testing |

A central diagram of the top-level layout is shown below.

```mermaid
graph TB
    Root["Repository Root"]
    Assets["assets/<br/>CSS + JS inputs"]
    Config["config/<br/>Global + env config"]
    Docs["docs/<br/>Guides + test evidence"]
    Lib["lib/<br/>Elixir source"]
    Priv["priv/<br/>Repo + snapshots + static"]
    TestDir["test/<br/>specs + support"]
    Manifest["mix.exs<br/>MIX project"]

    Root --> Assets
    Root --> Config
    Root --> Docs
    Root --> Lib
    Root --> Priv
    Root --> TestDir
    Root --> Manifest

    Lib --> LibApp["lib/ash_desk/"]
    Lib --> LibWeb["lib/ash_desk_web/"]
    Lib --> LibTask["lib/mix/tasks/"]

    Priv --> PrivRepo["priv/repo/"]
    Priv --> PrivSnap["priv/resource_snapshots/"]
    Priv --> PrivStatic["priv/static/"]
```

**Diagram sources **
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

### Where new files should go

- New **Phoenix controllers, LiveViews, layouts, plugs, or the router** belong under `lib/ash_desk_web/`.
- New **Ash resources, domains, or generators** belong under `lib/ash_desk/`.
- New **Mix tasks** belong under `lib/mix/tasks/` and must be invoked via `Mix.Task.run(...)`.
- New **static assets** (HTML pages, JS engines, generated files) belong under `priv/static/`.
- New **database migrations** belong under `priv/repo/migrations/` following the timestamped naming convention.
- New **Ash resource snapshot definitions** belong under `priv/resource_snapshots/repo/<resource_name>/`.
- New **domain tests** belong under `test/ash_desk/`; new **web tests** belong under `test/ash_desk_web/`.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Core Components

The top-level project behavior is declared in `mix.exs`. Two behaviors are particularly relevant for directory structure navigation:

1. **`elixirc_paths(Mix.env())`** returns `["lib", "test/support"]` only in the `:test` environment, meaning `test/support/*.ex` files are compiled alongside `lib/` during test runs. In all other environments only `lib/` is compiled.
2. **`aliases/0`** defines `setup`, `ecto.setup`, `ecto.reset`, `test`, `assets.setup`, `assets.build`, `assets.deploy`, and `precommit`. Notably, `test` runs `ash.setup --quiet` before the test suite, which reads the snapshot definitions under `priv/resource_snapshots/repo/`.

The `assets.build` alias compiles, then runs Tailwind (`tailwind ash_desk`) and esbuild (`esbuild ash_desk`). The `assets.deploy` alias minifies both and then runs `phx.digest` to fingerprint the generated artifacts.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Architecture Overview

At runtime the OTP application boots the supervision tree defined in `AshDesk.Application`, which starts Telemetry, the Ecto repo, Oban (configured via `AshOban.config`), a DNS cluster, Phoenix PubSub, and finally the Phoenix Endpoint. The Endpoint wires up the CORS plug, static file serving, the request pipeline (Parsers, MethodOverride, Session), and the Router.

```mermaid
graph TB
    subgraph "OTP Application (ash_desk)"
        App["AshDesk.Application<br/>Supervisor"]
        Telemetry["AshDeskWeb.Telemetry"]
        Repo["AshDesk.Repo"]
        ObanNode["Oban"]
        PubSub["Phoenix.PubSub"]
        Endpoint["AshDeskWeb.Endpoint"]
        Router["AshDeskWeb.Router"]
    end

    subgraph "Web Layer"
        Router2["Routes:<br/>/api/json, /api,<br/>/.well-known/search,<br/>live /"]
        JsonApi["AshJsonApiRouter"]
        Cors["Plugs.AgenticCors"]
    end

    App --> Telemetry
    App --> Repo
    App --> ObanNode
    App --> PubSub
    App --> Endpoint
    Endpoint --> Cors
    Endpoint --> Router
    Router --> JsonApi
    JsonApi --> JsonApi2["Domains: AshDesk.BookingDomain"]
```

**Diagram sources **
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

## Detailed Component Analysis

### `assets/` — Frontend Inputs

The `assets/` directory holds the human-authored frontend sources that feed the Phoenix asset pipeline. Its role is deliberately minimal:

| File | Role |
| --- | --- |
| `css/app.css` | Tailwind input; processed into `priv/static/assets/css/app.css` |
| `js/app.js` | esbuild entry point; bundles Phoenix Socket, LiveSocket, colocated hooks, and topbar |
| `tsconfig.json` | Editor-only TypeScript configuration enabling autocomplete for LiveView's JavaScript API; `noEmit` means it produces no output |

#### How `mix assets.build` feeds them

The `assets.build` alias chains three steps: `compile`, `tailwind ash_desk`, and `esbuild ash_desk`. The Tailwind and esbuild configurations live in `config/config.exs` and reference the `ash_desk` named configuration:

- **Tailwind**: `--input=assets/css/app.css` → `priv/static/assets/css/app.css`. Working directory is `..` (the repo root).
- **esbuild**: `js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.`, working directory is `../assets`.

Consequently, compiling the project emits a bundled JS bundle into `priv/static/assets/js/` and a processed CSS file into `priv/static/assets/css/`, which Phoenix then serves through `Plug.Static` mapped to `priv/static`.

The `js/app.js` entry initializes `LiveSocket` at `/live`, wires `phoenix_html`, imports colocated hooks from `phoenix-colocated/ash_desk`, and includes development-only log streaming via `phoenix_live_reload` when `NODE_ENV` is `development`. The `tsconfig.json` enables editor autocompletion for LiveView's JavaScript API using a generic `*` path alias pointing at `../deps/*`, mirroring how esbuild resolves Phoenix and LiveView JavaScript assets.

Where to place new frontend code: add new JavaScript modules under `assets/js/` and import them from `js/app.js` (or colocate them inside LiveView components), and extend `css/app.css` for new styles.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [assets/js/app.js:1-83](file://assets/js/app.js#L1-L83)
- [assets/tsconfig.json:1-32](file://assets/tsconfig.json#L1-L32)

### `config/` — Global Defaults, Environment Overrides, and Secrets

All files under `config/` are loaded by Phoenix's `Config` module in a fixed order. The `import_config "#{config_env()}.exs"` line at the bottom of `config/config.exs` ensures the environment-specific override is applied last, giving each file a clear responsibility boundary.

#### `config/config.exs` — Global defaults

This file establishes every setting that is either shared across environments or too broad to leave for env-specific overrides. It covers:

| Area | Content |
| --- | --- |
| `ash_oban` | Disables the production Pro feature in development |
| `ash_desk` (Oban) | Basic engine, PG notifier, default queue limit 5, poll interval, lifeline/rescue_after, pruner max_age, repo, cron |
| `mime` | Maps `.json` → `application/json` and registers `application/vnd.api+json` as a `json` type |
| `ash_json_api` | Public calculations hidden by default; update/destroy authorized with errors |
| `ash` | Forward-compat flags for the next Ash major version (keyset paging, string length, redacted errors, etc.) |
| `spark` | Formatter settings including `Ash.Resource` and `Ash.Domain` section ordering |
| `ash_desk` | Ecto repos list, generator timestamp type, and the `ash_domains` list containing `AshDesk.BookingDomain` |
| Endpoint | URL host, Bandit adapter, error render formats, PubSub name, LiveView signing salt |
| Phoenix LiveView | Root tag attribute (`phx-r`) |
| Mailer | Default `Swoosh.Adapters.Local` adapter |
| esbuild | Version, args, cwd, and `NODE_PATH` |
| Tailwind | Version, args, cwd, and `NODE_PATH` |
| Logger | Default formatter pattern including `request_id` |
| Phoenix JSON library | `Jason` |

Key guidance: never move secrets here. Put secrets in `runtime.exs` so they are read at startup rather than at compile time.

#### `config/dev.exs` — Development overrides

Sets `show_policy_breakdowns?`, a dev keyset signing secret, and the Repo connection (via `DATABASE_URL` or a local Postgres `ash_desk_dev` database). It binds the Endpoint to `127.0.0.1`, enables `code_reloader` and `debug_errors`, seeds watchers for esbuild and Tailwind (`--watch`), enables development routes, switches Logger to concise output, raises `stacktrace_depth` to 20, sets `plug_init_mode: :runtime`, enables HEEx debug annotations and expensive LiveView runtime checks, and disables Swoosh's API client.

#### `config/test.exs` — Test overrides

Disables Oban's async mode via `testing: :manual`, enables policy breakdowns and `disable_async?`, picks the Repo from `DATABASE_URL_TEST` or `ash_desk_test#{MIX_TEST_PARTITION}` using `Ecto.Adapters.SQL.Sandbox`, pins the Endpoint on port 4002 with `server: false`, uses `Swoosh.Adapters.Test`, logs only warnings/errors, sets `plug_init_mode: :runtime`, enables expensive LiveView runtime checks, and sorts verified route query params for deterministic URL comparison.

#### `config/prod.exs` — Production overrides

References the cache manifest generated by `assets.deploy`, forces SSL with `force_ssl` (with `x_forwarded_proto` rewrite and localhost exclusions), configures Swoosh's Req API client, disables local memory storage, and lowers the logger level to `:info`.

#### `config/runtime.exs` — Secrets loaded at `Application.start`

As the comments state, this file executes for all environments after compilation and before the system starts. It loads runtime configuration:

| Block | Behavior |
| --- | --- |
| Server enablement | If `PHX_SERVER` is set, sets `server: true` on the Endpoint |
| Endpoint HTTP | Binds to the port from `PORT` (default `4000`) |
| Dev live_reload | Watches static assets (excluding uploads), Gettext `.po` files, the router, and web modules |
| Prod DB | Reads `DATABASE_URL`, supports `ECTO_IPV6`, reads `POOL_SIZE`, applies socket options |
| Prod secrets | Requires `SECRET_KEY_BASE`; derives the Ash `keyset_signing_secret` via HMAC |
| Prod host | Uses `PHX_HOST` for the Endpoint URL scheme/host/port |
| Prod DNS | Reads `DNS_CLUSTER_QUERY` |

Because this file is evaluated at startup, it is the correct place for any value that differs per deployment and must not be baked into releases. Note that values required to generate static assets (such as the agent manifest content) are derived at asset-generation time, whereas deployment-time values such as the database URL and signing keys are resolved here.

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/test.exs:1-62](file://config/test.exs#L1-L62)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)

### `docs/` — Human-Readable Guides and Test Evidence

The `docs/` directory holds documentation written for humans rather than for compilers. It separates narrative guides from raw test evidence:

| Path | Content | Guidance |
| --- | --- | --- |
| `docs/universal-bridge.md` | Specification of the zero-dependency ES module served at `/universal-bridge.js` for Cognizant browser runtime and Chrome WebMCP hosts | New bridge behavior changes should be reflected here |
| `docs/test-report.md` | Independent acceptance report (Weekend 2 retest round) with verdict, resolution table, and gate summaries | Add new reports here when validating releases |
| `docs/mime-static-json.md` | Notes on MIME configuration for static JSON | Keep with related MIME/static doc |
| `docs/weekend3-test-report.md` | Follow-up report for the third weekend's verification | Same convention as above |
| `docs/test-evidence/` | Raw trace outputs (e.g., `weekend2-live-checks.txt`, `weekend3-compile-dev.txt`, `weekend3-hygiene-final.txt`, `weekend3-tree-integrity.txt`, `weekend3-secret-static-scan.txt`, `weekend3-test-run.txt`) | Append new trace files; never edit committed history |

Where to place new guides: create a new Markdown file directly under `docs/` with a descriptive kebab-case name, and point test-report narratives toward newly created files in `docs/test-evidence/`.

**Section sources**
- [docs/universal-bridge.md:1-119](file://docs/universal-bridge.md#L1-L119)
- [docs/test-report.md:1-40](file://docs/test-report.md#L1-L40)

### `lib/` — Source Code Tree

The `lib/` tree splits into three distinct areas. The following subsections describe each.

#### `lib/ash_desk/` — OTP App Root

This is the OTP application root. It contains the supervision tree, persistence configuration, email delivery, the Ash domain aggregate, and the Agentic web generator.

| File | Responsibility |
| --- | --- |
| `application.ex` | Defines `AshDesk.Application`, a `:one_for_one` supervisor whose children are Telemetry, Repo, Oban, DNSCluster, PubSub, and the Endpoint. Also forwards config changes to the Endpoint. |
| `repo.ex` | Declares `AshDesk.Repo` as an `AshPostgres.Repo` with otp_app `ash_desk`, declares the installed `ash-functions` extension, disables unnecessary transactions via `prefer_transaction?`, and enforces a minimum Postgres version of 16.0. |
| `mailer.ex` | Declares `AshDesk.Mailer` using `Swoosh.Mailer` with otp_app `ash_desk`. |
| `booking_domain.ex` | Declares `AshDesk.BookingDomain`, an `Ash.Domain` extending `AshJsonApi.Domain` and `AshAi`. It registers public `read` tools for facilities and bookings, lists the three resources (`Facility`, `Booking`, `NegotiationOffer`), and authorizes all actions always. |
| `agentic_web/generator.ex` | Deterministic generator producing the five public browser tool assets (`agent-manifest.json`, `ash_desk.hocon`, `ash_desk.network.json`, `links.json`, `actions.js`, `agent-mcp.json`, `.well-known/*`, `bridge/*`). |
| `agentic_web/ordered_json.ex` | Deterministic JSON encoder keyed by insertion order, used so generated files are byte-identical across runs. |

New OTP app modules (workers, services, observers) should be added as sibling files under `lib/ash_desk/`, and their children registered in the `start/2` function of `application.ex`.

**Section sources**
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/mailer.ex:1-3](file://lib/ash_desk/mailer.ex#L1-L3)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/agentic_web/ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)

#### `lib/ash_desk_web/` — Phoenix Web Layer

This module implements everything Phoenix needs to serve HTTP requests. Its responsibilities break down cleanly by subdirectory.

| Submodule | Responsibility |
| --- | --- |
| `controllers/` | `page_controller.ex`, `api_facilities_controller.ex`, `discovery_controller.ex`, plus `error_html.ex` and `error_json.ex` |
| `components/layouts/root.html.heex` | The HEEx root template rendered by `Layouts.app` |
| `components/core_components.ex` | Reusable core Phoenix/LiveView components |
| `components/layouts.ex` | `AshDeskWeb.Layouts`, which embeds templates under `layouts/*` and defines `app/1`, `flash_group/1`, and `theme_toggle/1` |
| `live/schedule_board_live.ex` (+ HTML) | The `ScheduleBoardLive` LiveView hosted at the root route |
| `plags/agentic_cors.ex` | Adds permissive `Access-Control-Allow-Origin: *` headers and answers `OPTIONS` preflight with `204` for agentic paths (`/agent-manifest.json`, `*.network.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js`, and anything under `/.well-known/`); leaves all other paths untouched |
| `endpoint.ex` | Registers the `/live` LiveView socket, installs `AgenticCors` and `Plug.Static`, conditionally mounts Tidewave and dev MCP routes in development, and builds the full request pipeline (RequestLogger, RequestId, Telemetry, Parsers with `AshJsonApi.Plug.Parser`, MethodOverride, Head, Session) ending with the Router |
| `router.ex` | Defines `:browser` and `:api` pipelines, scopes `/api/json` (SwaggerUI forward + `AshJsonApiRouter`), `/api` (facilities action + `AshJsonApiRouter`), `.well-known` discovery routes, the LiveView root, and development dashboard/mailbox routes gated by `dev_routes` |
| `ash_json_api_router.ex` | Delegates to `AshJsonApi.Router` with `domains: [AshDesk.BookingDomain]` and an OpenAPI spec at `/open_api` |
| `telemetry.ex` | A Supervisor exposing Phoenix, Ecto repo, and VM metrics via `Telemetry.Metrics`, polling every 10 seconds |
| `gettext.ex` | Gettext backend module for i18n translations |

Where to place new web artifacts:

- New HTTP endpoints → `lib/ash_desk_web/controllers/`.
- New LiveViews → `lib/ash_desk_web/live/`.
- New page layouts → `lib/ash_desk_web/components/layouts/`.
- New request-time middleware → `lib/ash_desk_web/plugs/`.
- New routing or pipelines → `lib/ash_desk_web/router.ex`.

Note the ordering in `endpoint.ex`: `AgenticCors` is mounted early, so its headers apply to static files served by `Plug.Static`, while the Router sits last.

**Section sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)
- [lib/ash_desk_web/gettext.ex:1-25](file://lib/ash_desk_web/gettext.ex#L1-L25)
- [lib/ash_desk_web/components/layouts.ex:1-160](file://lib/ash_desk_web/components/layouts.ex#L1-L160)

#### `lib/mix/tasks/ash_agentic_web.gen.ex` — Agentic Asset Generator Task

This Mix task exposes `mix ash_agentic_web.gen` and `mix ash_agentic_web.gen --check`. Without flags it writes deterministic files under `priv/static/`; with `--check` it performs a dry-run comparison against the freshly generated output and fails if anything differs. Internally it delegates to `AshDesk.AgenticWeb.Generator.write!/1` and `Generator.check/1`, respectively, and requires compilation before running.

New generator output types should be added in `lib/ash_desk/agentic_web/generator.ex` so the same deterministic contract governs both write and check modes.

**Section sources**
- [lib/mix/tasks/ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [lib/ash_desk/agentic_web/generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)

### `priv/repo/{migrations,seeds.exs}` — Schema Evolution and Seed Data

| Path | Role |
| --- | --- |
| `priv/repo/migrations/` | Ecto migrations driven by timestamps, e.g. `add_oban`, `initialize_extensions_1`, `add_booking_domain`, `add_counts_as_probe` |
| `priv/repo/seeds.exs` | Idempotent seed script populated via `mix run priv/repo/seeds.exs` (also chained by `ecto.setup`); inserts facilities by name and skips existing rows |

Seeds use the actor-based Ash interface (`actor: admin`) and verify idempotency by filtering on `name` before inserting. Migrations declare extensions through `Repo.installed_extensions/0` in `lib/ash_desk/repo.ex` (`ash-functions`), keeping extension installation declarative rather than inline in migrations.

Where to place new schema evolution: add a timestamp-prefixed migration file. Where to place new initial data: append idempotent insert logic to `seeds.exs`.

**Section sources**
- [priv/repo/seeds.exs:1-66](file://priv/repo/seeds.exs#L1-L66)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

### `priv/resource_snapshots/repo/{bookings,facilities,negotiation_offers,extensions.json}` — Ash Snapshot Definitions

These JSON files are the Ash resource snapshot definitions consumed by `ash.setup`. Each resource lives in its own directory keyed by a timestamp, and `extensions.json` declares the `ash_functions_version` and the list of installed extensions (`ash-functions`).

| Path | Role |
| --- | --- |
| `bookings/20261219081428.json` | Booking resource snapshot |
| `facilities/20261219081429.json` | Facility resource snapshot |
| `negotiation_offers/20261219081430.json` | NegotiationOffer resource snapshot |
| `negotiation_offers/20261219093136.json` | Second revision of the NegotiationOffer snapshot |
| `extensions.json` | Extension registry declaring `ash_functions_version` and installed extensions |

The `ash.setup` task (invoked by `mix setup` and `mix test`) reads these snapshots to reconstruct the resource schema on each run, which is why `test` aliases to `"ash.setup --quiet" && mix test`. Adding a new resource therefore requires adding a corresponding directory under `priv/resource_snapshots/repo/`.

**Section sources**
- [priv/resource_snapshots/repo/extensions.json:1-6](file://priv/resource_snapshots/repo/extensions.json#L1-L6)
- [mix.exs:1-139](file://mix.exs#L1-L139)

### `priv/static/` — Publicly Served Artifacts

This directory contains everything the Endpoint serves through `Plug.Static` at `/`. It is the largest and most varied subtree because it mixes hand-authored files with machine-generated output.

| Path | Role |
| --- | --- |
| `.well-known/agent-facts.json` | NANDA Agent Facts Card |
| `.well-known/nsdeploy-agent.json` | Agent linking artifact for `.well-known` |
| `.well-known/nsdeploy.json` | Deployment linking artifact for `.well-known` |
| `bridge/action-bridge.html` | Action bridge HTML shell |
| `bridge/agent-manifest.json` | Bridge-side manifest |
| `images/` | Static images served to clients |
| `runtime/generated/graph.gen.mjs` | Generated graph model |
| `runtime/generated/sly_data.gen.mjs` | Generated sly-data mapping |
| `runtime/generated/validation.gen.mjs` | Generated validation helpers |
| `runtime/LICENSE.txt` | Runtime license |
| `runtime/README.md` | Runtime documentation |
| `runtime/*.js` | Runtime engine, sandbox worker, runner, MCP, model, LLM, kernel, tracing, and UI modules |
| `actions.js` | Generated action registry consumed by the universal bridge and agents |
| `agent-manifest.json` | Agent manifest listing available tools and networks |
| `agent-mcp.json` | Machine-communicable protocol definition |
| `ash_desk.hocon` | Configuration source used to generate the network file |
| `ash_desk.network.json` | Derived network definition built from the domain introspection |
| `links.json` | Agent-to-network link definitions |
| `robots.txt` | Standard robots exclusion directive |
| `universal-bridge.js` | Zero-dependency ES module that turns the site into agent tools for the Cognizant browser runtime and Chrome WebMCP |

The `Runtime.*` and `generated/` directories contain hand-authored (or third-party) runtime modules plus code generated by the build process. `actions.js`, `agent-manifest.json`, `ash_desk.hocon`, `ash_desk.network.json`, `links.json`, and `agent-mcp.json` are produced deterministically by `lib/ash_desk/agentic_web/generator.ex`. All paths except `runtime/` and `generated/` are covered by the permissive CORS headers in `AgenticCors` and by the discovery endpoints.

Where to place new static artifacts: put hand-authored files directly under `priv/static/` (or in a sibling subdirectory), and avoid editing `runtime/generated/` by hand—those files are regenerated. Any new top-level artifact that agents need to discover should be included in `files/1` in `generator.ex`.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [docs/universal-bridge.md:1-119](file://docs/universal-bridge.md#L1-L119)

### `test/` — Specifications and Harnesses

Tests mirror the source tree:

| Path | Role |
| --- | --- |
| `test/ash_desk/` | Domain specs: `booking_expiration_test.exs`, `booking_lifecycle_test.exs`, `booking_overlap_test.exs`, `domain_policy_meta_test.exs`, `negotiation_offer_test.exs` |
| `test/ash_desk_web/controllers/error_html_test.exs` | Error HTML controller rendering |
| `test/ash_desk_web/controllers/error_json_test.exs` | Error JSON controller rendering |
| `test/ash_desk_web/controllers/page_controller_test.exs` | Page controller |
| `test/ash_desk_web/live/schedule_board_live_test.exs` | LiveView lifecycle test |
| `test/ash_desk_web/agentic_actions_test.exs` | Verifies `actions.js` against the real registry via a Node harness |
| `test/ash_desk_web/agentic_api_test.exs` | Agentic JSON:API integration |
| `test/ash_desk_web/agentic_assets_test.exs` | Ensures generated assets exist and parse |
| `test/ash_desk_web/agentic_generator_test.exs` | Determinism of the agentic generator output |
| `test/ash_desk_web/booking_status_api_test.exs` | Booking status lookup behavior |
| `test/ash_desk_web/discovery_controller_test.exs` | Discovery endpoint (`search`, `llms`) |
| `test/ash_desk_web/universal_bridge_test.exs` | Universal bridge loading behavior |
| `test/support/conn_case.ex` | Conn test case fixture |
| `test/support/data_case.ex` | Data test case fixture |
| `test/support/fixtures.ex` | Shared test fixtures |
| `test/support/agentic_actions_harness.mjs` | Node harness executed by `agentic_actions_test.exs` |
| `test/support/universal_bridge_harness.mjs` | Node harness for bridge testing |
| `test/test_helper.exs` | Global test configuration |

Where to place new tests: domain specs under `test/ash_desk/`, web specs under `test/ash_desk_web/` in the matching subdirectory (controllers/live), and shared fixtures/harnesses under `test/support/`. Because `elixirc_paths(:test)` compiles `test/support` together with `lib`, shared support modules behave like ordinary app code during tests.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Dependency Analysis

The following diagram maps the structural dependencies between the configuration, OTP app, web layer, generator, and the static artifact tree.

```mermaid
graph TB
    Config["config/config.exs"]
    Env["config/dev.exs / test.exs / prod.exs"]
    Runtime["config/runtime.exs"]
    Mix["mix.exs"]

    Mix --> Config
    Config --> Env
    Env --> Runtime

    Config --> RepoCfg["ash_desk -> AshDesk.Repo"]
    Config --> EndpointCfg["ash_desk -> Endpoint"]
    Config --> DomainCfg["ash_desk -> ash_domains"]

    DomainCfg --> DomainMod["lib/ash_desk/booking_domain.ex"]

    RepoCfg --> RepoMod["lib/ash_desk/repo.ex"]
    EndpointCfg --> EndpointMod["lib/ash_desk_web/endpoint.ex"]

    EndpointMod --> RouterMod["lib/ash_desk_web/router.ex"]
    RouterMod --> JsonApiRouter["lib/ash_desk_web/ash_json_api_router.ex"]

    JsonApiRouter --> DomainMod

    Mix --> GenTask["lib/mix/tasks/ash_agentic_web.gen.ex"]
    GenTask --> GenMod["lib/ash_desk/agentic_web/generator.ex"]
    GenMod --> Static["priv/static/*"]

    Static --> Cors["lib/ash_desk_web/plugs/agentic_cors.ex"]
```

**Diagram sources **
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/agentic_web/generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)

Key observations about coupling:

- `lib/ash_desk/agentic_web/generator.ex` depends only on `Ash.Domain.Info` and `AshJsonApi.Resource.Info` for introspection, so changing a resource automatically propagates to the generated assets through the generator's `tool_definitions/0` and related accessors.
- `lib/ash_desk_web/ash_json_api_router.ex` declares the single dependency on `AshDesk.BookingDomain`; adding a second domain requires updating that declaration.
- The CORS plug in `lib/ash_desk_web/plugs/agentic_cors.ex` explicitly enumerates the paths it protects; adding a new discovered agent path means extending `@exact_paths` or the `@network_path` regex.
- Configuration flows one direction: `mix.exs` → `config/config.exs` → environment overrides → `config/runtime.exs`. Nothing in `config/` imports outward.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk/agentic_web/generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)

## Performance Considerations

Several layout decisions affect startup and query performance and are visible in the source.

- **Transaction batching.** `AshDesk.Repo.prefer_transaction?/0` returns `false`, avoiding the overhead of wrapping every operation in a transaction. This is noted as the future default for Ash v4.
- **Minimum PostgreSQL version.** `min_pg_version/0` pins Postgres 16.0, allowing the use of newer server-side capabilities.
- **Pool sizing.** `config/dev.exs` sets `pool_size: 10`; `config/test.exs` scales pool size based on `System.schedulers_online()` with a floor of 10, a high `queue_target` of 5000, and a generous `ownership_timeout` of 120 seconds for parallel CI partitions. `config/runtime.exs` reads `POOL_SIZE` in production.
- **Minification.** `assets.deploy` minifies both Tailwind and esbuild output and then runs `phx.digest`, so production bundles carry fingerprints and can be aggressively cached.
- **Compiled vs runtime plugs.** Both `dev.exs` and `test.exs` set `plug_init_mode: :runtime` to reduce compile-time work; production does not set this, letting Plug initialize plugs at compile time for faster request dispatch.
- **Logger verbosity.** Production sets logger level to `:info`; test restricts to `:warning`. Avoid printing large stacktraces in production because building deep stack traces is expensive.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

Common issues tied to directory layout and configuration, with the files that explain or fix them:

| Symptom | Likely cause | Where to look |
| --- | --- | --- |
| Tests fail with missing resources on first run | `ash.setup` has not recreated the snapshot tree | `mix test` aliases to `ash.setup --quiet` before running tests |
| Generated assets differ between machines | The generator is not deterministic or a hand-edited file was touched | `mix ash_agentic_web.gen --check` reports stale files under `priv/static/` |
| Browser console cannot load `/actions.js` across origins | Missing CORS preflight handling for the path | Verify the path matches one of the exact patterns in `lib/ash_desk_web/plugs/agentic_cors.ex` |
| Build fails finding `js/app.js` | esbuild cwd is wrong or the file was moved | The esbuild `cd` option points at `../assets` relative to `config/` |
| `secret_key_base` crashes at startup | Not provided in the deployment environment | `config/runtime.exs` requires `SECRET_KEY_BASE` in `:prod` |
| Database connection fails in production | `DATABASE_URL` not present | `config/runtime.exs` raises with a helpful message when it is missing |
| CSS class names change between machines | Tailwind or esbuild were not re-bundled | Run `mix assets.build` or `mix assets.deploy` |
| New module is not found by tests | Not under `lib/` or incorrectly placed outside `test/support` | Remember `elixirc_paths(:test)` adds only `test/support` |

**Section sources**
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Conclusion

AshDesk's top-level layout follows Phoenix conventions while layering Ash and Agentic concerns:

- `assets/` holds the single source of truth for CSS and JS that the `assets.build` alias compiles into `priv/static/`.
- `config/` follows a strict progression from global defaults in `config/config.exs`, through environment overrides in `dev.exs`/`test.exs`/`prod.exs`, to secrets loaded at startup in `runtime.exs`.
- `docs/` keeps human-facing guides separate from raw test evidence traces.
- `lib/` cleanly separates the OTP app (`ash_desk/`), the Phoenix web layer (`ash_desk_web/`), and the Mix task that drives deterministic asset generation.
- `priv/repo/` owns migrations and idempotent seeds, while `priv/resource_snapshots/repo/` owns the Ash schema snapshots consumed by `ash.setup`.
- `priv/static/` aggregates hand-authored public assets with the deterministic outputs of the agentic generator, and `test/` mirrors the source tree for domain and web specifications.

When adding a feature, start by asking which tree owns the concern: `lib/ash_desk/` for domain and OTP logic, `lib/ash_desk_web/` for HTTP and LiveView, `priv/static/` for public assets, `priv/repo/` for schema changes, `priv/resource_snapshots/repo/` for snapshot definitions, `test/` for specs, and `config/runtime.exs` for deployment-time configuration.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Compile-time versus runtime configuration summary

| Concern | Compiled into release? | Set in |
| --- | --- | --- |
| Global defaults (mime, ash, spark, esbuild, tailwind, logger) | Yes | `config/config.exs` |
| Database credentials (dev, test) | No (evaluated at start) | `config/dev.exs`, `config/test.exs` |
| Database credentials (prod) | No | `config/runtime.exs` |
| Signing secrets (prod) | No | `config/runtime.exs` |
| Asset pipeline inputs | Yes (paths only) | `config/config.exs` |
| Asset pipeline outputs | Yes | `priv/static/` |

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)

### Directory ownership cheat sheet

| Directory | Owner | New-file rule |
| --- | --- | --- |
| `assets/css`, `assets/js` | Frontend | Update `app.js` entry; do not hard-code deps beyond `deps/` |
| `config` | Platform | Add env override files; keep secrets out |
| `docs` | Docs | Free-form Markdown; append evidence to `test-evidence/` |
| `lib/ash_desk` | Domain | Add OTP children to `Application.start/2` |
| `lib/ash_desk_web` | Web | Mirror the Phoenix submodule layout |
| `lib/mix/tasks` | Tooling | Invoke via `Mix.Task.run(...)` |
| `priv/repo` | Persistence | Timestamp-prefixed migration files; idempotent seeds |
| `priv/resource_snapshots/repo` | Persistence | One directory per Ash resource |
| `priv/static` | Static | Hand-authored assets here; generator owns generated files |
| `test` | QA | Mirror `lib/` structure, fixtures in `support/` |

[No sources needed since this section consolidates previously sourced rules]