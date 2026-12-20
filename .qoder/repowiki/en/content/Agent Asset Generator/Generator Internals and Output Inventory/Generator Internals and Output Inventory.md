# Generator Internals and Output Inventory

<cite>
**Referenced Files in This Document**
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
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

`AshDesk.AgenticWeb.Generator` is the deterministic builder behind AshDesk’s agentic web assets. It reads one compiled Ash domain, locates public actions and attributes, derives JSON:API routes, constructs five agent-facing tool definitions, and returns eleven generated files as pure `{relative_path, content}` tuples under `priv/static`.

The module exposes three primary contracts:

| Contract | Return type | Side effects | Typical use |
|---|---|---|---|
| `files/0` or `files/opts` | List of `{relative_path, content}` tuples | None | Test discovery, snapshot comparison, virtual file rendering |
| `write!/0` or `write!/opts` | List of absolute output paths | Creates directories and writes files | Build tasks and release generation |
| `check/0` or `check/opts` | `:ok` or `{:error, stale_relative_paths}` | Only reads disk files | CI determinism checks |
| `static_dir/0` or `static_dir/opts` | Absolute path string | None | Path resolution for tests and tasks |

All JSON artifacts are produced through `AshDesk.AgenticWeb.OrderedJson`, whose key order is explicitly preserved so that repeated builds and reference validators produce byte-identical outputs with a trailing newline. The generator also intentionally omits administrative resources such as `read_floor`, `expire`, `create`, `update`, `destroy`, and plain `read` from its public tool set.

**Section sources**
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)

## Project Structure

The generator is implemented entirely in one Elixir module, but it conceptually depends on several parts of the repository:

```mermaid
graph TB
  Generator["Generator<br/>files, write!, check, static_dir"]
  OrderedJson["OrderedJson<br/>deterministic key ordering"]
  Domain["BookingDomain<br/>resources and JSON:API extension"]
  Tools["Tool maps<br/>search_facilities to cancel_booking"]
  Manifest["agent-manifest.json"]
  Network["ash_desk.network.json<br/>agents + tools"]
  HOCON["ash_desk.hocon"]
  Actions["actions.js<br/>browser action registry"]
  Facts[".well-known/agent-facts.json"]
  Bridge["bridge/action-bridge.html"]

  Generator --> OrderedJson
  Generator --> Domain
  Generator --> Tools
  Tools --> Manifest
  Tools --> Network
  Tools --> HOCON
  Tools --> Actions
  Tools --> Facts
  Generator --> Bridge
```

**Diagram sources**
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

The build task referenced by the generated HOCON header is defined outside this generator implementation, in `mix/tasks/ash_agentic_web.gen.ex`. The corresponding test validates that the task module exists and exports a runnable `run/1` function.

## Core Components

### Public API contract

| Function | Signature | Purpose | Determinism rules |
|---|---|---|---|
| `files` | `_opts \\ []` | Returns all generated files without touching disk | Depends only on the compiled domain; same inputs always return equal tuples |
| `write!` | `opts \\ []` | Creates `priv/static` trees and writes every tuple | Uses `Path.dirname/1` to create missing parent directories before writing |
| `check` | `opts \\ []` | Compares fresh output against existing files | Returns `:ok` when no differences exist, otherwise the list of stale relative paths |
| `static_dir` | `opts \\ []` | Resolves the target directory | Defaults to `File.cwd!()` combined with `priv/static` |
| `tool_definitions` | No arguments | Introspects the domain and returns ordered tool maps | Returns the same five names each time |

`write!/1` calls `files/1`, joins each relative path to the static directory, creates the containing directory, and writes binary content. It returns the full output path for every created file. `check/1` performs the inverse comparison without modifying anything on disk.

