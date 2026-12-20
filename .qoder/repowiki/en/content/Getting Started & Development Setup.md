# Getting Started & Development Setup

<cite>
**Referenced Files in This Document**
- [README.md](file://README.md)
- [AGENTS.md](file://AGENTS.md)
- [mix.exs](file://mix.exs)
- [config/config.exs](file://config/config.exs)
- [config/dev.exs](file://config/dev.exs)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [priv/repo/seeds.exs](file://priv/repo/seeds.exs)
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
AshDesk is a Phoenix web application that exposes Ash resources for facility listings, negotiation offers, bookings, and time-window utilities through a Phoenix API stack plus a LiveView schedule board. This guide explains how to install prerequisites, set up the database and assets, run `mix setup`, launch the development server, explore the seed data, and troubleshoot common first-run issues.

The repository includes these key setup entry points:
- `mix setup` runs dependency resolution, Ash setup, asset tooling installation and build, then executes the seed script.
- `mix phx.server` or `iex -S mix phx.server` starts the development endpoint on port 4000.
- `mix ecto.setup` / `mix ecto.reset` handle database creation, migration, seeding, and full resets.
- `mix test` ensures Ash schema checks are applied before running tests.

For general startup information, see [README.md](file://README.md). For project workflow guidance such as `mix precommit`, see [AGENTS.md](file://AGENTS.md).

## Project Structure
At a high level, the development workspace is organized into configuration, library modules, Web endpoints, migrations, seeds, static assets, and tests. The most relevant paths for getting started are:

| Area | Purpose |
| --- | --- |
| `config/dev.exs` | Endpoint host/port, Repo URL defaults, logger formatting, LiveReload watchers, development-only options |
| `config/config.exs` | Global Mix aliases, Ecto repos, MIME handling, esbuild and Tailwind bundler config, Logger default |
| `mix.exs` | Elixir version constraint, dependencies, `setup`, `ecto.setup`, `test`, `precommit`, and asset tasks |
| `lib/ash_desk/repo.ex` | Postgres repo, extension list, and minimum supported Postgres version |
| `lib/ash_desk/booking_domain/*` | Facility, Booking, NegotiationOffer, and TimeWindow domain models |
| `lib/ash_desk_web/endpoint.ex` | Phoenix endpoint, CORS plug, LiveView sockets, dev tooling pluggable code-reload hooks |
| `priv/repo/seeds.exs` | Idempotent facility seeding driven by name |

```mermaid
graph TB
    DevConfig["dev.exs<br/>Endpoint + Repo + watchers"] --> MixExs["mix.exs<br/>setup, ecto.tasks, test"]
    BaseConfig["config.exs<br/>aliases, esbuild, tailwind,<br/>mime, JSON settings"] --> MixExs
    MixExs --> Repo["Repo<br/>Postgres 16 + extensions"]
    MixExs --> Web["Phoenix Endpoint"]
    Repo --> Models["Facility, Booking,<br/>NegotiationOffer, TimeWindow"]
    Seeds["seeds.exs"] --> Models
    Assets["esbuild + Tailwind"] --> Web
```

**Diagram sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk/booking_domain/time_window.ex](file://lib/ash_desk/booking_domain/time_window.ex)
- [priv/repo/seeds.exs](file://priv/repo/seeds.exs)

**Section sources**
- [README.md:1-18](file://README.md#L1-L18)
- [AGENTS.md:1-181](file://AGENTS.md#L1-L181)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Core Components
The following components form the core runtime chain used during first-run and normal operation:

- **Repo and Postgres requirement**: `AshDesk.Repo` requests the `ash-functions` Postgres extension and requires Postgres 16.0.0 or higher.
- **Endpoint and bindings**: The Phoenix endpoint binds to the configured IP address and mounts the router, LiveView socket, CORS plug, static files, and dev pluggable tools.
- **Domain resources**: `Facility`, `Booking`, and `NegotiationOffer` expose read, create, update, and state-driven booking actions with policies and validations.
- **Seeding**: The seed script looks up facilities by name and creates missing rows using the admin actor; it is idempotent across repeated runs.
- **Mix aliases**: `setup`, `ecto.setup`, `ecto.reset`, `test`, `assets.setup`, `assets.build`, and `precommit` centralize repetitive workflows.

```mermaid
flowchart TD
    Start["User machine"] --> Prereqs["Install Elixir ~> 1.17 and Postgres 16"]
    Prereqs --> Database["Create ash_desk_dev and enable btree_gist"]
    Database --> Setup["mix setup"]
    Setup --> Dependencies["deps.get"]
    Setup --> AshSetup["ash.setup"]
    Setup --> AssetSetup["assets.setup<br/>install esbuild + Tailwind"]
    Setup --> BuildAssets["assets.build<br/>compile, tailwind, esbuild"]
    Setup --> Seed["run priv/repo/seeds.exs"]
    BuildAssets --> Server["mix phx.server or iex -S mix phx.server"]
    Seed --> Server
    Server --> Board["http://localhost:4000<br/>Live schedule board"]
    Server --> ApiSwagger["http://localhost:4000/api/json/swaggerui"]
```

**Diagram sources**
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [priv/repo/seeds.exs:1-66](file://priv/repo/seeds.exs#L1-L66)

**Section sources**
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [lib/ash_desk/booking_domain/time_window.ex:1-12](file://lib/ash_desk/booking_domain/time_window.ex#L1-L12)
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [priv/repo/seeds.exs:1-66](file://priv/repo/seeds.exs#L1-L66)

## Architecture Overview
The development server boots an OTP application that initializes logging, MIME handling, Ecto repositories, Oban, live dashboard support, and the Phoenix endpoint. The endpoint then chains CORS, static file serving, parsing, session handling, and the main Phoenix router.

```mermaid
graph TB
    Application["AshDesk.Application<br/>OTP boot"] --> Repo["AshDesk.Repo<br/>Postgres 16"]
    Application --> Oban["Oban<br/>background processing"]
    Application --> Endpoint["AshDeskWeb.Endpoint"]
    Endpoint --> Parsers["Parsers and JSON decoding"]
    Endpoint --> Router["Router and controllers"]
    Endpoint --> LiveSocket["LiveView socket"]
    Endpoint --> Static["Static files from priv/static"]
    Repo --> Facilities["facilities"]
    Repo --> Bookings["bookings"]
    Repo --> Offers["negotiation_offers"]
```

**Diagram sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

## Detailed Component Analysis

### Prerequisites and Installation Commands
Before running the project, prepare these system-level requirements:

1. Install **Elixir ~> 1.17**. The project's Mix definition constrains the supported Elixir series; installing 1.17.x aligns directly with that constraint.
2. Install **Postgres 16.0.0 or newer**. The repository explicitly sets the minimum Postgres version to 16.0.0 in the Repo module.
3. Create the development database. The default configuration targets a development database named `ash_desk_dev` when `DATABASE_URL` is not set.
4. Enable the `btree_gist` extension. The Booking resource declares a custom migration statement that installs this extension so the exclusion constraint can use gist indexing.

Then run the standard project setup:

- `mix setup` — resolves dependencies, applies Ash setup, installs esbuild and Tailwind if missing, compiles and bundles assets, and finally seeds the facility listing.
- `mix phx.server` — starts the development server.
- `iex -S mix phx.server` — starts the same server inside IEx for interactive exploration.

If you need more explicit control over database lifecycle, use:
- `mix ecto.setup` — creates the database, runs migrations, then seeds facilities.
- `mix ecto.reset` — drops the database, then recreates, migrates, and re-seeds it.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)

### Default Dev Configuration
The development environment provides explicit defaults for the HTTP endpoint, Repo connection, logging, LiveReload, and front-end asset pipelines. These values can be overridden per machine without changing committed defaults.

| Setting | Default behavior | How to adjust |
| --- | --- | --- |
| Endpoint binding | Loopback IPv4 at `{127, 0, 0, 1}` | Replace the `http:` tuple in the Endpoint configuration under the current environment |
| Secret and debug flags | Code reloader and debug errors enabled; secret key base included for development | Do not commit production secrets; derive them for other environments |
| Repo URL | Uses `DATABASE_URL` when present; otherwise `postgres://postgres:postgres@localhost/ash_desk_dev` | Set `DATABASE_URL` in your shell or deploy target to change host, user, password, database, and SSL |
| Logging | Compact level-tagged output without timestamp metadata | Edit the default formatter format string under `logger` for the development environment |
| LiveReload and watchers | Watches JavaScript and CSS via `esbuild` and `Tailwind` | Remove or replace the watcher tuples if another frontend pipeline is required |
| Frontend pipelines | `assets.setup` installs the tools; `assets.build` compiles, runs Tailwind, and bundles JS | Adjust `args` and working directory settings in `config.exs` only if your asset locations differ |

```mermaid
flowchart TD
    Startup["Start server"] --> Bind["Bind loopback endpoint"]
    Bind --> ConnectRepo["Connect to Repo"]
    ConnectRepo --> HasEnv{"DATABASE_URL present?"}
    HasEnv -->|Yes| UseUrl["Use url + ssl from environment"]
    HasEnv -->|No| UseDefaults["Use localhost postgres credentials and ash_desk_dev"]
    UseUrl --> RunWatchers["Run esbuild and Tailwind watchers"]
    UseDefaults --> RunWatchers
    RunWatchers --> Serve["Serve static files and route to Phoenix"]
```

**Diagram sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)

**Section sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [mix.exs:97-139](file://mix.exs#L97-L139)

### Seed Data Walkthrough
The seed script creates three facility records by name. It uses an administrative actor context and raises an error if a new facility cannot be created. Repeated execution is safe because existing records are found by name before insertion.

| Facilitiy name | Category | Hourly rate | Capacity | Required tier | Cancellation policy | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| Skyline Glass Boardroom | Boardroom | 240.00 | 14 | enterprise | flexible_24h | Highest tier and capacity |
| Harbor View Podcast Studio | Studio | 95.00 | 4 | standard | non_refundable | Lowest capacity and fixed-rate option |
| Aurora Training Loft | Workshop | 150.00 | 30 | pro | flexible_24h | Largest room |

After seeding, you can immediately exercise the following flows:

1. **Facility listing** — Read facilities publicly; only administrators can access private attributes such as the minimum acceptable rate.
2. **Offer submission** — Submit a deterministic negotiation offer for a facility, time window, hours, budget, and caller fingerprint.
3. **Booking creation** — Agreed offers generate pending bookings with expiration scheduling.
4. **Confirm flow** — Confirm a pending booking while its expiration window is still valid.
5. **Cancel flow** — Cancel a pending or confirmed booking.
6. **Agent asset generation** — Regenerate agentic web artifacts after model changes using `mix ash_agentic_web.gen`.

```mermaid
sequenceDiagram
    participant User as "Developer"
    participant Repo as "AshDesk.Repo"
    participant Facility as "Facility resource"
    participant Offer as "NegotiationOffer action"
    participant Booking as "Booking resource"

    User->>Repo: Run seeds.exs
    Repo->>Facility: Find facility by name
    alt Missing
        Facility-->>Repo: Created facility record
    else Present
        Facility-->>Repo: Existing record returned
    end
    User->>Offer: submit_offer(facility_id, start_time, hours, max_budget, fingerprint)
    Offer->>Booking: Create pending booking when agreed
    Booking-->>User: Status, expires_at, status_url
```

**Diagram sources**
- [priv/repo/seeds.exs:1-66](file://priv/repo/seeds.exs#L1-L66)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

**Section sources**
- [priv/repo/seeds.exs:1-66](file://priv/repo/seeds.exs#L1-L66)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

### Recommended Tasks and Workflow
Use these tasks in the order below until all initial setup passes.

| Task | Effect | When to use |
| --- | --- | --- |
| `mix setup` | Chains `deps.get`, `ash.setup`, `assets.setup`, `assets.build`, and `run priv/repo/seeds.exs` | Initial bootstrap and frequent clean rebuilds |
| `mix ecto.setup` | Creates the database, runs migrations, then seeds facilities | Standalone database initialization |
| `mix ecto.reset` | Drops the database and re-runs `ecto.setup` | Start completely fresh with migrations and seed data |
| `mix test` | Runs `ash.setup --quiet` before executing tests | Validating resources and test suites |
| `mix ash_agentic_web.gen` | Regenerates agent-facing assets after model changes | After editing domain resources, routes, or actions |
| `mix precommit` | Compiles with warnings as errors, removes unused dependencies, formats, and runs tests | Before opening pull requests |

```mermaid
flowchart TD
    Change["Edit domain or generator model"] --> Gen["mix ash_agentic_web.gen"]
    Gen --> Test["mix test"]
    Test --> Precommit["mix precommit"]
    Precommit --> Commit["Open PR"]
```

**Diagram sources**
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [AGENTS.md:1-181](file://AGENTS.md#L1-L181)

**Section sources**
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [AGENTS.md:1-181](file://AGENTS.md#L1-L181)

### Interactive Exploration with IEx
You can inspect domain data directly through the running server process:

- Launch `iex -S mix phx.server`.
- Query repositories using `AshDesk.Repo`.
- List facilities through the domain layer with `AshDesk.BookingDomain.Facility |> Ash.read()`.
- Explore actions exposed by the resources for facilities, negotiations, and bookings.

This approach is useful for validating seed state, testing policy behavior, and tracing validation failures outside the browser.

**Section sources**
- [README.md:1-18](file://README.md#L1-L18)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

## Dependency Analysis
Development depends on the Phoenix framework, Ash resources, Postgres adapter, LiveView, background processing, asset tooling, and optional developer tooling. The most important setup-related relationships are:

- `mix setup` depends on Elixir, Mix, Ash tooling, Postgres connectivity, and Node-based asset tooling.
- `assets.setup` installs esbuild and Tailwind only when missing.
- `assets.build` depends on compilation, Tailwind, and esbuild producing output into `priv/static`.
- `test` runs Ash setup quietly so resource definitions remain consistent with the runtime environment.

```mermaid
graph LR
    Dev["Development machine"] --> Elixir["Elixir ~> 1.17"]
    Dev --> Postgres["Postgres >= 16.0.0"]
    Dev --> NpmTools["esbuild + Tailwind"]
    MixTask["mix setup"] --> Deps["deps.get"]
    MixTask --> Ash["ash.setup"]
    MixTask --> AssetSetup["assets.setup"]
    MixTask --> Build["assets.build"]
    MixTask --> Seed["seeds.exs"]
    Build --> Esbuild["esbuild task"]
    Build --> Tailwind["tailwind task"]
```

**Diagram sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Performance Considerations
Keep performance considerations practical for local development:

- Keep `mix setup` focused on fresh dependencies and generated outputs.
- Avoid enabling heavy diagnostic features in shared environments, since debug annotations and expensive runtime checks are primarily intended for development.
- Use `ecto.reset` selectively. Dropping and recreating the database forces a complete regeneration of schema state.
- Generate only necessary agent assets; regenerating agentic web artifacts should follow model changes rather than every edit.
- Prefer targeted test invocations for debugging failing assertions instead of rerunning the entire suite repeatedly.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Postgres port or credentials mismatch
**Symptoms:**
- Connection refused or authentication failure during migration or `mix setup`.
- The default Repo URL does not match your installed Postgres.

**Resolution:**
- Verify the Postgres service is listening on the expected host and port.
- Set `DATABASE_URL` to include the correct username, password, hostname, port, and database name. When `DATABASE_URL` is absent, the default uses `postgres://postgres:postgres@localhost/ash_desk_dev`.
- Restart the server after changing environment variables so the new URL is loaded.

**Section sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)

### Missing `btree_gist` extension causes migration failure
**Symptoms:**
- Migration fails while creating the booking overlap exclusion.
- Errors mention unsupported gist operator families.

**Resolution:**
- Ensure Postgres supports `btree_gist`.
- The Booking resource installs the extension conditionally during its custom migration statements. If you drop the database and recreate it, `mix ecto.reset` applies the statement again.
- Manually enabling the extension before running migrations is also a valid recovery step if automated migration attempts fail.

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

### Stale generated assets or browser shows old UI
**Symptoms:**
- Changes to JavaScript or CSS do not appear.
- The browser still renders the previous bundle even though the source changed.

**Resolution:**
- Rerun `mix assets.build` to compile Tailwind and rebundle JavaScript.
- Confirm `assets.setup` has already installed the required esbuild and Tailwind binaries.
- Clear the browser cache or force reload if static content appears cached.
- Remember that `assets.deploy` performs minification and digesting, whereas `mix setup` uses development-friendly builds.

**Section sources**
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

### DNS cluster binding errors or unexpected network listener
**Symptoms:**
- Phoenix reports address or port conflicts.
- A bind error indicates the host or port is already in use.

**Resolution:**
- Verify no other Phoenix or Bandit instance occupies port 4000.
- The default endpoint binds to loopback IPv4. Change the endpoint binding if other machines must reach the service, but review security implications carefully.
- Stop the conflicting process and restart with `mix phx.server`.

**Section sources**
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

### Esbuild or Tailwind installation issues
**Symptoms:**
- `assets.setup` fails to find esbuild or Tailwind.
- Build steps report missing Node tooling.

**Resolution:**
- Run `assets.setup` again; it installs each tool if it is missing.
- Confirm Node.js is available on your system PATH.
- Review the build pipeline in the global configuration for working directories and external alias mappings.
- If binaries are corrupted, delete the tool installation and allow `assets.setup` to reinstall them.

**Section sources**
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

## Conclusion
Getting AshDesk running depends on pairing Elixir 1.17 with Postgres 16.0.0+, creating the development database, and running `mix setup`. That single task connects dependency resolution, schema readiness, asset building, and seed population into one predictable workflow. From there, `mix phx.server` opens the Live schedule board and JSON API entry points locally. Use `ecto.setup` and `ecto.reset` for explicit database control, keep asset generation in sync with model edits, and finish feature work with `mix precommit` before opening pull requests.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Quick Command Reference
| Goal | Command |
| --- | --- |
| Bootstrap project | `mix setup` |
| Start development server | `mix phx.server` |
| Start server with IEx | `iex -S mix phx.server` |
| Visit Live board | Open http://localhost:4000 |
| Visit JSON API documentation | Open http://localhost:4000/api/json/swaggerui |
| Recreate database and seed | `mix ecto.reset` |
| Run tests with Ash setup | `mix test` |
| Regenerate agent assets | `mix ash_agentic_web.gen` |
| Prepare pull request | `mix precommit` |

**Section sources**
- [mix.exs:97-139](file://mix.exs#L97-L139)
- [README.md:1-18](file://README.md#L1-L18)
- [AGENTS.md:1-181](file://AGENTS.md#L1-L181)