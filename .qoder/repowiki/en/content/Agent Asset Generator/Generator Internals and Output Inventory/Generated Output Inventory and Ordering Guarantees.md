# Generated Output Inventory and Ordering Guarantees

<cite>
**Referenced Files in This Document**   
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
- [agent-manifest.json](file://priv/static/agent-manifest.json)
- [ash_desk.hocon](file://priv/static/ash_desk.hocon)
- [ash_desk.network.json](file://priv/static/ash_desk.network.json)
- [links.json](file://priv/static/links.json)
- [actions.js](file://priv/static/actions.js)
- [agent-mcp.json](file://priv/static/agent-mcp.json)
- [nsdeploy.json](file://priv/static/.well-known/nsdeploy.json)
- [nsdeploy-agent.json](file://priv/static/.well-known/nsdeploy-agent.json)
- [agent-facts.json](file://priv/static/.well-known/agent-facts.json)
- [action-bridge.html](file://priv/static/bridge/action-bridge.html)
- [bridge-agent-manifest.json](file://priv/static/bridge/agent-manifest.json)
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

## Introduction

`Generator.files/0` is the deterministic producer of AshDesk’s agentic web assets. It derives agent-facing behavior from the compiled `AshDesk.BookingDomain`, its public actions, JSON:API routes, and resource attributes, then returns eleven `{relative_path, content}` tuples rooted at `priv/static`. Every JSON file uses `OrderedJson` to produce sorted-like insertion order with consistent `JSON.stringify(value, null, 2)` formatting and a trailing newline. The generated bundle intentionally excludes private or admin-only artifacts such as lifecycle and server-side caller arguments.

The generator supports three entry points:

| Entry point | Behavior | Return value |
|---|---|---|
| `Generator.files(root:)` | Builds tool definitions and pure file contents | List of `{relative_path, content}` pairs |
| `Generator.write!(root:)` | Creates directories and writes every path under the resolved static root | Absolute written paths |
| `Generator.check(root:)` | Compares on-disk files against fresh output | `:ok` or `{:error, stale_relative_paths}` |

The `static_dir/1` function defaults the project root to `File.cwd!()` and appends `priv/static`, which makes directory-relative invocation safe without changing working-directory semantics across test and production builds.

**Section sources**
- [generator.ex:1-111](file://lib/ash_desk/agentic_web/generator.ex#L1-L111)
- [generator.ex:112-148](file://lib/ash_desk/agentic_web/generator.ex#L112-L148)

## Project Structure

Eleven entries are produced under `priv/static`:

| Relative path | Produced by | Primary consumer | Deterministic key strategy |
|---|---|---|---|
| `agent-manifest.json` | `manifest_definition/1` | Agent launcher and action runtime | Top-level fields use `OrderedJson.object`; nested objects are ordered through the tool pipeline |
| `ash_desk.hocon` | `hocon_source/1` | HOCON-aware network builders | Comment header plus embedded `ash_desk.network.json` binary |
| `ash_desk.network.json` | `network_definition/1` | Cruse-driven LLM agents | Keys created through `OrderedJson.object` preserve insertion order |
| `links.json` | `links_json/1` | Link discovery | Plain stable map encoding |
| `actions.js` | `actions_javascript/1` | Browser action executor | Template rendering with no Elixir map ordering |
| `agent-mcp.json` | `agent_mcp/0` | Agent MCP capability probe | Single-use ordered object emitted directly |
| `.well-known/nsdeploy.json` | `linking/0` | nsdeploy linking protocol | Export order derived from `linking_export/0` |
| `.well-known/nsdeploy-agent.json` | `agent_mcp/0` | Agent MCP probing | Byte duplicate of `agent-mcp.json` content |
| `.well-known/agent-facts.json` | `agent_facts/1` | NANDA Agent Facts Card consumers | Capability list generated from the same ordered tool set |
| `bridge/action-bridge.html` | `bridge_html/0` | Hidden frame for inter-frame action sharing | Normalized template source with LF line endings and trailing newline |
| `bridge/agent-manifest.json` | `bridge_manifest/0` | Bridge action manifest loader | Small manifest with network name and action version |

```mermaid
graph TB
    Generator["Generator.files(root:)"] --> Tools["tool_definitions()"]
    Generator --> Manifest["agent-manifest.json"]
    Generator --> Hocon["ash_desk.hocon"]
    Generator --> Network["ash_desk.network.json"]
    Generator --> Links["links.json"]
    Generator --> Actions["actions.js"]
    Generator --> Mcp["agent-mcp.json"]
    Generator --> Nsdeploy[".well-known/nsdeploy.json"]
    Generator --> McpAgent[".well-known/nsdeploy-agent.json"]
    Generator --> Facts[".well-known/agent-facts.json"]
    Generator --> BridgeHtml["bridge/action-bridge.html"]
    Generator --> BridgeManifest["bridge/agent-manifest.json"]
    Ordered["OrderedJson"] --> Manifest
    Ordered --> Network
    Ordered --> Mcp
    Ordered --> Nsdeploy
    Ordered --> Facts
    Ordered --> BridgeManifest
```

**Diagram sources**
- [generator.ex:79-111](file://lib/ash_desk/agentic_web/generator.ex#L79-L111)
- [ordered_json.ex:27-32](file://lib/ash_desk/agentic_web/ordered_json.ex#L27-L32)

**Section sources**
- [generator.ex:79-111](file://lib/ash_desk/agentic_web/generator.ex#L79-L111)
- [agentic_generator_test.exs:28-54](file://test/ash_desk_web/agentic_generator_test.exs#L28-L54)

## Core Components

### OrderedJson

`OrderedJson` is responsible for byte-identical JSON generation. It represents objects as `{:object, [{key, value}, ...]}` tuples so insertion order is preserved rather than relying on Erlang/Elixir map hashing. Its encoder produces two-space indentation and appends exactly one trailing newline. Because tests validate both `\n` usage and final-newline normalization, this module must not introduce `\r`, omit the newline, or reorder keys.

| Function | Role | Determinism guarantee |
|---|---|---|
| `object/1` | Wraps an ordered key-value list | Key order equals input list order |
| `encode/1` | Formats the entire value tree | Always ends with `\n` |
| `to_plain/1` | Converts the internal structure back to maps/lists | Used only where a normal Elixir term is needed |
| `encode_string/1` | Escapes quotes, backslashes, whitespace, and control characters | Avoids locale-specific string handling |
| `encode_value/1` | Dispatches object, array, primitive, and string cases | Reuses the same escape and spacing rules everywhere |

The test suite requires every JSON file to decode into a plain map and asserts that all generator outputs are LF-only strings ending in `\n`. External verification also compares generated bytes against the Node reference implementation’s expected format.

**Section sources**
- [ordered_json.ex:1-32](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L32)
- [ordered_json.ex:33-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L33-L97)
- [agentic_generator_test.exs:43-54](file://test/ash_desk_web/agentic_generator_test.exs#L43-L54)

### Generator Module Contract

The module exposes five public responsibilities:

| Responsibility | Function | Important contract detail |
|---|---|---|
| Enumerate outputs | `files/1` | Never performs filesystem IO |
| Write outputs | `write!/1` | Calls `File.mkdir_p!/1` and `File.write!/1` for each path |
| Verify outputs | `check/1` | Compares every relative path against fresh output |
| Resolve static directory | `static_dir/1` | Defaults root to `File.cwd!()` |
| Derive tools | `tool_definitions/0` | Depends only on the compiled domain and routes |

Tool derivation raises when required resources, actions, attributes, or JSON:API routes are missing. This prevents silently producing a partially correct manifest. Effects derive from action type: reads become `"read"` and everything else becomes `"irreversible"`, while `irreversible` is also exposed as a boolean flag.

**Section sources**
- [generator.ex:60-111](file://lib/ash_desk/agentic_web/generator.ex#L60-L111)
- [generator.ex:149-248](file://lib/ash_desk/agentic_web/generator.ex#L149-L248)

## Architecture Overview

The following sequence shows the complete producer chain.

```mermaid
sequenceDiagram
    participant Caller as "Caller"
    participant Generator as "Generator.files/1"
    participant Domain as "Ash.Domain.Info"
    participant JsonApi as "AshJsonApi.Resource.Info"
    participant Ordered as "OrderedJson"
    participant Files as "Filesystem"

    Caller->>Generator: files(root)
    Generator->>Domain: inspect resources and actions
    Generator->>JsonApi: resolve route method and path
    JsonApi-->>Generator: route metadata
    Domain-->>Generator: attribute and argument types
    Generator->>Ordered: encode manifest, network, facts, MCP, links, bridge manifest
    Ordered-->>Generator: LF-formatted, trailing-newline content
    Caller->>Generator: write!(root)
    Generator->>Files: mkdir_p + write for each path
    Files-->>Generator: absolute path
```

**Diagram sources**
- [generator.ex:79-148](file://lib/ash_desk/agentic_web/generator.ex#L79-L148)
- [generator.ex:249-327](file://lib/ash_desk/agentic_web/generator.ex#L249-L327)

The verification side runs independently through Node. The test invokes `build_network.mjs --check` over the generated HOCON and manifest, then asserts exit status zero, success wording, and absence of warnings.

```mermaid
flowchart TD
    Test["agentic_generator_test.exs"] --> Node["node build_network.mjs"]
    Node --> Hocon["priv/static/ash_desk.hocon"]
    Node --> Manifest["priv/static/agent-manifest.json"]
    Node --> Validation["Conformance checks"]
    Validation --> Success{"Status 0 and no warnings?"}
    Success -->|"Yes"| Pass["Test passes"]
    Success -->|"No"| Fail["Assertion fails with captured output"]
```

**Diagram sources**
- [agentic_generator_test.exs:74-108](file://test/ash_desk_web/agentic_generator_test.exs#L74-L108)

## Detailed Component Analysis

### asset Inventory

| Relative path | Media type / Consumer | Purpose | Key sub-fields |
|---|---|---|---|
| `agent-manifest.json` | Agent launcher; deployment consumer | Declares brand, peer policy, router configuration, linking protocol, deployment mode, and tool surface | `brand`, `networks.name`, `llm_router.base_url/byok_router/mock`, `allowed_peers`, `peer_policy.mode`, `agent_mcp`, `theme.primary`, `linking.protocol/exports/imports/link_updates`, `deployment.mode`, `actions.version/module/bridge`, `actions.agentTools`, `toolMetadata[effect,irreversible,method,path]`, `inputSchemas` |
| `ash_desk.hocon` | HOCON network builder reference | Human-editable comment header with embedded network metadata and tools | `metadata.description/sample_queries`, `llm_config.model_name`, `max_steps`, `cruse.version`, `commondefs.replacement_strings[site_name,grounding_rules,result_rules,cruse_rules]`, `tools` |
| `ash_desk.network.json` | LLM/Cruse agent graph | Machine-consumed network definition matching the embedded HOCON | Same top-level structure as the HOCON except it omits the comment header |
| `links.json` | nsdeploy link discovery | Lightweight export registry used by link scanners | `version == 1`, `networks.ash_desk == {}` |
| `actions.js` | JavaScript runtime | Registers browser actions that call same-origin JSON:API endpoints | No deterministic-key concern; loaded through `actions.module` |
| `agent-mcp.json` | MCP capability probe | Reports available MCP facade configuration | `protocol`, `network`, `front_man`, `available == false`, `reason` |
| `.well-known/nsdeploy.json` | nsdeploy HTTP discovery | Declares exported network, aliases, and update scope | `protocol`, `exports[network/front_man/aliases/url]`, `imports`, `link_updates.mode == "browser-local"` |
| `.well-known/nsdeploy-agent.json` | Agent MCP discovery | Duplicate of `agent-mcp.json` for agent-side detection | Same fields as `agent-mcp.json` |
| `.well-known/agent-facts.json` | NANDA Agent Facts Card consumer | Provides human and machine-friendly capability declarations | `schema`, `version`, `name/description/provider/homepage/domain/auth`, `agent_network[name/front_man/manifest/network/links]`, `capabilities`, `tools` |
| `bridge/action-bridge.html` | Hidden iframe | Cross-frame action bridge template copied from the shared reference site | CRLF normalized to LF and ending in `\n` |
| `bridge/agent-manifest.json` | Bridge action manifest loader | Minimal bridge context for the shared bridge HTML | `networks[0].name == @network_name`, `actions.version == 1` |

#### agent-manifest.json Consumption

The manifest contains the exact fields agents read during launch and action registration:

| Field | Value | Consumer |
|---|---:---|---|
| `brand` | `AshDesk Assistant` | User-facing agent branding |
| `networks[0].name` | `ash_desk` | Route and bundle association |
| `networks[0].front_man` | `ash_desk_assistant` | Front agent identity |
| `llm_router.base_url` | OTARI v1 URL | Default remote routing endpoint |
| `llm_router.byok_router` | OTARI v1 URL | Bring-your-own-key fallback URL |
| `llm_router.mock` | `false` | Disables offline mock routing |
| `allowed_peers` | Empty array | Rejects external peers by default |
| `peer_policy.mode` | `closed` | Limits execution to local agents and page-local actions |
| `agent_mcp.available` | `false` | Prevents assuming a host-backed MCP proxy |
| `theme.primary` | `#2563eb` | UI accent color supplied to agents and browsers |
| `linking.link_updates.mode` | `browser-local` | Prevents persistent cross-site link state updates |
| `deployment.mode` | `static` | Informs consumers this bundle has no application host |
| `deployment.self_contained_runtime` | `true` | Runtime dependencies ship with the bundle |
| `deployment.direct_byok` | `true` | Allows direct BYOK routing |
| `deployment.direct_mcp_requires_cors` | `true` | Direct MCP requests expect CORS support |
| `deployment.public_mcp_facade` | `false` | Confirms there is no public MCP facade |
| `actions.agentTools` | Five tool names | Selects tools exposed as model functions |
| `toolMetadata.*.effect` | `read` or `irreversible` | Determines mutation risk classification |
| `toolMetadata.*.irreversible` | Boolean copy of effect category | Typed confirmation hint |
| `toolMetadata.*.method/path` | JSON:API HTTP shape | Drives request construction |
| `inputSchemas` | Per-tool schemas | Validates caller-provided parameters before execution |

**Section sources**
- [generator.ex:571-623](file://lib/ash_desk/agentic_web/generator.ex#L571-L623)
- [generator.ex:624-704](file://lib/ash_desk/agentic_web/generator.ex#L624-L704)
- [generator.ex:705-729](file://lib/ash_desk/agentic_web/generator.ex#L705-L729)
- [generator.ex:730-776](file://lib/ash_desk/agentic_web/generator.ex#L730-L776)
- [agent-manifest.json:1-100](file://priv/static/agent-manifest.json#L1-L100)

#### ash_desk.hocon and ash_desk.network.json

Both files share the same logical structure. `ash_desk.hocon` begins with a generated comment header explaining that the file is produced from the generator and that the referenced build script derives the network JSON and discovery files. The network JSON embeds the identical data without comments because HOCON parsing consumes the full document.

Top-level structure:

| Field | Producer | Meaning |
|---|---|---|
| `metadata.description` | Module description constant | Tool-purpose summary |
| `metadata.sample_queries` | Module sample query list | Example user prompts |
| `llm_config.model_name` | `alibaba/qwen3.8-flash` | Selected LLM provider and model identifier |
| `max_steps` | `12` | Agent turn limit |
| `cruse.version` | `1` | Renderer contract version |
| `commondefs.replacement_strings.site_name` | `AshDesk` | Website label injected into instructions |
| `commondefs.replacement_strings.grounding_rules` | Instruction generator | Factual sourcing guardrails |
| `commondefs.replacement_strings.result_rules` | Instruction generator | Status-to-response mapping |
| `commondefs.replacement_strings.cruse_rules` | Instruction generator | Form, table, chart, and presentation constraints |
| `tools` | `network_tools/1` | Four specialist agents plus five toolbox references |

The four specialists are `ash_desk_assistant`, `facility_specialist`, `booking_specialist`, and `arbiter_specialist`. They do not execute HTTP themselves; they orchestrate tool calls through the shared toolbox names such as `website_search_facilities`, `website_booking_status`, `website_submit_offer`, `website_confirm_booking`, and `website_cancel_booking`.

**Section sources**
- [generator.ex:730-776](file://lib/ash_desk/agentic_web/generator.ex#L730-L776)
- [generator.ex:777-896](file://lib/ash_desk/agentic_web/generator.ex#L777-L896)
- [ash_desk.hocon:1-40](file://priv/static/ash_desk.hocon#L1-L40)
- [ash_desk.network.json:1-40](file://priv/static/ash_desk.network.json#L1-L40)

#### links.json

This is the smallest entry. It declares discovery version `1` and exports the `ash_desk` network. The empty map body means the scanner can rely on additional discovery files such as `.well-known/nsdeploy.json` for the actual front-man details.

**Section sources**
- [links.json:1-6](file://priv/static/links.json#L1-L6)

#### actions.js

`actions.js` registers the runtime actions consumed through `actions.module`. It creates a browser-local caller fingerprint through `crypto.randomUUID()` or a compatible fallback and stores it in `localStorage`. Every operation fetches same-origin JSON:API endpoints:

| Action | Endpoint | Outcome rule |
|---|---|---|
| `searchFacilities` | `GET /api/facilities` | Filters returned facility rows by name or category |
| `bookingStatus` | `/api/bookings/:id/status` | Returns `ok:false` for unknown IDs; throws on transport/server failure |
| `submitOffer` | `POST /api/negotiations` | Pre-validates facility existence before sending an offer |
| Confirmation/cancellation transitions | `PATCH /api/bookings/:id/confirm\|cancel` | Throws for 5xx; converts other failures to `ok:false` |

The module treats `ok:false` responses as refused business decisions and throws for unknown outcomes. This design ensures the runtime does not retry failed writes after a server error.

**Section sources**
- [actions.js:1-20](file://priv/static/actions.js#L1-L20)
- [actions.js:20-140](file://priv/static/actions.js#L20-L140)
- [actions.js:140-200](file://priv/static/actions.js#L140-L200)

#### agent-mcp.json and .well-known/nsdeploy-agent.json

Both files expose MCP discovery fields but assert availability as `false`. A static bundle cannot serve a public MCP facade because it has no long-lived application host. The `reason` field documents this constraint for automated consumers.

The test explicitly loads these files as part of the JSON assertion list and verifies they parse as plain objects. The duplicate `nsdeploy-agent.json` mirrors `agent-mcp.json` because different discovery layers expect their own well-known path while describing the same network and front man.

**Section sources**
- [generator.ex:660-669](file://lib/ash_desk/agentic_web/generator.ex#L660-L669)
- [generator.ex:89-92](file://lib/ash_desk/agentic_web/generator.ex#L89-L92)
- [agent-mcp.json:1-7](file://priv/static/agent-mcp.json#L1-L7)
- [nsdeploy-agent.json:1-7](file://priv/static/.well-known/nsdeploy-agent.json#L1-L7)

#### .well-known/nsdeploy.json

The linking protocol declaration includes:

- `protocol: "nsdeploy-link/v1"`
- One export for network `ash_desk`, front man `ash_desk_assistant`, and aliases `[ash_desk, ash_desk_assistant]`
- An empty imports array
- `link_updates.mode: "browser-local"`

The alias list ensures the network remains reachable through either the network name or the front-man name. The browser-local link update mode avoids writing cross-session remote link state.

**Section sources**
- [generator.ex:671-689](file://lib/ash_desk/agentic_web/generator.ex#L671-L689)
- [nsdeploy.json:1-18](file://priv/static/.well-known/nsdeploy.json#L1-L18)

#### .well-known/agent-facts.json

The NANDA Agent Facts Card follows schema `nanda-agent-facts-card/v1` with version `1.0`. Its important top-level sub-fields are:

| Sub-field | Values or Shape |
|---|---|
| `name` | `AshDesk` |
| `description` | Public tool-surface summary |
| `provider` | Object with `name` and `homepage` |
| `homepage` | `/` |
| `domain` | `/` |
| `auth` | `none` |
| `agent_network.name` | `ash_desk` |
| `agent_network.front_man` | `ash_desk_assistant` |
| `agent_network.manifest` | `/agent-manifest.json` |
| `agent_network.network` | `/ash_desk.network.json` |
| `agent_network.links` | `/links.json` |
| `capabilities` | Array mirroring the five public tools |
| `tools` | Parallel capability declaration consumed by card readers |

Each capability or tool entry repeats `name`, `description`, `effect`, `irreversible`, `method`, `path`, and `inputSchema`. Keeping these alongside the manifest avoids redundant tool-description generation elsewhere.

**Section sources**
- [generator.ex:57-59](file://lib/ash_desk/agentic_web/generator.ex#L57-L59)
- [generator.ex:897-940](file://lib/ash_desk/agentic_web/generator.ex#L897-L940)
- [agent-facts.json:1-35](file://priv/static/.well-known/agent-facts.json#L1-L35)

#### bridge/action-bridge.html

This HTML template is sourced from `_reference/agentic-web/skills/agentify-website/templates/bridge/action-bridge.html` at compile time. The generator copies it into `bridge/action-bridge.html`. Its contract includes:

- CRLF line endings normalized to LF
- Trailing newline preserved by normalization
- A `<script type="module">` tag referencing `../runtime/action-bridge.js`
- Comments explaining that the reference script builds this bridge and that frame-blocking rules apply

The bridge allows another agent-hosted page to open a hidden frame, load `agent-manifest.json` from the same folder, and share only the actions listed by the manifest. If no site-specific actions are present, the bridge shares nothing and executes no site code.

**Section sources**
- [generator.ex:60-61](file://lib/ash_desk/agentic_web/generator.ex#L60-L61)
- [action-bridge.html:1-18](file://priv/static/bridge/action-bridge.html#L1-L18)
- [agentic_generator_test.exs:43-54](file://test/ash_desk_web/agentic_generator_test.exs#L43-L54)

#### bridge/agent-manifest.json

This is intentionally minimal. It asserts that `networks[0].name` equals the generator’s network constant and that `actions.version` equals `1`. Bridge code relies on it to identify which network context the running action should belong to, separate from the full deployment-oriented `agent-manifest.json`.

**Section sources**
- [generator.ex:88-92](file://lib/ash_desk/agentic_web/generator.ex#L88-L92)
- [generator.ex:90-92](file://lib/ash_desk/agentic_web/generator.ex#L90-L92)
- [bridge-agent-manifest.json:1-10](file://priv/static/bridge/agent-manifest.json#L1-L10)

## Dependency Analysis

```mermaid
graph LR
    Domain["Compiled BookingDomain"] --> Tools["tool_definitions()"]
    Routes["JSON:API routes"] --> Tools
    Attr["Public attributes"] --> Tools
    Args["Action arguments"] --> InputSchemas["inputSchemas"]
    Tools --> Manifest["agent-manifest.json"]
    Tools --> Network["ash_desk.network.json"]
    Tools --> Facts[".well-known/agent-facts.json"]
    Tools --> BridgeManifest["bridge/agent-manifest.json"]
    SiteName["@site_name"] --> Hocon["ash_desk.hocon"]
    SiteName --> Network
    Ordered["OrderedJson"] --> Manifest
    Ordered --> Network
    Ordered --> Facts
    Ordered --> BridgeManifest
```

**Diagram sources**
- [generator.ex:149-248](file://lib/ash_desk/agentic_web/generator.ex#L149-L248)
- [generator.ex:571-776](file://lib/ash_desk/agentic_web/generator.ex#L571-L776)
- [ordered_json.ex:27-64](file://lib/ash_desk/agentic_web/ordered_json.ex#L27-L64)

Key coupling observations:

1. **Domain → Tool Surface:** Changes to public attributes, action names, descriptions, argument types, or JSON:API routes propagate automatically to the manifest, network, facts card, tool metadata, and input schemas.
2. **OrderedJson → JSON Stability:** Only generators emitting JSON through `OrderedJson.encode/1` participate in byte-stability guarantees. Files produced by string templates or raw Elixir map conversion depend on their own stability assumptions.
3. **Bridge Templates → Static Copy:** `bridge/action-bridge.html` is copied from an external `_reference/...` path, so changes to the shared reference template change generated output even if no Agentic Web code changes.
4. **External Verification → CI:** The Node-based conformance check acts as a second validator independent of Elixir’s JSON encoder. Tests require exit status `0`, the success message, and absence of `WARN`.

**Section sources**
- [generator.ex:571-776](file://lib/ash_desk/agentic_web/generator.ex#L571-L776)
- [agentic_generator_test.exs:74-108](file://test/ash_desk_web/agentic_generator_test.exs#L74-L108)

## Performance Considerations

Generator performance is driven primarily by domain introspection rather than I/O. `files/0` itself performs no disk access; all expensive work happens inside `tool_definitions/0` and its helpers. Filesystem operations are separated into `write!/0`, which performs explicit `mkdir` and write calls per path, and `check/0`, which reads every existing file and compares it to freshly computed content.

For typical small domain graphs like `BookingDomain`, this is negligible. For domains with many resources, the bottleneck is:

| Operation | Complexity | Recommendation |
|---|---:|---|
| Resource enumeration | Linear over resources | Cache if reinvoked frequently within a single process |
| Action lookup | Linear per resource | Prefer `Enum.find` on already filtered resource lists |
| Route lookup | Linear over registered routes | Fail fast when no route exists |
| Schema encoding | Proportional to total fields | Keep property order intentional to avoid downstream diffs |
| Filesystem comparison | Linear in number of generated files | Call once after regeneration, not inside hot loops |

Because every generator run emits LF-encoded content with a single trailing newline, tests and reference scripts can compare binaries directly without trimming, decoding, or platform-specific newline expansion.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Generator Check Fails

`Generator.check/1` returns `{:error, stale_relative_paths}` when any on-disk file differs from the fresh output. The most common causes are:

| Symptom | Likely cause | Resolution |
|---|---|---|
| File differs | Manual edit outside the generator | Regenerate with `Generator.write!(root: project_root)` |
| Missing file | Deleted or never generated | Run `Generator.write!/1`; it creates parent directories automatically |
| Different line endings | Text editor converted LF to CRLF | Ensure UTF-8/LF settings in editor and VCS diff tool |
| Missing trailing newline | Hand edited terminator | Restore through `Generator.write!/1` or normalize to a single trailing `\n` |
| Nonexistent root directory | Wrong project root | Use `Generator.check(root: Path.expand("/absolute/project/root"))` |

The suite specifically asserts that checking against a nonexistent directory still behaves predictably by not returning `:ok`.

**Section sources**
- [generator.ex:112-136](file://lib/ash_desk/agentic_web/generator.ex#L112-L136)
- [agentic_generator_test.exs:55-66](file://test/ash_desk_web/agentic_generator_test.exs#L55-L66)

### Private Identifier Leak

Tests assert that generated outputs must not contain forbidden identifiers such as `min_acceptable_rate` or `caller_fingerprint`. These names appear in the runtime and internal domain layer but must remain excluded from public bundles.

| Field | Required treatment | Rationale |
|---|---|---|
| `caller_fingerprint` | Excluded from `inputSchemas` | Internal client correlation handle |
| `min_acceptable_rate` | Not exposed as public attribute | Internal domain threshold |
| `universal-bridge.js` | Also scanned for forbidden text | Shared runtime is treated as part of generated safety expectations |

If a public resource or action introduces a new field, generate and verify again before committing.

**Section sources**
- [generator.ex:32-37](file://lib/ash_desk/agentic_web/generator.ex#L32-L37)
- [agentic_generator_test.exs:34-36](file://test/ash_desk_web/agentic_generator_test.exs#L34-L36)
- [agentic_generator_test.exs:66-72](file://test/ash_desk_web/agentic_generator_test.exs#L66-L72)

### Node Conformance Failure

The test spawns Node with `build_network.mjs` and passes:

- `priv/static/ash_desk.hocon`
- `--manifest priv/static/agent-manifest.json`
- `--check`

Failure typically indicates a mismatch between Elixir-generated JSON and the Node formatter. Common issues include key-order differences, unexpected integer representation, missing newline, or changed embedding logic in `ash_desk.hocon`. Capture the combined stdout/stderr, verify the exit code, and confirm the message contains `OK: these files are up to date:` without `WARN`.

**Section sources**
- [agentic_generator_test.exs:74-108](file://test/ash_desk_web/agentic_generator_test.exs#L74-L108)

### Missing Domain Primitives

The generator raises hard errors for:

- A resource without a `listed_hourly_rate` public attribute
- A missing public action on a required resource
- A missing public action description
- A missing JSON:API route
- An unsupported Ash argument type

These failures signal incomplete domain evolution rather than generator bugs. Add or rename the required primitive, or adjust the corresponding tool definition.

**Section sources**
- [generator.ex:149-221](file://lib/ash_desk/agentic_web/generator.ex#L149-L221)

## Conclusion

`Generator.files/0` transforms a compiled booking domain into eleven carefully scoped static files. The manifest, network JSON, MCP declaration, link discovery, facts card, and bridge manifest all agree about the five public tools. Ordered JSON preserves insertion order, enforces LF line endings, and adds a trailing newline, giving byte-identical output across runs. `Generator.write!/1` and `Generator.check/1` provide deterministic installation and validation contracts, while the external `build_network.mjs --check` step closes the loop between Elixir generation and JavaScript ecosystem consumers. The result is a reproducible agentic web bundle whose public surface changes only when the underlying public domain evolves.

[No sources needed since this section summarizes without analyzing specific files]