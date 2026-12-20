# Middleware & Plugs

<cite>
**Referenced Files in This Document**
- [agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [ash_desk_web.ex](file://lib/ash_desk_web.ex)
- [discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [telemetry.ex](file://lib/ash_desk_web/telemetry.ex)
- [conn_case.ex](file://test/support/conn_case.ex)
- [agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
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
This document explains how HTTP requests travel through AshDesk's web pipeline, focusing on middleware and plugs that sit between the Phoenix Endpoint and your controllers/routers. It covers the custom `AgenticCors` plug (its allowlist, preflight handling, and why it runs before the API pipeline), the built-in `:browser` and `:api` pipelines (composition, CSRF, sessions, and live socket behavior), and the Endpoint configuration (static serving, session opts, adapter choices, and hooks). It also provides diagrams of the request lifecycle, a table of every plug with its position/responsibility/error exit, practical examples for extending the pipeline, security considerations, and troubleshooting steps for common 401/403 and blocked-browser-script symptoms.

The goal is to make the web layer safe by design while remaining understandable to readers who are new to Phoenix.

## Project Structure
The web layer is composed of three cooperating files:

- `lib/ash_desk_web/endpoint.ex` — the Phoenix Endpoint that bootstraps the entire plug stack and serves static assets.
- `lib/ash_desk_web/router.ex` — the Router that groups routes into `:browser` and `:api` pipelines and defines scopes.
- `lib/ash_desk_web/plugs/agentic_cors.ex` — a small custom Plug that whitelists agentic discovery/static assets for CORS.

```mermaid
graph TB
  subgraph "Phoenix Endpoint"
    EP["AshDeskWeb.Endpoint"]
    AC["AgenticCors plug"]
    PS["Plug.Static"]
    PD["Plug.Session"]
    PARS["Plug.Parsers"]
    HEAD["Plug.Head"]
    REQID["Plug.RequestId"]
    TLM["Plug.Telemetry"]
    MVOV["Plug.MethodOverride"]
    RTR["AshDeskWeb.Router"]
  end

  subgraph "Router Pipelines"
    PB[:browser pipeline]
    PA[:api pipeline]
    SC1["scope /api/json"]
    SC2["scope /api"]
    SC3["scope /"]
  end

  EP --> AC
  AC --> PS
  PS --> PD
  PD --> TLM
  TLM --> PARS
  PARS --> MVOV
  MVOV --> HEAD
  HEAD --> RTR
  RTR --> PB
  RTR --> PA
  SC1 --> PA
  SC2 --> PA
  SC3 --> PB
```

**Diagram sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

## Core Components
- AgenticCors — permissive CORS only for public agentic discovery assets; short-circuits preflights.
- `:browser` pipeline — HTML accept, session fetch, flash fetch, root layout, CSRF protection, secure browser headers.
- `:api` pipeline — JSON-only content negotiation.
- Endpoint static serving and session wiring — `Plug.Static` over `priv/static`, cookie-signed sessions, LiveView sockets inheriting those options.
- Health/status hooks — RequestLogger, Telemetry, RequestId, MethodOverride, Head, Session, and Router composition at the bottom of the Endpoint.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [router.ex:1-20](file://lib/ash_desk_web/router.ex#L1-L20)
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

## Architecture Overview
The Endpoint runs every incoming request through a fixed chain of plugs before handing control to the Router. The Router then dispatches through one of two pipelines (`:browser`, `:api`) plus optional `forward`s and scopes.

```mermaid
sequenceDiagram
  participant B as "Browser / Client"
  participant E as "AshDeskWeb.Endpoint"
  participant C as "AgenticCors plug"
  participant S as "Plug.Static"
  participant L as "LiveReloader (dev)"
  participant PL as "Plug.Parsers"
  participant MO as "Plug.MethodOverride"
  participant HD as "Plug.Head"
  participant SE as "Plug.Session"
  participant RO as "AshDeskWeb.Router"
  participant BR as ":browser pipeline"
  participant AR : ":api pipeline"
  participant CT as "Controller / LiveView"

  B->>E: HTTP request
  E->>C: call(conn, opts)
  alt matched agentic asset path
    C-->>E: conn with CORS headers (or 204 + halt for OPTIONS)
  else not matched
    C-->>E: unchanged conn
  end
  E->>S: serve static?
  S-->>E: static body or pass
  opt code reloading active
    E->>L: dev reload pluggables
    L-->>E: pass
  end
  E->>SE: load signed cookie session
  E->>PL: parse urlencoded/multipart/json
  E->>MO: override method via _method param
  E->>HD: HEAD normalization
  E->>RO: dispatch
  RO->>BR: pipe_through :browser
  RO->>AR: pipe_through :api
  BR->>CT: render HTML / run LiveView
  AR->>CT: serialize JSON:API
  CT-->>B: response (session cookies on :browser routes)
```

**Diagram sources**
- [endpoint.ex:23-66](file://lib/ash_desk_web/endpoint.ex#L23-L66)
- [router.ex:3-20](file://lib/ash_desk_web/router.ex#L3-L20)
- [router.ex:22-40](file://lib/ash_desk_web/router.ex#L22-L40)

## Detailed Component Analysis

### AgenticCors Plug
`AgenticCors` is a minimal Plug that adds permissive CORS headers strictly for public agentic discovery assets. It is designed to be early in the Endpoint so that browsers can preflight these resources without leaking the setting into API responses.

- **Allowlist patterns**
  - Exact matches: `/agent-manifest.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js`.
  - Regex pattern: `/<single-segment-name>.network.json` (e.g., `/ash_desk.network.json`). Nested directories are NOT matched by this regex, which is intentional.
  - Prefix: any path starting with `/.well-known/`.
- **Behavior**
  - Adds `Access-Control-Allow-Origin: *` to responses for matched paths.
  - For `OPTIONS` requests on matched paths, responds `204 No Content` immediately after adding `Access-Control-Allow-Methods`, `Access-Control-Allow-Headers`, and `Access-Control-Max-Age` headers, then halts the pipeline so no further processing occurs.
  - All other methods on matched paths fall through (pass-through) without modification beyond the allowed-origin header.
  - Non-matched paths, including `/api/*` and `/`, receive no special treatment from this plug.
- **Error/exit behavior**
  - Does not rescue exceptions. If upstream calls fail, the exception propagates.
  - Only successful `OPTIONS` exits via `send_resp(204, "") |> halt()`.
- **Why it must run before the API pipeline**
  - Because it sits near the top of the Endpoint, any route under `/api` still traverses later plugs but never receives CORS headers from this plug. This keeps the wildcard origin out of authenticated API responses while allowing agent tooling to preflight asset URLs safely.

```mermaid
flowchart TD
  START(["call(conn, _)"]) --> PATH{"path in exact list<br/>or <name>.network.json<br/>or starts with /.well-known/ ?"}
  PATH -->|No| PASS["return conn unchanged"]
  PATH -->|Yes| ADDOR["add Access-Control-Allow-Origin: *"]
  ADDOR --> METHOD{"method == OPTIONS ?"}
  METHOD -->|Yes| PRE["add allow-methods / allow-headers / max-age<br/>send_resp 204 ''"]
  PRE --> HALT["halt"]
  METHOD -->|No| FLOW["fall through (conn passed upward)"]
  PASS --> END(["done"])
  HALT --> END
  FLOW --> END
```

**Diagram sources**
- [agentic_cors.ex:28-60](file://lib/ash_desk_web/plugs/agentic_cors.ex#L28-L60)

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

#### Allowed Origin/Header Patterns
- Origin header: `*` for all matched paths (public-only assets).
- Preflight allowed methods: `GET, HEAD, OPTIONS`.
- Preflight allowed headers: `Content-Type`.
- Preflight cache: `Access-Control-Max-Age: 86400`.

These values are added only when the requested path matches the allowlist. Browser scripts consume them directly; clients should send `Origin` and `Content-Type` when preflighting.

**Section sources**
- [agentic_cors.ex:28-53](file://lib/ash_desk_web/plugs/agentic_cors.ex#L28-L53)
- [agentic_assets_test.exs:55-96](file://test/ash_desk_web/agentic_assets_test.exs#L55-L96)

#### Asset Path Matching Details
- Exact: `/agent-manifest.json`, `/links.json`, `/actions.js`, `/agent-mcp.json`, `/universal-bridge.js`.
- Single-level name: `<something>.network.json` at the root. Nested directory versions (for example `/nested/something.network.json`) do NOT match the regex, which the test asserts explicitly.
- Well-known: everything under `/.well-known/` (including `/search`).

```mermaid
flowchart TD
  A["Path /foo.bar.network.json"] --> B{"Starts with '/.well-known/' ?"}
  B -->|No| C{"In exact list?"}
  C -->|Yes| MATCH["match"]
  C -->|No| D{"Matches 'name.network.json' regex ?"}
  D -->|Yes| MATCH
  D -->|No| NOMATCH["no match"]
  B -->|Yes| MATCH
```

**Diagram sources**
- [agentic_cors.ex:54-60](file://lib/ash_desk_web/plugs/agentic_cors.ex#L54-L60)

**Section sources**
- [agentic_cors.ex:22-27](file://lib/ash_desk_web/plugs/agentic_cors.ex#L22-L27)
- [agentic_cors.ex:54-60](file://lib/ash_desk_web/plugs/agentic_cors.ex#L54-L60)
- [agentic_assets_test.exs:63-73](file://test/ash_desk_web/agentic_assets_test.exs#L63-L73)

#### Short-Circuiting Preflight Responses
For `OPTIONS` on matched paths, the plug appends preflight-specific headers and sends `204 No Content`, then calls `halt()` to stop further pipeline execution. This means downstream plugs (parsers, session, router, controllers) never run for successful preflights.

```mermaid
stateDiagram-v2
  [*] --> Enter
  Enter --> CheckMatch: "request.method"
  CheckMatch --> ApplyHeaders: "matched AND method=OPTIONS"
  CheckMatch --> PassThrough: "matched AND method!=OPTIONS"
  CheckMatch --> Unchanged: "not matched"
  ApplyHeaders --> Halt: "halt()"
  PassThrough --> Exit: "return conn"
  Unchanged --> Exit: "return conn"
  Halt --> Exit: "response already sent"
```

**Diagram sources**
- [agentic_cors.ex:33-48](file://lib/ash_desk_web/plugs/agentic_cors.ex#L33-L48)

**Section sources**
- [agentic_cors.ex:33-51](file://lib/ash_desk_web/plugs/agentic_cors.ex#L33-L51)

#### Why AgenticCors Must Run Before the API Pipeline
Because `AgenticCors` is placed high in the Endpoint chain, its `*` origin policy is limited to the allowlisted asset routes. Any route under `/api` will not match the allowlist, so it bypasses the cors block entirely and returns no `Access-Control-Allow-Origin` header. This preserves a strict allowlist posture: the permissive origin is scoped purely to discovery assets rather than being inherited by protected endpoints.

**Section sources**
- [endpoint.ex:23-24](file://lib/ash_desk_web/endpoint.ex#L23-L24)
- [router.ex:22-40](file://lib/ash_desk_web/router.ex#L22-L40)
- [agentic_assets_test.exs:98-113](file://test/ash_desk_web/agentic_assets_test.exs#L98-L113)

---

### The `:browser` Pipeline
Defined in the Router, `:browser` composes standard Phoenix browser-facing behavior:

- `accepts ["html"]` — limits accepted formats to HTML.
- `fetch_session` — loads session data from cookies.
- `fetch_live_flash` — reads flash messages for LiveView rendering.
- `put_root_layout` — assigns the root HTML layout module/function pair.
- `protect_from_forgery` — verifies CSRF tokens on state-changing requests.
- `put_secure_browser_headers` — applies recommended security headers (such as CSP/HSTS where configured).

Routes that use `pipe_through :browser` therefore get session support, CSRF protection, and HTML layout rendering out of the box.

```mermaid
classDiagram
  class BrowserPipeline {
    "+ accepts html"
    "+ fetch_session"
    "+ fetch_live_flash"
    "+ put_root_layout(html)"
    "+ protect_from_forgery"
    "+ put_secure_browser_headers"
  }
```

**Diagram sources**
- [router.ex:3-11](file://lib/ash_desk_web/router.ex#L3-L11)

**Section sources**
- [router.ex:3-11](file://lib/ash_desk_web/router.ex#L3-L11)

#### CSRF Placement in the `:browser` Pipeline
`protect_from_forgery` is invoked after session and flash fetching so that tokens can be embedded into forms and validated against the session context. When testing `POST`/`PATCH`/`DELETE` against browser-scoped routes, you must include the CSRF token provided by the framework helpers so validation passes.

**Section sources**
- [router.ex:9](file://lib/ash_desk_web/router.ex#L9)

#### Cookie and Session Behavior for Browser Routes
The `:browser` pipeline uses session plumbing sourced from the Endpoint:

- `@session_options` configures `store: :cookie` with a signing salt. Cookies are readable but tamper-resistant due to signing.
- SameSite is set to `Lax`, balancing cross-site safety with typical redirect flows.
- LiveView sockets and longpoll channels inherit `@session_options` via `connect_info: [session: @session_options]`.

```mermaid
graph LR
  SO["@session_options store=:cookie<br/>signing_salt same_site:Lax"] --> FS[":browser fetch_session"]
  SO --> LS["socket ... connect_info: session:@session_options"]
  FS --> CK["Signed session cookie"]
```

**Diagram sources**
- [endpoint.ex:6-16](file://lib/ash_desk_web/endpoint.ex#L6-L16)
- [router.ex:3-11](file://lib/ash_desk_web/router.ex#L3-L11)

**Section sources**
- [endpoint.ex:6-16](file://lib/ash_desk_web/endpoint.ex#L6-L16)
- [router.ex:3-11](file://lib/ash_desk_web/router.ex#L3-L11)

#### How Custom Plugs Are Inserted Into the `:browser` Pipeline
You can insert additional behavior by composing a custom pipeline inside the router scope (recommended, to avoid polluting every route) or by prepending to an existing pipeline. Composition looks like:

- Define a private pipeline in the same Router file using `pipeline :my_stack do ... end`.
- Scope routes under `scope "/", AshDeskWeb do; pipe_through [:browser, :my_stack]; ... end`.

Alternatively, define a top-level plug in the endpoint if it must run globally, or write a dedicated scope pipeline to keep change surface narrow. See the Appendix for concrete, copyable patterns.

**Section sources**
- [router.ex:1-20](file://lib/ash_desk_web/router.ex#L1-L20)

---

### The `:api` Pipeline
The `:api` pipeline currently composes a single plug:

- `accepts ["json"]` — restricts accepted content types to JSON.

All routes under the `/api/json` and `/api` scopes are piped through this pipeline, ensuring predictable JSON serialization and preventing accidental HTML rendering.

```mermaid
classDiagram
  class ApiPipeline {
    "+ accepts json"
  }
  ApiPipeline --> JsonAcceptance["Plug.Conn content-type acceptance"]
```

**Diagram sources**
- [router.ex:13-15](file://lib/ash_desk_web/router.ex#L13-L15)

**Section sources**
- [router.ex:13-15](file://lib/ash_desk_web/router.ex#L13-L15)

#### API Scopes and Routing
- `scope "/api/json"` — pipes through `:api`, forwards `/swaggerui` to OpenApiSpex with a model expand depth, and forwards `/` to the AshJsonApi router.
- `scope "/api"` — pipes through `:api`, exposes a plain facilities index, and forwards `/` to the AshJsonApi router.
- Public discovery routes under `"/"` register `/.well-known/search` and `/llms.txt` controllers without using `:browser`, so they remain lightweight and don't attach full session machinery.

```mermaid
graph TB
  RA["/:api/json + :api"] --> FSW["forward /swaggerui -> OpenApiSpex.Plug.SwaggerUI"]
  RA --> AJR["forward / -> AshDeskWeb.AshJsonApiRouter"]
  RA --> FAC["GET /facilities -> ApiFacilitiesController.index"]
  RDP[".well-known/search -> DiscoveryController.search"]
  RDT["/llms.txt -> DiscoveryController.llms"]
```

**Diagram sources**
- [router.ex:17-40](file://lib/ash_desk_web/router.ex#L17-L40)

**Section sources**
- [router.ex:17-40](file://lib/ash_desk_web/router.ex#L17-L40)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)

---

### Endpoint Configuration
The Endpoint wires global HTTP behavior:

- `plug AshDeskWeb.Plugs.AgenticCors` — first plug in the chain.
- `plug Plug.Static` — serves `priv/static` under `/`, gzip-disabled during code reloading, restricted to paths declared by `AshDeskWeb.static_paths()`, and raises on missing only when code reloading is active.
- Development-only plugs: `Tidewave` MCP plug in development; `AshAi.Mcp.Dev`, LiveReloader socket/relay, CodeReloader, and Ecto repo status check during code reloading.
- Shared monitoring/logging: `Phoenix.LiveDashboard.RequestLogger`, `Plug.RequestId`, `Plug.Telemetry`.
- Request processing: `Plug.Parsers` for urlencoded, multipart, and JSON (plus a custom AshJsonApi parser); `Plug.MethodOverride`; `Plug.Head`.
- Session: `Plug.Session` with `@session_options`.
- Routing: `plug AshDeskWeb.Router`.

```mermaid
graph TB
  EP["Endpoint"] --> AC["AgenticCors"]
  EP --> ST["Plug.Static (only static_paths())"]
  EP --> DEV["dev: Tidewave"]
  EP --> RL["code_reloading?: LiveReloader + CodeReloader + Mcp.Dev"]
  EP --> RLK["RequestLogger(RequestId cookie/param)"]
  EP --> RID["RequestId"]
  EP --> TEL["Telemetry(event_prefix)"]
  EP --> PAR["Parsers(urlencoded,multipart,json,AshJsonApi)"]
  EP --> MV["MethodOverride"]
  EP --> HD["Head"]
  EP --> SES["Session(@session_options)"]
  EP --> RT["Router"]
```

**Diagram sources**
- [endpoint.ex:23-66](file://lib/ash_desk_web/endpoint.ex#L23-L66)

**Section sources**
- [endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

#### Static Serving and `static_paths`
`Plug.Static` is bound to `at: "/"` and served from the `ash_desk` app resource. Its `only` option enumerates allowed asset paths, which are defined centrally in `AshDeskWeb.static_paths`. These include runtime, images, fonts, manifest files, actions, bridge assets, `.well-known`, and more. In production (when code reloading is off), gzipped digested assets are served automatically.

**Section sources**
- [endpoint.ex:25-31](file://lib/ash_desk_web/endpoint.ex#L25-L31)
- [ash_desk_web.ex:19-22](file://lib/ash_desk_web.ex#L19-L22)

#### Session Options and Plug Adapter Choices
- Session storage is cookie-based with explicit key and signing salt. Cookies are tamper-resistant due to signing.
- `same_site: "Lax"` applies to all cookies, including sessions.
- LiveView sockets and longpoll channels receive these same session options through `connect_info`, ensuring consistent identity across WebSockets.
- No custom Plug adapter is required here; the project relies on Phoenix's default adapter wiring.

**Section sources**
- [endpoint.ex:6-16](file://lib/ash_desk_web/endpoint.ex#L6-L16)

#### Health and Status Hooks
- `Phoenix.LiveDashboard.RequestLogger` enables per-request logging keyed by param or cookie.
- `Plug.RequestId` adds a request identifier to each response.
- `Plug.Telemetry` emits event metrics under the `:phoenix, :endpoint` prefix.
- `Plug.Head` normalizes HEAD handling.
- `Plug.MethodOverride` supports PUT/DELETE/PATCH via `_method`.

**Section sources**
- [endpoint.ex:45-58](file://lib/ash_desk_web/endpoint.ex#L45-L58)

## Dependency Analysis
Plugs depend on earlier phases of the Endpoint chain. The order below determines what information is available (for example, parsers run before session parsing is meaningful for POST bodies, while session is loaded before the Router so controllers can read `conn.assigns.session`).

```mermaid
flowchart LR
  AG["AgenticCors"] --> ST["Plug.Static"]
  ST --> SE["Plug.Session"]
  SE --> TL["Plug.Telemetry"]
  TL --> PA["Plug.Parsers"]
  PA --> MO["Plug.MethodOverride"]
  MO --> HD["Plug.Head"]
  HD --> RT["AshDeskWeb.Router"]
  RT --> BR[":browser"]
  RT --> AP[":api"]
```

**Diagram sources**
- [endpoint.ex:23-66](file://lib/ash_desk_web/endpoint.ex#L23-L66)
- [router.ex:3-15](file://lib/ash_desk_web/router.ex#L3-L15)

**Section sources**
- [endpoint.ex:23-66](file://lib/ash_desk_web/endpoint.ex#L23-L66)

### Plug Reference Table
| # | Plug | Position | Responsibility | Error Exit Behavior |
|---|------|----------|----------------|---------------------|
| 1 | `AgenticCors` | First | Add CORS headers for whitelisted asset paths; respond `204` + halt on matched `OPTIONS` | No `try/rescue`; halts only on successful preflight |
| 2 | `Plug.Static` | After AgenticCors | Serve static files from `priv/static` under `/` | Raises on missing only when code reloading is on |
| 3 | `Plug.Session` (via endpoint) | Near end of global chain | Load signed cookie session into `conn.assigns.session` | Fails open with empty session on malformed cookies |
| 4 | `Phoenix.LiveDashboard.RequestLogger` | Global | Enable per-request diagnostic logging | Logging failure does not abort request |
| 5 | `Plug.RequestId` | Global | Inject stable request id | Propagates exceptions |
| 6 | `Plug.Telemetry` | Global | Emit endpoint duration/start events | Metrics loss on telemetry errors |
| 7 | `Plug.Parsers` | Global | Parse urlencoded, multipart, JSON, and AshJsonApi | Returns error responses for unparseable payloads |
| 8 | `Plug.MethodOverride` | Global | Override HTTP method from `_method` | Safe pass-through |
| 9 | `Plug.Head` | Global | Convert GET to HEAD semantics | Normalized pass-through |
| 10 | `AshDeskWeb.Router` | Last | Dispatch to pipelines and routes | Route-not-found and controller errors bubble to error handlers |

**Section sources**
- [endpoint.ex:23-66](file://lib/ash_desk_web/endpoint.ex#L23-L66)
- [agentic_cors.ex:28-51](file://lib/ash_desk_web/plugs/agentic_cors.ex#L28-L51)

## Performance Considerations
- Keep `AgenticCors` at the very top so matching is cheap and `OPTIONS` preflights never reach the database or routers.
- Use `Plug.Static` `only` (already applied) to prevent filesystem scans for non-whitelisted paths, reducing I/O and enabling faster misses.
- Prefer pipeline-scoped plugs (like `:browser` vs `:api`) over global plugs when possible; this avoids paying for session/crypto overhead on pure-API routes.
- Telemetry is already instrumented; publish the endpoint metrics to your observability backend.

## Troubleshooting Guide

### Requests 401/403 Unexpectedly
- **CSRF rejected on `POST`/`PATCH` to browser routes**: Make sure the `X-CSRF-Token` header or form field matches the token provided by the helper. Ensure the request goes through the `:browser` pipeline and includes the signed session cookie.
- **Missing session cookie**: Verify `SameSite: Lax` expectations on cross-site redirects; add `credentials: "include"` on client calls if the browser requires cookies.
- **Route not found**: Confirm the scope prefix and `pipe_through` placement. Under `/api`, only the `:api` pipeline is used, so CSRF protection is not attached there.
- **Malformed request body**: `Plug.Parsers` rejects unknown formats; confirm your client sends recognized content types and encodings.

### Responses Block Browser Scripts Due to Missing Headers
- **Preflight fails (no `204`)**: Confirm the URL matches the allowlist. The regex covers only top-level `<name>.network.json`; nested names do not match. Check for typos in the trailing slash or capitalization.
- **`Access-Control-Allow-Origin` absent on APIs**: This is expected. Only discovery/static assets receive `*`. If a script needs to read API responses, implement a server-side proxy or adjust policy carefully rather than broadening `*`.
- **Custom headers in client requests**: The allowlist permits `Content-Type` specifically in preflights. For additional headers, extend `AgenticCors`'s `access-control-allow-headers` and whitelist those names on the client side too.

```mermaid
flowchart TD
  FAIL["401/403 or blocked script"] --> Q1{"Is route under :api?"}
  Q1 -->|Yes| H1["No CSRF expected; check params/payload"]
  Q1 -->|No| Q2{"Session present?"}
  Q2 -->|No| H2["Include session cookie and credentials"]
  Q2 -->|Yes| Q3{"Form submission?"}
  Q3 -->|Yes| H3["Include X-CSRF-Token from helper"]
  Q3 -->|No| H4["Check route scope and pipe_through"]
```

[No sources needed since this diagram shows conceptual troubleshooting workflow]

## Conclusion
AshDesk's web pipeline layers a narrowly-scoped, permissive CORS policy over a small allowlist of public discovery assets, then hands off to strict, purpose-built pipelines: `:browser` for HTML pages with sessions and CSRF, and `:api` for JSON-only endpoints. The Endpoint centralizes static serving, session signing, logging, telemetry, and request normalization so that custom logic stays focused. Keeping CORS tight, scoping sessions behind `:browser`, and exercising plugging composition through tests ensures that changes remain both correct and easy to reason about.

## Appendices

### Appendix A: Adding a New Plug (Inspection, Logging)
Two practical approaches:

1. **Scope-local inspection plug (recommended)**
   - Define a private pipeline in the Router that inserts your log/inspector, then apply it alongside `:browser` or `:api` in the scope. This limits side effects to the intended routes.
   - Example sketch paths to consult: router pipeline definition ([router.ex:3-15](file://lib/ash_desk_web/router.ex#L3-L15)) and a scope using `pipe_through`.

2. **Global endpoint plug**
   - Place the plug near `AgenticCors` or beside `Plug.Telemetry` if it must observe every request. Be aware that it runs before parsers and session loading for requests that reach it.
   - Endpoint composition reference: ([endpoint.ex:23-66](file://lib/ash_desk_web/endpoint.ex#L23-L66)).

### Appendix B: Testing Plugging Composition
- Use `ConnCase` helpers to build connections, assert status codes, and inspect response headers. The agentic assets tests demonstrate:
  - Verifying `200` for each whitelisted static asset.
  - Asserting CORS headers on covered paths and absence on `/api`.
  - Building `OPTIONS` requests with `access-control-request-method` and asserting `204` plus preflight headers.
- Refer to: ([agentic_assets_test.exs:38-113](file://test/ash_desk_web/agentic_assets_test.exs#L38-L113)), ([conn_case.ex:1-38](file://test/support/conn_case.ex#L1-L38)).

### Appendix C: Security Checklist
- **Header hygiene**: Validate the `access-control-allow-headers` allowlist strictly; avoid exposing internal headers.
- **CSP**: Ensure `put_secure_browser_headers` is enabled for `:browser` routes and review CSP directives for your assets.
- **Cookie signing**: Use a strong `signing_salt`; keep the session key secret. Avoid encrypting unless needed, in which case configure the salt accordingly.
- **Strict CORS allowlist**: Keep origins narrow in production. The current design intentionally restricts `*` to public discovery assets only.
- **Rate limiting and auth**: The negotiation layer defers edge IP/session rate limiting; place authentication before state-changing actions once introduced, preferably scoped around `:api` and private routes.

**Section sources**
- [agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [endpoint.ex:6-16](file://lib/ash_desk_web/endpoint.ex#L6-L16)
- [router.ex:3-15](file://lib/ash_desk_web/router.ex#L3-L15)