# Agent Asset Generator

<cite>
**Referenced Files in This Document**   
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
- [mix.exs](file://mix.exs)
- [agent-manifest.json](file://priv/static/agent-manifest.json)
- [ash_desk.network.json](file://priv/static/ash_desk.network.json)
- [agent-mcp.json](file://priv/static/agent-mcp.json)
- [links.json](file://priv/static/links.json)
- [actions.js](file://priv/static/actions.js)
- [nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)
- [nsdeploy-agent.json](file://priv/static/.well-known/nsdeploy-agent.json)
- [agent-facts.json](file://priv/static/.well-known/agent-facts.json)
- [action-bridge.html](file://priv/static/bridge/action-bridge.html)
- [bridge-agent-manifest.json](file://priv/static/bridge/agent-manifest.json)
- [universal-bridge.md](file://docs/universal-bridge.md)
</cite>

## Table of Contents
1. Introduction
2. Project Structure
3. Core Components
4. Architecture Overview
5. Detailed Component Analysis
6. Dependency Analysis
7. Performance Considerations
8. Troubleshooting Guide
9. Conclusion

## Introduction

The Agent Asset Generator is a deterministic build step that turns the compiled AshDesk domain into static browser and agent artifacts. It is exposed through Mix task `Mix.Tasks.AshAgenticWeb.Gen`. Without flags it regenerates under `priv/static`; with `--check` it writes nothing and fails if the existing files differ from fresh output. This makes it suitable for development regeneration, release generation, and CI verification.

The generator reads public resource attributes, actions, arguments, and JSON:API routes to produce tool definitions. Those definitions describe the five browser tools used by the frontend runtime and the LLM-based specialist agents in the network configuration. The generator itself never performs I/O when constructing its data structures; only explicit calls to `write!/1` perform file operations.

Deterministic generation matters because:
- Caching can reuse previous artifact sets.
- Diffs reveal exact human-visible changes.
- Release audits can prove that deployed artifacts were produced by this generator without manual edits.
- Byte-identical output prevents spurious CI failures caused by hash maps or unordered collections.

## Project Structure

```mermaid
graph TB
  Client["CI or developer shell"] --> GenTask["Mix task<br/>ash_agentic_web.gen"]
  GenTask --> Generator["AshDesk.AgenticWeb.Generator"]
  Generator --> Domain["Compiled AshDomain<br/>AshDesk.BookingDomain"]
  Domain --> ResourceInfo["public_actions<br/>public_attributes<br/>Resource.Info"]
  Generator --> OrderedJson["OrderedJson encoder"]
  Generator --> Manifest["agent-manifest.json"]
  Generator --> Network["ash_desk.network.json"]
  Generator --> Hocon["ash_desk.hocon"]
  Generator --> Links["links.json"]
  Generator --> Actions["actions.js"]
  Generator --> Mcp["agent-mcp.json"]
  Generator --> WellKnown1[".well-known/nsdeploy.json"]
  Generator --> WellKnown2[".well-known/nsdeploy-agent.json"]
  Generator --> Facts[".well-known/agent-facts.json"]
  Generator --> BridgeHtml["bridge/action-bridge.html"]
  Generator --> BridgeManifest["bridge/agent-manifest.json"]
```

**Diagram sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:40-140](file://lib/ash_desk/agentic_web/generator.ex#L40-L140)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)

The task delegates to `Generator.write!()` or `Generator.check()`. The generator composes an ordered list of `{relative_path, content}` pairs under `priv/static`, where some paths live directly at the static root and others under `.well-known/` or `bridge/`.

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Core Components

| Module | Responsibility | Primary Contract |
|---|---|---|
| `Mix.Tasks.AshAgenticWeb.Gen` | Parses Mix CLI options and selects write or check behavior | `run/1` |
| `AshDesk.AgenticWeb.Generator` | Produces pure generated values and optional filesystem writes | `files/`, `write!/1`, `check/1`, `tool_definitions/0`, `static_dir/1` |
| `AshDesk.AgenticWeb.OrderedJson` | Renders insertion-ordered JSON with LF line endings and trailing newline | `object/1`, `encode/1`, `to_plain/1`, `encode_string/1` |
| `mix.exs` | Declares application dependencies including Ash, AshJsonApi, Phoenix, and Jason | `deps/0` |
| Test module | Validates determinism, JSON validity, byte identity, and schema correctness | `agentic_generator_test.exs` |

Key behaviors:

- `files/` returns a list of two-element tuples containing a relative path and binary content.
- `write!/1` creates directories as needed and writes each tuple into `priv/static`.
- `check/1` compares on-disk files with freshly generated strings and returns either `:ok` or `{:error, stale_paths}`.
- `OrderedJson.encode/1` renders objects using a fixed indentation style plus one final newline, which the reference build script compares byte for byte.

**Section sources**
- [generator.ex:40-140](file://lib/ash_desk/agentic_web/generator.ex#L40-L140)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Architecture Overview

```mermaid
sequenceDiagram
  participant User as "Developer or CI"
  participant Task as "Mix.Tasks.AshAgenticWeb.Gen"
  participant Generator as "AshDesk.AgenticWeb.Generator"
  participant Domain as "AshDesk.BookingDomain"
  participant FileSystem as "priv/static"

  User->>Task: "mix ash_agentic_web.gen [--check]"
  Task->>Task: "compile before generating"
  Task->>Task: "parse --check flag"
  alt "no --check"
    Task->>Generator: "write!(opts)"
    Generator->>Generator: "files(opts)"
    Generator->>Domain: "introspect resources, actions, attributes, JSON:API routes"
    Domain-->>Generator: "compiled resource metadata"
    Generator->>FileSystem: "mkdir_p and File.write for each entry"
    FileSystem-->>Generator: "written paths"
    Generator-->>Task: "list of written file paths"
  else "--check"
    Task->>Generator: "check()"
    Generator->>Generator: "files(opts)"
    Generator->>FileSystem: "File.read each expected path"
    FileSystem-->>Generator: "current contents"
    Generator-->>Task: ":ok or {:error, stale_paths}"
  end
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [generator.ex:80-135](file://lib/ash_desk/agentic_web/generator.ex#L80-L135)

## Detailed Component Analysis

### Mix Task Implementation

`Mix.Tasks.AshAgenticWeb.Gen` uses Mix Task conventions and runs compilation first to ensure the compiled domain exists during introspection. It parses `strict: [check: :boolean]`, supports no additional positional arguments, and raises a usage message for unsupported arguments.

Without `--check`, the task calls `Generator.write!()`. With `--check`, it calls `Generator.check()` and converts `{:error, stale_paths}` into an error through `Mix.raise/1`. Normal success prints informational status messages.

Return types and failure points are deliberately simple so CI and developers get clear signals:

- Success: zero exit code and progress text.
- Drift: non-zero exit code listing stale paths and instructing regeneration.
- Bad usage: immediate exception listing accepted arguments.

```mermaid
flowchart TD
  Start(["Run mix ash_agentic_web.gen"]) --> Compile["Compile project"]
  Compile --> Parse["Parse strict options"]
  Parse --> Flags{"--check present?"}
  Flags -->|No| Write["Call Generator.write!"]
  Flags -->|Yes| Check["Call Generator.check"]
  Write --> Written["Print generated file count"]
  Check --> Status{"Result equals :ok?"}
  Status -->|Yes| UpToDate["Print up-to-date message"]
  Status -->|No| Raise["Mix.raise drift error"]
  Written --> End(["Exit 0"])
  UpToDate --> End
  Raise --> Fail(["Exit non-zero"])
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

### Generator Public Interface

The generator exposes four documented public functions and one helper:

| Function | Return type | Behavior |
|---|---|---|
| `files(opts)` | `[generated_file()]` | Builds deterministic relative paths and string contents without writing files. |
| `write!(opts)` | `[String.t()]` | Writes every generated file below `static_dir(opts)` and returns the written absolute paths. |
| `check(opts)` | `:ok \| {:error, [String.t()]}` | Compares disk contents with fresh generation. |
| `tool_definitions()` | `[map()]` | Derives browser tool definitions from the compiled Ash domain. |
| `static_dir(opts)` | `String.t.` | Returns the absolute directory rooted at `priv/static`. |

All JSON-generating parts use `OrderedJson` to guarantee canonical key order and formatting.

#### Deterministic Generation Principle

The design separates computation from mutation:

1. Build pure values through `files/` and `tool_definitions()`.
2. Introspect the compiled domain exactly once per call.
3. Compose structured maps with explicitly ordered entries.
4. Render encoded strings through `OrderedJson.encode/1`.
5. Only then allow `write!/1` to perform filesystem mutations.

This separation enables caching and diffing because consumers can run `files/` repeatedly and compare return lists rather than scanning the filesystem. It also prevents accidental side effects from testing or inspection code paths.

```mermaid
classDiagram
  class Generator {
    +files(opts)
    +write!(opts)
    +check(opts)
    +tool_definitions()
    +static_dir(opts)
    -resources()
    -resource_with_action!(name)
    -facility_resource!()
    -public_action!(resource, name)
    -action_description!(action, resource)
    -json_api_route!(resource, name)
    -tool_definitions_builders()
  }

  class OrderedJson {
    +object(entries)
    +encode(value)
    +to_plain(value)
    +encode_string(value)
    -encode_value(value, depth)
  }

  class ToolDefinition {
    +string name
    +string description
    +string method
    +string path
    +string effect
    +bool irreversible
    +object input_schema
    +string execute
  }

  Generator --> OrderedJson : "renders JSON"
  Generator --> ToolDefinition : "returns tool list"
```

**Diagram sources**
- [generator.ex:40-140](file://lib/ash_desk/agentic_web/generator.ex#L40-L140)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)

**Section sources**
- [generator.ex:40-140](file://lib/ash_desk/agentic_web/generator.ex#L40-L140)

### Introspection and Tool Definitions

Tool definitions are derived from the compiled domain and JSON:API routes:

- `search_facilities` uses the facility resource found by looking for the public attribute `listed_hourly_rate`.
- `booking_status`, `confirm_booking`, and `cancel_booking` map to booking resources exposing those public actions.
- `submit_offer` maps to a resource exposing public action `submit_offer`.
- Each booking-related tool resolves its HTTP method and path through AshJsonApi route information.
- `effect_for/1` treats read actions as `"read"` and all other actions as `"irreversible"`.
- `argument_schema/1` rejects unknown argument types by raising, forcing maintainers to add explicit support instead of silently emitting incorrect schemas.

Excluded private identifiers such as `caller_fingerprint` are removed before generating public input schemas, and required fields are determined by absent nilability and missing defaults.

```mermaid
flowchart TD
  Start(["Build tool definitions"]) --> Facility["Resolve facility resource"]
  Facility --> Booking["Resolve booking actions"]
  Booking --> Offer["Resolve submit_offer action"]
  Offer --> SearchTool["Create search_facilities tool"]
  SearchTool --> BookingTools["Create booking tools"]
  BookingTools --> SubmitTool["Create submit_offer tool"]
  SubmitTool --> Schema["Derive input schemas"]
  Schema --> MethodPath["Derive method and JSON:API path"]
  MethodPath --> Effect["Classify effect as read or irreversible"]
  Effect --> Output(["Return ordered tool list"])
```

**Diagram sources**
- [generator.ex:125-140](file://lib/ash_desk/agentic_web/generator.ex#L125-L140)
- [generator.ex:201-330](file://lib/ash_desk/agentic_web/generator.ex#L201-L330)
- [generator.ex:330-470](file://lib/ash_desk/agentic_web/generator.ex#L330-L470)

**Section sources**
- [generator.ex:125-470](file://lib/ash_desk/agentic_web/generator.ex#L125-L470)
- [agentic_generator_test.exs:120-200](file://test/ash_desk_web/agentic_generator_test.exs#L120-L200)

### Canonical JSON Rendering with OrderedJson

`OrderedJson` represents objects as tuples with a list of pairs. This avoids Erlang/Elixir map ordering, which is intentionally nondeterministic. `encode/1` produces indented pretty JSON ending with exactly one newline. Arrays and nested objects are rendered recursively with consistent two-space indentation. Strings are escaped character by character, including control characters.

This guarantees:

- Stable key order inside `OrderedJson.object/1`.
- Stable array element order.
- Stable indentation across platforms.
- A trailing newline matching the reference JavaScript formatter used by tests.

Because `files/` already orders tuples explicitly before encoding, even keys introduced by different function branches remain reproducible.

**Section sources**
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [agentic_generator_test.exs:40-80](file://test/ash_desk_web/agentic_generator_test.exs#L40-L80)

### Generated Artifact Inventory

Each entry in `files/` defines an output file relative to `priv/static`.

| Relative path | Kind | Purpose |
|---|---|---|
| `agent-manifest.json` | Manifest | Registers the network, agent tools, bridge page, tool metadata, and input schemas. |
| `ash_desk.hocon` | HOCON source | Human-editable source that embeds the generated network JSON. |
| `ash_desk.network.json` | Network definition | LLM agent orchestration, tool routing, specialist instructions, and replacement strings. |
| `links.json` | Discovery link index | Maps generated networks for cross-network linking. |
| `actions.js` | Browser action registry | Implements same-origin JSON:API client logic for browser tools. |
| `agent-mcp.json` | MCP metadata | Declares the MCP protocol, network identity, and availability constraints. |
| `.well-known/nsdeploy.json` | Link service discovery | Publishes exported network links via `.well-known`. |
| `.well-known/nsdeploy-agent.json` | Agent MCP discovery | Same MCP identity as the manifest for agent discovery. |
| `.well-known/agent-facts.json` | NANA agent facts card | Exposes public capabilities and tool descriptions. |
| `bridge/action-bridge.html` | Bridge page | Loads the universal action bridge module. |
| `bridge/agent-manifest.json` | Bridge manifest | Minimal manifest consumed by bridged pages. |

#### Manifest Fields

`agent-manifest.json` is consumed by browsers and agent runtimes. Important fields include:

| Field | Meaning |
|---|---|
| `brand` | Friendly branding displayed to users and tools. |
| `networks[].name` | Internal network identifier. |
| `networks[].front_man` | Default front man agent identity. |
| `networks[].hocon` | Relative path to the generated HOCON source. |
| `networks[].description` | Summary of what visitors and agents can accomplish. |
| `networks[].sample_queries` | Example requests used to guide agent behavior. |
| `llm_router.base_url` and `byok_router` | External model endpoint settings. |
| `peer_policy.mode` | Restricts peer trust; this bundle uses closed mode. |
| `agent_mcp.protocol` | Protocol version consumed by MCP-facing clients. |
| `agent_mcp.available` | Indicates whether MCP functionality is available. |
| `linking.exports` | Networks published by this bundle. |
| `deployment.mode` | Marks the bundle as static. |
| `actions.version` | Action contract version. |
| `actions.module` | Action registry loaded from `actions.js`. |
| `actions.bridge` | Bridged HTML frame loaded for action execution. |
| `actions.agentTools` | Names promoted to model tools. |
| `actions.toolMetadata[tool].method, path, effect, irreversible` | Runtime tool shape. |
| `actions.inputSchemas[tool]` | Per-tool JSON Schema used for validation. |

#### Network Definition Fields

`ash_desk.network.json` configures how LLM specialists call browser tools:

| Field | Meaning |
|---|---|
| `metadata.description` | High-level capability description. |
| `metadata.sample_queries` | Representative user prompts. |
| `llm_config.model_name` | Selected language model. |
| `max_steps` | Maximum reasoning steps for the agent. |
| `cruse.version` | Presentation component protocol version. |
| `commondefs.replacement_strings` | Substitution template values passed to agents. |
| `tools[]` | Agents and toolbox wrappers that form the orchestrator graph. |

The specialist agents are constructed from the derived tool definitions, but their instructions use descriptive text rather than raw executable code. Toolbox agents expose per-browser-tool endpoints referenced by name.

#### MCP Metadata

`agent-mcp.json` identifies the protocol, network name, and front man. It marks `available` as false because the public MCP facade requires a running host beyond the static assets. The same data is duplicated into `.well-known/nsdeploy-agent.json` so discovery finds identical agent identity under both locations.

#### Links

`links.json` declares version 1 and lists the generated network. `.well-known/nsdeploy.json` publishes exports with protocol `nsdeploy-link/v1` and browser-local link updates. These are discovery contracts rather than runtime executors.

#### Bridge Artifacts

`bridge/action-bridge.html` is an iframe-style bridge page. Its comment explicitly states that the build script copies it and that the page should not be edited manually. `bridge/agent-manifest.json` is intentionally minimal and tells the bridge which network and action contract version apply.

The bridge interacts with the generated `actions.js`, but that file contains hand-written runtime plumbing rather than auto-generated tool bodies. The generator's responsibility is to declare `actions.module`, register names in `agentTools`, and keep tool metadata consistent with `actions.js` behavior.

**Section sources**
- [generator.ex:40-120](file://lib/ash_desk/agentic_web/generator.ex#L40-L120)
- [generator.ex:470-624](file://lib/ash_desk/agentic_web/generator.ex#L470-L624)
- [agent-manifest.json:1-211](file://priv/static/agent-manifest.json#L1-L211)
- [ash_desk.network.json:1-144](file://priv/static/ash_desk.network.json#L1-L144)
- [agent-mcp.json:1-7](file://priv/static/agent-mcp.json#L1-L7)
- [links.json:1-6](file://priv/static/links.json#L1-L6)
- [nsdeploy.json:1-18](file://priv/static/.well-known/nsdeploy.json#L1-L18)
- [nsdeploy-agent.json:1-7](file://priv/static/.well-known/nsdeploy-agent.json#L1-L7)
- [agent-facts.json:1-200](file://priv/static/.well-known/agent-facts.json#L1-L200)
- [action-bridge.html:1-18](file://priv/static/bridge/action-bridge.html#L1-L18)
- [bridge-agent-manifest.json:1-10](file://priv/static/bridge/agent-manifest.json#L1-L10)
- [universal-bridge.md:1-119](file://docs/universal-bridge.md#L1-L119)

### Public Interface Contracts

| API | Arguments | Returns | Notes |
|---|---|---|---|
| `files/1` | Keyword list with optional `:root` | List of `{relative_path, binary_content}` | Pure; safe to call from tests. |
| `write!/1` | Optional keyword list | Absolute file paths | Creates directories and writes files. |
| `check/1` | Optional keyword list | `:ok` or `{:error, [relative_path]}` | Fails when generated and disk contents differ. |
| `tool_definitions/0` | None | Ordered list of tool maps | Requires compiled domain. |
| `static_dir/1` | Optional `:root` | Absolute directory string | Defaults current working directory. |

Extending the generator generally means adding new entries to `files/`, deriving their structure from existing tool definitions or explicit constants, and updating tests that enumerate known outputs and validate schema properties. Do not introduce unsorted maps unless they go through `OrderedJson`.

**Section sources**
- [generator.ex:80-140](file://lib/ash_desk/agentic_web/generator.ex#L80-L140)
- [agentic_generator_test.exs:20-80](file://test/ash_desk_web/agentic_generator_test.exs#L20-L80)

### Regeneration Workflow

Use this workflow after changing domain resources, public attributes, actions, or arguments.

1. Inspect the compiled domain to confirm the desired resource, action, attribute, or argument change.
2. Run the default generation command:
   ```bash
   mix ash_agentic_web.gen
   ```
3. Verify affected artifacts:
   - `agent-manifest.json`
   - `ash_desk.network.json`
   - `agent-mcp.json`
   - `.well-known/agent-facts.json`
   - `actions.js` for interface consistency
4. For assertions against the reference build network scripts, run the test suite or refer to the reference documentation described by the generator tests.
5. Commit generated files as part of the release change, not as temporary scratch artifacts.
6. In CI, prefer the verification flow instead of modifying files on checkout.

```mermaid
flowchart TD
  Dev["Change Ash domain"] --> Compile["Compile project"]
  Compile --> Generate["Run generator"]
  Generate --> Inspect["Inspect affected priv/static files"]
  Inspect --> Decision{"Reference scripts or tests pass?"}
  Decision -->|No| Debug["Add support for new type or route"]
  Debug --> Generate
  Decision -->|Yes| Check["Run generator --check"]
  Check --> Ci["Commit generated files"]
  Ci --> Cmp["CI compares --check against committed tree"]
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [generator.ex:80-135](file://lib/ash_desk/agentic_web/generator.ex#L80-L135)

### CI Verification

Add `mix ash_agentic_web.gen --check` to the verification pipeline. The task:

- Compiles the project.
- Builds fresh artifacts in memory.
- Reads every expected file path from the filesystem.
- Compares them to freshly generated bytes.
- Prints “Agentic web assets are up to date” when all match.
- Raises with the list of stale paths otherwise.

Do not regenerate files automatically in CI unless the job intentionally creates and commits new artifacts. Instead, fail fast when generated files are out of sync so reviewers can see meaningful diffs.

**Section sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [generator.ex:100-135](file://lib/ash_desk/agentic_web/generator.ex#L100-L135)
- [agentic_generator_test.exs:40-120](file://test/ash_desk_web/agentic_generator_test.exs#L40-L120)

### Maintaining `actions.js`

`actions.js` must stay synchronized with:

- The names listed in `actions.agentTools`.
- The methods and paths in `actions.toolMetadata`.
- The per-tool input schemas.
- The browser-side endpoint behavior for `/api/facilities`, `/api/bookings/:id/status`, `/api/bookings/:id/confirm`, `/api/bookings/:id/cancel`, and `/api/negotiations`.

If an agent tool is renamed in the domain, update the generator mapping and its corresponding implementation in `actions.js`. If a field is added to a tool’s input schema, update both the generator schema construction and the caller code that sends that field. Tests assert that the generated input schemas match public arguments excluding private fields, so mismatched changes usually appear there first.

**Section sources**
- [actions.js:1-200](file://priv/static/actions.js#L1-L200)
- [generator.ex:470-624](file://lib/ash_desk/agentic_web/generator.ex#L470-L624)
- [agentic_generator_test.exs:120-200](file://test/ash_desk_web/agentic_generator_test.exs#L120-L200)

## Dependency Analysis

The generator depends on the compiled Ash domain and AshJsonApi route metadata. At compile time, the module binds the target domain and network identifiers. At generation time, it asks resource introspection modules for public attributes, public actions, and JSON:API routes.

```mermaid
graph LR
  Task["Mix.Tasks.AshAgenticWeb.Gen"] --> G["AshDesk.AgenticWeb.Generator"]
  G --> OJ["AshDesk.AgenticWeb.OrderedJson"]
  G --> Domain["AshDesk.BookingDomain"]
  Domain --> Info["Ash.Resource.Info<br/>Ash.Domain.Info"]
  G --> JsonApi["AshJsonApi.Resource.Info.routes"]
  G --> Static["priv/static artifacts"]
```

**Diagram sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:40-140](file://lib/ash_desk/agentic_web/generator.ex#L40-L140)

External package coupling appears in `mix.exs`. The generator needs Ash and AshJsonApi to introspect resources and routes. Phoenix and LiveView dependencies are unrelated to asset generation. The build depends on Erlang/Elixir standard library functions for path handling, JSON escaping, and string formatting.

Coupling concerns:

- Tool metadata, network tools, inputs schemas, and manifest actions are derived from shared constants like `@network_name`, `@front_man`, `@site_name`, and `@description`.
- Any new agent artifact should obtain these values from module attributes or central generators instead of duplicating literals.
- The generator does not load the application supervision tree, so it can run without starting services, but it does require the domain to be compiled.

**Section sources**
- [generator.ex:20-80](file://lib/ash_desk/agentic_web/generator.ex#L20-L80)
- [mix.exs:60-139](file://mix.exs#L60-L139)

## Performance Considerations

Asset generation is a batch build operation, not runtime performance critical code. However, deterministic generation still has measurable cost characteristics:

- Domain introspection happens once per generator invocation.
- JSON encoding is proportional to the size of the tool and instruction set.
- Writing files occurs only when `write!/1` is called.
- `check/1` performs a complete filesystem read for every generated path.

Optimization recommendations:

- Cache the result of `files/` in tests and higher-level scripts when multiple comparisons are performed.
- Keep agent instructions concise while preserving behavioral intent to limit JSON payload growth.
- Avoid adding large hard-coded templates to the generator unless they belong under `assets/` or external reference folders.
- Prefer explicit key insertion order over post-processing sorting. Sorting introduces allocation and comparison overhead and can destabilize stable key semantics.

Caching benefits:

- Tests can assert twice on the same `files/` result with confidence.
- Bundlers and publish jobs can cache `priv/static` between builds when dependency inputs do not change.
- Release pipelines can skip full regeneration when prior outputs are validated by `--check`.

## Troubleshooting Guide

### Mixed Task Raises Invalid Usage

The Mix task accepts only the boolean `--check` option and no extra positional arguments. Passing unsupported flags triggers an explicit usage message.

Remedy:

- Verify the spelling of the task name.
- Pass `--check` alone for verification.
- Pass no flags for regeneration.
- Ensure no stray arguments are injected by wrapper scripts.

**Section sources**
- [ash_agentic_web.gen.ex:30-42](file://lib/mix/tasks/ash_agentic_web.gen.ex#L30-L42)

### Malformed Domain Introspection

The generator raises when required domain expectations are not met:

- No resource in the domain exposes a public action by name.
- No facility resource provides the required public attribute.
- An action lacks a description.
- No JSON:API route exists for a required action.
- An argument type is unsupported.

These errors indicate that the domain changed in a way that breaks the assumption enforced by the generator. Common causes include renaming a public action, removing a public attribute, changing the action type, removing a JSON:API route, or adding a custom argument type without `argument_type_entries/1`.

Remedy:

- Confirm the action is public.
- Confirm the resource name or alias matches the domain binding.
- Add a description to the relevant action.
- Add or restore the JSON:API route.
- Extend `argument_type_entries/1` with a deterministic schema mapping.
- Update or adjust tests so the new behavior is intentional.

**Section sources**
- [generator.ex:125-195](file://lib/ash_desk/agentic_web/generator.ex#L125-L195)
- [generator.ex:390-470](file://lib/ash_desk/agentic_web/generator.ex#L390-L470)
- [agentic_generator_test.exs:120-200](file://test/ash_desk_web/agentic_generator_test.exs#L120-L200)

### Missing Dependencies

The generator compiles against `ash`, `ash_json_api`, `phoenix`, and other dependencies declared in `mix.exs`. If dependencies are missing or versions do not supply the expected introspection APIs, compilation or runtime introspection will fail.

Remedy:

- Run dependency resolution commands defined by the project.
- Ensure `ash.setup` is executed before tests that assume setup state.
- Pin compatible versions in `mix.exs` rather than upgrading independently.
- Verify the compiler includes the expected Elixir paths.

**Section sources**
- [mix.exs:60-139](file://mix.exs#L60-L139)
- [ash_agentic_web.gen.ex:31-33](file://lib/mix/tasks/ash_agentic_web.gen.ex#L31-L33)

### Assertion Failures from `--check` Drift

When generated output differs from committed files, `--check` reports stale relative paths. Typical causes are:

- Manual edits to files under `priv/static`.
- Newlines or encoding differences after regeneration.
- Changes to resource attributes or actions without regenerating.
- Updated `actions.js` without updating tool metadata or schemas.
- Changed agent instructions affecting embedded JSON or HOCON.

Remedy:

- Re-run the generator to replace stale files.
- Inspect the git diff before committing.
- Treat unexpected drift as review material rather than suppressing the error.
- If drift is intentional and correct, commit the new generated artifacts.
- Confirm the reference network build script passes after changes.

**Section sources**
- [ash_agentic_web.gen.ex:44-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L44-L53)
- [generator.ex:100-135](file://lib/ash_desk/agentic_web/generator.ex#L100-L135)
- [agentic_generator_test.exs:40-120](file://test/ash_desk_web/agentic_generator_test.exs#L40-L120)

### Outdated `actions.js`

`actions.js` contains hand-written runtime implementations for the five browser tools. Outdated files can show symptoms such as:

- Mismatch between `agentTools` names and function names.
- Missing query parameter handling for `q`.
- Incorrect endpoint paths or Content-Type headers.
- Missing booking confirmation or cancellation request bodies.
- Input schemas expecting fields that the browser code ignores.
- Schema-required fields that the caller does not provide.

Remedy:

- Compare generated tool names with registered function names.
- Compare generated metadata methods and paths with endpoint URLs.
- Compare generated `inputSchemas` with actual arguments sent by each action.
- Rebuild the whole asset set with `mix ash_agentic_web.gen`.
- Run tests to catch mismatches automatically.

**Section sources**
- [actions.js:1-200](file://priv/static/actions.js#L1-L200)
- [generator.ex:470-624](file://lib/ash_desk/agentic_web/generator.ex#L470-L624)
- [agentic_generator_test.exs:120-200](file://test/ash_desk_web/agentic_generator_test.exs#L120-L200)

### Non-deterministic Output

JSON generated through ordinary maps may reorder on subsequent runs depending on the runtime or process lifetime. If artifacts flip randomly, check that object construction goes through `OrderedJson.object/1`.

Remedy:

- Replace map literals with `OrderedJson.object/1` wherever stable JSON ordering is required.
- Verify the output ends with a newline.
- Verify the output uses LF line endings rather than platform-specific CRLF.
- Assert two successive calls to `files/` return identical results.

**Section sources**
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [agentic_generator_test.exs:40-80](file://test/ash_desk_web/agentic_generator_test.exs#L40-L80)

## Conclusion

The Agent Asset Generator follows a clean, deterministic pattern: introspect the compiled domain, compute pure values, render canonical JSON through `OrderedJson`, and optionally persist results. `Mix.Tasks.AshAgenticWeb.Gen` provides a simple CLI surface and strong CI verification through `--check`.

For reliable long-term maintenance, treat `priv/static` as generated output except where files such as `actions.js` require deliberate developer synchronization. Always regenerate after changing domain resources and verify with `--check`. Add new artifacts by extending `files/`, `tool_definitions/0`, and the related tests, while keeping JSON encoding and agent identity consistent with the existing manifest, network, MCP, well-known discovery, and bridge contracts.