# Agent Static Assets & Bridge

<cite>
**Referenced Files in This Document**
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [universal-bridge.js](file://priv/static/universal-bridge.js)
- [actions.js](file://priv/static/actions.js)
- [agent-manifest.json](file://priv/static/agent-manifest.json)
- [agent-mcp.json](file://priv/static/agent-mcp.json)
- [ash_desk.hocon](file://priv/static/ash_desk.hocon)
- [ash_desk.network.json](file://priv/static/ash_desk.network.json)
- [links.json](file://priv/static/links.json)
- [agent-facts.json](file://priv/static/.well-known/agent-facts.json)
- [action-bridge.html](file://priv/static/bridge/action-bridge.html)
- [mime-static-json.md](file://docs/mime-static-json.md)
- [universal-bridge.md](file://docs/universal-bridge.md)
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
9. [Versioning and Change Implications](#versioning-and-change-implications)
10. [Conclusion](#conclusion)

## Introduction
This document describes the static assets served from `priv/static/` that agents, browser runtimes, MCP clients, and host pages consume. The generator derives these artifacts from the compiled Ash domain, public resource actions, public attributes, arguments, and JSON:API routes. Agents use the manifest and tool metadata to discover tools, describe them, choose network descriptors, and load actions. Browser runtimes use the manifest and action module to register executable tools with the Cognizant runtime or Chrome WebMCP when available.

Key responsibilities are split as follows:
- Phoenix serves the generated files directly through `Plug.Static`. There is no Phoenix controller for these endpoints.
- `AshDesk.AgenticWeb.Generator.files/0` produces deterministic, ordered JSON and JavaScript assets.
- `Mix.Tasks.AshAgenticWeb.Gen --check` enforces bit-for-bit generation so stale artifacts fail CI.
- `AshDeskWeb.Plugs.AgenticCors` adds CORS preflight support only for the published discovery and loading endpoints.

The primary browser bootstrap sequence is: fetch `/agent-manifest.json`, resolve `actions.module`, load `actions.js`, call its `registerActions(registry)` function, obtain registered definitions, and finally invoke a tool such as `search_facilities` or `submit_offer`.

**Section sources**
- [generator.ex:1-100](file://lib/ash_desk/agentic_web/generator.ex#L1-L100)
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)
- [universal-bridge.js:1-30](file://priv/static/universal-bridge.js#L1-L30)
- [universal-bridge.md:1-30](file://docs/universal-bridge.md#L1-L30)

## Project Structure
The relevant server-side code lives under `lib/ash_desk/agentic_web/`, `lib/mix/tasks/`, and `lib/ash_desk_web/plugs/`. The generated public artifacts live under `priv/static/`, including `agent-manifest.json`, `actions.js`, `agent-mcp.json`, `ash_desk.hocon`, `ash_desk.network.json`, `links.json`, `.well-known/agent-facts.json`, `universal-bridge.js`, and the bridge shell at `bridge/action-bridge.html`.

```mermaid
graph TB
    Generator["Generator.files/0"]
    Ordered["OrderedJson.encode"]
    MixTask["Mix.Tasks.AshAgenticWeb.Gen"]
    Endpoint["Endpoint | Plug.Static"]
    Cors["AgenticCors plug"]
    ActionsJS["actions.js"]
    Manifest["agent-manifest.json"]
    Facts[".well-known/agent-facts.json"]
    MCP["agent-mcp.json"]
    HOCON["ash_desk.hocon"]
    Network["ash_desk.network.json"]
    Links["links.json"]
    Bridge["bridge/action-bridge.html"]
    UniversalBridge["universal-bridge.js"]

    MixTask --> Generator
    Generator --> Ordered
    Generator --> Manifest
    Generator --> ActionsJS
    Generator --> MCP
    Generator --> HOCON
    Generator --> Network
    Generator --> Links
    Generator --> Facts
    Generator --> Bridge
    Endpoint --> ActionsJS
    Endpoint --> Manifest
    Endpoint --> Facts
    Endpoint --> MCP
    Endpoint --> HOCON
    Endpoint --> Network
    Endpoint --> Links
    Endpoint --> Bridge
    Endpoint --> UniversalBridge
    Cors --> Endpoint
```

**Diagram sources**
- [generator.ex:60-100](file://lib/ash_desk/agentic_web/generator.ex#L60-L100)
- [ordered_json.ex:20-40](file://lib/ash_desk/agentic_web/ordered_json.ex#L20-L40)
- [ash_agentic_web.gen.ex:20-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L52)
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

**Section sources**
- [generator.ex:60-100](file://lib/ash_desk/agentic_web/generator.ex#L60-L100)
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)
- [router.ex:1-38](file://lib/ash_desk_web/router.ex#L1-L38)

## Core Components

### Deterministic JSON encoding
`AshDesk.AgenticWeb.OrderedJson` represents objects as tuples carrying key-value lists and serializes them in insertion order. It formats output like `JSON.stringify(value, null, 2)` and appends a trailing newline. This design guarantees identical byte output across Phoenix runs, which is required by deterministic drift detection.

The encoder handles strings, integers, floats, booleans, `nil`, arrays, and nested ordered objects. Escape sequences for quotes, backslashes, whitespace, and characters below `0x20` are written consistently. Any change to formatting, escaping, insertion order, or line endings can make previously stable files fail the check task.

**Section sources**
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)

### Asset generator contract
`files(_opts \\\\ [])` computes the complete asset set and returns relative path-to-content pairs. Its inputs include:
- Facility resources with a public `listed_hourly_rate` attribute.
- Resources exposing the public actions used by the five agent tools.
- Public attribute names and argument names.
- JSON:API route definitions.

Generated outputs include:
| Asset | Path from `priv/static` | Producer | Consumers |
|---|---:|---|---|
| Agent manifest | `agent-manifest.json` | `files/0` via `manifest_definition(tools)` | Bridges, agents, fact parser |
| Action registry | `actions.js` | `actions_javascript(tools)` | Manifest loader, Cognizant runtime, WebMCP |
| MCP descriptor | `agent-mcp.json` | `files/0` via `agent_mcp()` | MCP proxy discovery |
| HOCON config artifact | `ash_desk.hocon` | `files/0` via `hocon_source(network_json)` | Build pipeline and reference loaders |
| Network topology | `ash_desk.network.json` | `files/0` via `network_definition(tools)` | Network-aware agent hosts |
| Link index | `links.json` | `files/0` via `links_json()` | Link discovery |
| Agent facts card | `.well-known/agent-facts.json` | `files/0` via `agent_facts(tools)` | NANDA-style agents and capability scanners |
| Bridge shell | `bridge/action-bridge.html` | `files/0` via `bridge_html()` | Cross-origin framing agents |
| Bridge manifest | `bridge/agent-manifest.json` | `files/0` via `bridge_manifest()` | Bridge frame loader |

`write!(opts)` creates directories under `priv/static` and writes each file. `check(opts)` compares every fresh encoded artifact against the corresponding on-disk file. Only byte inequality produces a list of stale relative paths.

```mermaid
flowchart TD
    Start(["Generator.files/0"]) --> Tools["Compute tool_definitions()"]
    Tools --> Network["Encode ash_desk.network.json"]
    Tools --> Manifest["Encode agent-manifest.json"]
    Tools --> Actions["Render actions.js"]
    Tools --> MCP["Encode agent-mcp.json"]
    Network --> Hocon["Render ash_desk.hocon"]
    Tools --> Links["Render links.json"]
    Tools --> Facts["Encode .well-known/agent-facts.json"]
    Tools --> BridgeShell["Render bridge/action-bridge.html"]
    Tools --> BridgeManifest["Encode bridge/agent-manifest.json"]
    Manifest --> Return(["Return {path, content} pairs"])
    Hocon --> Return
    Actions --> Return
    MCP --> Return
    Links --> Return
    Facts --> Return
    BridgeShell --> Return
    BridgeManifest --> Return
```

**Diagram sources**
- [generator.ex:60-100](file://lib/ash_desk/agentic_web/generator.ex#L60-L100)

**Section sources**
- [generator.ex:60-100](file://lib/ash_desk/agentic_web/generator.ex#L60-L100)
- [generator.ex:100-200](file://lib/ash_desk/agentic_web/generator.ex#L100-L200)

### Generation CLI and check mode
`Mix.Tasks.AshAgenticWeb.Gen` compiles the application first, then either calls `Generator.write!()` or `Generator.check()`. The `--check` flag does not write anything; it fails if any file on disk differs from freshly generated content. The error message includes the stale relative paths and instructs the caller to regenerate the assets.

CI should prefer `mix ash_agentic_web.gen --check` after changes to the Ash domain, actions, attributes, arguments, or JSON:API routes. Direct edits to generated files will not persist meaningfully unless the generator also produces identical output.

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Architecture Overview
The Phoenix endpoint registers `AgenticCors` before `Plug.Static`. Every request passes through the CORS plug. If the path matches one of the public asset patterns, the plug attaches permissive cross-origin headers. `OPTIONS` requests for those paths return `204` without touching response bodies. Non-matching paths, including `/api/*` and the site root, pass through unchanged.

Phoenix serves files from `priv/static` through `Plug.Static`. These endpoints are not defined in `AshDeskWeb.Router`; they are handled by Phoenix's static file serving machinery.

```mermaid
sequenceDiagram
    participant Client as "Agent or browser"
    participant Endpoint as "Phoenix Endpoint"
    participant Cors as "AgenticCors"
    participant Static as "Plug.Static"
    participant File as "priv/static asset"

    Client->>Endpoint: "HTTP GET /agent-manifest.json"
    Endpoint->>Cors: "Apply AgenticCors"
    Cors->>Cors: "Match agentic_path?"
    Cors-->>Static: "Put Access-Control-Allow-Origin"
    Static->>File: "Read agent-manifest.json"
    File-->>Client: "application/json + optional preflight headers"
```

**Diagram sources**
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

**Section sources**
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)
- [router.ex:1-38](file://lib/ash_desk_web/router.ex#L1-L38)

## Detailed Component Analysis

### HTTP path catalog

| Request path | Media type | Producer | Schema overview | Consumers | Notes |
|---:|---|---|---|---|---|
| `/agent-manifest.json` | `application/json` | `Generator.files/0` | Brand, networks array, LLM router and deployment flags, linking section, and `actions.version`, `module`, `agentTools`, `toolMetadata`, plus input schemas. | Bridge, agents, MCP consumers, hosting scripts | Base URL for `actions.module` and `bridge.action-bridge.html`. Re-resolving is required when hashes or module paths change. |
| `/actions.js` | `application/javascript` | `Generator.actions_javascript(tools)` | Exports `registerActions(registry)`, defines same-origin JSON:API callers, anonymous caller ID handling, facility search, booking status, offer submission, confirm, and cancel. | Manifest loader, universal bridge, runtime registries | Reads read-only data from `/api/facilities` and related JSON:API routes. Irreversible actions rely on the host to prevent accidental execution. |
| `/agent-mcp.json` | `application/json` | `Generator.files/0` | Protocol identifier, network name, front man, availability flag, and static-bundle reason. | MCP facade probe | Marks the bundle as static and not self-service as an MCP host. |
| `/ash_desk.hocon` | Configuration artifact, typically served as text or configuration source | `Generator.files/0` | Metadata, model name, step budget, Cruse schema version, replacement strings, grounding rules, result rules, UI rendering rules, and multi-specialist tools pointing to `website_*` toolbox keys. | Reference build pipelines and model orchestrators | Editing this file directly does not affect runtime until regenerated. |
| `/ash_desk.network.json` | `application/json` | `Generator.files/0` | Identical structure to `ash_desk.hocon` but serialized as JSON using `OrderedJson`. | Network-aware agents and link resolvers | Drift is detected as an ordinary file diff. |
| `/links.json` | `application/json` | `Generator.links_json()` | Version `1` and a `networks` object keyed by network name. | Link discovery | Keeps exported aliases stable and separate from the full network descriptor. |
| `/.well-known/agent-facts.json` | `application/json` | `Generator.agent_facts(tools)` | NANDA-style card with schema, version, provider info, `agent_network` references, and duplicated `capabilities` and `tools` entries including method, path, effect, and `inputSchema`. | Capability scanners and external agents | Mirrors `agent-manifest.json` tool metadata while conforming to a card-shaped top level. |
| `/universal-bridge.js` | `application/javascript` | Checked-in static artifact | Loads manifest, imports action module, collects definitions, wraps irreversible actions, and registers into a Cognizant registry and/or `navigator.modelContext`. | Pages, bridges, browsers, automated hosts | Zero-dependency module. Auto-init can be disabled before import. |
| `/bridge/action-bridge.html` | `text/html` | `Generator.bridge_html()` | Minimal HTML page referencing `../runtime/action-bridge.js` as an ES module and marking itself non-indexable. | Framing agents | Must remain frameable. Its own folder contains a small bridge manifest naming local actions. |

**Section sources**
- [agent-manifest.json:1-60](file://priv/static/agent-manifest.json#L1-L60)
- [actions.js:1-50](file://priv/static/actions.js#L1-L50)
- [agent-mcp.json:1-7](file://priv/static/agent-mcp.json#L1-L7)
- [ash_desk.hocon:1-20](file://priv/static/ash_desk.hocon#L1-L20)
- [ash_desk.network.json:1-20](file://priv/static/ash_desk.network.json#L1-L20)
- [links.json:1-6](file://priv/static/links.json#L1-L6)
- [agent-facts.json:1-30](file://priv/static/.well-known/agent-facts.json#L1-L30)
- [action-bridge.html:1-18](file://priv/static/bridge/action-bridge.html#L1-L18)

### Tool surface and implementation contract
The generator exposes exactly five browser-facing tools:
1. `search_facilities`
2. `booking_status`
3. `submit_offer`
4. `confirm_booking`
5. `cancel_booking`

They appear both in `agent-manifest.json.actions.agentTools` and as entries in `ash_desk.hocon` and `ash_desk.network.json` under dedicated specialist tools and `website_*` toolbox registrations. `actions.js` implements the same contracts as same-origin JSON:API callers rather than generic remote proxies.

For example, `search_facilities`:
- Fetches `/api/facilities` with `Accept: application/vnd.api+json`.
- Maps returned document rows to `{ id, name, category, required_tier, capacity, listed_hourly_rate, cancellation_policy, cancellation_premium }`.
- Applies case-insensitive filtering over name or category when `args.q` is present.

`booking_status`:
- Calls `/api/bookings/:id/status`.
- Treats a `404` response as `{ ok: false, reason: "booking_not_found" }`.
- Returns status and expiry when the read succeeds.
- Throws on transport or server errors so the runtime treats the outcome as unknown instead of silently retrying.

Offer and transition helpers:
- Read state before writing where possible.
- Map JSON:API client responses to `ok`, `reason`, `errors`, and payload-derived result fields.
- Throw for responses with status codes at or above `500`.

`universal-bridge.js`:
- Resolves `./agent-manifest.json` unless explicitly overridden.
- Requires `actions.version === 1`.
- Requires the action module to export `registerActions(registry)`.
- Wraps each definition with a validated `name`, `description`, `execute`, and object `inputSchema`.
- Infers `effect` from `definition.effect` or `actions.toolMetadata[name]`, defaulting `irreversible` accordingly.
- Confirms irreversible actions through `options.confirm`, then `window.confirm`, and returns `{ ok: false, reason: "confirmation_unavailable" }` when confirmation is impossible.
- Registers into an explicit Cognizant registry, then falls back to `__nsweb.engine.actions` and optionally `navigator.modelContext`.

```mermaid
sequenceDiagram
    participant Host as "Host page"
    participant Bridge as "universal-bridge.js"
    participant Manifest as "agent-manifest.json"
    participant Actions as "actions.js"
    participant Runtime as "Cognizant registry or webmcp"

    Host->>Bridge: "load /universal-bridge.js"
    Bridge->>Manifest: "fetch manifest"
    Manifest-->>Bridge: "{ actions.version, actions.module, ... }"
    Bridge->>Actions: "import(module)"
    Actions-->>Bridge: "exports.registerActions(registry)"
    Bridge->>Actions: "collect definitions"
    Bridge->>Runtime: "register tools"
    Host->>Runtime: "call tool(name, args)"
    Runtime->>Actions: "execute(args, context)"
    Actions->>Actions: "same-origin API call"
    Actions-->>Runtime: "result object"
```

**Diagram sources**
- [universal-bridge.js:30-180](file://priv/static/universal-bridge.js#L30-L180)
- [actions.js:50-220](file://priv/static/actions.js#L50-L220)

**Section sources**
- [actions.js:50-220](file://priv/static/actions.js#L50-L220)
- [universal-bridge.js:30-180](file://priv/static/universal-bridge.js#L30-L180)
- [universal-bridge.md:30-119](file://docs/universal-bridge.md#L30-L119)

### MIME types and static delivery
Historical configuration mapped the `json` extension globally to `application/vnd.api+json`, which caused ordinary static JSON assets to carry the JSON:API vendor media type. The documented behavior now uses:
- `application/json` for static `.json` files served by `Plug.Static`.
- `application/vnd.api+json` retained for API content negotiation.
- API controllers setting their content type explicitly.

Agents downloading `.well-known/agent-facts.json` or `/agent-manifest.json` should therefore accept `application/json`. API callers requesting facilities still expect `application/vnd.api+json` from Phoenix endpoints.

**Section sources**
- [mime-static-json.md:1-19](file://docs/mime-static-json.md#L1-L19)
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)

### CORS allowlist
`AgenticCors.call/2` allows the following exact paths:
- `/agent-manifest.json`
- `/links.json`
- `/actions.js`
- `/agent-mcp.json`
- `/universal-bridge.js`

It also allows any path matching `/<name>.network.json` and everything under `/.well-known/`. For matching paths, the plug sets `Access-Control-Allow-Origin: *`, responds to `OPTIONS` with allowed methods and headers, caches the preflight for `86400` seconds, and halts with `204`. Paths not matched are left untouched, so `/api/*` and other application paths do not automatically receive broad cross-origin headers.

This means a cross-origin agent hosted elsewhere can discover and load static assets, but actual JSON:API writes still depend on server-side CORS configuration for those API routes.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

## Dependency Analysis
Generation depends on the compiled Ash application because the generator introspects resources, public actions, public attributes, descriptions, and JSON:API routes. The mix task requires compilation before generating or checking. At runtime, consumer dependencies are:

- `/agent-manifest.json` → `actions.module` → `registerActions(registry)` → runtime registry.
- `bridge/action-bridge.html` → `../runtime/action-bridge.js`.
- `universal-bridge.js` → `/agent-manifest.json` → action module → runtime registry or `navigator.modelContext`.
- `ash_desk.hocon` and `ash_desk.network.json` share the same tool, instruction, and specialist graph produced by the same generator logic.
- `links.json` is lightweight metadata that must stay consistent with the current network name.

```mermaid
graph LR
    Domain["Compiled Ash domain"]
    Gen["Generator.files/0"]
    Manifest["agent-manifest.json"]
    Actions["actions.js"]
    Bridge["universal-bridge.js"]
    Net["ash_desk.network.json"]
    Hocon["ash_desk.hocon"]
    Facts[".well-known/agent-facts.json"]
    Registry["Runtime action registry"]

    Domain --> Gen
    Gen --> Manifest
    Gen --> Actions
    Gen --> Net
    Gen --> Hocon
    Gen --> Facts
    Manifest --> Bridge
    Bridge --> Actions
    Bridge --> Registry
    Net --> Domain
    Hocon --> Domain
```

**Diagram sources**
- [generator.ex:60-100](file://lib/ash_desk/agentic_web/generator.ex#L60-L100)
- [universal-bridge.js:30-180](file://priv/static/universal-bridge.js#L30-L180)
- [actions.js:1-50](file://priv/static/actions.js#L1-L50)

**Section sources**
- [ash_agentic_web.gen.ex:20-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L52)
- [generator.ex:100-200](file://lib/ash_desk/agentic_web/generator.ex#L100-L200)

## Performance Considerations
- Generation is CPU-bound by domain introspection and JSON encoding, but its result is cached by the build process during normal development builds.
- Static delivery uses Phoenix `Plug.Static`, with gzip enabled when code reloading is disabled, so production deployments can serve compressed artifacts.
- The bridge avoids heavy initialization until the manifest and action module are loaded.
- Irreversible actions introduce a user interaction branch only when confirmation is requested; reads execute directly.
- Drift detection performs one file read per generated asset and compares binary contents. On a typical deploy, this is fast but should remain part of post-build validation rather than repeated mid-request work.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### `GET /agent-manifest.json` returns 404
Likely causes:
- `mix ash_agentic_web.gen` was never run, so `priv/static/agent-manifest.json` is missing.
- Deployment skipped asset regeneration or deployed a previous release snapshot.
- The static root configuration changed so Phoenix no longer looks under `priv/static`.
- A reverse proxy rewrites `/agent-manifest.json` away from Phoenix's static handler.

Resolution:
1. Run `mix compile`.
2. Regenerate with `mix ash_agentic_web.gen`.
3. Verify the file exists at `priv/static/agent-manifest.json`.
4. Redeploy without deleting `priv/static` or exclude it from ignored artifacts.

**Section sources**
- [ash_agentic_web.gen.ex:30-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L30-L52)
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)

### Stale assets fail CI with `mix ash_agentic_web.gen --check`
Drift is reported as a comma-separated list of relative paths. Common triggers:
- Manual edits to generated JSON or JavaScript.
- A different platform converting line endings.
- A dependency updating ordering inside maps or arrays.
- Changes to descriptions, sample queries, or tool metadata not reflected by a fresh generator run.

Resolution:
1. Restore the original checked-in file if manual edits were accidental.
2. Update the generator or domain description rather than editing generated output.
3. Regenerate with `mix ash_agentic_web.gen`.
4. Commit the regenerated files and re-run CI.

**Section sources**
- [ordered_json.ex:1-30](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L30)
- [ash_agentic_web.gen.ex:42-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L42-L52)

### Content-Type mismatch for static JSON
If a browser or agent reports `application/vnd.api+json` for a static JSON file, the environment may use older global MIME mapping. Under the documented configuration:
- Static `.json` files are served as `application/json`.
- API responses keep `application/vnd.api+json`.

Verify:
- The request goes through `Plug.Static` for static assets.
- No middleware or CDN is rewriting or caching content types incorrectly.
- API calls explicitly set the JSON:API content type.

**Section sources**
- [mime-static-json.md:1-19](file://docs/mime-static-json.md#L1-L19)
- [endpoint.ex:23-31](file://lib/ash_desk_web/endpoint.ex#L23-L31)

### Pre-flight failures for cross-origin agents
If a cross-origin origin cannot resolve tools from `/agent-manifest.json` or `/universal-bridge.js`, check:
- Whether the path is in the CORS allowlist.
- Whether the server sends the expected `Access-Control-Allow-Origin` header.
- Whether `OPTIONS` receives `204` and the allowed methods and headers.

Paths outside the allowlist, such as `/api/*`, intentionally receive no permissive headers from `AgenticCors`.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

### Action loads but calling a tool throws
In `actions.js`, JSON parsing failures become plain payloads, while HTTP failures below `500` return structured `ok:false` results. Responses at or above `500` throw so the runtime treats the outcome as unknown instead of retrying blindly. In `universal-bridge.js`, missing `actions.version`, absent `actions.module`, or a module that does not export `registerActions(registry)` raises immediately during registration.

Troubleshoot by verifying:
- The agent manifest is reachable and parses.
- `actions.version` equals `1`.
- The action module exports `registerActions`.
- The referenced action ends points exist in the deployed API layer.

**Section sources**
- [actions.js:50-220](file://priv/static/actions.js#L50-L220)
- [universal-bridge.js:30-120](file://priv/static/universal-bridge.js#L30-L120)

## Versioning and Change Implications
Regenerating assets changes their contents and, depending on hosting strategy, their URLs, fingerprints, or hashes. Important implications:

- `/agent-manifest.json` acts as the single entry point for actions and bridge location. Changing `actions.module`, tool names, `inputSchemas`, `toolMetadata`, or network identifiers forces clients to re-resolve their tool map.
- `actions.js` may rename or renumber helper functions. However, the public contract is the exported `registerActions(registry)` function and the manifest’s `agentTools` list.
- `ash_desk.hocon` and `ash_desk.network.json` always reflect the same tool graph and specialist instructions. They are derived deterministically, so regeneration keeps them synchronized.
- `/.well-known/agent-facts.json` mirrors capabilities and input schemas. External agents scanning facts must tolerate schema versions, although its top-level version currently remains `1.0`.
- `links.json` stores network aliases. Adding or renaming the `ash_desk` alias may require link-aware clients to refresh their cache.
- `bridge/action-bridge.html` and its embedded reference to `../runtime/action-bridge.js` assume the bridge frame can access the runtime directory.

Recommended change process:
1. Modify the generator, domain metadata, or resource action documentation.
2. Run `mix ash_agentic_web.gen`.
3. Run `mix ash_agentic_web.gen --check` to confirm bit-for-bit stability.
4. Review diffs in the hocon/network files and `agent-mcp.json` for behavioral effects.
5. Redeploy and force clients to re-fetch the manifest.

```mermaid
stateDiagram-v2
    [*] --> CommittedGenerated : "Checked in after mix ash_agentic_web.gen"
    CommittedGenerated --> DryRun : "mix ash_agentic_web.gen --check"
    DryRun --> CommittedGenerated : "no drift"
    DryRun --> ModifiedAsset : "drift detected"
    ModifiedAsset --> Regenerate : "mix ash_agentic_web.gen"
    Regenerate --> CommittedGenerated : "commit updated artifact"
    CommittedGenerated --> Deployed : "build and publish"
    Deployed --> Regenerate : "domain or generator changes"
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L52)

[No sources needed since this section summarizes conceptual versioning workflow]

## Conclusion
These static assets are the contract between the Phoenix backend and the browser-based agentic ecosystem. The generator is the authoritative producer; Phoenix serves the resulting files directly; the manifest guides loading and registration; `actions.js` connects agents to same-origin JSON:API endpoints; and the CORS plug restricts broad preflight headers to discovery and loading paths only. Teams should treat `priv/static` under this namespace as generated artifacts protected by deterministic JSON encoding and CI check mode. When the Ash domain or action surface changes, regenerate, validate, review diffs, redeploy, and let clients re-resolve the manifest.

[No sources needed since this section summarizes without analyzing specific files]