**Section sources**
- [generator.ex:65-150](file://lib/ash_desk/agentic_web/generator.ex#L65-L150)

### The eleven generated files

| Relative path | Media type / producer | Consumer | Purpose |
|---|---|---|---|
| `agent-manifest.json` | Ordered JSON object | Agent frontend, runtime loader | Declares brand, LLM router, network links, theme, deployment mode, and action metadata |
| `ash_desk.hocon` | HOCON text source | Reference `build_network.mjs`, offline bundle tooling | Embeds the network JSON with an explanatory generator comment prefix |
| `ash_desk.network.json` | Ordered JSON object | Web agent runner, specialist agents | Contains LLM configuration, replacement strings, and the six agent tool maps |
| `links.json` | Ordered JSON object | Discovery system | Maps the `ash_desk` network alias for browser-side linking |
| `actions.js` | JavaScript module | Same-origin browser runtime | Registers `searchFacilities`, `submitOffer`, `book*` actions and forwards them to the site's JSON:API endpoints |
| `agent-mcp.json` | Ordered JSON object | MCP discovery layer | Publishes protocol, front man, and the closed availability reason for static bundles |
| `.well-known/nsdeploy.json` | Ordered JSON object | nsdeploy linking client | Declares link protocol, network export, aliases, and browser-local update behavior |
| `.well-known/nsdeploy-agent.json` | Ordered JSON object | Agent MCP facade discovery | Duplicates the agent MCP descriptor so discovery remains stable without application hosting |
| `.well-known/agent-facts.json` | Ordered JSON object | NANDA agent facts card consumer | Describes capabilities, endpoints, tool schemas, and networking identifiers |
| `bridge/action-bridge.html` | HTML template | Bridge host iframe | Sourced from an external bridge template and normalized to LF line endings |
| `bridge/agent-manifest.json` | Ordered JSON object | Bridge action bootstrap | Declares networks and a placeholder versioned actions entry for the bridge context |

The JSON outputs share a strict contract: they must decode into maps, not arrays, and none may contain forbidden private identifiers such as `caller_fingerprint` or `min_acceptable_rate`. The HOCON file must embed `ash_desk.network.json`, begin with the expected generator comment, and keep LF-only line endings ending with `\n`.

**Section sources**
- [generator.ex:70-150](file://lib/ash_desk/agentic_web/generator.ex#L70-L150)
- [generator.ex:1000-1051](file://lib/ash_desk/agentic_web/generator.ex#L1000-L1051)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)

## Architecture Overview

The generator follows a single-direction pipeline: domain → resource/action introspection → tool map → multiple static consumers.

```mermaid
flowchart TD
  Start(["files(opts)"]) --> Introspect["Introspect BookingDomain via Ash.Domain.Info.resources"]
  Introspect --> FindFacility{"Resource with public listed_hourly_rate?"}
  FindFacility -->|No| FacilityError["Raise missing facility error"]
  FindFacility -->|Yes| LocateBookings["Locate booking_status action"]
  LocateBookings -->|No| ActionError["Raise missing action error"]
  ActionError --> Stop(["Runtime failure"])
  LocateBookings --> SubmitOffer["Locate submit_offer action"]
  SubmitOffer -->|No| ActionError
  SubmitOffer --> BuildTools["Build five tool maps"]
  BuildTools --> Manifest["Derive agent-manifest.json"]
  BuildTools --> Network["Derive ash_desk.network.json"]
  BuildTools --> Schema["Derive JSON input schemas"]
  BuildTools --> Actions["Derive actions.js"]
  BuildTools --> Facts[".well-known/agent-facts.json"]
  Manifest --> Emit(["Return eleven files"])
  Network --> Emit
  Schema --> Emit
  Actions --> Emit
  Facts --> Emit
```

**Diagram sources**
- [generator.ex:135-260](file://lib/ash_desk/agentic_web/generator.ex#L135-L260)
- [generator.ex:260-420](file://lib/ash_desk/agentic_web/generator.ex#L260-L420)
- [generator.ex:420-624](file://lib/ash_desk/agentic_web/generator.ex#L420-L624)

The pipeline starts with `files/1`, which delegates to `tool_definitions/0`. That function finds three domain pieces, then returns exactly five named tool maps. Every downstream artifact—manifest, network, HOCON, JavaScript, MCP descriptor, and facts card—is derived from either the complete tool collection or those individual tools.

**Section sources**
- [generator.ex:135-260](file://lib/ash_desk/agentic_web/generator.ex#L135-L260)
- [generator.ex:420-624](file://lib/ash_desk/agentic_web/generator.ex#L420-L624)

## Detailed Component Analysis

### Tool definition pipeline

`tool_definitions/0` locates facilities, bookings, and negotiation offers by inspecting `AshDesk.BookingDomain`. It then returns these five tools in a fixed order:

| Tool name | Backing resource | Backing action | Method | Effect | Route role |
|---|---|---|---|---|---|
| `search_facilities` | Facility | `read` | `GET` | `read` | Static controller at `/api/facilities` |
| `booking_status` | Booking | `booking_status` | JSON:API-detected | `read` | `/api/bookings/:id/status` |
| `submit_offer` | NegotiationOffer | `submit_offer` | JSON:API-detected | `irreversible` | `/api/negotiations` |
| `confirm_booking` | Booking | `confirm` | JSON:API-detected | `irreversible` | `/api/bookings/:id/confirm` |
| `cancel_booking` | Booking | `cancel` | JSON:API-detected | `irreversible` | `/api/bookings/:id/cancel` |

The facility search tool is treated specially because it has no JSON:API route by design. Its method and path are hard-coded to represent the thin public facilities endpoint, while its description includes all humanized public attribute names.

For every other tool, the module resolves its public action, its JSON:API route, the HTTP method derived from the route's method or type, and whether the action is a plain read. It then attaches an input schema and the camelized Elixir function name used by the browser runtime.

```mermaid
flowchart LR
  Domain["BookingDomain"]
  Resources["Ash.Domain.Info.resources"]
  Attributes["Public attributes"]
  Actions["Public actions"]
  Routes["AshJsonApi.Resource.Info.routes"]

  Facility["Facility<br/>listed_hourly_rate"]
  Booking["Booking<br/>booking_status, confirm, cancel"]
  Offer["NegotiationOffer<br/>submit_offer"]

  Map["Five tool maps"]

  Domain --> Resources
  Resources --> Attributes
  Resources --> Actions
  Actions --> Routes

  Attributes --> Facility
  Booking --> Actions
  Offer --> Actions

  Facility --> Map
  Booking --> Map
  Offer --> Map
```

**Diagram sources**
- [generator.ex:260-420](file://lib/ash_desk/agentic_web/generator.ex#L260-L420)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

**Section sources**
- [generator.ex:260-420](file://lib/ash_desk/agentic_web/generator.ex#L260-L420)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Schema derivation for submit_offer

The `submit_offer` input schema demonstrates the generator's strict argument-handling logic:

1. **Argument filtering.** All arguments from the public `submit_offer` action are processed except those named `caller_fingerprint`, which belongs to the excluded-arguments list.
2. **Property construction.** Each retained argument becomes a string-keyed property using `Atom.to_string(argument.name)`.
3. **Required list.** A required argument must satisfy both conditions:
   - `allow_nil?` is `false`.
   - The argument has no `default` value.
4. **Type mapping per Ash.Type:**
   - `Ash.Type.UUID`: string with length bounds.
   - `Ash.Type.UtcDatetimeUsec`: string with ISO date-time length bounds.
   - `Ash.Type.Integer`: integer type plus optional `minimum` and `maximum` constraint projections.
   - `Ash.Type.Decimal`: number type; numeric minimum values are converted to integers when exact after rounding, otherwise floats.
   - `Ash.Type.String`: string type plus optional `minLength` and `maxLength` from constraint projection.
   - `Ash.Type.Boolean`: boolean type.
5. **Constraint projection.** Integer and String mappings project `min`/`max` or `min_length`/`max_length` only when present as integer constraints.
6. **Default handling.** Only Boolean defaults appear directly in the generated schema. All other defaults remain in the domain and are deliberately omitted from the published schema.
7. **Descriptions.** Custom descriptions override default descriptions for documented argument names; others receive a generated humanized label.
8. **Object structure.** Properties become an `OrderedJson.object`, the required list is included only when non-empty, and `additionalProperties` is always `false`.

The resulting required list for `submit_offer` is `[facility_id, start_time, hours, max_budget]`. The optional arguments `max_budget` and `include_flexible_cancellation` appear under `properties`, while `caller_fingerprint` never appears anywhere in the generated schema or documentation.

```mermaid
flowchart TD
  Action["Public submit_offer action"]
  Filter["Reject caller_fingerprint"]
  Arguments["Retained arguments"]
  TypeMap["Map Ash.Type to JSON Schema base"]
  Constraints["Project min, max, min_length, max_length"]
  Required["Build required from nilable + defaulted args"]
  Object["Ordered JSON object<br/>additionalProperties = false"]

  Action --> Filter
  Filter --> Arguments
  Arguments --> TypeMap
  TypeMap --> Constraints
  Arguments --> Required
  Constraints --> Object
  Required --> Object
```

**Diagram sources**
- [generator.ex:340-520](file://lib/ash_desk/agentic_web/generator.ex#L340-L520)

**Section sources**
- [generator.ex:340-520](file://lib/ash_desk/agentic_web/generator.ex#L340-L520)
- [agentic_generator_test.exs:120-240](file://test/ash_desk_web/agentic_generator_test.exs#L120-L240)

### Manifest fields

The manifest encodes agent identity, routing, peer policy, theme, discovery links, deployment settings, and action metadata.

| Field | Producer function | Meaning |
|---|---|---|
| `brand` | `manifest_definition/1` | Human-readable agent brand |
| `networks` | `network_summary/1` | One summary referencing `ash_desk.network.json` |
| `llm_router` | `llm_router/1` | LLM endpoint configuration and BYOK routing |
| `allowed_peers` | Literal | Empty peer allowlist |
| `peer_policy` | `peer_policy/1` | Closed-mode peer policy with local-only note |
| `agent_mcp` | `agent_mcp/1` | Protocol, network, front man, and unavailable reason |
| `theme.primary` | `manifest_definition/1` | Brand color |
| `linking` | `linking/1` | Protocol, export, imports, and link update mode |
| `deployment` | `deployment/1` | Static deployment, self-contained runtime, BYOK flags |
| `actions` | `manifest_actions/1`, `tool_metadata/1`, `input_schemas/1` | Module path, bridge, registered tool names, method/path/effect/irreversible mapping, and input schemas |

Manifest actions separate `agentTools`, `toolMetadata`, and `inputSchemas`. Tests assert that the keys of `toolMetadata` and `inputSchemas` exactly match the registered agent tools, and that every metadata value contains precisely the four fields `effect`, `irreversible`, `method`, and `path`.

**Section sources**
- [generator.ex:420-624](file://lib/ash_desk/agentic_web/generator.ex#L420-L624)
- [agentic_generator_test.exs:200-240](file://test/ash_desk_web/agentic_generator_test.exs#L200-L240)

### Network definition and agents

The network definition begins with shared metadata, LLM model choice, step limits, Cruse protocol version, and replacement strings. Replacement strings include the site name, grounding rules, result interpretation rules, and Cruse presentation rules.

The `tools` list is constructed from two families:

| Role | Name pattern | Source tool references | Responsibility |
|---|---|---|---|
| Front assistant | `ash_desk_assistant` | None | Decomposes requests among specialists |
| Facility specialist | `facility_specialist` | `website_search_facilities` | Answers facility, pricing, and cancellation questions |
| Booking specialist | `booking_specialist` | `website_booking_status`, `website_confirm_booking`, `website_cancel_booking` | Checks, confirms, and cancels bookings |
| Arbiter specialist | `arbiter_specialist` | `website_submit_offer`, `website_booking_status`, `website_search_facilities` | Evaluates, submits, and reports offer outcomes |
| Website toolbox entries | `website_*` | Derived from tool names | Browser tool façade descriptors |

Each specialist receives its own instructions, parameter schema, and permitted tool list. The booking specialist instructs callers to read booking status before performing transitions; the arbiter specialist instructs callers to retrieve the facility before submitting an offer and to report rejected reasons without guessing thresholds.

Tests verify:

- The first four agent names are the front assistant and three specialists.
- The remaining five names are the website toolbox entries.
- The raw network JSON still contains the Ash action descriptions for each booking tool.
- Specialist instruction texts mention confirmation and cancellation semantics.
- The `manifest.actions.inputSchemas.submit_offer.required` list matches the generator-derived required list.

**Section sources**
- [generator.ex:624-980](file://lib/ash_desk/agentic_web/generator.ex#L624-L980)
- [agentic_generator_test.exs:240-340](file://test/ash_desk_web/agentic_generator_test.exs#L240-L340)

### OrderedJson role

`OrderedJson.encode/1` produces pretty-printed JSON followed by exactly one trailing newline. Objects are represented as `{:object, entries}`, preserving insertion order instead of letting Erlang or Phoenix term encoding reorder map keys. This makes:

- Manifest field ordering predictable.
- JSON:API input-schemas reproducible across runs.
- Tests able to compare full file content byte-for-byte.
- The reference Node script able to validate that generated files are current.

`OrderedJson.to_plain/1` strips the custom object wrapper into normal Elixir maps, enabling assertions such as comparing nested `properties` structures and checking `additionalProperties`.

**Section sources**
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)

### Generated JavaScript actions

`actions_javascript/1` transforms each tool map into a JavaScript action definition. It emits:

- An action prelude describing purpose and safety guarantees.
- A constant JSON:API media type.
- A browser-local anonymous caller identifier strategy.
- LocalStorage-backed caller ID persistence with fallback crypto creation.
- Safe JSON parsing wrapped in error handling.
- HTTP-status-to-reason mapping for 404, 409, 400, and 422 responses.
- Facilitiy listing implementation over `/api/facilities`.
- Booking status reader returning `ok: false` for 404 rather than throwing.
- Generic booking transition helper for confirm and cancel.
- Final `registerActions(registry)` loop exporting the generated definitions.

The action registry receives the camelized `execute` names from each tool map. Write actions perform their state read before sending any change request and avoid sending changes when the read refuses.

**Section sources**
- [generator.ex:1050-1186](file://lib/ash_desk/agentic_web/generator.ex#L1050-L1186)
- [agentic_generator_test.exs:120-240](file://test/ash_desk_web/agentic_generator_test.exs#L120-L240)

## Dependency Analysis

```mermaid
graph TD
  Generator["Generator"]
  Ordered["OrderedJson"]
  Domain["BookingDomain"]
  Info["Ash.Domain.Info"]
  ResourceInfo["Ash.Resource.Info"]
  JsonApiRoutes["AshJsonApi.Resource.Info"]
  Types["Ash.Type"]

  Generator --> Ordered
  Generator --> Domain
  Generator --> Info
  Info --> ResourceInfo
  ResourceInfo --> JsonApiRoutes
  ResourceInfo --> Types
  Ordered --> Generator
```

**Diagram sources**
- [generator.ex:1-260](file://lib/ash_desk/agentic_web/generator.ex#L1-L260)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)

Coupling breakdown:

- The generator depends on the *compiled* domain, not on `BookingDomain.Facility` at compile time.
- `tool_definitions/0` uses `Ash.Domain.Info.resources/1` once and shares results internally.
- Attribute discovery searches public attributes of each resource returned by the domain.
- Action discovery enumerates `Ash.Resource.Info.public_actions/1`.
- Route discovery depends on `AshJsonApi.Resource.Info.routes/2` with the shared domain atom.
- Schema mapping inspects explicit `%{type: ...}` structs and raises for unsupported types.

There is no circular dependency inside the generator itself. The only indirect circular boundary exists with the reference scripts invoked by tests; those run externally through `System.cmd/3`.

**Section sources**
- [generator.ex:135-260](file://lib/ash_desk/agentic_web/generator.ex#L135-L260)

## Performance Considerations

The generator is designed for infrequent deterministic regeneration rather than per-request rendering:

- Domain introspection walks resources, attributes, actions, and JSON:API routes once per `files/1` call.
- Five tool maps are built with linear enumeration over resources and attributes.
- Ordered JSON serialization allocates iodata lists rather than repeatedly concatenating strings.
- File I/O occurs only through `write!/1`; `files/1` stays pure.
- Comparison in `check/1` is proportional to file count and size, suitable for small static output trees.

Because the output is fully derived from compiled modules, hot code reload or runtime mutation of unrelated state cannot change generated content. Developers should regenerate and recheck before committing new assets.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Private helper failures

The following private helpers intentionally raise when assumptions about the compiled domain no longer hold:

| Helper | Failure condition | Likely cause | Recommended fix |
|---|---|---|---|
| `resource_with_action!/2` | No resource exposes the requested public action | Resource removed, action renamed, or no longer public | Restore the action, make it public, or adjust the generator's lookup |
| `facility_resource!/0` | No resource declares a public `listed_hourly_rate` attribute | Facility schema changed | Add or expose `listed_hourly_rate` in the Facility resource |
| `action_description!/2` | A public action lacks a `description` | Missing developer-provided description | Add the action's `description` annotation in the domain |
| `json_api_route!/2` | No matching route for the action | JSON:API route changed or removed | Adjust the route or tool definition |
| Unsupported `argument_type_entries/1` | Argument type not handled | New `Ash.Type` added | Extend the type dispatcher and add a corresponding schema branch |

These failures fail fast during generator execution instead of producing silently broken assets. The test suite covers deterministic output, JSON validity, absent private identifiers, manifest keys, input-schemas, action descriptions, HTTP methods, paths, effect flags, schema-required lists, and the mix task availability.

**Section sources**
- [generator.ex:260-340](file://lib/ash_desk/agentic_web/generator.ex#L260-L340)
- [generator.ex:460-520](file://lib/ash_desk/agentic_web/generator.ex#L460-L520)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)
- [agentic_generator_test.exs:120-400](file://test/ash_desk_web/agentic_generator_test.exs#L120-L400)

### Direct invocation examples from Elixir

Use these invocation patterns when calling the generator directly:

| Invocation | Purpose | Notes |
|---|---|---|
| `AshDesk.AgenticWeb.Generator.files(root: project_root)` | Read eleven generated files without writing | Safe for validation and assertions |
| `AshDesk.AgenticWeb.Generator.write!(root: project_root)` | Write all files under `<root>/priv/static` | Creates missing directories automatically |
| `AshDesk.AgenticWeb.Generator.check(root: project_root)` | Compare generated content with disk | Returns `:ok` when consistent |
| `AshDesk.AgenticWeb.Generator.static_dir(root: project_root)` | Resolve `<root>/priv/static` | Defaults `root:` to `File.cwd!()` when absent |

When omitting `root:`, `static_dir/1` uses the current working directory. Tests pass the project root explicitly so written and compared paths are stable regardless of where ExUnit invokes them.

**Section sources**
- [generator.ex:135-180](file://lib/ash_desk/agentic_web/generator.ex#L135-L180)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)

### Common mismatches

- **Wrong line endings:** Every generated file must end with `\n` and must not contain `\r`.
- **Missing newline:** Reference scripts expect a trailing newline.
- **Key ordering:** Non-`OrderedJson` encoders can change object key order and break byte comparison.
- **Private identifiers:** `caller_fingerprint` and related internal attributes must not leak into any generated asset.
- **Stale files:** `check/1` fails when a file on disk differs from freshly regenerated content.
- **Reference script mismatch:** `build_network.mjs --check` must exit successfully without warnings.

**Section sources**
- [agentic_generator_test.exs:40-120](file://test/ash_desk_web/agentic_generator_test.exs#L40-L120)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)

## Conclusion

`AshDesk.AgenticWeb.Generator` converts one compiled booking domain into eleven deterministic static artifacts. Its design separates pure data derivation (`files/1`, `tool_definitions/1`) from side-effectful deployment operations (`write!/1`). Order preservation, trailing-newline encoding, and explicit forbidden-identifier rejection make the output safe for automated comparison and browser consumption.

The strongest consistency guarantee comes from deriving everything from public actions, public attributes, and JSON:API routes. Changing the domain should naturally surface through failing assertions rather than silently broken generated files. Tests document the expected tool order, action descriptions, route-based HTTP behavior, irreversible-effects flagging, required-argument computation, type mapping, and the exact shape of `agent-manifest.json`, `ash_desk.network.json`, and `.well-known/agent-facts.json`.