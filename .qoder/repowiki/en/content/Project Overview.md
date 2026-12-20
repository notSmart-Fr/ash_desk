# Project Overview

<cite>
**Referenced Files in This Document**
- [mix.exs](file://mix.exs)
- [README.md](file://README.md)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/ex](file://lib/ash_desk.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/mix/tasks/ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [priv/static/agent-manifest.json](file://priv/static/agent-manifest.json)
- [priv/static/actions.js](file://priv/static/actions.js)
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

AshDesk is a Phoenix and Elixir full-stack web application that owns the bookable-facilities scheduling domain and publishes it to three audiences:

- Browser users who need an operational, live-updating schedule board.
- HTTP clients and external AI agents that read facilities, negotiate booking rates, and manage booking state through JSON:API endpoints.
- Static-agent tooling and the Universal Browser Bridge that consume generated browser assets describing those same capabilities.

The primary domain contract is deterministic and server-side. Facilities expose public attributes such as name, category, capacity, required tier, listed hourly rate, cancellation policy, and cancellation premium. Negotiation offers are evaluated by an arbiter without LLM participation. The resulting agreement creates or updates a `Booking`, which moves through a state machine with `pending`, `confirmed`, `cancelled`, and `expired` states. Expiration is delegated to Oban so the LiveBoard can react to changes across all clients.

The secondary purpose is asset generation. `AgenticWeb.Generator` compiles together information from the `BookingDomain`, its resources, public actions, public attributes, and JSON:API routes. It emits static artifacts under `priv/static`. These artifacts include `agent-manifest.json`, `ash_desk.hocon`, `ash_desk.network.json`, `links.json`, `actions.js`, `agent-mcp.json`, `.well-known` discovery files, and bridge metadata. The same inputs must always produce byte-identical output. A dedicated Mix task exposes both write and dry-run modes so CI can guard against drifted documentation, agent manifests, or public action contracts.

The intended audience falls into three groups:

1. **AI agent developers** integrating with AshDesk should start with the discovery surfaces, then `agent-manifest.json`, `actions.js`, and the `/api` routes described by `AgentMcp` and `ApiFacilitiesController`.
2. **Backend developers** extending Facility pricing, Booking lifecycle, or NegotiationOffer rules should start with the `BookingDomain`, the four resources under `lib/ash_desk/booking_domain`, and their tests.
3. **Operators and release engineers** should understand OTP startup, static asset deployment, the Oban expiration path, and the precommit alias that runs compilation, unused dependency checks, formatting, and tests.

### Scope boundaries

Implemented scope includes:

- Public facility listing through `/api/facilities` and `/.well-known/search`.
- Deterministic offer negotiation for a specified facility slot.
- Booking creation via accepted negotiations.
- Booking confirm and cancel transitions driven by `AshStateMachine`.
- Booking expiry managed externally and observable through PubSub.
- Live ScheduleBoard subscription over Phoenix PubSub.
- Deterministic agentic asset generation consumed by agents and the Universal Browser Bridge.

Intentionally excluded behavior includes:

- LLM-driven pricing computation. Pricing derives from facility attributes, negotiation rules, and booked durations. LLM-capable dependencies exist in the dependency list, but the published tool surface does not invoke them as part of pricing.
- Agent-facing inclusion of server-only calls. The generator deliberately excludes admin, lifecycle control, read-floor access, raw `create`/`update`/`destroy` operations, and sensitive caller arguments from the emitted `actions.js` and manifest tool set.

## Project Structure

At the top level, AshDesk separates runtime service code, Phoenix web infrastructure, static assets, test evidence, configuration, and generated documentation:

| Area | Responsibility | Examples |
| --- | --- | --- |
| Root configuration | Application metadata, dependencies, aliases, compilers, and usage rules | `mix.exs`, `config/*.exs` |
| Domain logic | Aggregates, resources, state machines, policies, and determinism contracts | `lib/ash_desk/booking_domain/*` |
| Web layer | Endpoint, pipelines, router, controllers, LiveView, and CORS plug | `lib/ash_desk_web/**` |
| Code generation | Task and generator driving static agent and bridge artifacts | `lib/mix/tasks/ash_agentic_web.gen.ex`, `lib/ash_desk/agentic_web/generator.ex` |
| Database persistence | Ecto migrations and resource snapshots for Postgres-backed Ash resources | `priv/repo/migrations`, `priv/resource_snapshots/repo` |
| Static artifact tree | Generated JSON, HOCON, JavaScript, bridge HTML, and discovery cards | `priv/static/**` |
| Tests | Domain, API, generator, discovery, LiveBoard, and Universal Bridge verification | `test/**` |
| Documentation | Test evidence, universal bridge reference, and Markdown reports | `docs/**` |

A practical rule for adding new feature code:

- New business aggregates or resources belong under `lib/ash_desk/booking_domain`.
- New Phoenix controllers, LiveViews, plugs, or routers belong under `lib/ash_desk_web`.
- New public static assets owned by the compiled generator belong under `priv/static`.
- New CLI automation belongs under `lib/mix/tasks` and can be wired into `mix.exs` if needed.

### Top-level layout overview

```mermaid
graph TB
  Root["AshDesk Repository"] --> Config["Configuration<br/>config/<br/>.formatter.exs"]
  Root --> Domain["Domain Layer<br/>lib/ash_desk/booking_domain"]
  Root --> Web["Web Layer<br/>lib/ash_desk_web"]
  Root --> Generator["Code Generation<br/>lib/mix/tasks<br/>lib/ash_desk/agentic_web"]
  Root --> Static["Static Artifacts<br/>priv/static"]
  Root --> Migrations["Database Layer<br/>priv/repo"]
  Root --> TestSuite["Tests<br/>test"]
  Root --> Docs["Documentation<br/>docs"]
  Root --> Manifest["Generated Contract<br/>priv/static/agent-manifest.json"]
  Root --> Actions["Runtime Action Module<br/>priv/static/actions.js"]
```

**Diagram sources**
- [mix.exs:1-40](file://mix.exs#L1-L40)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk_web/router.ex:1-40](file://lib/ash_desk_web/router.ex#L1-L40)
- [lib/mix/tasks/ash_agentic_web.gen.ex:1-20](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L20)
- [lib/ash_desk/agentic_web/generator.ex:1-35](file://lib/ash_desk/agentic_web/generator.ex#L1-L35)
- [priv/static/agent-manifest.json:1-40](file://priv/static/agent-manifest.json#L1-L40)
- [priv/static/actions.js:1-12](file://priv/static/actions.js#L1-L12)

### Recommended navigation paths

Readers without much Elixir or Ash background can proceed conceptually before opening code:

1. Read the project description here.
2. Open `mix.exs` to locate `otp_app :ash_desk`, dependencies, and aliases.
3. Open `lib/ash_desk/application.ex` to see what starts first.
4. Open `priv/static/agent-manifest.json` to see the public agent tool surface.
5. Open `priv/static/actions.js` headers to understand how tools map to HTTP calls.
6. Open `lib/ash_desk/booking_domain/facility.ex` to inspect facility attributes.
7. Open `lib/ash_desk/booking_domain/booking.ex` to inspect booking state.
8. Open `lib/ash_desk/booking_domain/negotiation_offer.ex` to inspect offer data.
9. Open `lib/ash_desk/booking_domain/time_window.ex` to inspect temporal constraints.

Readers diving straight into an API should open:

- `lib/ash_desk_web/router.ex`
- `lib/ash_desk_web/controllers/api_facilities_controller.ex`
- `lib/ash_desk_web/controllers/discovery_controller.ex`
- `lib/ash_desk_web/ash_json_api_router.ex`
- `priv/static/actions.js`

Developers adding domain logic should open:

- `lib/ash_desk/booking_domain.ex`
- `lib/ash_desk/booking_domain/facility.ex`
- `lib/ash_desk/booking_domain/booking.ex`
- `lib/ash_desk/booking_domain/negotiation_offer.ex`
- `lib/ash_desk/booking_domain/time_window.ex`

## Core Components

The running application is OTP app `:ash_desk`. Its supervisor starts telemetry, the repository, Oban configured with `AshOban.config`, DNS cluster membership, Phoenix PubSub, and the Phoenix endpoint.

#### OTP bootstrap responsibility

| Component | Role |
| --- | --- |
| `AshDesk.Application` | Defines supervisor tree and application entry point |
| `AshDesk.Repo` | Ecto repository backed by PostgreSQL |
| Oban | Background job processing used for time-based bookings |
| `AshDesk.PubSub` | Cross-client schedule synchronization |
| `AshDeskWeb.Endpoint` | HTTP and WebSocket request pipeline |
| `AshDeskWeb.Router` | Routes `/api`, `/.well-known`, static discovery, and the LiveBoard |

#### Domain boundary responsibility

| Domain Concept | Location | Purpose |
| --- | --- | --- |
| `BookingDomain` | `lib/ash_desk/booking_domain.ex` | Groups Facility, Booking, and NegotiationOffer resources; exposes agent `tools`; authorizes at domain level |
| `Facility` | `lib/ash_desk/booking_domain/facility.ex` | Defines bookable location identity, pricing, and capacity |
| `Booking` | `lib/ash_desk/booking_domain/booking.ex` | Holds negotiated timing, status, and expiry |
| `NegotiationOffer` | `lib/ash_desk/booking_domain/negotiation_offer.ex` | Encapsulates submitted budget, hours, facility intent, and cancellation preference |
| `TimeWindow` | `lib/ash_desk/booking_domain/time_window.ex` | Represents scheduled duration and overlap constraints |

#### Web boundary responsibility

| Component | Location | Responsibility |
| --- | --- | --- |
| Endpoint | `lib/ash_desk_web/endpoint.ex` | Registers static serving, CORS plug, parsers, session, Live reload, and router |
| Router | `lib/ash_desk_web/router.ex` | Serves `/api/facilities`, JSON:API, discovery paths, and LiveBoard |
| Facilities controller | `lib/ash_desk_web/controllers/api_facilities_controller.ex` | Thin public JSON:API read without attaching `Facility` directly to `AshJsonApi` |
| Discovery controller | `lib/ash_desk_web/controllers/discovery_controller.ex` | Returns human-readable Markdown about facilities and index text |
| ScheduleBoardLive | `lib/ash_desk_web/live/schedule_board_live.ex` | Renders today's active bookings and subscribes to PubSub changes |
| CORS plug | `lib/ash_desk_web/plugs/agentic_cors.ex` | Adds permissive CORS headers only for agent-facing static paths |
| AshJsonApiRouter | `lib/ash_desk_web/ash_json_api_router.ex` | Binds `BookingDomain` to JSON:API and OpenAPI |

#### Static asset boundary

| Artifact | Producer | Consumer |
| --- | --- | --- |
| `agent-manifest.json` | `AgenticWeb.Generator` | Agent runtimes, Universal Browser Bridge |
| `actions.js` | `AgenticWeb.Generator` | Browser client calling the same-origin JSON:API surface |
| `ash_desk.hocon` | `AgenticWeb.Generator` | Static-network configuration |
| `ash_desk.network.json` | `AgenticWeb.Generator` | Network graph for the front-man agent |
| `links.json` | `AgenticWeb.Generator` | Deployment linking metadata |
| `agent-mcp.json` | `AgenticWeb.Generator` | MCP descriptor consumed by compatible runtimes |
| `.well-known/*` | `AgenticWeb.Generator` | Discovery and NANDA-style agent facts |
| `bridge/action-bridge.html` | `AgenticWeb.Generator` | In-browser execution bridge |
| `bridge/agent-manifest.json` | `AgenticWeb.Generator` | Bridge-specific manifest |

### Section sources

- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-40](file://lib/ash_desk_web/router.ex#L1-L40)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-25](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L25)
- [lib/ash_desk/agentic_web/generator.ex:1-35](file://lib/ash_desk/agentic_web/generator.ex#L1-L35)

## Architecture Overview

At runtime, browsers receive rendered pages and static assets from the Phoenix endpoint. HTTP clients call `/api/facilities` or the JSON:API namespace mounted by `AshJsonApiRouter`. Agents and external consumers may also fetch `/.well-known/search` and index text, or consume the statically hosted JSON and JS assets produced by the generator.

The live schedule board is the only component that maintains real-time cross-user state: it subscribes to the `bookings:changes` PubSub topic, reads facilities, filters bookings overlapping today in UTC, groups results by facility, and renders updated status and counts. State-changing events arrive either through JSON:API, Arbiter flows, or background expiry processes.

```mermaid
graph TB
  Client["Browser or External Client"] --> Router["Phoenix Router"]
  Router --> StaticAssets["priv/static Assets"]
  Router --> JsonApi["JSON:API Routes"]
  Router --> Discovery["Discovery Controller"]
  Router --> LiveBoard["ScheduleBoardLive"]

  LiveBoard --> PubSub["AshDesk.PubSub"]
  PubSub --> LiveBoard

  JsonApi --> Facilities["ApiFacilitiesController"]
  JsonApi --> Resources["BookingDomain Resources"]
  Discovery --> Resources
  Resources --> Repo["PostgreSQL through AshPostgres"]

  Generator["AgenticWeb.Generator"] --> StaticAssets
  Generator --> DomainInfo["Compiled BookingDomain Info"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:1-40](file://lib/ash_desk_web/router.ex#L1-L40)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-50](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L50)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-25](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L25)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-20](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L20)
- [lib/ash_desk/agentic_web/generator.ex:1-35](file://lib/ash_desk/agentic_web/generator.ex#L1-L35)

## Detailed Component Analysis

### OTP Application and Service Startup

`AshDesk.Application` defines the supervisor tree for the process graph. The order is intentional: repository initialization, Oban bootstrapping with domain awareness, PubSub availability, and finally the endpoint. Production deployments normally place the endpoint last so services have ready dependencies.

**Section sources**
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [mix.exs:40-60](file://mix.exs#L40-L60)

### Endpoint and Request Pipeline

The endpoint registers the AgenticCors plug before `Plug.Static`. This matters because the same handler serves both ordinary static assets and agent discovery content. The CORS plug intentionally ignores API routes and normal browser-scoped pages; it answers `OPTIONS` preflight requests for `/agent-manifest.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js`, named network files matching `<name>.network.json`, and anything under `/.well-known/`.

Parsers include URL-encoded, multipart, JSON, and AshJsonApi bodies. Session cookies use secure signing, and development conditions add Tidewave and Ash MCP development helpers.

**Section sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### Routing Surface

The router defines three important scopes:

- `/api/json` forwards to the AshJsonApi router and mounts OpenAPI UI.
- `/api` exposes `/facilities` and forwards remaining requests to the JSON:API router.
- `/` exposes `/.well-known/search`, `/llms.txt`, and the LiveBoard root.

```mermaid
flowchart LR
  Request["HTTP Request"] --> PathCheck{"Path"}
  PathCheck -->|"/api/json"| JsonApiScope["JSON:API + Swagger UI"]
  PathCheck -->|"/api"|"Facilities Controller<br/>and JSON:API Router"]
  PathCheck -->|"/.well-known/search"| SearchController["Discovery: Markdown"]
  PathCheck -->|"/llms.txt"| LlmsController["Discovery: Index Text"]
  PathCheck -->|"/"| LiveRoot["Live schedule board"]
  PathCheck -->|"static asset"| StaticHandler["Plug.Static"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:1-40](file://lib/ash_desk_web/router.ex#L1-L40)

### Public Facility Listing

Two separate interfaces publish facility data. `ApiFacilitiesController` serializes a sorted public subset as JSON:API without mounting `Facility` on the general JSON:API router. This deliberate separation supports the locked-policy meta test that asserts the `Facility` resource itself has no general JSON:API route while still allowing a public, policy-checked read operation.

The `discovery_controller` renders a human-oriented markdown listing that highlights the standard non-refundable rate and, when offered, the flexible 24-hour rate plus the cancellation trade-off. Both surfaces select explicitly whitelisted public fields.

**Section sources**
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-40](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L40)

### Live Schedule Board

`ScheduleBoardLive` mounts once per connection and subscribes to `bookings:changes` when connected. On mount, it computes today’s UTC day range, loads all facilities ordered by name, loads bookings overlapping today, sorts them by start and end time, and groups them by facility. It also marks pending bookings as `confirmable?` when they have not expired.

Confirm and cancel events read the current booking, build an update changeset for the corresponding domain action, and update it with the anonymous actor. Successful updates flash info and reload; domain errors flash a stale-state message instead of leaking internal details.

```mermaid
sequenceDiagram
  participant Browser as "Browser"
  participant LiveView as "ScheduleBoardLive"
  participant Ash as "Ash Query Layer"
  participant PubSub as "AshDesk.PubSub"
  participant Repo as "PostgreSQL"

  Browser->>LiveView: Mount and load /
  LiveView->>PubSub: Subscribe to bookings:changes
  LiveView->>Ash: Load facilities and today's bookings
  Ash->>Repo: Read entities
  Repo-->>LiveView: Entities
  LiveView-->>Browser: Render board
  Note over LiveView,PubSub: Later event arrives
  PubSub->>LiveView: Booking changed broadcast
  LiveView->>Ash: Reload filtered board
  Ash->>Repo: Re-read entities
  Repo-->>LiveView: Updated entities
  LiveView-->>Browser: Push updated board
```

**Diagram sources**
- [lib/ash_desk_web/live/schedule_board_live.ex:1-90](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L90)
- [lib/ash_desk/application.ex:1-30](file://lib/ash_desk/application.ex#L1-L30)

### Deterministic Pricing and Offer Negotiation Surface

The `BookingDomain` declares `list_facilities` and `list_bookings` tools. Public resource names are registered, and authorization is enabled at domain level. Pricing derivation itself is expressed in the domain layer rather than in controllers. The generator inspects the compiled domain for resources exposing relevant public actions and attributes, then produces tool definitions and input schemas.

For example, submit-offer, confirm, cancel, and booking-status tools are derived from public actions found in the compiled domain. Internal actions such as raw `create`, `update`, `destroy`, `read_floor`, or `expire` are not treated as public agent tools.

**Section sources**
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/agentic_web/generator.ex:85-120](file://lib/ash_desk/agentic_web/generator.ex#L85-L120)

### Agentic Asset Generator and Ordered JSON Output

`AgenticWeb.Generator` is a pure generator unless invoked through `write!` or `check`. Given the compiled `BookingDomain`, it builds:

- Tool definitions for the five published browser tools.
- Tool metadata including HTTP method, path, effect, and irreversibility.
- Input schemas using validated types and descriptions.
- Network, HOCON, links, MCP, and discovery documents.
- Bridge templates.

`OrderedJson` guarantees stable key ordering so repeated generations match exactly. The generator validates prerequisites, such as presence of a facility attribute named `listed_hourly_rate` and a resource exposing `booking_status`, `submit_offer`, and related public actions. If these assumptions change without regenerating or fixing the generator, failure is loud.

The file interface returns `{relative_path, content}` pairs, which keeps IO out of pure validation routines. `write!` resolves `priv/static` under an optional root, ensures directories, and writes every path. `check` compares fresh output with on-disk content and returns stale relative paths rather than side effects.

```mermaid
flowchart TD
  Start["Generator.files()"] --> Tools["Tool definitions"]
  Tools --> Manifest["agent-manifest.json"]
  Tools --> Hocon["ash_desk.hocon"]
  Tools --> Network["ash_desk.network.json"]
  Tools --> Links["links.json"]
  Tools --> Actions["actions.js"]
  Tools --> Mcp["agent-mcp.json"]
  Tools --> Discovery[".well-known files"]
  Tools --> Bridge["bridge metadata"]
  Manifest --> Compare{"On disk differs?"}
  Hocon --> Compare
  Network --> Compare
  Links --> Compare
  Actions --> Compare
  Mcp --> Compare
  Discovery --> Compare
  Bridge --> Compare
  Compare -->|No| UpToDate[":ok"]
  Compare -->|Yes| Stale["{:error, stale_paths}"]
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:35-120](file://lib/ash_desk/agentic_web/generator.ex#L35-L120)

### Mix Alias Surface and Code Generation Task

`mix.exs` wires the OTP app name to `:ash_desk`, sets version `0.1.0`, requires Elixir `~> 1.17`, uses Phoenix LiveView compilers, and applies production permanence. Aliases centralize common workflows.

| Alias or Task | Effect |
| --- | --- |
| `mix setup` | Fetches dependencies, runs `ash.setup`, installs and builds assets, then seeds |
| `mix ecto.setup` | Creates database, migrates, and seeds |
| `mix ecto.reset` | Drops database and re-runs setup |
| `mix test` | Runs `ash.setup --quiet` then tests |
| `mix assets.setup` | Installs Tailwind and esbuild where missing |
| `mix assets.build` | Compiles Tailwind and esbuild assets |
| `mix assets.deploy` | Minifies CSS and JS, then digests static assets |
| `mix precommit` | Compiles with warnings-as-errors, unlocks unused deps, formats, and tests |
| `mix ash_agentic_web.gen` | Writes generated static assets |
| `mix ash_agentic_web.gen --check` | Verifies static assets without writing |

`Mix.Tasks.AshAgenticWeb.Gen` requires compilation before generation and accepts only the `--check` flag. Failure paths raise clear messages telling operators which files are stale and how to regenerate them.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/mix/tasks/ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

### Static Manifest and Runtime Actions

`priv/static/agent-manifest.json` is authoritative consumer metadata. It lists brand, network name, front man, sample queries, tool names, action module, bridge page, input schemas, and deployment characteristics. It records the five tools: `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking`, and `cancel_booking`.

`priv/static/actions.js` is the browser-side registry. Its header explains that reads return `ok:false` when the site refuses, that mutating actions read current state first, and that network failures never cause silent retries. Caller identification is browser-local and stored in storage when available.

Agents consuming the Universal Browser Bridge load this manifest, register the tools, and route tool calls to the appropriate same-origin API paths.

**Section sources**
- [priv/static/agent-manifest.json:1-40](file://priv/static/agent-manifest.json#L1-L40)
- [priv/static/actions.js:1-12](file://priv/static/actions.js#L1-L12)

## Dependency Analysis

The runtime depends on Phoenix, Ecto, Postgres, Ash Framework extensions, AshJsonApi, AshStateMachine, AshOban, Oban, LiveView, Swoosh, GenStage-derived telemetry, Bandit, and OpenAPI Spex. Development dependencies add Sourceror, Igniter, UsageRules, TidenWave, LazyHtml, esbuild, Tailwind, Heroicons, and DaisyUI. `req_llm` appears as a dependency even though pricing is computed deterministically in the domain.

```mermaid
graph TB
  AshDesk[":ash_desk App"] --> Phoenix["Phoenix"]
  AshDesk --> Ecto["Ecto SQL"]
  AshDesk --> Postgres["PostgreSQL through Postgrex"]
  AshDesk --> AshCore["Ash Core"]
  AshDesk --> AshJsonApi["AshJsonApi"]
  AshDesk --> AshState["AshStateMachine"]
  AshDesk --> AshOban["AshOban"]
  AshDesk --> Oban["Oban Scheduler"]
  AshDesk --> LiveView["Phoenix LiveView"]
  AshDesk --> OpenApiSpex["OpenApiSpex"]
  AshDesk --> Swoosh["Swoosh"]
  AshDesk --> ReqLlm["Req LLM Integration"]
```

**Diagram sources**
- [mix.exs:60-139](file://mix.exs#L60-L139)

**Section sources**
- [mix.exs:60-139](file://mix.exs#L60-L139)

### Coupling Notes

- `Endpoint` depends on `Plugs.AgenticCors` but delegates routing to `AshDeskWeb.Router`.
- `ScheduleBoardLive` depends on the Ash query layer, not directly on the repository.
- `ApiFacilitiesController` avoids coupling the whole `Facility` resource to the general JSON:API namespace.
- `AgenticWeb.Generator` depends on compiled domain introspection and `OrderedJson`, not on runtime HTTP state.
- Public discovery and API responses depend only on whitelisted public fields, keeping the generator contract and controller contract aligned with domain policy.

## Performance Considerations

- Use `Ash.Query.select` to avoid loading hidden pricing or caller-sensitive attributes. Both controllers demonstrate explicit field selection.
- Avoid joining unrelated resources inside high-frequency reads where the LiveBoard already filters by UTC date range.
- Keep asset generation offline or guarded by `--check` in CI, since it performs filesystem checks and can fail loudly on drift.
- Serve static assets with gzip in production through `Plug.Static` options controlled by code reloading and digest state.
- Treat PubSub broadcasts as lightweight notifications; keep heavy aggregation in `load_board`, which runs after each broadcast.
- Prefer deterministic computations over probabilistic ones for pricing and cancellation calculations to ensure reproducible offers and predictable agent behavior.

## Troubleshooting Guide

| Symptom | Likely Cause | Where to Look |
| --- | --- | --- |
| `/api/facilities` returns unexpected fields | Hidden or internal attributes were not removed from the selected public list | `ApiFacilitiesController` public field list |
| Agent manifest lists more tools than intended | A previously private action became publicly readable or its type changed | `AgenticWeb.Generator.tool_definitions` and `resource_with_action!` |
| `mix ash_agentic_web.gen --check` fails silently | The task raised a clean error message listing stale paths | `Mix.Tasks.AshAgenticWeb.Gen` and `Generator.check` |
| Live board stops updating | PubSub subscription lost or `connected?` returned false | `ScheduleBoardLive.mount` and `handle_info` |
| CORS preflight blocked in a browser | Request did not match the exact, network, or `.well-known/` patterns | `Plugs.AgenticCors.agentic_path?` |
| JSON:API OpenAPI schema missing an expected route | Resource lacks a matching public action or JSON:API route | `json_api_route!` and `public_action!` |
| Database schema out of sync | Migration not applied during setup | `ecto.setup` and migration files |

**Section sources**
- [lib/mix/tasks/ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [lib/ash_desk/agentic_web/generator.ex:85-120](file://lib/ash_desk/agentic_web/generator.ex#L85-L120)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-50](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L50)

## Conclusion

AshDesk models a narrow but complete booking scheduling domain. Its primary value is deterministic, policy-controlled facility listing, negotiation outcome, and booking lifecycle management backed by Postgres through Ash. Its secondary value is generating a stable, auditable contract between that domain and external AI agents.

New contributors should remember the naming contract: `BookingDomain` owns resources `Facility`, `Booking`, `NegotiationOffer`, and `TimeWindow`. Operators should remember that `assets.deploy`, `ecto.setup`, and `ash_agentic_web.gen` are separate concerns — one ships assets, one prepares the database, and one regenerates agent-facing static contracts. Developers should remember that the generated agent surface is intentionally smaller than the internal server surface: no LLM pricing step, no administrative write path, and no sensitive caller payload leaks into discovery, JSON, or static JS.

## Appendices

### Quick Reference for New Readers

1. Run the application locally: install dependencies, setup assets, and start the server as documented at the top level.
2. View the live board at the root path.
3. Read `GET /.well-known/search` for human-readable facility summaries.
4. Consume `GET /api/facilities` for JSON:API listings.
5. Review `agent-manifest.json` for the complete public tool surface.
6. Regenerate agent assets with `mix ash_agentic_web.gen`, or validate them without changing files using `--check`.

### Terminology Consistency

| Term | Meaning in This Codebase |
| --- | --- |
| `BookingDomain` | Phoenix/Elixir domain grouping Facility, Booking, NegotiationOffer, and agent tool definitions |
| `Facility` | Bookable entity with public pricing, capacity, and cancellation settings |
| `Booking` | Time-bound, state-machine-controlled booking created by offer acceptance |
| `NegotiationOffer` | Submission proposing a budget, facility, hours, and cancellation preference |
| `TimeWindow` | Temporal representation supporting overlaps and expiry handling |
| `ScheduleBoardLive` | LiveView rendering today’s booking matrix and subscribing to change events |
| `AgenticCors` | Permissive CORS plug limited to agent-discovery static paths |
| `Generator` | Deterministic producer of agent manifest, actions, hocon, network, and discovery artifacts |
| `OrderedJson` | Stable JSON encoder ensuring identical bytes across repeated generation |
| Universal Bridge | Static runtime module consuming `agent-manifest.json` and `actions.js` |

**Section sources**
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-20](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L20)
- [lib/ash_desk/agentic_web/generator.ex:1-35](file://lib/ash_desk/agentic_web/generator.ex#L1-L35)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-20](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L20)