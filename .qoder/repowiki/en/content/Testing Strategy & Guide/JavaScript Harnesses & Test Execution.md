# JavaScript Harnesses & Test Execution

<cite>
**Referenced Files in This Document**
- [agentic_actions_harness.mjs](file://test/support/agentic_actions_harness.mjs)
- [universal_bridge_harness.mjs](file://test/support/universal_bridge_harness.mjs)
- [agentic_actions_test.exs](file://test/ash_desk_web/agentic_actions_test.exs)
- [universal_bridge_test.exs](file://test/ash_desk_web/universal_bridge_test.exs)
- [actions.js](file://priv/static/actions.js)
- [universal-bridge.js](file://priv/static/universal-bridge.js)
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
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

This document explains how AshDesk's JavaScript/MJS harnesses exercise generated browser-side code from inside ExUnit tests. Two harness scripts live under `test/support/`:

- `agentic_actions_harness.mjs` — imports `priv/static/actions.js` and the copied browser runtime, registers actions into an in-process `ActionRegistry`, validates each tool's input schema and effect against `agent-manifest.json`, then drives every action through stubbed HTTP calls.
- `universal_bridge_harness.mjs` — exercises `priv/static/universal-bridge.js`, verifying that it loads the manifest, imports `actions.js`, registers definitions into a stub Cognizant registry and WebMCP model context, honors confirmation for irreversible actions, and supports preloaded manifests and scoped registries.

Each Elixir test invokes its harness by spawning a Node process with `System.cmd("node", [...])` and asserts on either an exit status or a specific output line (for example `HARNESS_OK` / `UNIVERSAL_BRIDGE_OK`). The harness scripts report pass/fail by printing these markers and exiting with status `0` on success or `1` on failure.

The purpose of this guide is to make those harnesses understandable: what they import, which static assets they read, how they validate schemas and manifests, and how to run the full suite, individual files, or the harnesses standalone.

[No sources needed since this section provides a conceptual overview without analyzing specific source lines]

## Project Structure

The relevant parts of the repository fall into three layers:

| Layer | Location | Role |
| --- | --- | --- |
| Elixir tests | `test/ash_desk_web/agentic_actions_test.exs`, `test/ash_desk_web/universal_bridge_test.exs` | Spawn `node`, assert on stdout markers and exit codes |
| MJS harnesses | `test/support/agentic_actions_harness.mjs`, `test/support/universal_bridge_harness.mjs` | Import generated static JS, stub `fetch`/`localStorage`, assert behavior |
| Generated/runtime assets | `priv/static/actions.js`, `priv/static/universal-bridge.js`, `priv/static/agent-manifest.json`, `priv/static/runtime/*` | The modules under test |

```mermaid
graph TB
    subgraph "ExUnit tests"
        ACT["agentic_actions_test.exs"]
        UBT["universal_bridge_test.exs"]
    end

    subgraph "MJS harnesses"
        AAH["agentic_actions_harness.mjs"]
        UBH["universal_bridge_harness.mjs"]
    end

    subgraph "Generated runtime assets"
        ACTSJS["actions.js"]
        UBRIDGE["universal-bridge.js"]
        MANIFEST["agent-manifest.json"]
        RUNTIME["priv/static/runtime/*"]
    end

    ACT -->|"System.cmd(\"node\", ...)"| AAH
    UBT -->|"System.cmd(\"node\", ...)"| UBH

    AAH --> ACTSJS
    AAH --> RUNTIME
    AAH --> MANIFEST

    UBH --> UBRIDGE
    UBH --> ACTSJS
    UBH --> MANIFEST
```

**Diagram sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)
- [agentic_actions_harness.mjs:1-120](file://test/support/agentic_actions_harness.mjs#L1-L120)
- [universal_bridge_harness.mjs:1-120](file://test/support/universal_bridge_harness.mjs#L1-L120)

**Section sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)

## Core Components

### agentic_actions_harness.mjs

The Agentic Actions harness is the entry point used by `agentic_actions_test.exs`. Its responsibilities are:

1. **Imports** — it uses `node:assert/strict` and `node:fs`; there are no NPM dependencies, so it runs directly with `node`.
2. **Loads three assets relative to its own location**:
   - `priv/static/runtime/actions.js` (the copied browser runtime),
   - `priv/static/actions.js` (the generated site action module),
   - `priv/static/agent-manifest.json` (the manifest describing agent tools).
3. **Stubs browser APIs** — overrides `globalThis.fetch` and `globalThis.localStorage` so the runtime behaves deterministically without a real browser or server. All captured fetch calls are stored in a local array keyed by `"METHOD URL"`.
4. **Registers actions via the real runtime** — it creates a `runtime.ActionRegistry`, passes a fake `{ register }` implementation, and collects the catalog. It asserts the registered names equal `manifest.actions.agentTools`.
5. **Validates schema fields/types per tool** — for each catalog entry it:
   - asserts `entry.effect` matches the expected effect map (`search_facilities` → `read`, `submit_offer`/`confirm_booking`/`cancel_booking` → `irreversible`),
   - asserts `toolMetadata[effect]` exists and mirrors `effect` and `irreversible`,
   - calls `runtime.checkSchema(entry.inputSchema)` to enforce the schema definition itself,
   - asserts the serialized `inputSchema` does **not** contain disallowed keys such as `caller_fingerprint`, `caller_finger_print`, or `min_acceptable_rate`.
6. **Drives each action** through a helper `run(name, args)` that validates arguments with `runtime.validateData` and invokes `entry.execute` with a request scope containing `requestId`, an `AbortController.signal`, and an empty `slyData` object.
7. **Verifies behavior end-to-end** — `search_facilities`, `booking_status`, `submit_offer` (agreed, rejected, unknown facility), `confirm_booking` (pending, expired, non-pending, missing), `cancel_booking`, plus 5xx and network-error paths, including receipt handling where a failed write becomes an `unknown` receipt and is not retried.
8. **Reports results** — prints `HARNESS_OK <checks>` on success; the top-level `try/catch` prints `HARNESS_FAIL: ...` and exits with code `1` on any assertion failure.

Key validation logic in the harness:

```mermaid
flowchart TD
    Start(["main()"]) --> LoadAssets["Import actions.js + runtime + agent-manifest.json"]
    LoadAssets --> StubBrowser["Override fetch and localStorage"]
    StubBrowser --> Register["Call registerActions with ActionRegistry"]
    Register --> Catalog["Build registry.entries Map + catalog"]
    Catalog --> AssertNames{"catalog.names == manifest.actions.agentTools?"}
    AssertNames -->|No| Fail(["exit 1"])
    AssertNames -->|Yes| LoopEntries["Iterate catalog entries"]
    LoopEntries --> CheckEffect["Check effect matches expectedEffects[name]"]
    CheckEffect --> CheckManifest["Assert manifest toolMetadata effect/irreversible"]
    CheckManifest --> Schema["runtime.checkSchema(inputSchema)"]
    Schema --> NoDisallowed{"inputSchema has no caller_fingerprint<br/>or min_acceptable_rate?"}
    NoDisallowed -->|No| Fail
    NoDisallowed -->|Yes| RunAll["Run each action with stubbed routes"]
    RunAll --> AssertOutcome["Assert ok, reason, calls, receipts"]
    AssertOutcome --> Report["Print HARNESS_OK checks"]
```

**Diagram sources**
- [agentic_actions_harness.mjs:88-185](file://test/support/agentic_actions_harness.mjs#L88-L185)
- [agentic_actions_harness.mjs:186-672](file://test/support/agentic_actions_harness.mjs#L186-L672)

**Section sources**
- [agentic_actions_harness.mjs:1-672](file://test/support/agentic_actions_harness.mjs#L1-L672)

### universal_bridge_harness.mjs

The Universal Bridge harness is used by `universal_bridge_test.exs`. It verifies `priv/static/universal-bridge.js`'s registration behavior:

1. **Imports** — same pattern: `node:assert/strict` and `node:fs`.
2. **Loads assets** — reads `agent-manifest.json` synchronously and dynamically imports `universal-bridge.js`.
3. **Exports check** — asserts `registerUniversalBridge` and `initUniversalBridge` are both exported functions.
4. **Stubs browser APIs** — replaces `globalThis.fetch` and `globalThis.localStorage`; also builds a `manifestFetch` helper that asserts the exact URL used to load the manifest and returns it.
5. **Provides stub hosts** — a simple `runtimeRegistry.register(definition)` collector, a `webMcpTools` array, and a `modelContext.registerTool(tool)` counter.
6. **Calls `registerUniversalBridge`** with `manifestUrl`, `fetch`, `runtimeRegistry`, `modelContext`, `confirm`, and `requestIdPrefix`, asserting:
   - the manifest was fetched exactly once,
   - the returned `result.manifestUrl` and `result.moduleUrl` resolve relative to the manifest,
   - `result.runtime` reports `status: "registered", via: "registry", count: 5`,
   - `result.modelContext` reports `status: "registered", via: "registerTool", count: 5`,
   - `registerTool` is called once per action,
   - both the Cognizant registry and WebMCP receive tools in manifest order,
   - each runtime definition exposes only the keys `["description", "effect", "execute", "inputSchema", "name"]`,
   - each WebMCP tool carries `effect`, boolean `irreversible`, and matching `readOnlyHint`/`destructiveHint`.
7. **Executes actions through the bridge** — reads execute directly without asking confirmation; irreversible actions require confirmation and return `{ ok: false, reason: "not_confirmed" }` when `confirm` rejects.
8. **Covers configuration variants**:
   - Missing hosts produce `{ status: "skipped", via: null, count: 0 }` for both runtime and modelContext while still collecting the tools list.
   - A preloaded `manifest` option avoids fetching.
   - A scoped registry receives `{ base, network }` inferred from the manifest or supplied explicitly via `runtimeScope`.
   - `initUniversalBridge` acts as an alias returning the same result shape.
9. **Reports results** — prints `UNIVERSAL_BRIDGE_OK <checks>`; fails with `UNIVERSAL_BRIDGE_FAIL:` and exit code `1` on assertion errors.

```mermaid
sequenceDiagram
    participant ExUnit as "universal_bridge_test.exs"
    participant Shell as "Node process"
    participant Harness as "universal_bridge_harness.mjs"
    participant Bridge as "universal-bridge.js"
    participant Manifest as "agent-manifest.json"
    participant Actions as "actions.js"

    ExUnit->>Shell: System.cmd("node", harness)
    Shell->>Harness: main()
    Harness->>Manifest: fs.readFileSync
    Manifest-->>Harness: manifest
    Harness->>Actions: import("./actions.js")
    Harness->>Bridge: import("./universal-bridge.js")
    Bridge->>Bridge: collectDefinitions(manifest, options)
    Bridge->>Actions: await actionModule.registerActions(registry)
    Actions-->>Bridge: definitions[]
    Bridge->>Bridge: buildTool(definition, manifest, options, state)
    Bridge->>Shell: registry.register(scope, definition)
    Bridge->>Shell: modelContext.registerTool(tool)
    Bridge-->>Harness: { runtime, modelContext, tools, moduleUrl }
    Harness->>Harness: eq / ok assertions
    Harness-->>Shell: console.log("UNIVERSAL_BRIDGE_OK n checks")
    Shell-->>ExUnit: exit 0
```

**Diagram sources**
- [universal_bridge_harness.mjs:88-185](file://test/support/universal_bridge_harness.mjs#L88-L185)
- [universal-bridge.js:1-80](file://priv/static/universal-bridge.js#L1-L80)

**Section sources**
- [universal_bridge_harness.mjs:1-441](file://test/support/universal_bridge_harness.mjs#L1-L441)

## Architecture Overview

At a high level, ExUnit tests act as thin orchestrators. They locate the harness file, spawn a Node process, and assert on its exit code and stdout. The harness owns all the JavaScript-world concerns: importing static assets, stubbing the environment, invoking the real runtime or bridge, and asserting invariant properties.

```mermaid
graph TB
    subgraph "Elixir layer"
        TACT["agentic_actions_test.exs"]
        TUTB["universal_bridge_test.exs"]
        MC["mix ash_agentic_web.gen"]
    end

    subgraph "Node layer"
        HAAH["agentic_actions_harness.mjs"]
        HUBH["universal_bridge_harness.mjs"]
    end

    subgraph "Static assets"
        ACTS["actions.js"]
        UBR["universal-bridge.js"]
        AMN["agent-manifest.json"]
        RT["runtime/actions.js + runtime/*"]
    end

    MC --> ACTS
    MC --> AMN
    MC --> RT

    TACT --> HAAH
    TUTB --> HUBH

    HAAH --> ACTS
    HAAH --> RT
    HAAH --> AMN

    HUBH --> UBR
    HUBH --> ACTS
    HUBH --> AMN
```

**Diagram sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Detailed Component Analysis

### How ExUnit Invokes the Harnesses

Both tests follow the same shape:

- They compute `@project_root = Path.expand("../..", __DIR__)` and `@harness = Path.join(@project_root, "test/support/<harness>.mjs")`.
- Each defines one `test "..."` block that asserts `File.exists?(@harness)`.
- Inside a `try/rescue`, they call `System.cmd("node", [@harness], cd: @project_root, stderr_to_stdout: true)`.
- On `ErlangError` they `flunk(...)` explaining that Node could not be started.
- If `status != 0` they `flunk(...)` printing the captured output.
- Finally they assert the expected marker string is present in `output`.

| Aspect | `agentic_actions_test.exs` | `universal_bridge_test.exs` |
| --- | --- | --- |
| Module | `AshDeskWeb.AgenticActionsTest` | `AshDeskWeb.UniversalBridgeTest` |
| Base module | `ExUnit.Case, async: false` | `AshDeskWeb.ConnCase, async: false` |
| Harness path | `test/support/agentic_actions_harness.mjs` | `test/support/universal_bridge_harness.mjs` |
| Expected marker | `HARNESS_OK` | `UNIVERSAL_BRIDGE_OK` |
| Additional assertions | none | CORS headers, content-types, preflight responses |

The Elixir side intentionally sets `async: false` because the harness relies on global process state (`globalThis.fetch`, `globalThis.localStorage`) that would otherwise leak between concurrently running tests.

**Section sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)

### Schema and Effect Validation in `agentic_actions_harness.mjs`

The harness enforces several invariants between the generated `actions.js` module and the manifest:

| Assertion | Source concept |
| --- | --- |
| `site.registerActions` is a function | `actions.js` must export `registerActions` |
| `catalog.map(e => e.name) == manifest.actions.agentTools` | Only manifest-declared tools become agent tools |
| `entry.effect === expectedEffects[entry.name]` | Hardcoded effect expectations per tool |
| `toolMetadata[name].effect === entry.effect` | Manifest metadata mirrors the effective effect |
| `toolMetadata[name].irreversible === (entry.effect === "irreversible")` | Irreversible flag derived from effect |
| `runtime.checkSchema(entry.inputSchema)` passes | Schema definitions are well-formed |
| `inputSchema` contains no `caller_fingerprint`, `caller_finger_print`, `min_acceptable_rate` | Disallowed internal keys are stripped |

The hard-coded `expectedEffects` map pins the semantics:

| Tool name | Expected effect |
| --- | --- |
| `search_facilities` | `read` |
| `booking_status` | `read` |
| `submit_offer` | `irreversible` |
| `confirm_booking` | `irreversible` |
| `cancel_booking` | `irreversible` |

**Section sources**
- [agentic_actions_harness.mjs:88-185](file://test/support/agentic_actions_harness.mjs#L88-L185)

### Invocation Flow of Each Action Type

The harness drives each action through `run(name, args)`, which validates arguments and delegates to `entry.execute(args, scope)`. The following flow illustrates the write-before-read guard implemented in `actions.js` and verified by the harness.

```mermaid
flowchart TD
    Start(["action.execute(args)"]) --> ReadState["Read current state (GET status or GET facilities)"]
    ReadState --> StateOk{"Response ok?<br/>status != 404"}
    StateOk -->|No, 404| ReturnNotFound["Return {ok:false, reason:'booking_not_found'}"]
    StateOk -->|No, other| Throw["Throw -> unknown receipt"]
    StateOk -->|Yes| Guard{"Guard passes?<br/>(e.g. facility exists,<br/>booking is pending, not expired)"}
    Guard -->|No| ReturnGuard["Return {ok:false, reason:...}"]
    Guard -->|Yes| Write["POST or PATCH with JSON:API"]
    Write --> WriteOk{"Response.ok ?"}
    WriteOk -->|No, >= 500| ThrowWrite["Throw -> unknown receipt, no retry"]
    WriteOk -->|No, other| ReturnFail["Return {ok:false, reason,...}"]
    WriteOk -->|Yes| ReturnSuccess["Return {ok:true, attributes...}"]
```

**Diagram sources**
- [agentic_actions_harness.mjs:200-672](file://test/support/agentic_actions_harness.mjs#L200-L672)
- [actions.js:1-200](file://priv/static/actions.js#L1-L200)

**Section sources**
- [agentic_actions_harness.mjs:186-672](file://test/support/agentic_actions_harness.mjs#L186-L672)

### `universal-bridge.js` Registration Behavior Under Test

The harness verifies that `universal-bridge.js` performs the following steps:

1. Resolves the manifest URL relative to the base URL.
2. Loads the manifest, throwing if `actions.version !== 1` or `actions.module` is missing.
3. Imports the action module and calls `registerActions(registry)`, rejecting anything that does not export `registerActions`.
4. Builds tool definitions via `buildTool`, which requires `definition.name` to be a non-empty string.
5. Registers definitions into either a provided `runtimeRegistry` or the browser runtime globals, and into `navigator.modelContext` (WebMCP) when available.
6. Returns a result object carrying `runtime`, `modelContext`, and `tools`, with `via` indicating whether registration went through `registry`, `registry-inferred-scope`, `registry-scope`, `registerTool`, or `provideContext`.

The harness covers these scenarios explicitly:

| Scenario | Expected behavior |
| --- | --- |
| Standard registration | `runtime: {status:"registered", via:"registry", count:5}` |
| Inferred scope from manifest location | `scope.base` is `new URL(".", manifestUrl).href`, `scope.network` is `"ash_desk"` |
| Explicit `runtimeScope` passed through | `scope.base` equals the supplied value |
| Missing `modelContext` | `modelContext: {status:"skipped", via:null, count:0}` |
| Neither host present | Both `runtime` and `modelContext` are skipped; `tools` still length 5 |
| Preloaded `manifest` | Zero fetch calls |
| `initUniversalBridge` alias | Same result shape as `registerUniversalBridge` |

**Section sources**
- [universal_bridge_harness.mjs:88-441](file://test/support/universal_bridge_harness.mjs#L88-L441)
- [universal-bridge.js:1-80](file://priv/static/universal-bridge.js#L1-L80)

### Generated Assets and the Mix Task

The `mix ash_agentic_web.gen` task drives asset generation:

- Without flags it writes deterministic files under `priv/static/` via `Generator.write!()`.
- With `--check` it writes nothing and fails if any file on disk differs from freshly generated output.
- It compiles first (`Mix.Task.run("compile")`) and raises a helpful message listing stale files when `--check` detects differences.

Because the harnesses import `priv/static/actions.js` and `agent-manifest.json`, these files must exist before the Node harness can run. Running the generator is therefore a prerequisite.

```mermaid
stateDiagram-v2
    [*] --> Compile : "mix ash_agentic_web.gen [--check]"
    Compile --> CheckMode : "--check present"
    Compile --> WriteMode : "no flags"
    CheckMode --> UpToDate : "no diff"
    CheckMode --> Stale : "files differ"
    UpToDate --> [*]
    Stale --> WriteMode : "run without --check"
    WriteMode --> Generated : "Generator.write!()"
    Generated --> [*]
```

**Diagram sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Dependency Analysis

The dependency graph below shows how the Elixir tests, MJS harnesses, and generated assets relate. The Elixir layer depends only on the presence of the harness file and the Node binary. The harnesses depend on generated artifacts being on disk.

```mermaid
graph LR
    subgraph "Elixir"
        E1["agentic_actions_test.exs"]
        E2["universal_bridge_test.exs"]
    end
    subgraph "Node harnesses"
        N1["agentic_actions_harness.mjs"]
        N2["universal_bridge_harness.mjs"]
    end
    subgraph "Static assets"
        S1["actions.js"]
        S2["universal-bridge.js"]
        S3["agent-manifest.json"]
        S4["runtime/actions.js"]
        S5["runtime/*"]
    end

    E1 --> N1
    E2 --> N2
    N1 --> S1
    N1 --> S3
    N1 --> S4
    N1 --> S5
    N2 --> S2
    N2 --> S1
    N2 --> S3
```

**Diagram sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)
- [agentic_actions_harness.mjs:88-120](file://test/support/agentic_actions_harness.mjs#L88-L120)
- [universal_bridge_harness.mjs:88-120](file://test/support/universal_bridge_harness.mjs#L88-L120)

**Section sources**
- [agentic_actions_harness.mjs:1-672](file://test/support/agentic_actions_harness.mjs#L1-L672)
- [universal_bridge_harness.mjs:1-441](file://test/support/universal_bridge_harness.mjs#L1-L441)

## Performance Considerations

Spawning a Node process per test run introduces a measurable overhead: each `System.cmd("node", [...])` call pays for VM startup, module loading of both the generated `actions.js` and the entire runtime tree under `priv/static/runtime/`, and the fetch/localStorage stub setup. In CI, where these tests may run repeatedly (for example on every commit push), that cost compounds.

Recommendations:

- **Batch multiple assertions within a single harness**. Both harnesses already print a single `HARNESS_OK <n checks>` / `UNIVERSAL_BRIDGE_OK <n checks>` line after running the entire suite of assertions. This means the Node process is started exactly once per ExUnit test case, regardless of how many internal assertions fire. Do not split them into more harnesses unless you need separate fixtures.
- **Skip unnecessary work during fast feedback loops**. For example, run the JS harnesses only when a change touches `priv/static/`, `test/support/*`, or the generator.
- **Reuse cached modules at the shell level if feasible**. Since Node does not persist ES module caches across invocations, avoid splitting related assertions across harnesses just to force re-invocation.
- **Consider parallelizing at the Elixir process boundary rather than within a harness**. Because the harness mutates `globalThis`, keeping the Node process serial is correct; do not attempt to run one harness concurrently with another.
- **Use tag filters in CI** to gate slower harness runs behind explicit tags, so daily builds can stay fast while targeted jobs cover the JavaScript surface.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Node Is Not Installed or Not on PATH

Symptom: the Elixir test rescues an `ErlangError` and flunks with a message such as "Node is required to run the ... harness, but it could not be started".

Cause: `System.cmd("node", ...)` could not start the process.

Resolution: install Node.js and ensure `node` is available in `PATH` for the shell running `mix test`.

**Section sources**
- [agentic_actions_test.exs:18-30](file://test/ash_desk_web/agentic_actions_test.exs#L18-L30)
- [universal_bridge_test.exs:61-75](file://test/ash_desk_web/universal_bridge_test.exs#L61-L75)

### Missing Runtime Assets Under `priv/static/runtime/`

Symptom: the Node harness throws a module resolution error when importing `../../priv/static/runtime/actions.js`.

Cause: the generated runtime bundle does not exist under `priv/static/runtime/`.

Resolution: run `mix ash_agentic_web.gen` before running the JS harness. See the generator task section above for the `--check` variant.

**Section sources**
- [agentic_actions_harness.mjs:88-105](file://test/support/agentic_actions_harness.mjs#L88-L105)
- [ash_agentic_web.gen.ex:30-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L30-L53)

### Mismatched `actions.js` or `agent-manifest.json`

Symptom: the harness flunks early with an assertion such as "registered actions must equal manifest.actions.agentTools" or "manifest effect mismatch for <name>".

Cause: `actions.js` and `agent-manifest.json` are out of sync, typically because the domain changed but the generator was not re-run.

Resolution: re-run `mix ash_agentic_web.gen` and confirm with `mix ash_agentic_web.gen --check`, which fails fast listing stale files.

**Section sources**
- [agentic_actions_harness.mjs:120-175](file://test/support/agentic_actions_harness.mjs#L120-L175)
- [ash_agentic_web.gen.ex:42-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L42-L53)

### Stale Static JSON Assets

Symptom: `universal_bridge_test.exs` fails on content-type or CORS assertions.

Cause: static assets are served without the expected `Content-Type: application/json` or without the proper `Access-Control-Allow-Origin` / preflight headers.

Resolution: verify the router/Plug serves `/universal-bridge.js`, `/agent-manifest.json`, `/ash_desk.network.json`, `/links.json`, `/agent-mcp.json`, and `.well-known/*.json` with `application/json`, and that preflight `OPTIONS` returns `204` with `access-control-allow-methods: GET, HEAD, OPTIONS` and `access-control-allow-headers: Content-Type`.

**Section sources**
- [universal_bridge_test.exs:16-60](file://test/ash_desk_web/universal_bridge_test.exs#L16-L60)

### Output-Based Diagnostics

Both harnesses print diagnostic lines that double as pass/fail signals:

| Harness | Success marker | Failure marker |
| --- | --- | --- |
| `agentic_actions_harness.mjs` | `HARNESS_OK <checks>` | `HARNESS_FAIL: <stack>` + exit `1` |
| `universal_bridge_harness.mjs` | `UNIVERSAL_BRIDGE_OK <checks>` | `UNIVERSAL_BRIDGE_FAIL: <stack>` + exit `1` |

If `mix test` fails, inspect the captured `output` printed by `flunk(...)` to see the Node stack trace.

**Section sources**
- [agentic_actions_harness.mjs:660-672](file://test/support/agentic_actions_harness.mjs#L660-L672)
- [universal_bridge_harness.mjs:430-441](file://test/support/universal_bridge_harness.mjs#L430-L441)

## Conclusion

AshDesk's JavaScript harnesses are intentionally small, dependency-free Node scripts that import the generated `priv/static` assets, stub the browser environment, and assert behavioral invariants. The Elixir tests are minimal shells that invoke them via `System.cmd("node", ...)` and assert on a stable output marker and exit code.

For reliable development and CI:

1. Run `mix ash_agentic_web.gen` whenever the Ash domain, resource actions, or JSON:API routes change, and validate with `mix ash_agentic_web.gen --check`.
2. Keep `actions.js` and `agent-manifest.json` in sync with the generated output.
3. Use `mix test` to run the full suite, narrow to a file or line, apply tag filters, and limit failures as described in the appendices.
4. Keep harnesses batched so each Node process is spawned once per test case.
5. When debugging, read the `HARNESS_OK`/`UNIVERSAL_BRIDGE_OK` counters and the `HARNESS_FAIL`/`UNIVERSAL_BRIDGE_FAIL` traces for immediate diagnosis.

[No sources needed since this section summarizes without analyzing specific files]

## Appendices

### Running the Tests

| Command | Purpose |
| --- | --- |
| `mix test` | Run the full test suite, including both JS harness tests |
| `mix test test/ash_desk_web/agentic_actions_test.exs` | Run only the Agentic Actions tests |
| `mix test test/ash_desk_web/agentic_actions_test.exs:42` | Run only line 42 of the Agentic Actions test file |
| `mix test -t tag_name` | Run only tests tagged with `<tag_name>` |
| `mix test --max-failures N` | Stop the suite after `N` failures, useful for quick feedback |
| `node test/support/agentic_actions_harness.mjs` | Run the Agentic Actions harness standalone from repo root |
| `node test/support/universal_bridge_harness.mjs` | Run the Universal Bridge harness standalone from repo root |

Notes:

- All harness commands must be executed from the repository root, because the harnesses resolve assets relative to `import.meta.url` using `../../priv/static/...`.
- Tagging harness tests lets CI skip them unless changes touch the JavaScript surface.
- `--max-failures` is especially useful in CI to fail fast on mis-generated assets rather than flooding logs with assertion details.

**Section sources**
- [agentic_actions_test.exs:1-34](file://test/ash_desk_web/agentic_actions_test.exs#L1-L34)
- [universal_bridge_test.exs:1-90](file://test/ash_desk_web/universal_bridge_test.exs#L1-L90)