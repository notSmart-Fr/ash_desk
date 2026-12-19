# Universal Bridge (`priv/static/universal-bridge.js`)

A zero-dependency ES module that turns an agentified website into tools for two
hosts: the Cognizant browser runtime (`priv/static/runtime/`) and Chrome WebMCP
(`navigator.modelContext`). It is served at `/universal-bridge.js` with CORS
enabled for cross-origin agent discovery.

## Quick start

Static site with default settings (auto-init):

```html
<script type="module" src="/universal-bridge.js"></script>
```

The module loads `./agent-manifest.json` relative to the page, imports the
manifest's `actions.module` (for example `./actions.js`), calls
`registerActions(registry)` to collect the public action definitions, and then
registers them with whatever hosts are present.

Dynamic site with explicit configuration:

```js
import { registerUniversalBridge } from "/universal-bridge.js";

const result = await registerUniversalBridge({
  manifestUrl: "/agent-manifest.json",
  runtimeRegistry: window.__nsweb?.engine?.actions,
  runtimeScope: window.__nsweb ? {
    base: window.__nsweb.engine.top.base,
    network: window.__nsweb.engine.top.network.name,
  } : undefined,
});
console.log(result.runtime, result.modelContext);
```

To disable browser auto-init before importing manually, set
`globalThis.__UNIVERSAL_BRIDGE_AUTO_INIT__ = false` before the module loads.

## Options

| Option | Purpose |
| --- | --- |
| `manifestUrl` | Manifest URL; default `./agent-manifest.json`. Relative values resolve against `baseUrl`, then `document.baseURI` in a browser, then this module's URL. |
| `baseUrl` | Explicit base for resolving a relative manifest URL. |
| `manifest` | Preloaded manifest object; skips the fetch. The action module still resolves against `manifestUrl`. |
| `fetch` | Custom fetch implementation used only to load the manifest. |
| `actionsUrl` | Override the action module URL; defaults to the manifest's `actions.module`. |
| `loadModule` | Custom module loader; defaults to dynamic `import(url)`. |
| `runtimeRegistry` | Existing Cognizant registry (`register(definition)` wrapper such as the `actions` object returned by `boot()`) or an `ActionRegistry` instance. |
| `runtimeScope` / `scope` | `{ base, network }` passed when `runtimeRegistry` is an `ActionRegistry`-style registry with `register(scope, definition)`. |
| `modelContext` | Override `navigator.modelContext`, useful for hosts and tests. |
| `confirm` | Confirmation function for irreversible actions. Receives `{ name, description, effect, irreversible, arguments, message }` and returns a boolean or a promise of one. |
| `requestIdPrefix` | Prefix for the deterministic action context request ids (`universal-bridge-1`, ...). |

## Manifest expectations

- `actions.version` must be `1`.
- `actions.module` must name an ES module exporting `registerActions(registry)`.
- The module registers definitions shaped like `actions.js`: `name`,
  `description`, `effect`, `inputSchema`, and `execute`.
- `actions.toolMetadata` is optional; when present its `effect` and
  `irreversible` values mirror or fill in the definition metadata.

## Registration behavior

### Cognizant browser runtime

- If `runtimeRegistry` is supplied, each definition is registered into it. A
  wrapper with `register(definition)` receives only the definition. An
  `ActionRegistry` instance (its `register` takes `scope` and `definition`)
  receives `runtimeScope`/`scope`, or an inferred `{ base: new
  URL(".", manifestUrl).href, network: manifest.networks[0].name }` scope.
- Otherwise the bridge looks for the globals created by `runtime/index.js`
  `boot()`: `window.__nsweb.engine.actions` (with `engine.top`) or
  `window.__nsweb.actions`. If neither exists, runtime registration is skipped
  and reported as `{ status: "skipped", count: 0 }`.
- Registered definitions keep the original `inputSchema` and `effect`; the
  wrapped `execute` forwards `args` and a minimal context `{ requestId, slyData }`
  (plus `signal` when supplied by the host).

### Chrome WebMCP (`navigator.modelContext`)

Feature detection picks the available API shape:

- `registerTool(tool)` - called once per action.
- `provideContext({ tools })` - called once with all actions.
- If neither exists, WebMCP registration is skipped.

Each WebMCP tool carries `name`, `description`, `inputSchema`, `execute`,
`effect`, `irreversible`, and `annotations`
(`readOnlyHint: effect === "read"`, `destructiveHint: irreversible === true`).
`execute` calls the site's action with the same minimal context. The bridge
does not run an LLM; the host page or agent decides when to call a tool.

### Irreversible actions

Actions with `effect: "irreversible"` or `irreversible: true` are confirmed
before `execute` runs:

1. `options.confirm(request)` when supplied.
2. Otherwise `window.confirm(request.message)` in a browser.
3. If neither is available, the tool refuses with
   `{ ok: false, reason: "confirmation_unavailable" }` and does not run the
   action.

A declined confirmation returns `{ ok: false, reason: "not_confirmed" }`.
Reading actions skip confirmation and run directly.

## Limitations

- Manifest and action module fetches/imports follow browser CORS rules; serve
  both from the site origin (the bridge's action endpoints are same-origin).
- Chrome WebMCP support is experimental and API shapes may differ; only
  `registerTool` and `provideContext({ tools })` are recognized.
- The bridge forwards the action arguments to the site's existing actions; it
  does not add server-side authorization, validation, or audit logging.
- Auto-init only runs in a browser context; Node/bundler users should call
  `registerUniversalBridge` or `initUniversalBridge` explicitly.
