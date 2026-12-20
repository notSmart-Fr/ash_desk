# Tool Introspection and Definition Pipeline

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/agentic_web/generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [lib/ash_desk/agentic_web/ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [test/ash_desk_web/agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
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
The generator module inspects a compiled Ash domain, resolves public resources and actions, derives JSON:API route shapes, and emits deterministic JavaScript and JSON assets for the agentic web layer. Its most important contract is the ordered list of five public tool definitions. Those tools are consumed by browser assets, manifest metadata, MCP metadata, network configuration, and test assertions.

`tool_definitions/0` is the stable, documented public entry point for that inspection pipeline. It does not write files. The caller `files/0` calls it once per invocation and passes the resulting maps into every asset definition, then serializes them with `OrderedJson.encode/1`.

## Project Structure
The introspection and emission logic lives under `lib/ash_desk/agentic_web`:

| File | Responsibility |
|---|---|
| `generator.ex` | Public API (`files/0`, `write!/1`, `check/1`), domain introspection helpers, tool-map construction, and all asset renderers. |
| `ordered_json.ex` | Deterministic key-order JSON encoder used throughout emitted output. |
| `booking_domain.ex` | Declares `AshDesk.BookingDomain`, including its three resources. |
| `booking_domain/facility.ex` | Facility resource, public attributes, private `min_acceptable_rate`, admin-only `read_floor`, and lifecycle actions. |
| `booking_domain/booking.ex` | Booking resource, state machine, public status/confirm/cancel routes, plus admin lifecycle and expiration actions. |
| `booking_domain/negotiation_offer.ex` | Offer resource with `submit_offer`, JSON:API POST route, arguments, and policies. |
| `agentic_generator_test.exs` | Determinism, byte identity, action-derived fields, private-identifier rejection, and reference-script conformance. |

```mermaid
graph TB
    Test["agentic_generator_test.exs"]
    Generator["Generator<br/>files / tool_definitions"]
    OrderedJson["OrderedJson<br/>encode"]
    Domain["BookingDomain"]
    FacilityResource["Facility Resource"]
    BookingResource["Booking Resource"]
    OfferResource["NegotiationOffer Resource"]
    StaticAssets["priv/static generated files"]

    Test --> Generator
    Generator --> OrderedJson
    Generator --> Domain
    Domain --> FacilityResource
    Domain --> BookingResource
    Domain --> OfferResource
    Generator --> StaticAssets
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:1-90](file://lib/ash_desk/agentic_web/generator.ex#L1-L90)
- [lib/ash_desk/agentic_web/ordered_json.ex:1-25](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L25)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/booking_domain/facility.ex:1-40](file://lib/ash_desk/booking_domain/facility.ex#L1-L40)
- [lib/ash_desk/booking_domain/booking.ex:1-45](file://lib/ash_desk/booking_domain/booking.ex#L1-L45)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-30](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L30)
- [test/ash_desk_web/agentic_generator_test.exs:1-40](file://test/ash_desk_web/agentic_generator_test.exs#L1-L40)

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [test/ash_desk_web/agentic_generator_test.exs:1-40](file://test/ash_desk_web/agentic_generator_test.exs#L1-L40)

## Core Components
| Function or helper | Module | Purpose |
|---|---|---|
| `files/0` | `Generator` | Builds `tool_definitions()`, encodes every static asset with `OrderedJson`, and returns `{relative_path, content}` pairs. |
| `tool_definitions/0` | `Generator` | Loads the booking domain and emits the ordered five-tool map list. |
| `resources/0` | `Generator` | Alias for `Ash.Domain.Info.resources(AshDesk.BookingDomain)`. |
| `resource_with_action!(action_name)` | `Generator` | Finds a resource exposing a matching public action; raises otherwise. |
| `facility_resource!/0` | `Generator` | Finds the resource exposing `listed_hourly_rate`; raises otherwise. |
| `public_action!(resource, action_name)` | `Generator` | Fetches a named public action; raises otherwise. |
| `action_description!(action, resource)` | `Generator` | Requires an explicit action description; raises otherwise. |
| `json_api_route!(resource, action_name)` | `Generator` | Finds a JSON:API route for an action; raises otherwise. |
| `route_method(route)` | `Generator` | Derives uppercase HTTP method from `route.method` or `route.type`. |
| `route_path(route)` | `Generator` | Prefixes `route.route` with `/api`. |
| `effect_for(action)` | `Generator` | Returns `read` for `:read` type, otherwise `irreversible`. |
| `search_facilities_tool/1` | `Generator` | Emits the `search_facilities` tool. |
| `booking_tool/3` | `Generator` | Emits a booking-status-style tool using route data. |
| `submit_offer_tool/1` | `Generator` | Emits the `submit_offer` tool. |

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:37-120](file://lib/ash_desk/agentic_web/generator.ex#L37-L120)
- [lib/ash_desk/agentic_web/generator.ex:120-200](file://lib/ash_desk/agentic_web/generator.ex#L120-L200)

## Architecture Overview
The generation pipeline has four clear phases:

1. **Domain discovery.** `tools/0` loads `AshDesk.BookingDomain` and asks Ash for its resources and public actions.
2. **Tool-map construction.** Each helper produces one Erlang/Map representation containing name, description, effect flags, endpoint shape, input schema, and JavaScript function-name field.
3. **Asset composition.** Every asset renderer reads the same tool list. Manifest, network JSON, MCP, links, agent facts, and actions JavaScript reuse tool names, methods, paths, effects, and schemas.
4. **Deterministic serialization.** `OrderedJson.encode/1` preserves insertion order, adds two-space indentation, and appends one trailing newline.

```mermaid
flowchart TD
    A["files(opts)"] --> B["tool_definitions()"]
    B --> C["Search facilities, booking, offer resources"]
    C --> D["Build ordered tool list"]
    D --> E["Manifest definition"]
    D --> F["Network definition"]
    D --> G["Actions JavaScript"]
    D --> H["MCP, links, agent facts"]
    E --> I["OrderedJson.encode(...)"]
    F --> I
    G --> I
    H --> I
    I --> J["{path, binary} file list"]
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:37-120](file://lib/ash_desk/agentic_web/generator.ex#L37-L120)
- [lib/ash_desk/agentic_web/generator.ex:110-160](file://lib/ash_desk/agentic_web/generator.ex#L110-L160)
- [lib/ash_desk/agentic_web/ordered_json.ex:16-30](file://lib/ash_desk/agentic_web/ordered_json.ex#L16-L30)

## Detailed Component Analysis

### Entry Point: `files/0` and `tool_definitions/0`
`files/0` is pure: given no options it uses the current working directory, and given `root:` it changes where `priv/static` is resolved. Internally it evaluates `tool_definitions()` exactly once and distributes the resulting list into manifest, HOCON, network JSON, links, actions JavaScript, MCP metadata, well-known linking and agent facts, bridge HTML, and bridge manifest.

`tool_definitions/0` resolves these domain-level inputs:

- The single facility resource through `facility_resource!/0`.
- The booking resource through `resource_with_action!(:booking_status)`.
- The negotiation-offer resource through `resource_with_action!(:submit_offer)`.

It then emits this exact five-entry list:

| Index | Tool name | Source |
|---|---|---|
| 1 | `search_facilities` | `search_facilities_tool(facility)` |
| 2 | `booking_status` | `booking_tool("booking_status", :booking_status, booking)` |
| 3 | `submit_offer` | `submit_offer_tool(offer)` |
| 4 | `confirm_booking` | `booking_tool("confirm_booking", :confirm, booking)` |
| 5 | `cancel_booking` | `booking_tool("cancel_booking", :cancel, booking)` |

This ordering is asserted directly by the generator tests.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:37-120](file://lib/ash_desk/agentic_web/generator.ex#L37-L120)
- [test/ash_desk_web/agentic_generator_test.exs:100-125](file://test/ash_desk_web/agentic_generator_test.exs#L100-L125)

### Domain Resolution Helpers

#### `resources/0`
`resources/0` is a thin alias returning `Ash.Domain.Info.resources(AshDesk.BookingDomain)`. The domain declares three resources: facility, booking, and negotiation offer.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:132-135](file://lib/ash_desk/agentic_web/generator.ex#L132-L135)
- [lib/ash_desk/booking_domain.ex:22-31](file://lib/ash_desk/booking_domain.ex#L22-L31)

#### `resource_with_action!(action_name)`
This helper scans every domain resource and finds the first one whose public action list contains `action_name`. If none matches, it raises:

```text
No resource in #{inspect(@domain)} exposes public action #{inspect(action_name)}
```

Both `booking_status` and `submit_offer` rely on it because they must identify their owning resource before routing to `public_action!` and `json_api_route!`.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:137-145](file://lib/ash_desk/agentic_web/generator.ex#L137-L145)
- [lib/ash_desk/booking_domain/booking.ex:56-77](file://lib/ash_desk/booking_domain/booking.ex#L56-L77)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:138-148](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L138-L148)

#### `facility_resource!/0`
Facility lookup does not use action resolution. Instead it searches public attributes for `:listed_hourly_rate`. The failure contract is:

```text
No facility resource with a public listed_hourly_rate attribute found
```

That attribute exists on the facility resource and is marked `public? true`, while the private floor attribute is explicitly `public? false`, `select_by_default? false`, and `sensitive? true`.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:147-152](file://lib/ash_desk/agentic_web/generator.ex#L147-L152)
- [lib/ash_desk/booking_domain/facility.ex:80-150](file://lib/ash_desk/booking_domain/facility.ex#L80-L150)

#### `public_action!(resource, action_name)`
`public_action!` inspects only `Ash.Resource.Info.public_actions(resource)/1`. When the requested action is absent, it raises:

```text
Missing public action #{inspect(action_name)} on #{inspect(resource)}
```

It protects the generated outputs from silently selecting a private or non-public action.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:154-158](file://lib/ash_desk/agentic_web/generator.ex#L154-L158)

#### `action_description!(action, resource)`
This helper requires an explicit `description` clause on the referenced Ash action. If missing, it raises:

```text
Action #{inspect(action.name)} on #{inspect(resource)} needs a description
```

The booking status, confirm, cancel, and submit offer actions all declare descriptions, so they pass validation.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:160-164](file://lib/ash_desk/agentic_web/generator.ex#L160-L164)
- [lib/ash_desk/booking_domain/booking.ex:84-90](file://lib/ash_desk/booking_domain/booking.ex#L84-L90)
- [lib/ash_desk/booking_domain/booking.ex:171-185](file://lib/ash_desk/booking_domain/booking.ex#L171-L185)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:186-189](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L189)

#### `json_api_route!(resource, action_name)`
Route lookup queries `AshJsonApi.Resource.Info.routes(resource, @domain)` for a route whose `action` equals the requested name. On failure it raises:

```text
No JSON:API route for #{inspect(action_name)} on #{inspect(resource)}
```

Booking routes expose `status`, `confirm`, and `cancel` under `/api/bookings/:id`. Negotiation offers expose `submit_offer` under `/api/negotiations`. Facilities have no JSON:API routes, which is why `search_facilities` hardcodes its own endpoint.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:166-170](file://lib/ash_desk/agentic_web/generator.ex#L166-L170)
- [lib/ash_desk/booking_domain/booking.ex:33-40](file://lib/ash_desk/booking_domain/booking.ex#L33-L40)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:141-144](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L141-L144)

### Derived Route Helpers

#### `route_method(route)`
If `route.method` is present it is used; otherwise `route.type` is used. The value is coerced to a string and uppercased. For example, the booking routes derive `PATCH` and the offer route derives `POST`.

#### `route_path(route)`
Always prepends `/api` to `route.route`. The booking routes therefore become `/api/bookings/:id/status`, `/api/bookings/:id/confirm`, and `/api/bookings/:id/cancel`; the offer route becomes `/api/negotiations`.

#### `effect_for(action)`
Returns `"read"` when `action.type` is exactly `:read`. Every other action, including the negotiation submission, becomes `"irreversible"`.

#### Why `search_facilities` overrides defaults
Facility deliberately exposes no JSON:API route. The comment inside the generator states that `/api/facilities` is a thin custom controller over the public read action. Consequently `search_facilities_tool/1` does not call `json_api_route!`. It instead:

- Uses `read_action = public_action!(facility, :read)` to obtain a read-type action.
- Calls `effect_for(read_action)`, producing `read`.
- Overrides `method` to the literal `"GET"`.
- Overrides `path` to the literal `"/api/facilities"`.
- Overrides `execute` to the camelized identifier `"searchFacilities"`.

Because the hardcoded route does not come from `route_method` or `route_path`, the default PATCH/POST-derived values never reach this tool.

```mermaid
flowchart TD
    Start(["tool_definitions"]) --> Facility["facility_resource!/0"]
    Start --> Booking["resource_with_action!(:booking_status)"]
    Start --> Offer["resource_with_action!(:submit_offer)"]
    Facility --> SearchTool["search_facilities_tool(facility)"]
    Booking --> StatusTool["booking_tool(booking_status, :booking_status, booking)"]
    Offer --> SubmitTool["submit_offer_tool(offer)"]
    Booking --> ConfirmTool["booking_tool(confirm_booking, :confirm, booking)"]
    Booking --> CancelTool["booking_tool(cancel_booking, :cancel, booking)"]
    SearchTool --> Entries["Five tool maps"]
    StatusTool --> Entries
    SubmitTool --> Entries
    ConfirmTool --> Entries
    CancelTool --> Entries
    Entries --> Encode["OrderedJson.encode(... for each asset)"]
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:37-120](file://lib/ash_desk/agentic_web/generator.ex#L37-L120)
- [lib/ash_desk/agentic_web/generator.ex:120-200](file://lib/ash_desk/agentic_web/generator.ex#L120-L200)

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:172-181](file://lib/ash_desk/agentic_web/generator.ex#L172-L181)
- [lib/ash_desk/agentic_web/generator.ex:183-200](file://lib/ash_desk/agentic_web/generator.ex#L183-L200)
- [lib/ash_desk/agentic_web/generator.ex:200-220](file://lib/ash_desk/agentic_web/generator.ex#L200-L220)

### Tool Map Fields
Every emitted tool map shares the same keys:

| Key | Source |
|---|---|
| `name` | Tool literal: `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking`, or `cancel_booking`. |
| `description` | From `action_description!/2` for generated actions, or built manually for `search_facilities`. |
| `effect` | `effect_for(action)`, except `search_facilities` reuses `effect_for(read_action)`, which is `"read"`. |
| `irreversible` | `effect == "irreversible"`. |
| `method` | `route_method(route)` for derived tools; `"GET"` only for `search_facilities`. |
| `path` | `route_path(route)` for derived tools; `"/api/facilities"` only for `search_facilities`. |
| `input_schema` | Built from action arguments or resource route parameters. Always wrapped with `"type": "object"`, `properties`, optional `required`, and `"additionalProperties": false`. |
| `execute` | `String.camelize(tool_name)`, except `search_facilities` sets the literal `"searchFacilities"`. |

#### Required `required` arrays

| Tool | Required property | Reason |
|---|---|---|
| `search_facilities` | none | `q` is optional and has no `allow_nil? false` requirement. |
| `booking_status` | `booking_id` | Route pattern contains `:id`. |
| `submit_offer` | `facility_id`, `start_time`, `hours`, `max_budget` | These arguments are `allow_nil? false` and have no `default`. |
| `confirm_booking` | `booking_id` | Route pattern contains `:id`. |
| `cancel_booking` | `booking_id` | Route pattern contains `:id`. |

The `submit_offer` argument list intentionally excludes `caller_fingerprint` because the generator maintains `@excluded_arguments` containing that atom. This prevents both inclusion in properties and accidental presence in `required`.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:183-220](file://lib/ash_desk/agentic_web/generator.ex#L183-L220)
- [lib/ash_desk/agentic_web/generator.ex:200-215](file://lib/ash_desk/agentic_web/generator.ex#L200-L215)
- [lib/ash_desk/agentic_web/generator.ex:260-305](file://lib/ash_desk/agentic_web/generator.ex#L260-L305)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:192-233](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L192-L233)
- [lib/ash_desk/booking_domain/booking.ex:33-40](file://lib/ash_desk/booking_domain/booking.ex#L33-L40)

### Concrete Examples

Calling the generator without writing:

```elixir
Generator.files(root: Path.expand("../..", __DIR__))
```

returns a list of eleven `{relative_path, content_binary}` tuples. The first step for every entry is `tool_definitions()`, followed by a deterministic `OrderedJson.encode/1` call for generated JSON and plain source rendering for the bridge HTML template.

Calling the introspection pipeline directly:

```elixir
Generator.tool_definitions()
```

returns a non-empty list whose first element is `%{name: "search_facilities", ...}`, second is `booking_status`, third is `submit_offer`, fourth is `confirm_booking`, and fifth is `cancel_booking`. Each map contains the eight shared keys described above.

The test harness treats this return value as a source of truth and builds a map keyed by tool name to validate descriptions, effect values, method/path derivation, input-schema keys, required arrays, and `additionalProperties`.

**Section sources**
- [test/ash_desk_web/agentic_generator_test.exs:125-200](file://test/ash_desk_web/agentic_generator_test.exs#L125-L200)
- [lib/ash_desk/agentic_web/generator.ex:37-120](file://lib/ash_desk/agentic_web/generator.ex#L37-L120)

### Full Assertion Surface for the Five Tools

| Aspect | Expected Behavior |
|---|---|
| Tool order | `[search_facilities, booking_status, submit_offer, confirm_booking, cancel_booking]`. |
| Description source | Booking-related tools assert their map description equals the corresponding Ash action description. |
| `search_facilities.description` | Must be a binary beginning with “List facilities with their public details:” and containing humanized public attribute names. |
| `booking_status.effect` | `"read"`. |
| `booking_status.irreversible` | `false`. |
| `confirm_booking.effect` | `"irreversible"`. |
| `confirm_booking.irreversible` | `true`. |
| `cancel_booking.effect` | `"irreversible"`. |
| `cancel_booking.irreversible` | `true`. |
| `submit_offer.effect` | `"irreversible"`. |
| `submit_offer.irreversible` | `true`. |
| `booking_status.method/path` | Derived from `(route.method || route.type)` converted to uppercase and prefixed with `/api`. |
| `submit_offer.method/path` | `POST` and `/api/negotiations`. |
| `search_facilities.method` | Literal `"GET"`. |
| `search_facilities.path` | Literal `"/api/facilities"`. |
| `booking_id-based input schema` | `required == ["booking_id"]`, `properties.booking_id.type == "string"`. |
| `submit_offer schema` | `required == ["facility_id", "start_time", "hours", "max_budget"]`, `additionalProperties == false`, property keys sorted according to public arguments minus `caller_fingerprint`. |
| `hours constraint` | Type `integer`, minimum `1`, maximum `720`. |
| `max_budget constraint` | Type `number`, minimum `0`. |
| `include_flexible_cancellation` | Boolean with default `false` and the documented human description. |
| `search_facilities.schema` | `properties.q.type == "string"` and `additionalProperties == false`. |
| Private identifiers | No generated asset should match `min_acceptable_rate` or `caller_fingerprint`. |
| Admin actions | `read_floor`, `expire`, `create`, `update`, `destroy`, and `read` must not appear as generated tool names. |

#### Rejection of admin and lifecycle actions
The generator does not enumerate every domain action. It starts from public actions and explicitly selected action names:

- `search_facilities_tool/1` only selects `:read` on the facility.
- `booking_status` selects the action by public name.
- `submit_offer_tool/1` selects `:submit_offer`.
- `booking_tool/3` looks up `:confirm` and `:cancel` by public name.

The test then asserts that the forbidden admin action names are absent from the final `name` list. This is the primary reason `read_floor`, `expire`, `create`, `update`, `destroy`, and generic `read` do not leak into the tool set. Combined with the private-field scan across all generated text outputs, the combination keeps pricing floors and caller fingerprints out of browser assets.

**Section sources**
- [test/ash_desk_web/agentic_generator_test.exs:100-200](file://test/ash_desk_web/agentic_generator_test.exs#L100-L200)
- [test/ash_desk_web/agentic_generator_test.exs:200-240](file://test/ash_desk_web/agentic_generator_test.exs#L200-L240)
- [lib/ash_desk/agentic_web/generator.ex:137-220](file://lib/ash_desk/agentic_web/generator.ex#L137-L220)
- [lib/ash_desk/booking_domain/facility.ex:44-115](file://lib/ash_desk/booking_domain/facility.ex#L44-L115)
- [lib/ash_desk/booking_domain/booking.ex:164-200](file://lib/ash_desk/booking_domain/booking.ex#L164-L200)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:186-233](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L186-L233)

## Dependency Analysis
The generator depends on Ash’s compile-time information functions rather than runtime execution. This makes the generator deterministic and independent of database contents.

```mermaid
graph LR
    Generator["Generator"]
    AshDomain["Ash.Domain.Info"]
    AshResource["Ash.Resource.Info"]
    AshJsonApi["AshJsonApi.Resource.Info"]
    OrderedJson["OrderedJson"]

    Generator --> AshDomain
    Generator --> AshResource
    Generator --> AshJsonApi
    Generator --> OrderedJson
```

**Diagram sources**
- [lib/ash_desk/agentic_web/generator.ex:132-170](file://lib/ash_desk/agentic_web/generator.ex#L132-L170)
- [lib/ash_desk/agentic_web/ordered_json.ex:16-30](file://lib/ash_desk/agentic_web/ordered_json.ex#L16-L30)

Coupling points:

| Dependency | Direction | Stability Concern |
|---|---|---|
| `Ash.Domain.Info.resources(@domain)` | Generator → Domain | Must keep naming consistent with `@domain`. |
| `Ash.Resource.Info.public_actions/1` | Generator → Resource | Private-only actions cannot be reached. |
| `Ash.Resource.Info.action/2` | Tests only | Used to compute expected action descriptions. |
| `Ash.Resource.Info.public_attributes/1` | Generator → Facility | Used to build the search description and `search_facilities_tool/1` argument list. |
| `AshJsonApi.Resource.Info.routes(resource, @domain)` | Generator → JSON:API extension | Missing route causes `json_api_route!/2` to raise. |
| `OrderedJson` | Generator → Encoder | JSON assertion and reference-conformance contracts depend on key order and trailing newline. |

There is no circular dependency within the generator module. All introspection helpers flow downward into tool-map construction.

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:120-200](file://lib/ash_desk/agentic_web/generator.ex#L120-L200)
- [lib/ash_desk/agentic_web/ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [test/ash_desk_web/agentic_generator_test.exs:100-240](file://test/ash_desk_web/agentic_generator_test.exs#L100-L240)

## Performance Considerations
The introspection path performs bounded enumeration over:

1. Domain resources.
2. Each resource’s public actions.
3. Each action’s arguments.
4. JSON:API routes mapped by action name.

The number of tools and resources is fixed at five tools and three resources, so time complexity is effectively constant relative to application lifetime. The more expensive part is filesystem writes and reference-script validation, which are outside the `tool_definitions()` contract.

For repeated production use:

- Cache `tool_definitions()` if multiple renderers need it in the same process.
- Keep JSON payload small by avoiding additional dynamic fields.
- Prefer `files(root:)` once per deployment invocation instead of reopening large templates repeatedly.
- Run `Generator.check/1` after builds to detect unexpected regeneration instead of comparing bytes by hand.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

| Symptom | Likely Cause | Fix |
|---|---|---|
| `No resource in #Function... exposes public action ...` | Requested action name is not public on any resource. | Add the action to a resource and mark it `public? true`, then verify `resource_with_action!/1`. |
| `No facility resource with a public listed_hourly_rate attribute found` | Attribute renamed or removed. | Keep `listed_hourly_rate` public or update `facility_resource!/0`. |
| `Missing public action ... on ...` | Action removed or became non-public. | Restore the action or change the generator’s explicit action name. |
| `Action ... needs a description` | Action declaration lacks `description`. | Add an explicit description clause. |
| `No JSON:API route for ... on ...` | Route removal or rename in `json_api.routes`. | Update the route or regenerate assets. |
| `Unsupported Ash argument type ...` | New argument type added without handling in `argument_type_entries/1`. | Add a case mapping the type to schema entries. |
| Generated tool list omits or includes an action unexpectedly | Public visibility or explicit name changed. | Re-run generator tests and confirm the action name appears only through public selection. |
| Reference script reports stale files | LF line ending, key order, indentation, or trailing newline differs. | Regenerate assets from the same root and ensure `OrderedJson.encode/1` output stays unchanged. |
| `min_acceptable_rate` or `caller_fingerprint` detected | Private argument or attribute leaked into generated text. | Verify exclusion in `@excluded_arguments`, policy visibility, and generator traversal. |

**Section sources**
- [lib/ash_desk/agentic_web/generator.ex:137-170](file://lib/ash_desk/agentic_web/generator.ex#L137-L170)
- [lib/ash_desk/agentic_web/generator.ex:260-305](file://lib/ash_desk/agentic_web/generator.ex#L260-L305)
- [test/ash_desk_web/agentic_generator_test.exs:20-40](file://test/ash_desk_web/agentic_generator_test.exs#L20-L40)

## Conclusion
The tool-introspection pipeline is intentionally narrow: it reads public domain metadata once, validates that every generated tool has a matching public action, JSON:API route (when applicable), explicit description, and deterministic schema, and then embeds those same structures into every downstream asset. The five-tool ordering, method/path derivation, effect flagging, required-property array, and `additionalProperties = false` rule together form a precise interface contract tested byte-for-byte by `agentic_generator_test.exs`.

Private identifiers stay out of public assets because:

- Only public actions can be selected by `resource_with_action!` and `public_action!`.
- Facilitator `listed_hourly_rate` detection never exposes `min_acceptable_rate`.
- `@excluded_arguments` removes `caller_fingerprint` from argument schemas.
- Field policies protect the floor and fingerprint.
- Tests assert that neither private identifier nor forbidden admin action appears anywhere in generated output.

The result is a generator that derives tools from declared behavior rather than duplicating endpoint strings by hand, while still retaining full control over the deliberate exceptions around `search_facilities`.

[No sources needed since this section summarizes without analyzing specific files]