# Contributing & Code Guidelines

<cite>
**Referenced Files in This Document**
- [AGENTS.md](file://AGENTS.md)
- [mix.exs](file://mix.exs)
- [.formatter.exs](file://.formatter.exs)
- [README.md](file://README.md)
- [assets/css/app.css](file://assets/css/app.css)
- [assets/js/app.js](file://assets/js/app.js)
- [lib/ash_desk_web/components/layouts.ex](file://lib/ash_desk_web/components/layouts.ex)
- [lib/ash_desk_web/components/core_components.ex](file://lib/ash_desk_web/components/core_components.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [lib/ash_desk_web/controllers/error_json.ex](file://lib/ash_desk_web/controllers/error_json.ex)
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [test/support/data_case.ex](file://test/support/data_case.ex)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Project Structure](#project-structure)
3. [Core Contribution Workflow](#core-contribution-workflow)
4. [Phoenix v1.8 Rules from AGENTS.md](#phoenix-v18-rules-from-agentsmd)
5. [JavaScript and CSS Rules](#javascript-and-css-rules)
6. [Elixir Language Rules from AGENTS.md](#elixir-language-rules-from-agentsmd)
7. [Formatting, Mix Aliases, and Usage Rules](#formatting-mix-aliases-and-usage-rules)
8. [Naming and File Placement Conventions](#naming-and-file-placement-conventions)
9. [Adding Domain Resources, JSON:API Actions, LiveViews, and Tests](#adding-domain-resources-jsonapi-actions-liveviews-and-tests)
10. [Generated Assets and Generator Regeneration](#generated-assets-and-generator-regeneration)
11. [Troubleshooting Common Issues](#troubleshooting-common-issues)
12. [Conclusion](#conclusion)

## Introduction

AshDesk is a Phoenix 1.8 web application that exposes Ash resources through LiveView interfaces and public JSON:API endpoints. The project contains intentional constraints to keep generated assets deterministic, shared components consistent, and precommit checks passing before any code reaches a branch or pull request.

This document explains those expectations for newcomers and experienced contributors:

- Use the documented workflow before opening a pull request.
- Follow the Phoenix, Elixir, JS/CSS, formatter, and file placement conventions.
- Add tests beside the code you touch.
- Regenerate generator artifacts when domain contracts change.

The repository’s README describes basic server startup, while `AGENTS.md`, `.formatter.exs`, `mix.exs`, and the Phoenix directory tree define the contribution rules used throughout this guide.

**Section sources**
- [README.md:1-18](file://README.md#L1-L18)
- [AGENTS.md:1-181](file://AGENTS.md#L1-L181)
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Project Structure

At the root, the conventional Phoenix directories hold the main responsibilities:

| Area | Responsibility |
|---|---|
| `lib/ash_desk/` | Domain, data layer, background job integration, routing helpers, and generator logic |
| `lib/ash_desk_web/` | Phoenix router, endpoint, controllers, LiveViews, components, plugs, and API routers |
| `assets/js` and `assets/css` | Supported frontend bundles and Tailwind setup |
| `priv/repo/migrations` | Database schema changes |
| `priv/static` | Static assets and generated agent-facing files |
| `test/` | Unit, integration, controller, LiveView, and generator tests |
| `config/` | Environment-specific and runtime configuration |

```mermaid
graph TB
    Client["Browser"] --> Router["Phoenix Router<br/>lib/ash_desk_web/router.ex"]
    Router --> BrowserRoutes["Browser Routes<br/>LiveViews and HTML"]
    Router --> JsonApiRouter["JSON:API Router<br/>lib/ash_desk_web/ash_json_api_router.ex"]
    JsonApiRouter --> BookingDomain["Ash Booking Domain<br/>lib/ash_desk/booking_domain/booking.ex"]
    BrowserRoutes --> ScheduleBoardLive["Schedule Board LiveView<br/>lib/ash_desk_web/live/schedule_board_live.ex"]
    ScheduleBoardLive --> Layouts["Layouts Component<br/>lib/ash_desk_web/components/layouts.ex"]
    ScheduleBoardLive --> CoreComponents["Core Components<br/>lib/ash_desk_web/components/core_components.ex"]
    BrowserRoutes --> ErrorJson["Error JSON Renderer<br/>lib/ash_desk_web/controllers/error_json.ex"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [lib/ash_desk_web/components/layouts.ex:1-160](file://lib/ash_desk_web/components/layouts.ex#L1-L160)
- [lib/ash_desk_web/components/core_components.ex:1-200](file://lib/ash_desk_web/components/core_components.ex#L1-L200)
- [lib/ash_desk_web/controllers/error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)
- [lib/ash_desk/booking_domain/booking.ex:1-150](file://lib/ash_desk/booking_domain/booking.ex#L1-L150)

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Core Contribution Workflow

Follow this routine every time you finish a change set.

### Step-by-step workflow

1. Make your source changes under `lib`, `assets`, `config`, `priv`, or `test`.
2. If the change affects compiled dependencies, run dependency-related setup as usual.
3. Run the required precommit alias:

   ```
   mix precommit
   ```

4. Fix warnings until compilation passes with warnings treated as errors.
5. Fix unused dependency warnings produced by `deps.unlock --unused`.
6. Allow `format` to style changed files.
7. Fix failing tests.
8. Open a pull request only after `mix precommit` succeeds.

The `precommit` alias performs four sequential steps:

| Alias step | Purpose | Failure behavior |
|---|---|---|
| `compile --warnings-as-errors` | Enforces strict compilation standards | Stops the chain immediately if anything produces a warning |
| `deps.unlock --unused` | Reports unused dependencies | Must be resolved before continuing |
| `format` | Applies repository formatting rules | Changes should be committed after this step |
| `test` | Runs tests using the configured test setup | Must pass before a pull request |

Because `--warnings-as-errors` is enabled, ordinary compiler warnings such as unused variables, missing attributes, dead paths, or unsafe patterns will fail a branch before a reviewer sees it.

```mermaid
flowchart TD
    Start["Developer finishes changes"] --> Compile["mix compile --warnings-as-errors"]
    Compile --> CompileOK{"Compilation warnings?"}
    CompileOK -->|"Yes"| FixCompile["Fix warnings until clean"]
    FixCompile --> Compile
    CompileOK -->|"No"| UnusedDeps["mix deps.unlock --unused"]
    UnusedDeps --> RemoveUnused["Remove unused dependency"]
    RemoveUnused --> Format["mix format"]
    Format --> Test["mix test"]
    Test --> Pass{"All tests pass?"}
    Pass -->|"No"| FixTests["Update or add tests"]
    FixTests --> Test
    Pass -->|"Yes"| Ready["Open pull request"]
```

**Diagram sources**
- [mix.exs:110-138](file://mix.exs#L110-L138)
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Phoenix v1.8 Rules from AGENTS.md

The Phoenix-specific guidance in `AGENTS.md` establishes the boundaries for LiveView templates, layouts, flash handling, icon usage, and form inputs.

### Mandatory template wrapper

Every LiveView template must begin rendering inside the app layout component:

```heex
<Layouts.app flash={@flash} ...>
```

`Layouts.app` renders the header, theme toggle, page content slot, and a flash group. Because the layout expects a required `flash` attribute, routes that reach a LiveView must pass this assign through its session and route setup. Missing `current_scope` usually means either the route is not inside the correct `live_session` scope or the scope was not passed into `<Layouts.app>`.

### Forbidden `flash_group` calls outside layouts

Phoenix v1.8 moved the combined flash group into the `Layouts` module. Calling `<.flash_group>` directly from a LiveView template breaks the agreed layout contract. Render flash messages through the layout instead.

### Icon convention

Use `<.icon>` rather than importing or calling Heroicons modules directly. The core component supplies `<.icon>`, and the layout uses it for logo and status icons.

### Form input convention

Use the imported `<.input>` component for form fields whenever it supports the needed input type. It accepts `Phoenix.HTML.FormField`, explicit name/value attributes, error lists, select options, and global attributes. When overriding default classes on `<.input>`, remember that your custom class replaces inherited defaults.

### Recommended pattern

```mermaid
flowchart TD
    LiveView["LiveView Template"] --> AppLayout["<Layouts.app flash={@flash}>"]
    AppLayout --> Content["Page Slot Content"]
    Content --> Form["Form Built With .input"]
    Content --> Icons["Icons Built With .icon"]
    AppLayout --> FlashGroup["Flash Group Managed by Layouts Module"]
    FlashGroup -->|.forbidden| DirectCall["Direct .flash_group call outside Layouts Module"]
    DirectCall --> Error["Violation of Phoenix v1.8 guideline"]
```

**Diagram sources**
- [AGENTS.md:1-55](file://AGENTS.md#L1-L55)
- [lib/ash_desk_web/components/layouts.ex:1-160](file://lib/ash_desk_web/components/layouts.ex#L1-L160)
- [lib/ash_desk_web/components/core_components.ex:1-200](file://lib/ash_desk_web/components/core_components.ex#L1-L200)

**Section sources**
- [AGENTS.md:1-55](file://AGENTS.md#L1-L55)
- [lib/ash_desk_web/components/layouts.ex:1-160](file://lib/ash_desk_web/components/layouts.ex#L1-L160)
- [lib/ash_desk_web/components/core_components.ex:1-200](file://lib/ash_desk_web/components/core_components.ex#L1-L200)

## JavaScript and CSS Rules

Frontend work is intentionally limited to supported bundles and a mandated Tailwind import structure.

### Bundle contract

Only two production bundles are officially supported:

| File | Role |
|---|---|
| `assets/js/app.js` | Phoenix socket, LiveSocket setup, vendor imports, development reload hooks, and global hooks |
| `assets/css/app.css` | Tailwind entry, plugin registrations, theme definitions, custom variants, and base styles |

Do not reference external vendor scripts or links directly from layouts. Import dependencies inside these bundles so they participate in esbuild and Tailwind asset generation.

### Tailwind import syntax

Tailwind CSS v4 no longer requires `tailwind.config.js`. The project uses an explicit import and source declaration block at the top of `assets/css/app.css`:

- Base Tailwind import
- Colocated CSS discovery
- Local CSS and JS source discovery
- Library discovery for web components
- Optional dev colocated CSS watch path
- Vendor plugins such as heroicons and daisyUI

The exact import lines must remain recognizable so that Tailwind scanning continues to collect class usage correctly.

### No raw `@apply`

When writing raw CSS, do not use Tailwind’s `@apply` directive. Prefer composition through Tailwind utility classes in HEEx markup or explicitly styled component wrappers.

### Do not rely on DaisyUI primitives as primary design

Although daisyUI is registered as a plugin and themes are present, the project's stated preference is hand-written Tailwind-based components rather than direct reliance on preset UI primitives. Build reusable visual behavior in small LiveView component functions while keeping Tailwind utilities readable and predictable.

### Global LiveView helpers

`app.js` initializes the Phoenix socket, LiveSocket, topbar progress, dev reload hooks, and a debuggable `window.liveSocket`. Any client-side addition should integrate with these established mechanisms rather than attaching globals elsewhere.

```mermaid
flowchart TD
    Entry["HEEx Template"] --> Classes["Tailwind Utility Classes"]
    Entry --> Components["Hand-Written Phoenix Components"]
    Styles["assets/css/app.css"] --> Tailwind["@import tailwindcss"]
    Styles --> Sources["@source declarations"]
    Styles --> Plugins["heroicons and daisyUI plugins"]
    Scripts["assets/js/app.js"] --> Phoenix["Phoenix and LiveSocket"]
    Scripts --> Vendors["Imported vendor libraries"]
    Phoenix --> Route["LiveRoute View"]
```

**Diagram sources**
- [assets/css/app.css:1-105](file://assets/css/app.css#L1-L105)
- [assets/js/app.js:1-83](file://assets/js/app.js#L1-L83)
- [AGENTS.md:57-94](file://AGENTS.md#L57-L94)

**Section sources**
- [AGENTS.md:57-94](file://AGENTS.md#L57-L94)
- [assets/css/app.css:1-105](file://assets/css/app.css#L1-L105)
- [assets/js/app.js:1-83](file://assets/js/app.js#L1-L83)

## Elixir Language Rules from AGENTS.md

The Elixir section of `AGENTS.md` defines idiomatic practices for matching, errors, function design, data structures, testing, and debugging. These apply across domain logic, web code, generator logic, and tests.

### Preferred patterns over conditionals

Prefer pattern matching on function heads. Use `case` only when several clauses live in one function body, and prefer multiple function clauses where possible. Nested `case` statements should be refactored into a single `with`, a clearer `case`, or separate private functions.

### Success and error tuples

Return `{:ok, result}` and `{:error, reason}` tuples for operations that may fail. Avoid exceptions for normal control flow. Use `with` chains for sequences of returning tuples.

### Guard clauses and predicates

Guard clauses belong in function signatures. Predicate names must end in `?` and must not start with `is`. Reserved `is_thing` identifiers are reserved for guards.

### Data structure conventions

| Situation | Convention |
|---|---|
| Known shape | Use a struct defined with `defstruct` |
| Named option sets | Use keyword lists |
| Dynamic key-value data | Use maps |
| Prepending lists | Use `[new | list]` instead of list concatenation |

### Enumerables and streams

Avoid applying eager `Enum` operations on large collections when a lazy `Stream` is more appropriate. Prefer `Enum.reduce` over manual recursion. Prefer `Stream` for transformations before final reduction or enumeration.

### Testing and debugging conventions

Run tests in specific files or lines when debugging. Tag tests when necessary. Expect failures to be reviewed alongside the change. Use `dbg/1` only during temporary local debugging; avoid leaving debug traces in production-ready commits.

### Real example alignment

The booking update helper demonstrates several of these conventions together:

- It validates state using `with`.
- It matches `{:ok, booking}` and `{:ok, _updated}`.
- It handles `{:error, _error}`.
- It sets flash messages and reloads board state without raising control-flow exceptions.

```mermaid
flowchart TD
    Entry["transition/4"] --> Load["Load resource"]
    Load --> Update["Create changeset and update"]
    Update --> Success{"Result OK?"}
    Success -->|"Success"| SetFlash["Set success flash"]
    SetFlash --> Reload["Reload board"]
    Reload --> ReturnOK["Return updated socket"]
    Success -->|"Failure"| SetError["Set error flash"]
    SetError --> Reload
```

**Diagram sources**
- [lib/ash_desk_web/live/schedule_board_live.ex:33-64](file://lib/ash_desk_web/live/schedule_board_live.ex#L33-L64)
- [AGENTS.md:97-181](file://AGENTS.md#L97-L181)

**Section sources**
- [AGENTS.md:97-181](file://AGENTS.md#L97-L181)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)

## Formatting, Mix Aliases, and Usage Rules

### Formatter as single source of truth

`.formatter.exs` centralizes Elixir and HEEx formatting:

- Imported dependencies supply additional formatter rules.
- Migration subdirectories are formatted.
- Spark and LiveView HTML formatters are applied.
- Inputs cover HEEx, Elixir, config, lib, and test files.

Any developer can safely run formatting before submitting changes. A formatter diff after adding files usually means they were placed outside the configured input pattern or require re-running formatting.

### Relevant Mix aliases

| Alias | Behavior |
|---|---|
| `setup` | Get dependencies, set up Ash, build assets, and seed data |
| `ecto.setup` | Create database, migrate, and seed |
| `ecto.reset` | Drop, recreate, migrate, and seed |
| `test` | Run `ash.setup --quiet` then `mix test` |
| `assets.setup` | Install Tailwind and esbuild tooling |
| `assets.build` | Compile, build Tailwind assets, and build esbuild assets |
| `assets.deploy` | Minify both CSS and JS bundles and run `phx.digest` |
| `precommit` | Compile with warnings as errors, check unused deps, format, and test |

### Usage rules

The project integrates the `usage_rules` Mix extension through `mix.exs`. Its primary configuration points:

- Documentation target file: `AGENTS.md`
- Active skill groups under `.qoder/skills`
- `ash-framework` skill for Ash resources, actions, policies, state machine, Postgres, JsonApi, and Oban
- `phoenix-framework` skill for controllers, routers, LiveView, HEEx templates, and PubSub

For documentation lookup within dependencies or Elixir itself, use:

- `mix usage_rules.docs Module`
- `mix usage_rules.docs Module.function`
- `mix usage_rules.docs Module.function/arity`

Documentation search tasks include general project searches, scoped package searches, multi-word queries, title-only searches, and per-package filtering.

### Adding a new skill or usage rule

To expand what an agent skill discovers:

1. Update the relevant skill definition under the project’s `usage_rules.skills.build` configuration.
2. Include the desired rule names, regexes, description, and usage rule references.
3. Ensure `AGENTS.md` remains the documented output surface for consumption tools.
4. Keep generated skills in `.qoder/skills` as indicated by the configuration location.

```mermaid
flowchart TD
    SkillConfig["Usage Rules Configuration<br/>mix.exs"] --> AgentSkill["Agent Skill Definition"]
    SkillConfig --> AGENT["AGENTS.md Usage Sections"]
    SkillConfig --> Tools["mix usage_rules.docs and search_docs Tasks"]
    Tools --> Contributor["Contributor Searches Documentation"]
    Contributor --> CorrectChoice["Correct Function or Package Choice"]
```

**Diagram sources**
- [mix.exs:26-52](file://mix.exs#L26-L52)
- [AGENTS.md:96-181](file://AGENTS.md#L96-L181)

**Section sources**
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)
- [mix.exs:26-52](file://mix.exs#L26-L52)
- [mix.exs:95-138](file://mix.exs#L95-L138)
- [AGENTS.md:96-181](file://AGENTS.md#L96-L181)

## Naming and File Placement Conventions

The project already reflects common Phoenix and Ash naming patterns. Contributors should preserve and extend these consistently.

### Elixir module and file placement

| Concern | Convention |
|---|---|
| Application OTP entry | `lib/ash_desk/application.ex` |
| Web bootstrap | `lib/ash_desk_web.ex` |
| Shared endpoint, telemetry, and gettext | `lib/ash_desk_web/*.ex` |
| Controllers | `lib/ash_desk_web/controllers/*_controller.ex` |
| LiveViews | `lib/ash_desk_web/live/*_live.ex` |
| LiveView templates | `lib/ash_desk_web/live/*_live.html.heex` |
| Shared components | `lib/ash_desk_web/components/*` |
| Layouts | `lib/ash_desk_web/components/layouts.*` |
| Routing helpers | `lib/ash_desk_web/ash_json_api_router.ex` |
| Domain resources | `lib/ash_desk/booking_domain/*.ex` |
| Repository and repo-level code | `lib/ash_desk/*` |
| Migrations | `priv/repo/migrations/*_*.exs` |
| Seeds | `priv/repo/seeds.exs` |
| Static assets | `priv/static/*` |
| Frontend JS/CSS | `assets/js/app.js`, `assets/css/app.css` |
| Tests | Mirror `lib/` structure under `test/` |

### LiveView organization

A LiveView lives under `lib/ash_desk_web/live/`, its HEEx template uses the same name with a `.html.heex` suffix, and its state flows through `mount/3`, event handlers, and `handle_info/2`. Helpers should be private functions. Status mapping, label formatting, badge styling, and similar presentation concerns should stay in the same LiveView module near related display helpers, matching the current schedule board implementation.

### Phoenix component organization

Shared HTML behavior belongs under `lib/ash_desk_web/components/`. Layout-specific logic stays in `layouts.ex`, and generic shared widgets can go into the parent `components` module. `core_components.ex` provides lower-level building blocks such as flash, button, and input helpers.

### Controller and JSON response placement

Public JSON responses follow Phoenix convention under `lib/ash_desk_web/controllers/`, with corresponding renderers such as `error_json.ex`. Error JSON rendering currently maps templates to a standard `{errors: %{detail: ...}}` payload.

### Route organization

Global routes and discovery endpoints use unscoped Phoenix routes. API routes live under `/api`, while JSON:API routes are forwarded to the Ash JSON:API router. Browser routes pass through the browser pipeline.

```mermaid
graph LR
    Lib["lib/ash_desk_web/*"] --> Router["router.ex"]
    Lib --> Components["components/*"]
    Lib --> Live["live/*_live.ex"]
    Lib --> Controllers["controllers/*_controller.ex"]
    Router --> JSONAPI["ash_json_api_router.ex"]
    JSONAPI --> Domain["booking_domain/*"]
    Lib --> Repo["ash_desk/repo.ex"]
    Lib --> Endpoint["ash_desk_web/endpoint.ex"]
```

**Diagram sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [lib/ash_desk_web/components/layouts.ex:1-160](file://lib/ash_desk_web/components/layouts.ex#L1-L160)
- [lib/ash_desk_web/components/core_components.ex:1-200](file://lib/ash_desk_web/components/core_components.ex#L1-L200)
- [lib/ash_desk_web/controllers/error_json.ex:1-21](file://lib/ash_desk_web/controllers/error_json.ex#L1-L21)

## Adding Domain Resources, JSON:API Actions, LiveViews, and Tests

### Domain resource additions

Ash resources live under their domain namespace. The existing booking resource shows the expected structure:

- Resource declaration with `use Ash.Resource`.
- Domain linkage.
- Data layer configuration.
- Extension declarations such as `AshStateMachine`, `AshJsonApi.Resource`, and `AshOban`.
- JSON:API type, base route, and named public actions.
- State machine transitions.
- Postgres table, custom statements, and exclusion constraints.
- Oban trigger configuration.
- Field and action policies.
- Public read, create, and patch actions.

When adding a field, action, policy, transition, state, route, validation, constraint, notifier, or Oban trigger, review the whole resource because ordering, exclusions, and generated assets depend on its declared shape.

### Public JSON:API actions

Public actions should be explicitly marked, described, filtered, and routed under the domain’s `json_api` block. The booking status action shows the public-read pattern: it is marked as a public status lookup and selects only the required fields.

The public action set also feeds a deterministic generator. Adding or removing an action can affect `agent-manifest.json`, `actions.js`, `links.json`, OpenAPI metadata, bridge assets, and static linking files.

### LiveView additions

New interactive screens belong under `lib/ash_desk_web/live/`. Every new LiveView template should:

1. Render inside `<Layouts.app flash={@flash} ...>`.
2. Use `<.input>` for supported form controls.
3. Use `<.icon>` for icon rendering.
4. Avoid `<.flash_group>` outside the layout module.
5. Put client-visible state changes behind events or broadcasts.
6. Keep presentation helpers private in the same module unless another component clearly owns them.
7. Register routes appropriately, ensuring authentication scopes and assigns are passed when `current_scope` is required.

### Test placement

Tests mirror library structure:

| Library location | Test location |
|---|---|
| `lib/ash_desk/domain/*.ex` | `test/ash_desk/*_test.exs` |
| `lib/ash_desk_web/live/*.ex` | `test/ash_desk_web/live/*_test.exs` |
| `lib/ash_desk_web/controllers/*.ex` | `test/ash_desk_web/controllers/*_test.exs` |
| `lib/ash_desk_web/*.ex` | `test/ash_desk_web/*_test.exs` |
| Generator logic | `test/ash_desk_web/agentic_generator_test.exs` |

Database-dependent tests should use `AshDesk.DataCase`. Web tests should generally use `AshDeskWeb.ConnCase`. Tests requiring Oban schedulers or workers should combine the appropriate `use` directives and disable concurrency when shared scheduler state could collide.

`DataCase` starts the SQL sandbox, imports repository and Ecto helpers, and exposes an `errors_on/1` helper for normalized changeset error inspection.

### Suggested workflow for a new feature

```mermaid
sequenceDiagram
    participant Dev as "Contributor"
    participant Domain as "Booking Domain Resource"
    participant LiveView as "LiveView or Controller"
    participant Router as "Phoenix Router"
    participant Test as "Test Suite"
    participant Build as "mix precommit"

    Dev->>Domain: "Add fields, actions, policies, or transitions"
    Dev->>LiveView: "Add template, event handlers, and displays"
    Dev->>Router: "Register route and pipeline"
    Dev->>Test: "Add tests alongside changed code"
    Dev->>Build: "mix precommit"
    Build-->>Dev: "Warnings, formatting, and test results"
    Dev->>Dev: "Fix issues until all steps succeed"
    Build-->>Dev: "Ready to open pull request"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/booking.ex:1-150](file://lib/ash_desk/booking_domain/booking.ex#L1-L150)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [test/support/data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)
- [mix.exs:110-138](file://mix.exs#L110-L138)

**Section sources**
- [lib/ash_desk/booking_domain/booking.ex:1-150](file://lib/ash_desk/booking_domain/booking.ex#L1-L150)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [test/support/data_case.ex:1-58](file://test/support/data_case.ex#L1-L58)

## Generated Assets and Generator Regeneration

The project includes a deterministic generator that reads the Ash domain and derives public agentic assets. Its documented purpose is to produce byte-identical outputs for stable diffs and reproducible deployments.

Files derived from domain and action metadata include:

- Agent manifest
- HOCON network configuration
- Network JSON
- Links JSON
- Generated actions JavaScript
- MCP manifest
- Namespace deployment manifests
- Agent facts card
- Bridge HTML and bridge manifests

### When regeneration matters

Regenerate and commit regenerated assets when:

- A resource declares a new public action.
- A public action gains or loses arguments.
- Public attribute exposure changes.
- JSON:API route names or base routes change.
- OpenAPI metadata depends on the published interface.
- Static linking or bridge files must reflect updated capability descriptions.

### Verification expectation

Treat regenerated files as part of the contract. Their contents should be checked into version control after regeneration, because they describe the public interface that external agents and clients consume. Determinism is intentionally enforced by reading structured domain inputs and encoding outputs consistently.

```mermaid
graph TB
    Domain["Ash Domain Declarations"] --> Generator["Agentic Generator<br/>lib/ash_desk/agentic_web/generator.ex"]
    Actions["Public Actions and Arguments"] --> Generator
    Domains["BookingDomain Resources"] --> Generator
    Generator --> Manifest["agent-manifest.json"]
    Generator --> Hocon["ash_desk.hocon"]
    Generator --> Network["ash_desk.network.json"]
    Generator --> ActionsJS["actions.js"]
    Generator --> MCP["agent-mcp.json"]
    Generator --> WellKnown[".well-known and bridge artifacts"]
    Generator --> Links["links.json"]
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:1-80](file://lib/ash_desk/agentic_web/generator.ex#L1-L80)
- [lib/ash_desk/booking_domain/booking.ex:1-150](file://lib/ash_desk/booking_domain/booking.ex#L1-L150)

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-80](file://lib/ash_desk/agentic_web/generator.ex#L1-L80)

## Troubleshooting Common Issues

| Symptom | Likely cause | Resolution |
|---|---|---|
| `mix precommit` stops at `compile --warnings-as-errors` | Compiler warnings still exist | Read the first failing warning and fix it before running the alias again |
| `deps.unlock --unused` reports removed dependencies | An unused dependency remains | Verify whether the code truly needs it, then remove or adjust configuration |
| `mix format` changes many files | Files were edited outside the formatter input paths | Move or rename files under supported locations and rerun formatting |
| `Mix.MissingExtensionError` appears | An extension is added but not registered | Add the extension to the resource and run migration/setup as required |
| Missing `current_scope` error | Route is missing a proper `live_session` or layout receives missing assigns | Move route into the correct scope and pass required assigns to `<Layouts.app>` |
| Flash message never appears | `<.flash_group>` was called outside the layout module | Move flash rendering into `Layouts.flash_group` |
| Icon does not render | Heroicons module was called directly instead of `<.icon>` | Replace direct module invocation with the core `<.icon>` component |
| Input has missing default style | Custom class replaced inherited defaults | Add complete styling when overriding `<.input>` classes |
| Static bundle fails to load | External script or link tag exists in layout | Move dependency import into `assets/js/app.js` or `assets/css/app.css` |
| Tailwind class disappears | Class was not collected or raw `@apply` was used | Use allowed Tailwind syntax and ensure `@source` entries cover the path |
| Action cannot be found in JSON:API | Action was not declared in the resource `json_api` block | Declare the action with required metadata and verify route visibility |
| Duplicate or overlapping bookings succeed unexpectedly | Exclusion constraint is missing or migration did not run | Check Postgres custom statements and migrations |
| Oban expiration does not run | Trigger, scheduler, worker, or test sandbox is not properly configured | Use the appropriate Oban test helpers and ensure async constraints |
| Generator output differs between runs | Non-deterministic input or order | Confirm domain inputs and encoded outputs are stable |

**Section sources**
- [AGENTS.md:1-181](file://AGENTS.md#L1-L181)
- [mix.exs:110-138](file://mix.exs#L110-L138)
- [.formatter.exs:1-18](file://.formatter.exs#L1-L18)
- [lib/ash_desk_web/components/layouts.ex:1-160](file://lib/ash_desk_web/components/layouts.ex#L1-L160)
- [lib/ash_desk_web/components/core_components.ex:1-200](file://lib/ash_desk_web/components/core_components.ex#L1-L200)
- [assets/css/app.css:1-105](file://assets/css/app.css#L1-L105)
- [assets/js/app.js:1-83](file://assets/js/app.js#L1-L83)
- [lib/ash_desk/booking_domain/booking.ex:1-150](file://lib/ash_desk/booking_domain/booking.ex#L1-L150)

## Conclusion

Contribution quality for AshDesk depends less on individual style preferences and more on shared constraints. Before submitting, always run `mix precommit`. Respect the Phoenix v1.8 template wrapper, flash group, icon, and input rules. Keep Tailwind imports, asset bundles, and daisyUI usage aligned with the mandated setup. Follow the Elixir rules for pattern matching, `{:ok, :error}` tuples, `with` chains, guard clauses, predicate names, structs, keyword options, and idiomatic enumerables.

Treat `.formatter.exs` as the formatting authority. Use the available Mix aliases for setup, databases, assets, testing, and precommit verification. Place domain resources under their domain, expose JSON:API actions deliberately, connect them to the right routes, and place tests beside the affected code. When a domain contract changes, regenerate the generator artifacts and commit their deterministic output.

Following these rules reduces surprises for reviewers, keeps CI-like checks fast, and keeps the public agentic interface stable.