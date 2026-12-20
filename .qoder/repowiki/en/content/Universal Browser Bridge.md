# Universal Browser Bridge

<cite>
**Referenced Files in This Document**
- [universal-bridge.js](file://priv/static/universal-bridge.js)
- [action-bridge.html](file://priv/static/bridge/action-bridge.html)
- [agent-manifest.json](file://priv/static/agent-manifest.json)
- [index.js](file://priv/static/runtime/index.js)
- [kernel.js](file://priv/static/runtime/kernel.js)
- [provider-error.js](file://priv/static/runtime/provider-error.js)
- [provider-http-error.js](file://priv/static/runtime/provider-http-error.js)
- [universal-bridge.md](file://docs/universal-bridge.md)
- [universal_bridge_test.exs](file://test/ash_desk_web/universal_bridge_test.exs)
- [universal_bridge_harness.mjs](file://test/support/universal_bridge_harness.mjs)
- [mime-static-json.md](file://docs/mime-static-json.md)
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

The Universal Browser Bridge is a small ES module that turns an already agentic website into tools for external browser hosts. Its purpose is to expose a stable, low-level interface for:

- Cognizant’s browser runtime under `priv/static/runtime/`.
- Chrome WebMCP through `navigator.modelContext`.

The bridge does not implement the LLM loop. Instead, it reads the site's static agent manifest, loads the site's action module, converts each action definition into an executable tool, and registers that tool with every available host. It also handles irreversible-action confirmation, deterministic request IDs, shared execution state, error classes, and safe registration fallbacks.

Embedders can either include the script as a default auto-initializing module or call the explicit export functions with an options object. The surrounding page remains responsible for routing the server endpoints referenced by actions.

## Project Structure

The Universal Browser Bridge lives alongside the generated runtime modules and static site assets. Static JSON manifests are served from the project's static directory, while the bridge itself is delivered under the site root.

```mermaid
graph TB
  Root["Site Root"]
  Bridge["/universal-bridge.js<br/>Universal Bridge"]
  Manifest["./agent-manifest.json<br/>Actions entry point and metadata"]
  ActionModule["./actions.js<br/>registerActions(registry)"]
  RuntimeIndex["priv/static/runtime/index.js<br/>Cognizant boot exports"]
  RuntimeKernel["priv/static/runtime/kernel.js<br/>Config, kernel, URL parsing"]
  ErrorClasses["provider-error.js<br/>provider-http-error.js"]
  BridgeHtml["/bridge/action-bridge.html<br/>Isolated action frame"]

  Root --> Bridge
  Bridge --> Manifest
  Manifest --> ActionModule
  Bridge --> RuntimeIndex
  RuntimeIndex --> RuntimeKernel
  RuntimeIndex --> ErrorClasses
  Manifest --> BridgeHtml
```

**Diagram sources**
- [universal-bridge.js:1-45](file://priv/static/universal-bridge.js#L1-L45)
- [agent-manifest.json:1-50](file://priv/static/agent-manifest.json#L1-L50)
- [index.js:1-15](file://priv/static/runtime/index.js#L1-L15)
- [kernel.js:1-30](file://priv/static/runtime/kernel.js#L1-L30)
- [provider-error.js:1-10](file://priv/static/runtime/provider-error.js#L1-L10)
- [provider-http-error.js:1-15](file://priv/static/runtime/provider-http-error.js#L1-L15)
- [action-bridge.html:1-18](file://priv/static/bridge/action-bridge.html#L1-L18)

Key files:

| File | Role |
| --- | --- |
| `priv/static/universal-bridge.js` | Main bridge entry, manifest loader, action builder, runtime and WebMCP registration. |
| `priv/static/agent-manifest.json` | Declares the action module, discovered action names, tool metadata, network identity, and optional bridge HTML path. |
| `priv/static/bridge/action-bridge.html` | Minimal HTML frame used by other agent sites to discover actions. |
| `priv/static/runtime/index.js` | Public runtime surface: engine, trace, UI mounting, registry-style `boot()` wrapper. |
| `priv/static/runtime/kernel.js` | Config filtering, agent reference handling, sly-data rules, ChatMessage envelope, and MCP/external URL helpers. |
| `priv/static/runtime/provider-error.js` | Safe network failure wrapper for AI provider connections. |
| `priv/static/runtime/provider-http-error.js` | HTTP-level provider error translation and user-facing message construction. |

**Section sources**
- [universal-bridge.js:1-60](file://priv/static/universal-bridge.js#L1-L60)
- [action-bridge.html:1-18](file://priv/static/bridge/action-bridge.html#L1-L18)
- [index.js:1-25](file://priv/static/runtime/index.js#L1-L25)

## Core Components

### Exported Bridge API

The bridge exports two top-level functions:

| Export | Purpose |
| --- | --- |
| `registerUniversalBridge(options)` | Load the manifest, load actions, build executable tools, register them into the Cognizant runtime and Chrome WebMCP, and return structured results. |
| `initUniversalBridge(options)` | Aliased entry point that calls `registerUniversalBridge`. |

Both functions return:

| Result Field | Meaning |
| --- | --- |
| `manifestUrl` | Resolved absolute URL of the loaded manifest. |
| `moduleUrl` | Absolute URL resolved against the manifest for the action module. |
| `manifest` | Parsed manifest contents when a manifest was used or preloaded. |
| `tools` | Array of built tool objects available for direct invocation. |
| `runtime` | Result object describing whether and how Cognizant registration occurred. |
| `modelContext` | Result object describing whether and how WebMCP registration occurred. |

Auto-init behavior is controlled by `globalThis.__UNIVERSAL_BRIDGE_AUTO_INIT__`:

| Condition | Behavior |
| --- | --- |
| Non-browser context | Auto-init returns without importing or registering anything. |
| Flag is `false` before the module finishes loading | No automatic registration occurs. |
| Default browser load | Registration runs once per module load in a microtask. |
| Registration throws | Auto-init emits a console warning instead of raising out of module import. |

**Section sources**
- [universal-bridge.js:220-333](file://priv/static/universal-bridge.js#L220-L333)
- [universal-bridge.md:1-60](file://docs/universal-bridge.md#L1-L60)

### Options Object

Embedders pass configuration through the `options` parameter rather than global singletons.

| Option | Required | Default | Effect |
| --- | --- | --- | --- |
| `manifestUrl` | Optional | `./agent-manifest.json` relative to the resolved base. | Location of the manifest JSON. |
| `baseUrl` | Optional | Module resolution fallback. | Base used when resolving a relative `manifestUrl`. |
| `manifest` | Optional | None. | Preloaded manifest; skips the fetch entirely but still resolves the action module URL. |
| `fetch` | Optional | Browser `fetch`. | Custom function used only for loading the manifest. |
| `actionsUrl` | Optional | Value of `actions.module` from the manifest. | Override the imported action module URL. |
| `loadModule` | Optional | `import(url)`. | Custom ES module loader for the action module. |
| `runtimeRegistry` | Optional | None. | Existing Cognizant registry, a `register(definition)` wrapper such as `boot()`'s returned `actions.register`, or an `ActionRegistry`-style registry. |
| `runtimeScope` / `scope` | Optional | Inferred from manifest and runtime when possible. | Scope passed as the first argument when the registry supports `register(scope, definition)`. |
| `modelContext` | Optional | `navigator.modelContext`. | Explicit model context object for WebMCP registration. |
| `confirm` | Optional | None. | Confirmation function called for irreversible actions before execution. |
| `requestIdPrefix` | Optional | `universal-bridge`. | Prefix used with the call counter for deterministic request IDs. |

A successful registration is not required to produce `tools`. When both hosts are missing, the bridge still collects action definitions so callers can inspect or display them.

**Section sources**
- [universal-bridge.js:46-130](file://priv/static/universal-bridge.js#L46-L130)
- [universal-bridge.js:253-300](file://priv/static/universal-bridge.js#L253-L300)
- [universal_bridge_harness.mjs:120-170](file://test/support/universal_bridge_harness.mjs#L120-L170)

## Architecture Overview

The bridge acts as a translator between three layers:

1. **Static manifest and action module:** declared by the site and authored in `actions.js`.
2. **Universal bridge runtime:** resolves references, validates definitions, wraps execution, and builds tools.
3. **Host runtimes:** Cognizant's registry or Chrome WebMCP.

```mermaid
sequenceDiagram
  participant Page as "Page or Node Harness"
  participant Bridge as "Universal Bridge"
  participant Manifest as "agent-manifest.json"
  participant Actions as "actions.js"
  participant Runtime as "Cognizant Runtime Registry"
  participant WebMcp as "Chrome WebMCP"

  Page->>Bridge: "registerUniversalBridge(options)"
  Bridge->>Manifest: "Fetch and parse manifest"
  Manifest-->>Bridge: "{ actions, networks, toolMetadata }"
  Bridge->>Actions: "Dynamic import and registerActions(registry)"
  Actions-->>Bridge: "[ name, description, effect, inputSchema, execute ]"
  Bridge->>Bridge: "Build tool.execute and confirmation gate"
  Bridge->>Runtime: "register(scope?, definition)"
  Runtime-->>Bridge: "registration result"
  Bridge->>WebMcp: "registerTool(tool)"
  WebMcp-->>Bridge: "WebMCP registration result"
  Bridge-->>Page: "{ manifestUrl, moduleUrl, tools, runtime, modelContext }"
```

**Diagram sources**
- [universal-bridge.js:60-220](file://priv/static/universal-bridge.js#L60-L220)
- [universal-bridge.js:253-300](file://priv/static/universal-bridge.js#L253-L300)

## Detailed Component Analysis

### Bootstrap Flow

Bootstrap has four clear stages:

1. **Resolve manifest URL.** Relative URLs resolve against `baseUrl`, then `document.baseURI` in a browser, then the module's own URL.
2. **Load manifest.** When `options.manifest` is not supplied, the custom or browser `fetch` retrieves the JSON. Non-OK responses throw a descriptive manifest-load error.
3. **Collect action definitions.** The module requires `actions.version === 1` and `actions.module`. It dynamically imports the action module, calls `registerActions(registry)`, and collects all objects pushed through `registry.register()`.
4. **Register and report.** Tools are built, registered into the Cognizant runtime if present, then registered into Chrome WebMCP if present. The final result includes both host outcomes.

```mermaid
flowchart TD
  Start(["registerUniversalBridge"]) --> Resolve["Resolve manifestUrl from options and baseUrl"]
  Resolve --> HasManifest{"Preloaded manifest?"}
  HasManifest -->|Yes| Collect["Parse manifest and validate actions.version"]
  HasManifest -->|No| Fetch["Use options.fetch or browser fetch"]
  Fetch --> Ok{"Response ok?"}
  Ok -->|No| ManifestError["Throw manifest-load error"]
  Ok -->|Yes| Collect
  Collect --> Validate{"Has actions.module?"}
  Validate -->|No| ModuleError["Throw module-url error"]
  Validate -->|Yes| Import["Import action module via options.loadModule"]
  Import --> RegisterActions["Call registerActions(registry)"]
  RegisterActions --> BuildTools["Wrap each definition into a tool"]
  BuildTools --> RegisterRuntime["Register into Cognizant runtime"]
  RegisterRuntime --> RegisterWebMcp["Register into Chrome WebMCP"]
  RegisterWebMcp --> Report["Return manifestUrl, moduleUrl, tools, runtime, modelContext"]
```

**Diagram sources**
- [universal-bridge.js:15-45](file://priv/static/universal-bridge.js#L15-L45)
- [universal-bridge.js:46-130](file://priv/static/universal-bridge.js#L46-L130)
- [universal-bridge.js:253-300](file://priv/static/universal-bridge.js#L253-L300)

**Section sources**
- [universal-bridge.js:15-45](file://priv/static/universal-bridge.js#L15-L45)
- [universal-bridge.js:46-130](file://priv/static/universal-bridge.js#L46-L130)

### Manifest Contract

The bridge expects `actions.version` to equal `1` and `actions.module` to name a module exporting `registerActions(registry)`. The sample manifest shows additional contract fields:

| Path | Purpose |
| --- | --- |
| `networks[0].name` | Inferred network name used when no explicit scope is provided. |
| `actions.module` | ES module that must accept a registry and push action definitions. |
| `actions.bridge` | Optional relative path pointing at the isolated action-bridge frame. |
| `actions.agentTools` | Ordered list of public action names consumed by test expectations and discovery surfaces. |
| `actions.toolMetadata.name.*` | Optional `method`, `path`, `effect`, and `irreversible` metadata mirrored into built tools. |
| `actions.inputSchemas.name` | Descriptive schemas associated with actions. |

The actual shape accepted by each definition is validated during tool building. A definition must have:

| Definition Field | Type | Notes |
| --- | --- | --- |
| `name` | String | Must be non-empty. |
| `description` | String | Required even when read-only. |
| `execute` | Function | Receives arguments and a minimal host context. |
| `inputSchema` | Plain object | Used as the tool's schema; not parsed by the bridge itself. |
| `effect` | String | Defaults to `"read"` unless metadata supplies another value. |
| `irreversible` | Boolean | Overrides or mirrors `effect === "irreversible"`. |

**Section sources**
- [universal-bridge.js:46-95](file://priv/static/universal-bridge.js#L46-L95)
- [universal-bridge.js:96-165](file://priv/static/universal-bridge.js#L96-L165)
- [agent-manifest.json:125-210](file://priv/static/agent-manifest.json#L125-L210)
- [universal-bridge.md:61-100](file://docs/universal-bridge.md#L61-L100)

### Cognizant Runtime Registration

When a registry is supplied or detected, the bridge adapts to three shapes:

| Host Shape | Detection | Registration Strategy |
| --- | --- | --- |
| Explicit `runtimeRegistry` | `options.runtimeRegistry.register` is a function. | Uses `runtimeScope`, `scope`, or inferred `{ base, network }` scope when supported. |
| `window.__nsweb.engine.actions.register(scope, definition)` | Engine exists beneath `__nsweb.engine`. | Registers with an inferred scope using `engine.top.base` and `engine.top.network.name`. |
| `window.__nsweb.actions.register(definition)` | Legacy actions container exists beneath `__nsweb.actions`. | Single-argument registration. |
| None found | Both lookups fail. | Returns `{ status: "skipped", via: null, count: 0 }`. |

The wrapped `execute` preserves the original definition's `inputSchema`, `effect`, and `irreversible` flags, then forwards arguments with:

| Context Field | Source |
| --- | --- |
| `requestId` | `${requestIdPrefix}-${calls}` unless the host context supplies one. |
| `slyData` | Host context or empty object. |
| `signal` | Host-supplied AbortSignal when present. |

If the Cognizant runtime cannot be initialized because the surrounding page did not mount it, the bridge continues with WebMCP and still returns collected tools.

**Section sources**
- [universal-bridge.js:176-218](file://priv/static/universal-bridge.js#L176-L218)
- [index.js:100-122](file://priv/static/runtime/index.js#L100-L122)
- [universal_bridge_harness.mjs:330-420](file://test/support/universal_bridge_harness.mjs#L330-L420)

### Chrome WebMCP Registration

WebMCP registration uses feature detection rather than version checks:

| API Shape | Call Pattern | Result Via Value |
| --- | --- | --- |
| `registerTool(tool)` | Called once per tool. | `registerTool` |
| `provideContext({ tools })` | Called once with all tools. | `provideContext` |
| Neither present | No registration. | Skipped with `count` of zero. |

Each tool added to WebMCP carries `name`, `description`, `inputSchema`, `effect`, `irreversible`, `annotations`, and `execute`. Annotations map `readOnlyHint` from the action's effect and `destructiveHint` from the action's irreversibility flag.

**Section sources**
- [universal-bridge.js:219-250](file://priv/static/universal-bridge.js#L219-L250)
- [universal_bridge_harness.mjs:95-145](file://test/support/universal_bridge_harness.mjs#L95-L145)

### Action Execution and Irreversible Guard

The bridge keeps the site's original `execute` function. Before running an irreversible action, it asks for confirmation through this order:

1. `options.confirm(request)`.
2. `window.confirm(request.message)` when available in a browser.
3. Absence of either causes `execute` to return `{ ok: false, reason: "confirmation_unavailable" }` without calling the site code.

A declined confirmation returns `{ ok: false, reason: "not_confirmed" }`. Read actions skip confirmation entirely.

The request object contains:

| Field | Value |
| --- | --- |
| `name` | Tool name. |
| `description` | Action description. |
| `effect` | Derived effective effect. |
| `irreversible` | Boolean flag. |
| `arguments` | Arguments passed to `tool.execute`. |
| `message` | Human-friendly prompt text including action name and description. |

```mermaid
flowchart TD
  Call["tool.execute(args, hostContext)"] --> IsIrreversible{"effect is irreversible?"}
  IsIrreversible -->|No| Direct["Run site execute directly"]
  IsIrreversible -->|Yes| ConfirmProvider{"options.confirm defined?"}
  ConfirmProvider -->|Yes| AskConfirm["Call confirm(request)"]
  ConfirmProvider -->|No| BrowserConfirm{"window.confirm exists?"}
  BrowserConfirm -->|Yes| AskConfirm
  BrowserConfirm -->|No| Unavailable["Return { ok: false, reason: 'confirmation_unavailable' }"]
  AskConfirm --> Allowed{"User allowed execution?"}
  Allowed -->|No| NotConfirmed["Return { ok: false, reason: 'not_confirmed' }"]
  Allowed -->|Yes| RunSite["Call site execute with args and context"]
  RunSite --> Return["Return site response"]
  Direct --> Return
```

**Diagram sources**
- [universal-bridge.js:96-165](file://priv/static/universal-bridge.js#L96-L165)

**Section sources**
- [universal-bridge.js:96-165](file://priv/static/universal-bridge.js#L96-L165)
- [universal_bridge_harness.mjs:230-315](file://test/support/universal_bridge_harness.mjs#L230-L315)

### Relationship to Generated Artifacts

`generated/actions.js` is not part of this repository snapshot. The bridge refers to the action module configured by the manifest's `actions.module` field. At runtime:

- The manifest points to `./actions.js` under the static folder.
- Test harnesses verify that the resulting module URL resolves relative to the manifest base.
- The runtime directory provides generated graph and validation artifacts used by the Cognizant kernel and UI, but those are separate from the bridge's action-discovery contract.

To redeploy updated bridge code:

1. Edit the source under `priv/static/universal-bridge.js`.
2. Deploy the updated file to the same origin served under `/universal-bridge.js`.
3. Ensure the updated `agent-manifest.json` and its referenced action module are deployed together.
4. Avoid caching aggressive immutable URLs when iterating during development, because the manifest may later point at a new action module.

**Section sources**
- [universal-bridge.js:20-60](file://priv/static/universal-bridge.js#L20-L60)
- [agent-manifest.json:125-150](file://priv/static/agent-manifest.json#L125-L150)
- [universal_bridge_harness.mjs:160-200](file://test/support/universal_bridge_harness.mjs#L160-L200)

### Kernel and Connection Lifecycle Context

The bridge does not start an LLM connection, but callers should understand the runtime lifecycle around it:

- `priv/static/runtime/index.js` creates an `Engine`, attaches a `TraceBus`, mounts the UI, and exposes `window.__nsweb`.
- The returned `actions.register(scope, definition)` wrapper updates the connected actions catalog and notifies any change listener.
- The kernel module provides config filtering, sly-data redaction rules, ChatMessage types, and URL parsing for external or MCP agent references.

For end-to-end tracing, the bridge produces request identifiers and lets the host supply additional signals. Long-running or cancellable requests can propagate a signal through the executed context when the host provides one.

**Section sources**
- [index.js:1-40](file://priv/static/runtime/index.js#L1-L40)
- [index.js:80-122](file://priv/static/runtime/index.js#L80-L122)
- [kernel.js:1-40](file://priv/static/runtime/kernel.js#L1-L40)
- [kernel.js:40-120](file://priv/static/runtime/kernel.js#L40-L120)

### Error Classes

Two error classes make AI provider failures observable to callers and traces.

#### ProviderError

`ProviderError` wraps opaque browser-side connection failures and adds router-aware guidance. Key behaviors:

| Method | Purpose |
| --- | --- |
| `new ProviderError(message, cause)` | Preserves the underlying error while setting `code = "LLM_NETWORK_ERROR"`. |
| `friendly(error, routerUrl, pageUrl)` | Replaces generic network errors with specific advice for remote or local routers. |
| `isNetworkFailure(error)` | Detects `TypeError` fetch failures, SDK-specific connection errors, and nested causes. |
| `parseUrl(value)` | Safely returns `null` for invalid URLs. |
| `isLocalAddress(hostname)` | Recognizes loopback, local, private-range, and IPv6-formatted hosts. |

`friendly` distinguishes between remote routers, Ollama's default port, HTTPS-to-HTTP mixing, and general CORS problems.

#### ProviderHttpError

`ProviderHttpError` represents a non-success HTTP reply from an OpenAI-compatible provider. It:

- Keeps `status` and a truncated body.
- Exposes `MAX_DETAIL = 160` for the human message.
- Exposes `MAX_BODY = 2000` for traced payload retention.
- Parses several common provider shapes: bare strings, `error.message`, top-level `message`, and `detail`.
- Adds advice based on common status codes such as `401`, `403`, `429`, and server errors.

Callers catching provider errors can distinguish transport failures from provider responses by testing the `name` or `code` values.

**Section sources**
- [provider-error.js:1-92](file://priv/static/runtime/provider-error.js#L1-L92)
- [provider-http-error.js:1-196](file://priv/static/runtime/provider-http-error.js#L1-L196)

## Dependency Analysis

The bridge depends on very little. It relies on standard web APIs plus whatever host provides a registry. The runtime modules depend on generated graph and validation artifacts and on the rest of the runtime package.

```mermaid
graph LR
  Bridge["universal-bridge.js"]
  Manifest["agent-manifest.json"]
  Actions["actions.js"]
  CognitiveRegistry["Cognizant runtime registry"]
  WebMcp["Chrome WebMCP"]
  RuntimeBoot["runtime/index.js"]
  Kernel["runtime/kernel.js"]
  Errors["runtime/provider-error.js<br/>runtime/provider-http-error.js"]

  Bridge --> Manifest
  Bridge --> Actions
  Bridge --> CognitiveRegistry
  Bridge --> WebMcp
  Bridge --> RuntimeBoot
  RuntimeBoot --> Kernel
  RuntimeBoot --> Errors
```

**Diagram sources**
- [universal-bridge.js:1-60](file://priv/static/universal-bridge.js#L1-L60)
- [index.js:1-40](file://priv/static/runtime/index.js#L1-L40)
- [kernel.js:1-30](file://priv/static/runtime/kernel.js#L1-L30)

## Performance Considerations

The bridge performs work once per registration call:

- One JSON fetch for the manifest.
- One dynamic ES module import for the action module.
- One registration pass into the selected Cognizant registry.
- One registration pass into WebMCP.

Execution-time costs are dominated by the site's own action code and HTTP requests. The bridge adds:

- Lightweight input validation during tool building.
- An irreversible-action confirmation gate.
- A numeric call counter plus string concatenation for request IDs.
- Metadata lookups keyed by action name.

Because the bridge does not add a retry layer, request timeout policy, or caching layer, high-volume action use should rely on the hosting application or service worker for those concerns.

## Troubleshooting Guide

### Static Content Delivery Issues

Tests assert that the bridge and discovery paths respond with:

| Assertion | Expected Value |
| --- | --- |
| Status for exposed paths | `200` |
| `access-control-allow-origin` header | `*` |
| Preflight status | `204` |
| Preflight `Access-Control-Allow-Methods` | `GET, HEAD, OPTIONS` |
| Preflight `Access-Control-Allow-Headers` | `Content-Type` |

Static JSON must use `application/json`, while API responses keep `application/vnd.api+json`. Misconfigured MIME mapping can cause agents to reject static manifests or frames to be blocked.

**Section sources**
- [universal_bridge_test.exs:18-75](file://test/ash_desk_web/universal_bridge_test.exs#L18-L75)
- [mime-static-json.md:1-19](file://docs/mime-static-json.md#L1-L19)

### Manifest Loading Errors

Common manifest-related errors include:

| Symptom | Likely Cause |
| --- | --- |
| "`Universal bridge needs fetch`" | Running in a hosted environment where neither a custom `fetch` nor `browser fetch` is available. |
| "`Could not load the agent manifest`" | Network error, wrong URL, CORS block, or non-OK HTTP response. |
| "`actions.version must be 1`" | Stale or incorrectly generated manifest. |
| "`actions.module is required`" | Missing action module declaration. |
| "`Action module must export registerActions(registry)`" | Wrong action module or missing `registerActions` export. |
| Action build errors like missing `name`, `description`, `execute`, or `inputSchema` | Invalid definition pushed into the action registry. |

### Bridging Frame Problems

The action bridge HTML is intentionally minimal. If embedding code fails:

1. Open `/bridge/action-bridge.html` in isolation in a fresh tab.
2. Verify that the frame can reach `./agent-manifest.json`.
3. Confirm that framing is not blocked by the host or content-security policies.
4. Check developer logs for failed manifest fetches.
5. Confirm that the bridge does not try to run actions; the frame is a discovery and sharing boundary.

**Section sources**
- [action-bridge.html:1-18](file://priv/static/bridge/action-bridge.html#L1-L18)
- [universal-bridge.js:46-95](file://priv/static/universal-bridge.js#L46-L95)

### Inspector Tracing

Tracing flows through the runtime's `TraceBus` and engine. The bootstrap function exposes `window.__nsweb = { engine, trace }` after successful initialization. Use these objects to:

- Observe action registration changes.
- Inspect the live actions catalog scoped by base and network.
- Correlate bridge-generated `requestId` values with engine-produced trace events.

The bridge constructs a minimal request context containing `requestId`, `slyData`, and an optional `signal`. Do not assume that the bridge populates full agent-trace payloads; let the runtime's kernel and engine add trace boundaries.

**Section sources**
- [index.js:100-122](file://priv/static/runtime/index.js#L100-L122)
- [universal-bridge.js:118-145](file://priv/static/universal-bridge.js#L118-L145)

### Sandboxing and Worker Constraints

The runtime entry accepts a configurable `sandboxWorkerUrl`, which defaults to `/runtime/sandbox-worker.js`. The Universal Bridge itself does not create sandbox workers; however, when the runtime initializes an engine, sandbox configuration becomes relevant. Typical issues include:

| Problem | Diagnostic |
| --- | --- |
| Sandbox worker URL is blocked by CSP or MIME policy | Inspect the network tab and CSP diagnostics for the worker URL. |
| Worker permissions denied | Run tests against an embedder that allows dedicated web workers. |
| Action executes outside the expected origin context | Compare the bridge-request origin with the configured engine `base` and `network` scope. |

Do not use the bridge alone to infer sandbox boundaries. Treat the action's own domain access patterns and the surrounding page's sandboxing strategy as authoritative.

**Section sources**
- [index.js:50-75](file://priv/static/runtime/index.js#L50-L75)
- [universal-bridge.js:110-145](file://priv/static/universal-bridge.js#L110-L145)

### Compatibility and Content Security Policy

The bridge uses modern JavaScript features:

| Requirement | Reason |
| --- | --- |
| Top-level `await` and dynamic `import(url)` | Used by bootstrap and action-module loading. |
| `queueMicrotask` | Used by auto-init to avoid blocking module evaluation. |
| Optional `location.origin` | Used by error formatting in provider utilities. |
| Optional `window` and `document` | Guarded before auto-init. |
| Trusted Types compliance for embedders | Embedding scripts should ensure that any third-party handlers attached to `confirm` or event targets comply with the page's policy. |

Because the bridge forwards caller inputs straight into site action code, it does not add sanitization beyond basic definition validation. Embedders must treat action inputs as untrusted until their own `execute` implementation validates and authorizes them.

**Section sources**
- [universal-bridge.js:280-333](file://priv/static/universal-bridge.js#L280-L333)
- [provider-http-error.js:1-60](file://priv/static/runtime/provider-http-error.js#L1-L60)

### Testing Integration

The included Node harness exercises the real static action module with stubbed fetch and localStorage. It asserts:

- Correct manifest loading order.
- Deterministic action ordering.
- Cognizant registry keys and execution shape.
- WebMCP tool annotations.
- Read-only actions skipping confirmation.
- Irreversible declines returning `not_confirmed`.
- Missing confirm implementations returning `confirmation_unavailable`.
- Explicit and inferred scope passing.
- Preloaded manifest avoidance of fetch.
- Successful harness reporting line.

Use this harness before redeploying bridge changes. Add new assertions whenever a tool definition shape or registration route changes.

**Section sources**
- [universal_bridge_harness.mjs:1-120](file://test/support/universal_bridge_harness.mjs#L1-L120)
- [universal_bridge_harness.mjs:120-230](file://test/support/universal_bridge_harness.mjs#L120-L230)
- [universal_bridge_harness.mjs:330-441](file://test/support/universal_bridge_harness.mjs#L330-L441)

## Conclusion

The Universal Browser Bridge provides a predictable, host-neutral boundary between static site actions and browser-based agent runtimes. It enforces a strict manifest contract, builds typed tools, protects irreversible operations, reports registration results explicitly, and preserves enough context for runtime tracing without owning the LLM control flow.

For production integration, always:

- Serve `universal-bridge.js`, `agent-manifest.json`, and referenced modules from the same origin.
- Keep the explicit options call when integrating with existing applications.
- Configure `runtimeRegistry` or `modelContext` where automation cannot rely on globals.
- Provide `confirm` when actions can mutate state.
- Validate actions themselves, because the bridge trusts the action's `execute`.
- Redeploy the manifest and action module together with the bridge.

## Appendices

### Quick Start

#### Minimal script integration

Include the bridge as an ES module. The default auto-init loads `./agent-manifest.json`, imports the configured action module, and registers available tools.

| Scenario | Recommended Approach |
| --- | --- |
| Default static page | Include the bridge module without manual setup. |
| Controlled initialization | Disable auto-init and call `registerUniversalBridge`. |
| Tests or bundled builds | Pass `fetch` and `loadModule` overrides. |

The documented inline example path lives under `docs/universal-bridge.md`.

**Section sources**
- [universal-bridge.md:1-60](file://docs/universal-bridge.md#L1-L60)
- [universal-bridge.js:300-333](file://priv/static/universal-bridge.js#L300-L333)

#### Worked example concept

A typical workflow looks like this:

1. Load `registerUniversalBridge` and configure `manifestUrl`, optional `runtimeRegistry`, and optional `modelContext`.
2. Await registration.
3. Read `result.tools` and pick the desired action by name.
4. Call `tool.execute(arguments)`.
5. Inspect the response: read actions return their business data directly, while irreversible actions may return `ok`, `reason`, or the site's native response.

The harness demonstrates listing actions by mapping `registered` and `webMcpTools` arrays, and exercising `search_facilities`, `booking_status`, `submit_offer`, and confirmation flows.

**Section sources**
- [universal_bridge_harness.mjs:160-230](file://test/support/universal_bridge_harness.mjs#L160-L230)
- [universal_bridge_harness.mjs:230-315](file://test/support/universal_bridge_harness.mjs#L230-L315)