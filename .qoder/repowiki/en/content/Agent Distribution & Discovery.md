# Agent Distribution & Discovery

<cite>
**Referenced Files in This Document**
- [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web.ex](file://lib/ash_desk_web.ex)
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [priv/static/.well-known/agent-facts.json](file://priv/static/.well-known/agent-facts.json)
- [priv/static/.well-known/nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)
- [priv/static/.well-known/nsdeploy-agent.json](file://priv/static/.well-known/nsdeploy-agent.json)
- [priv/static/agent-manifest.json](file://priv/static/agent-manifest.json)
- [priv/static/agent-mcp.json](file://priv/static/agent-mcp.json)
- [priv/static/links.json](file://priv/static/links.json)
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [mix.exs](file://mix.exs)
- [test/ash_desk_web/discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
- [test/ash_desk_web/agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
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

Agent Distribution & Discovery is the surface through which browser agents, MCP clients, and other automated consumers locate the AshDesk tool registry and its network metadata before calling application endpoints. The deployed site serves four complementary discovery mechanisms:

- Static manifest files describing the agent brand, tools, deployment mode, and linked resources.
- Network link documents that point another agent or a local frontend at this network.
- A Markdown search endpoint under `.well-known/search` that exposes public facility details as a machine-readable listing.
- A human-facing `/llms.txt` index that re-discovering agents back to every discovery artifact.

Discovery must be safe by default: only a small allowlist receives `Access-Control-Allow-Origin: *`, no private pricing thresholds or caller identifiers reach static output, and all generated artifacts remain byte-identical so a deployed bundle can be validated against fresh generator output.

## Project Structure

Agent distribution spans three layers:

| Layer | Responsibility | Representative files |
|---|---|---|
| Generator | Produces deterministic JSON and JavaScript from compiled Ash modules | [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex) |
| Static bundle | Holds hand-checked defaults and generated outputs served over HTTP | [priv/static/agent-manifest.json](file://priv/static/agent-manifest.json), [priv/static/links.json](file://priv/static/links.json), [priv/static/agent-mcp.json](file://priv/static/agent-mcp.json) |
| Request stack | Registers discovered paths with Phoenix and adds permissive CORS headers for the allowed subset | [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex), [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex), [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex) |
| Dynamic discovery | Reads public facility data without exposing internal pricing fields | [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex) |
| Contract tests | Verify routing, response headers, asset presence, CORS scope, metadata alignment, and private-field exclusion | [test/ash_desk_web/agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs), [test/ash_desk_web/discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs) |

The generator declares its full file set first, then derives each document from the same domain introspection result. That contract is what makes `agent-manifest.json`, `ash_desk.network.json`, `links.json`, `actions.js`, `agent-mcp.json`, the `.well-known/*` artifacts, and the bridge files stay synchronized across builds.

```mermaid
graph TB
    Generator["Generator<br/>Derives assets from compiled Ash"] --> Manifest["agent-manifest.json"]
    Generator --> Links["links.json"]
    Generator --> McpDescriptor["agent-mcp.json"]
    Generator --> FactsCard[".well-known/agent-facts.json"]
    Generator --> LinkConfig[".well-known/nsdeploy.json"]
    Generator --> AgentMcp[".well-known/nsdeploy-agent.json"]
    Generator --> NetworkJson["ash_desk.network.json"]

    Router["Router<br/>/:api and root routes"] --> Api["API pipeline"]
    Router --> Search[".well-known/search"]
    Router --> LlmsTxt["/llms.txt"]

    Endpoint["Endpoint<br/>StaticPlug + AgenticCors"] --> Assets["priv/static"]
    Endpoint --> Cors["AgenticCors plug"]
    Cors --> AssetPaths["Allowed agentic asset paths"]

    Assets --> Manifest
    Assets --> Links
    Assets --> McpDescriptor
    Assets --> FactsCard
    Assets --> SearchFile[".well-known/*"]
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:53-91](file://lib/ash_desk/agentic_web/generator.ex#L53-L91)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/endpoint.ex:20-31](file://lib/ash_desk_web/endpoint.ex#L20-L31)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-91](file://lib/ash_desk/agentic_web/generator.ex#L1-L91)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/endpoint.ex:20-31](file://lib/ash_desk_web/endpoint.ex#L20-L31)

## Core Components

### Generated distribution artifacts

The published `agent-manifest.json` identifies the agent as `AshDesk Assistant`, points at the `ash_desk` network, lists sample queries, declares a closed peer policy suitable for a static site, records the `nsdeploy-agent-mcp/v1` descriptor as unavailable without an application host, and maps five browser tools to their API paths. It also declares `direct_mcp_requires_cors: true` because agent-runners may call the public MCP-related endpoints directly.

The `tools` and `toolMetadata` arrays describe read-only browsing plus three irreversible booking actions. Their method and path fields must agree with both the actual API routes and the NANDA facts card.

| Artifact | Served role | Produced or committed by |
|---|---|---|
| `agent-manifest.json` | Agent brand, tools, action descriptors, MCP descriptor, link configuration, and deployment metadata | Generator and kept in sync by tests |
| `ash_desk.network.json` | Network topology referenced by the manifest’s `hocon` entry | Generator |
| `links.json` | Declares the `ash_desk` network alias used by cross-network link resolution | Generator and tests assert minimal shape |
| `agent-mcp.json` | Public MCP protocol contract for external consumers | Generator and committed default |
| `.well-known/agent-facts.json` | NANDA Agent Facts Card enumerating tools, effects, input schemas, and discovery endpoints | Generator |
| `.well-known/nsdeploy.json` | `nsdeploy-link/v1` export for this site’s front-man network | Generator and committed default |
| `.well-known/nsdeploy-agent.json` | States whether a live MCP proxy facade is available; current static bundle marks it unavailable | Generator and committed default |

### Runtime discovery controller

The dynamic discovery endpoint reads facilities without an authenticated actor and selects only the explicitly declared public fields. Query normalization ignores non-string parameters, treats blanks as unfiltered searches, and filters case-insensitively over name, category, required tier, and cancellation policy. Results are sorted deterministically by lowercase name, original name, and identifier so output order does not change between runs.

Private reservation pricing—such as minimum acceptable rates or caller fingerprints—is never selected into the query response or rendered into the Markdown listing. The same privacy constraint is asserted by tests inspecting both response text and live anonymous reads.

```mermaid
flowchart TD
    Start["Request to /.well-known/search"] --> Normalize["Normalize q parameter"]
    Normalize --> ReadQuery{"q is present and non-empty?"}
    ReadQuery -->|"No"| PublicRead["Select public fields,<br/>read as anonymous actor"]
    ReadQuery -->|"Yes"| FilterByQ["Case-insensitive match<br/>against public text fields"]
    PublicRead --> Sort["Sort by lowercase name,<br/>original name, id"]
    FilterByQ --> Sort
    Sort --> Render{"Any facilities found?"}
    Render -->|"No"| EmptyResponse["Return Markdown notice<br/>with access-control-allow-origin"]
    Render -->|"Yes"| RenderFacilities["Render public fields<br/>and cancellation trade-offs"]
    RenderFacilities --> Response["text/markdown response"]
    EmptyResponse --> Response
```

**Diagram sources**
- [lib/ash_desk_web/controllers/discovery_controller.ex:28-43](file://lib/ash_desk_web/controllers/discovery_controller.ex#L28-L43)
- [lib/ash_desk_web/controllers/discovery_controller.ex:48-95](file://lib/ash_desk_web/controllers/discovery_controller.ex#L48-L95)
- [lib/ash_desk_web/controllers/discovery_controller.ex:100-131](file://lib/ash_desk_web/controllers/discovery_controller.ex#L100-L131)

### Static asset registration

Phoenix does not serve everything under `priv/static`. Instead, the endpoint uses the shared `static_paths()` helper and passes its result to both the asset server and verified route compilation. The include list contains:

- Build-generated client assets under `assets`.
- Fonts, images, favicon, and `robots.txt`.
- `runtime/`, `bridge/`, and `.well-known/`.
- The top-level agent manifest, network descriptor, links document, actions module, MCP descriptor, and universal bridge.

If a requested asset is absent, production leaves `raise_on_missing_only` disabled while development raises so developers immediately see stale or missing generated files rather than serving blank pages.

```mermaid
classDiagram
    class AshDeskWeb {
        +static_paths() list
        +verified_routes() quoted_ast
    }

    class Endpoint {
        +Plug.Static(at: "/", from: :ash_desk)
        +Plugs.AgenticCors
        +AshDeskWeb.Router
    }

    class Generator {
        +files(opts) list_of_files
        +write!(opts) written_paths
        +check(opts) ok_or_stale
    }

    Endpoint --> AshDeskWeb : "calls static_paths"
    Endpoint --> Generator : "consumes generated files"
    Generator --> StaticBundle : "writes priv/static artifacts"
```

**Diagram sources**
- [lib/ash_desk_web.ex:20-26](file://lib/ash_desk_web.ex#L20-L26)
- [lib/ash_desk_web.ex:99-116](file://lib/ash_desk_web.ex#L99-L116)
- [lib/ash_desk_web/endpoint.ex:20-31](file://lib/ash_desk_web/endpoint.ex#L20-L31)
- [lib/ash_desk/agentic_web/generator.ex:53-127](file://lib/ash_desk/agentic_web/generator.ex#L53-L127)

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-127](file://lib/ash_desk/agentic_web/generator.ex#L1-L127)
- [lib/ash_desk_web/ex:20-116](file://lib/ash_desk_web.ex#L20-L116)
- [lib/ash_desk_web/endpoint.ex:20-31](file://lib/ash_desk_web/endpoint.ex#L20-L31)
- [priv/static/agent-manifest.json:1-70](file://priv/static/agent-manifest.json#L1-L70)
- [priv/static/.well-known/agent-facts.json:1-40](file://priv/static/.well-known/agent-facts.json#L1-L40)

## Architecture Overview

```mermaid
sequenceDiagram
    participant Browser as "Browser or agent runtime"
    participant Endpoint as "Phoenix Endpoint"
    participant Cors as "AgenticCors plug"
    participant Static as "Plug.Static"
    participant Router as "Phoenix Router"
    participant Controller as "DiscoveryController"

    Browser->>Endpoint: GET /agent-manifest.json
    Endpoint->>Cors: Match request path
    Cors-->>Endpoint: Allow origin header
    Endpoint->>Static: Resolve priv/static/agent-manifest.json
    Static-->>Browser: 200 with agent manifest

    Browser->>Endpoint: OPTIONS /links.json
    Endpoint->>Cors: Preflight request
    Cors->>Cors: Check exact path or *.network.json or /.well-known/*
    Cors-->>Browser: 204 with allowed methods, headers, and cache age

    Browser->>Endpoint: GET /.well-known/search?q=Studio
    Endpoint->>Cors: Path matches well-known prefix
    Cors-->>Endpoint: Add allow-origin header
    Endpoint->>Router: Dispatch to /.:well-known/search
    Router->>Controller: search(q)
    Controller->>Controller: Select public fields and filter quietly
    Controller-->>Browser: text/markdown facility listing
```

**Diagram sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:28-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L28-L61)
- [lib/ash_desk_web/endpoint.ex:20-67](file://lib/ash_desk_web/endpoint.ex#L20-L67)
- [lib/ash_desk_web/router.ex:33-42](file://lib/ash_desk_web/router.ex#L33-L42)
- [lib/ash_desk_web/controllers/discovery_controller.ex:28-43](file://lib/ash_desk_web/controllers/discovery_controller.ex#L28-L43)

### How agent runtimes discover the site

An agent typically follows this sequence:

1. Fetch the Agent Facts Card under `/agent-facts.json` to learn tool names, effects, input schemas, and base paths.
2. Load `agent-manifest.json` for brand, sample queries, tool metadata, deployment mode, and link references.
3. Resolve network linking information from `/links.json` and the `.well-known/nsdeploy.json` export.
4. If needed, load the universal bridge or actions module referenced by the manifest.
5. Use `/api/facilities` for structured JSON:API data, or `.well-known/search` when a Markdown-friendly public listing is preferred.
6. Treat `agent-mcp.json` and `.well-known/nsdeploy-agent.json` as capability probes whose `available: false` indicates that no live MCP proxy exists in this static deployment.

### Router composition

The router defines two explicit pipelines and several scopes:

| Scope | Pipeline | Purpose |
|---|---|---|
| `/api/json` | `:api` | Swagger UI forward and generated Ash JSON:API router |
| `/api` | `:api` | Facilities index and Ash JSON:API forward |
| Root `/` | None | `.well-known/search` and `/llms.txt` |
| Root `/` | `:browser` | LiveView schedule board layout and session behavior |
| `/dev` | `:browser` (development only) | LiveDashboard and mailbox preview |

The `:api` pipeline accepts JSON. Neither it nor the static file plug adds broad CORS headers. Cross-origin access to agent assets comes exclusively from `AgenticCors`.

## Detailed Component Analysis

### Discovery controller analysis

The discovery controller is intentionally narrow. It declares public fields, normalizes incoming query values, performs an anonymous database read, filters text content safely, sorts deterministically, and renders either an empty notice or structured Markdown.

Its design has three important side effects for distribution:

- Agents can parse Markdown quickly and extract tool hints without depending on OpenAPI parsing.
- Human reviewers can examine `/llms.txt` without credentials.
- Private reservation fields are excluded by column selection, not merely by filtering the response map afterward.

```mermaid
classDiagram
    class DiscoveryController {
        -public_fields list
        +search(conn, params) conn
        +llms(conn, params) conn
        -normalize_query(value) string
        -filter_by_query(facilities, q) list
        -sort_facilities(facilities) list
        -render_search(query, facilities) string
        -render_facility(facility) string
        -cancellation_lines(...) list
        -format_amount(value) string
        -pad_cents(string) string
        -format_ratio(value) string
        -llms_text() string
    }

    class Facility {
        +id
        +name
        +category
        +listed_hourly_rate
        +capacity
        +required_tier
        +cancellation_policy
        +cancellation_premium
    }

    DiscoveryController --> Facility : "selects public fields"
```

**Diagram sources**
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-95](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L95)
- [lib/ash_desk_web/controllers/discovery_controller.ex:100-160](file://lib/ash_desk_web/controllers/discovery_controller.ex#L100-L160)

**Section sources**
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L201)
- [test/ash_desk_web/discovery_controller_test.exs:15-173](file://test/ash_desk_web/discovery_controller_test.exs#L15-L173)

### AgenticCors plug analysis

`AgenticCors` implements the Plug callback interface but holds no state. Its initializer returns options unchanged.

The allowlist covers:

- Exact paths: `/agent-manifest.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js`.
- Single-level network descriptors matching `<name>.network.json` at root.
- Any path beginning with `/.well-known/`.

For matching requests, the plug always sets `Access-Control-Allow-Origin: *`. It short-circuits `OPTIONS` preflight attempts by returning a `204 No Content` response with allowed methods, allowed headers, and a one-day max-age. Other HTTP verbs simply continue down the pipeline with the origin header already attached. Non-matching paths receive no modification and therefore no CORS headers.

This is the central security decision: permissive origin exposure applies strictly to public discovery artifacts, while `/api/*` and the application root retain standard secure defaults.

```mermaid
flowchart TD
    Request["Incoming connection"] --> CheckPath{"Request path<br/>in allowlist?"}
    CheckPath -->|"No"| PassThrough["Leave connection unchanged"]
    CheckPath -->|"Yes"| AddOrigin["Add Access-Control-Allow-Origin: *"]
    AddOrigin --> Method{"Method is OPTIONS?"}
    Method -->|"Yes"| Preflight["Allow methods,<br/>Content-Type header,<br/>204 and halt"]
    Method -->|"No"| Continue["Continue to StaticPlug or Router"]
    PassThrough --> Route["Route to correct handler"]
```

**Diagram sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

#### When preflight is applied versus bypassed

Preflight handling is confined to paths satisfying `agentic_path?`. The exact path match includes top-level agent JSON and JavaScript assets. The regular expression covers a single non-slash segment ending with `.network.json`, so `/other.network.json` matches while `/nested/other.network.json` does not. Everything under `/.well-known/` remains covered, regardless of depth.

#### Why non-whitelisted routes stay untouched

Every unmatched branch returns the original connection. Because the plug is mounted before `Plug.Static` and before the router, unmatched requests pass through unchanged. This guarantees that business routes do not unintentionally inherit `Access-Control-Allow-Origin: *` just because another code path happens to have added that header.

#### Extending the allowlist safely

To expose a new agent asset:

1. Add the path to the exact-path list if it is literal, or update the regular expression carefully if it is pattern-driven.
2. Keep nested segments away from the `*.network.json` pattern unless deliberate.
3. Keep sensitive routes out of the prefix or exact list.
4. Add assertions to `agentic_assets_test.exs` covering the new path, including optional preflight verification.
5. If the endpoint writes state, remember that `OPTIONS` is now handled directly; consider authorization elsewhere if necessary.

```mermaid
classDiagram
    class AgenticCors {
        -exact_paths list
        -network_path regex
        +init(opts) opts
        +call(conn, opts) conn
        -agentic_path?(path) boolean
    }

    class AllowedPaths {
        +"/agent-manifest.json"
        +"/links.json"
        +"/actions.js"
        +"/agent-mcp.json"
        +"/universal-bridge.js"
        +"/.well-known/*"
        +"<root>/<name>.network.json"
    }

    AgenticCors --> AllowedPaths : "matches via exact list,"
    AgenticCors ..> AllowedPaths : "or regex,"
    AgenticCors ..> AllowedPaths : "or prefix"
```

**Diagram sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:22-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L22-L61)

**Section sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [test/ash_desk_web/agentic_assets_test.exs:51-123](file://test/ash_desk_web/agentic_assets_test.exs#L51-L123)

### Discovery endpoint routing and asset serving

The root-scoped route registers `.well-known/search` and `/llms.txt` without applying the `:browser` pipeline. This means session, forgery protection, and secure browser headers are not prerequisites for discovery, which matches its public and anonymous nature.

The browser scope applies `:browser` and mounts the LiveView interface separately. Both coexist under `/` because Phoenix resolves the most specific controller or LiveView handler first.

Asset serving uses the shared `static_paths()` helper, mounting `Plug.Static` at `/` from the compiled application's `priv/static` directory. In production, gzip compression is enabled and the digested cache manifest controls revisioned asset lookup. Development enables strict error reporting so missing generated files surface during iteration.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/endpoint.ex:20-35](file://lib/ash_desk_web/endpoint.ex#L20-L35)
- [lib/ash_desk_web.ex:20-26](file://lib/ash_desk_web.ex#L20-L26)
- [mix.exs:96-114](file://mix.exs#L96-L114)

## Dependency Analysis

```mermaid
graph LR
    Generator["Generator"] --> Manifest["agent-manifest.json"]
    Generator --> Network["ash_desk.network.json"]
    Generator --> Links["links.json"]
    Generator --> Actions["actions.js"]
    Generator --> Facts[".well-known/agent-facts.json"]
    Generator --> NsDeploy[".well-known/nsdeploy.json"]
    Generator --> NsDeployAgent[".well-known/nsdeploy-agent.json"]
    Generator --> Mcp["agent-mcp.json"]

    Manifest --> UniversalBridge["universal-bridge.js"]
    Manifest --> ActionsModule["actions.js"]
    Manifest --> BridgeManifest["bridge/agent-manifest.json"]
    NsDeployLinks[".well-known/nsdeploy.json"] --> Links

    Endpoint["Endpoint"] --> Cors["AgenticCors"]
    Endpoint --> Static["Plug.Static"]
    Endpoint --> Router["Router"]
    Router --> Search[".well-known/search"]
    Router --> Llms["/llms.txt"]
    Router --> Api["/api routes"]
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:53-91](file://lib/ash_desk/agentic_web/generator.ex#L53-L91)
- [lib/ash_desk_web/endpoint.ex:20-67](file://lib/ash_desk_web/endpoint.ex#L20-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [priv/static/links.json:1-6](file://priv/static/links.json#L1-L6)

### Direct and indirect relationships

- The generator owns canonical schema ownership for distributed artifacts.
- `static_paths()` creates the compile-time contract telling Phoenix where to find those artifacts.
- `AgenticCors` enforces a runtime CORS boundary separate from routing and asset serving.
- `DiscoveryController` depends on public Ash attributes and the anonymous read model, avoiding secret-bearing authentication.
- Tests connect all three boundaries: routing correctness, asset availability, headers, metadata consistency, and private field exclusion.

There is no circular runtime dependency between discovery and distribution. The generator produces static output; the router and plug consume that output and additional live data.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-127](file://lib/ash_desk/agentic_web/generator.ex#L1-L127)
- [lib/ash_desk_web/ex:20-116](file://lib/ash_desk_web.ex#L20-L116)
- [test/ash_desk_web/agentic_assets_test.exs:125-164](file://test/ash_desk_web/agentic_assets_test.exs#L125-L164)

## Performance Considerations

CORS handling is low overhead. Path matching compares a small constant array, applies one regular expression, and evaluates one prefix check. Preflight responses are emitted immediately without reaching the database or asset resolver beyond successful early return.

Asset serving benefits from gzip in production and digested manifests after `assets.deploy`. Discovery query performance scales with facility count, but only public columns are selected and sorting occurs in Elixir memory. For very large collections, moving filter-and-sort work toward the database would reduce allocation, though current implementation favors portability and predictable Markdown output format.

Avoid adding expensive logic inside `agentic_path?`. Introduce caching or indexed checks only after measuring real agent traffic patterns.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Browsers reject agent assets due to missing CORS headers

Symptoms include `NetworkError` or CORS policy failures when an agent runner loads `/agent-manifest.json`, `/links.json`, `/actions.js`, `/universal-bridge.js`, a `*.network.json` file, or anything under `/.well-known/`.

Investigation steps:

1. Confirm the request reaches the Phoenix process and is not intercepted by a reverse proxy responding earlier.
2. Inspect the effective request path. A leading slash must match exactly, and nested `<name>.network.json` paths are deliberately excluded.
3. For cross-origin loading, confirm the browser sends `OPTIONS` first and receives `204` with `Access-Control-Allow-Methods`, `Access-Control-Allow-Headers`, and `Access-Control-Max-Age`.
4. Verify the origin header sent by the client is accepted. The current plug returns `*`, so any origin should be permitted for whitelisted paths.
5. Run the existing CORS tests to reproduce the exact request/response shapes.

Recommended fix:

- Ensure the file path is inside `static_paths()`.
- Ensure the path belongs to the `AgenticCors` allowlist.
- Do not copy additional CORS logic into every asset controller; let the plug provide uniform headers.

**Section sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:12-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L12-L61)
- [test/ash_desk_web/agentic_assets_test.exs:51-123](file://test/ash_desk_web/agentic_assets_test.exs#L51-L123)

### `.well-known` paths return 404

Possible causes:

- The static file was deleted and the generator was not re-run.
- The path is outside `static_paths()`.
- The Phoenix build has not been recompiled after writing the generated bundle.
- A proxy or web server sits in front of the application and strips or rewrites the path.
- The discovery route was removed or replaced without updating callers.

Resolution:

- Regenerate assets and validate them against fresh generator output.
- Confirm `.well-known/*` is included in `static_paths()`.
- Verify the `GET /.well-known/search` route exists and reaches `DiscoveryController.search`.
- Test directly with curl before checking browser logs.

**Section sources**
- [lib/ash_desk_web/ex:20-26](file://lib/ash_desk_web.ex#L20-L26)
- [lib/ash_desk_web/router.ex:33-42](file://lib/ash_desk_web/router.ex#L33-L42)
- [lib/ash_desk/agentic_web/generator.ex:88-127](file://lib/ash_desk/agentic_web/generator.ex#L88-L127)

### Stale generated artifacts

If `agent-manifest.json`, `agent-mcp.json`, `links.json`, `.well-known/agent-facts.json`, or related bridge files differ from what the generator produced, agent tools may reference outdated schemas or endpoints.

Use the generator’s check operation to compare live disk output against freshly computed definitions. When discrepancies appear:

1. Run the generator again.
2. Commit only intentional, reviewed changes.
3. Rebuild assets so digested filenames remain consistent.
4. Rerun the asset, manifest, and facts-card tests.

Do not manually edit generated files long term. Hand edits drift silently until validation fails. Prefer updating the source schema and regenerating.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:53-127](file://lib/ash_desk/agentic_web/generator.ex#L53-L127)
- [test/ash_desk_web/agentic_assets_test.exs:125-200](file://test/ash_desk_web/agentic_assets_test.exs#L125-L200)

### Private pricing appears in discovery output

If internal thresholds appear in Markdown search results, investigate three areas:

1. Column selection in the discovery controller must remain limited to public fields.
2. The test suite already asserts hidden values like `min_acceptable_rate` and `caller_fingerprint` are absent.
3. Generated facts cards and JSON:API tool metadata must not embed server-only argument names.

Rebuild generated artifacts and rerun both discovery and asset tests.

**Section sources**
- [lib/ash_desk_web/controllers/discovery_controller.ex:15-43](file://lib/ash_desk_web/controllers/discovery_controller.ex#L15-L43)
- [test/ash_desk_web/discovery_controller_test.exs:119-173](file://test/ash_desk_web/discovery_controller_test.exs#L119-L173)

### Production HTTPS and force-SSL behavior

Production configuration points the URL scheme at HTTPS, binds by environment variables, and enables force-SSL rewriting based on forwarded protocol by default. Self-signed certificate generation and `force_ssl` HSTS settings are documented for development and production respectively.

For reliable agent discovery behind HTTPS:

- Serve the whole site over HTTPS.
- Enable force-SSL and prefer `strict-transport-security`.
- Place agent assets and discovery endpoints under the same TLS termination boundary.
- Avoid mixing plain HTTP assets in HTTPS pages, because browsers block mixed active or insecure discovery content.
- Keep `Access-Control-Allow-Origin: *` on the allowed discovery assets even under HTTPS, since it is intentionally public.
- Validate with both curl and a real browser from a different origin.

**Section sources**
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:23-40](file://config/runtime.exs#L23-L40)
- [config/dev.exs:38-70](file://config/dev.exs#L38-L70)

## Conclusion

Agent distribution in AshDesk is split across clear responsibilities. The generator is the only trusted producer of manifest, network, link, facts, and MCP files. `static_paths()` registers those artifacts with Phoenix. `Plug.Static` serves immutable bundle contents. The discovery controller adds dynamic public listings backed by anonymous reads. `AgenticCors` provides a narrow permissive origin boundary for agent discovery assets without weakening the application’s remaining routes.

When extending the system, extend the generator and test contracts together. Add routes only when they represent genuine discovery or API endpoints, and add CORS coverage only for publicly intended assets. Keep generation, routing, static configuration, and tests aligned so future deploys can be validated without guessing which file governs agent discovery.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Example curl invocations

These commands verify discovery behavior locally. Replace `http://localhost:4000` with the real agent hostname in your environment.

| Goal | Command |
|---|---|
| Retrieve the Agent Facts Card | `curl -i http://localhost:4000/.well-known/agent-facts.json` |
| Retrieve the agent manifest | `curl -i http://localhost:4000/agent-manmanifest.json` |
| Retrieve links | `curl -i http://localhost:4000/links.json` |
| Retrieve MCP descriptor | `curl -i http://localhost:4000/agent-mcp.json` |
| Browse facilities as Markdown | `curl -i "http://localhost:4000/.well-known/search?q=Studio"` |
| Get the LLM index | `curl -i http://localhost:4000/llms.txt` |
| Send a CORS preflight | `curl -i -X OPTIONS -H "Access-Control-Request-Method: GET" -H "Access-Control-Request-Headers: Content-Type" http://localhost:4000/links.json` |
| Verify an API route is not CORS-enabled | `curl -i http://localhost:4000/api/bookings/<booking-id>/status` |

Expected behaviors under the current implementation:

- Discovery assets carry `Access-Control-Allow-Origin: *`.
- OPTIONS preflight on an allowed path returns `204` with allowed methods, `Content-Type` as the sole allowed header, and `Access-Control-Max-Age: 86400`.
- API endpoints and the application root should not receive the wildcard CORS header unless explicitly configured elsewhere.
- The search response uses `text/markdown`; `/llms.txt` uses `text/plain`.

[No sources needed since this appendix provides general operational examples]