# Generated Input Schema Derivation

<cite>
**Referenced Files in This Document**
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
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
This document explains how the Agentic Web generator derives JSON:Schema-compatible input schemas for public actions without writing any files at schema-building time. It focuses on `schema_object/2`, `submit_offer_schema/1`, `argument_schema/1`, `argument_type_entries/1`, `constraints/1`, `decimal_number/1`, `booking_schema/1`, and `search_facilities_schema/0`. These functions are pure, deterministic, and verified by `agentic_generator_test.exs` assertions that compare exact field types, constraints, defaults, required arrays, `additionalProperties`, and method/path/description inheritance from the compiled Ash domain.

The output is consumed as plain Erlang/Elixir maps that later become tool definitions, which themselves are embedded into manifest and network assets through `OrderedJson.encode/1`.

## Project Structure
```mermaid
graph TB
  A["generator.ex"] --> B["ordered_json.ex"]
  A --> C["agentic_generator_test.exs"]
  A --> D["BookingDomain"]
  A --> E["JSON:API Routes"]
  B --> F["Deterministic JSON text"]
  C --> D
  C --> E
```

**Diagram sources**
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [agentic_generator_test.exs:1-120](file://test/ash_desk_web/agentic_generator_test.exs#L1-L120)

## Core Components
- `schema_object(properties, required)` builds a minimal schema with an object type, ordered property entries, an optional `required` array, and a hard-coded false `additionalProperties`.
- `submit_offer_schema(action)` rejects excluded caller arguments, normalizes names, computes required fields from nilability and presence of defaults, and delegates per-argument typing to `argument_schema/1`.
- `argument_schema(argument)` merges its computed type constraint entries, includes an optional boolean default, and always appends a description.
- `argument_type_entries(argument)` dispatches on the runtime `Ash.Type` value to produce the correct base JSON:Schema metadata and projection of constraints.
- `constraints(argument)` and `decimal_number(value)` normalize integer constraints and round-trip Decimal values before embedding them into generated numbers.
- `booking_schema(route)` branches on whether the action’s JSON:API route carries `:id`, generating either a single required string identifier or an empty schema.
- `search_facilities_schema/0` emits a read-only search form with one string property constrained by maximum length.

**Section sources**
- [generator.ex:365-415](file://lib/ash_desk/agentic_web/generator.ex#L365-L415)
- [generator.ex:417-525](file://lib/ash_desk/agentic_web/generator.ex#L417-L525)
- [ordered_json.ex:25-45](file://lib/ash_desk/agentic_web/ordered_json.ex#L25-L45)

## Architecture Overview
```mermaid
flowchart TD
  Action["Public Ash action"] --> Reject["Reject @excluded_arguments"]
  Reject --> Normalize["Normalize argument name"]
  Normalize --> Required["Compute required from allow_nil? and default"]
  Required --> Types["Dispatch by argument.type"]
  Types --> Constraints["Project minimum / maximum / minLength / maxLength"]
  Constraints --> Defaults["Include default only for booleans"]
  Defaults --> Description["Resolve description map or generic template"]
  Description --> Schema["assemble {type, properties, required?, additionalProperties}"]
  Schema --> Output["Tool definition input_schema"]
```

[No sources needed since this diagram shows conceptual workflow, not actual code structure]

## Detailed Component Analysis

### schema_object/2
`schema_object(properties, required)` performs three steps:

1. Starts with `type` equal to `"object"` and `properties` wrapped by `OrderedJson.object/1`, preserving insertion order.
2. Appends the `required` array only when it is nonempty; otherwise no `required` key is emitted.
3. Always appends `{"additionalProperties", false}` as the final entry, guaranteeing that clients cannot pass undocumented fields.

Because it uses `OrderedJson.object/1`, callers can rely on stable field ordering inside each schema while still allowing tests to assert exact structural contents after conversion through `OrderedJson.to_plain/1`.

**Section sources**
- [generator.ex:379-385](file://lib/ash_desk/agentic_web/generator.ex#L379-L385)
- [ordered_json.ex:25-45](file://lib/ash_desk/agentic_web/ordered_json.ex#L25-L45)

### submit_offer_schema/1
This function implements the public offer submission input contract:

- **Argument rejection.** Arguments whose atom name occurs in `@excluded_arguments` are removed before any further processing. The configured exclusion set contains only `:caller_fingerprint`, representing server-side context that must never reach clients.
- **Property naming.** Each remaining argument becomes an entry where the key is produced by `Atom.to_string(argument.name)`, so internal atoms like `facility_id` become JSON keys such as `"facility_id"`.
- **Required array computation.** For every argument, the generator adds the stringified name to `required` only when both conditions hold:
  - `allow_nil? == false`
  - `default` is absent or explicitly `nil`
- **Exact expected assertion.** The test expects the resulting required list to be exactly `["facility_id", "start_time", "hours", "max_budget"]` when sorted lexicographically, and asserts that `properties` includes the humanized keys matching every non-excluded public argument.
- **Property construction.** Each property value comes from `argument_schema(argument)`.
- **Final assembly.** The result flows back into `schema_object(properties, required)`, so all required offers receive `additionalProperties: false`.

```mermaid
flowchart TD
  Start["submit_offer_schema(action)"] --> Filter["Reject :caller_fingerprint"]
  Filter --> Iterate{"For each argument"}
  Iterate --> Key["Key = Atom.to_string(name)"]
  Iterate --> Type["argument_schema(argument)"]
  Iterate --> NilCheck{"allow_nil? == false?"}
  NilCheck -->|Yes| DefaultCheck{"default == nil?"}
  DefaultCheck -->|Yes| AddRequired["Append name to required"]
  DefaultCheck -->|No| KeepOptional["Leave optional"]
  NilCheck -->|No| KeepOptional
  AddRequired --> Assemble["schema_object(properties, required)"]
  KeepOptional --> Assemble
  Assemble --> End["Object schema with additionalProperties: false"]
```

**Diagram sources**
- [generator.ex:395-415](file://lib/ash_desk/agentic_web/generator.ex#L395-L415)
- [generator.ex:379-385](file://lib/ash_desk/agentic_web/generator.ex#L379-L385)

#### Verified behavior against the test suite
- Public argument names appear as sorted keys under `properties`.
- `required` equals `["facility_id", "start_time", "hours", "max_budget"]`.
- `additionalProperties` equals `false`.
- The `hours` property has `type` `integer`, `minimum` `1`, and `maximum` `720`.
- `max_budget` has `type` `number` and `minimum` `0`.
- `include_flexible_cancellation` has `type` `boolean`, `default` `false`, and a custom description sourced from `@argument_descriptions`.

**Section sources**
- [generator.ex:395-415](file://lib/ash_desk/agentic_web/generator.ex#L395-L415)
- [agentic_generator_test.exs:120-230](file://test/ash_desk_web/agentic_generator_test.exs#L120-L230)

### argument_schema/1
`argument_schema(argument)` composes a per-property schema through these rules:

1. Obtain type metadata from `argument_type_entries(argument)`.
2. Retrieve `default` if present.
3. Append `{default: default}` only when `argument.type` is `Ash.Type.Boolean` and the default is not `nil`; boolean inputs are the only ones allowed to carry a generated static default.
4. Resolve the description:
   - Look up `Atom.to_string(argument.name)` in `@argument_descriptions`.
   - If missing, fall back to a generic template that describes the humanized argument name.

The resulting entries are assembled into a single ordered object containing type information first, followed by an optional default, ending with the resolved description.

```mermaid
flowchart TD
  Entry["argument_schema(argument)"] --> Entries["argument_type_entries(argument)"]
  Entries --> Default["Get :default"]
  Default --> IsBoolean{"Is Ash.Type.Boolean<br/>and default not nil?"}
  IsBoolean -->|Yes| WithDefault["Add {default => default}"]
  IsBoolean -->|No| WithoutDefault["No default entry"]
  WithDefault --> Lookup{"description map hit?"}
  WithoutDefault --> Lookup
  Lookup -->|Yes| CustomDesc["Use explicit description"]
  Lookup -->|No| Generic["Use generic template with humanized name"]
  CustomDesc --> Object["Order type entries, default?, description"]
  Generic --> Object
```

**Diagram sources**
- [generator.ex:387-410](file://lib/ash_desk/agentic_web/generator.ex#L387-L410)

#### Example decoded expectation for submit_offer.input_schema
The test converts the nested tool schema into plain maps through `OrderedJson.to_plain/1` and asserts these fields rather than printing raw JSON:

- `properties.hours` has `type`, `minimum`, `maximum`, and `description`.
- `properties.max_budget` has `type` and `minimum`.
- `properties.include_flexible_cancellation` has `type`, `default`, and `description`.
- The root object has `additionalProperties: false` and the fixed required list.
- Property keys exactly match normalized public argument names minus `caller_fingerprint`.

These same requirements should guide validation of any client or LLM tool call submitted to `submit_offer`: supply `facility_id`, `start_time`, `hours`, and `max_budget`, optionally provide `include_flexible_cancellation`, and do not include extra fields.

**Section sources**
- [generator.ex:387-410](file://lib/ash_desk/agentic_web/generator.ex#L387-L410)
- [agentic_generator_test.exs:160-235](file://test/ash_desk_web/agentic_generator_test.exs#L160-L235)

### argument_type_entries/1
This dispatcher defines type-specific JSON:Schema output per `Ash.Type`:

| Ash type | Base entry | Additional metadata | Notes |
|---|---|---|---|
| `Ash.Type.UUID` | `string` | `minLength` `1`, `maxLength` `64` | No constraints are projected from constraints unless added elsewhere. |
| `Ash.Type.UtcDatetimeUsec` | `string` | `minLength` `10`, `maxLength` `64` | Sufficient to accept ISO-8601 UTC date-time fragments while allowing full representations. |
| `Ash.Type.Integer` | `integer` | Optional `minimum` from `:min`, optional `maximum` from `:max` | Only added when the extracted value is already an integer. |
| `Ash.Type.Decimal` | `number` | Optional `minimum` derived from `decimal_number(:min)` | Uses rounding semantics described below. |
| `Ash.Type.String` | `string` | Optional `minLength` from `:min_length`, optional `maxLength` from `:max_length` | Only added when the extracted constraint is an integer. |
| `Ash.Type.Boolean` | `boolean` | None | Defaults may still be appended by `argument_schema/1`. |
| Unsupported terminal clause | Raises | — | Raises a descriptive runtime error naming the unsupported argument type and name during development. |

The terminal fallback behaves as a development guard: any future or custom `Ash.Type` value surfaces immediately rather than silently generating incomplete metadata.

**Section sources**
- [generator.ex:417-525](file://lib/ash_desk/agentic_web/generator.ex#L417-L525)

### constraints/1 and decimal_number/1
`constraints/1` safely reads `argument.constraints`, returning an empty keyword list when absent. This lets integer, decimal, and string handlers remain free of guard clauses.

`decimal_number/1` determines the most precise numeric form:

- `nil` remains `nil`, producing no minimum constraint.
- A `%Decimal{}` is rounded to zero fractional digits.
- If the original value equals its rounded form, the integer equivalent is returned.
- Otherwise, the float representation is returned so that genuine fractional limits remain expressible.

Consequently, a `minimum` of two whole units becomes an integer two rather than floating-point 2.0, while 2.5 stays a float. The generated test expects `max_budget.minimum == 0`, consistent with integer-equivalent projections.

```mermaid
flowchart TD
  Input{"decimal_number(value)"} --> Nil{"value == nil?"}
  Nil -->|Yes| ReturnNil["Return nil (no minimum)"]
  Nil -->|No| Round["Round to 0 decimal places"]
  Round --> Equal{"Equal to original?"}
  Equal -->|Yes| ToInteger["Return Integer.to_integer(rounded)"]
  Equal -->|No| ToFloat["Return Float of original value"]
```

**Diagram sources**
- [generator.ex:510-525](file://lib/ash_desk/agentic_web/generator.ex#L510-L525)

**Section sources**
- [generator.ex:505-525](file://lib/ash_desk/agentic_web/generator.ex#L505-L525)
- [agentic_generator_test.exs:200-215](file://test/ash_desk_web/agentic_generator_test.exs#L200-L215)

### booking_schema/1
`booking_schema(route)` inspects the JSON:API route used by a booking-related action:

- When the route string contains `":id"`, the schema has exactly one property named `booking_id`. Its schema sets `type` to `string`, `minLength` at least 1, `maxLength` at most 64, and includes the dedicated booking-id field description. The `required` array contains exactly `["booking_id"]`, and `additionalProperties` is `false`.
- Otherwise, the function returns an object schema with empty properties and an empty required array, keeping `additionalProperties` set to `false`.

The tests assert that `booking_status`, `confirm_booking`, and `cancel_booking` all require `booking_id`, have `additionalProperties` equal to `false`, and declare `booking_id.type` as `string`.

```mermaid
flowchart TD
  Route["JSON:API route string"] --> HasId{"Contains ':id'?"}
  HasId -->|Yes| IdSchema["{'booking_id': string, minLength >= 1, maxLength <= 64, description}"]
  HasId -->|No| Empty["{} with additionalProperties: false"]
  IdSchema --> Required["required = ['booking_id']"]
  Required --> Result["Schema object"]
  Empty --> Result
```

**Diagram sources**
- [generator.ex:352-377](file://lib/ash_desk/agentic_web/generator.ex#L352-L377)

**Section sources**
- [generator.ex:352-377](file://lib/ash_desk/agentic_web/generator.ex#L352-L377)
- [agentic_generator_test.exs:217-235](file://test/ash_desk_web/agentic_generator_test.exs#L217-L235)

### search_facilities_schema/0
`search_facilities_schema/0` generates a purely read-oriented input form:

- `properties.q` has `type` `string` and `maxLength` `200`.
- No `required` array is provided because the function passes an empty required list.
- `additionalProperties` is `false`.

The corresponding assertion confirms the `q` string type and verifies `additionalProperties: false`. Note that facility searches intentionally exclude route-derived parameters here and instead render their parameter mapping through the tool layer rather than injecting a dynamic identifier path into the schema.

**Section sources**
- [generator.ex:342-351](file://lib/ash_desk/agentic_web/generator.ex#L342-L351)
- [agentic_generator_test.exs:232-240](file://test/ash_desk_web/agentic_generator_test.exs#L232-L240)

## Dependency Analysis
The schema pipeline depends on three layers:

1. Compiled Ash introspection supplies argument atoms, `allow_nil?`, `default`, type identity, and constraints.
2. Ordered schema construction produces canonical maps.
3. `OrderedJson.encode/1` and `to_plain/1` convert those maps into byte-stable JSON text or plain nested maps for test comparison.

```mermaid
graph LR
  Ash["Compiled Ash args"] --> ArgSchema["argument_schema/1"]
  ArgSchema --> Order["schema_object/2"]
  Order --> Plain["OrderedJson.to_plain/1"]
  Plain --> Assert["Test assertions"]
  Order --> Encode["OrderedJson.encode/1"]
  Encode --> Manifest["Manifest and network assets"]
```

**Diagram sources**
- [generator.ex:342-415](file://lib/ash_desk/agentic_web/generator.ex#L342-L415)
- [ordered_json.ex:25-45](file://lib/ash_desk/agentic_web/ordered_json.ex#L25-L45)
- [agentic_generator_test.exs:120-240](file://test/ash_desk_web/agentic_generator_test.exs#L120-L240)

**Section sources**
- [generator.ex:1-120](file://lib/ash_desk/agentic_web/generator.ex#L1-L120)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [agentic_generator_test.exs:1-240](file://test/ash_desk_web/agentic_generator_test.exs#L1-L240)

## Performance Considerations
Schema derivation runs once per generation cycle and operates on small lists of public arguments. Primary costs are map lookups, Enum traversals, and string formatting. Determinism requires consistent iteration and ordering, which `OrderedJson.object/1` guarantees by construction. There are no file-system accesses or side effects inside the schema helpers, making repeated calls cheap during checks and build verification.

## Troubleshooting Guide
- **Missing public action.** Introspection raises when a requested action is absent from the resource’s public action list. Check that the resource exposes the action intended for the tool.
- **Action without description.** Tools require a non-nil `action.description`; otherwise introspection raises.
- **Missing JSON:API route.** A route lookup failure raises, indicating that the action lacks the expected JSON:API route configuration.
- **Unsupported argument type.** Any unknown `Ash.Type` value triggers a raise in the terminal `argument_type_entries/1` clause. Update the dispatcher or ensure the argument uses a recognized type.
- **Unexpected required field.** Verify `allow_nil?` and whether `default` is `nil`. Non-nil defaults keep an argument optional even when `allow_nil?` is `false`.
- **Extra fields rejected by clients.** Because `additionalProperties` is always `false`, include only generated properties.
- **Non-deterministic or stale output.** File content must use LF line endings, end with a newline, and match the freshly generated bytes exactly. Running the generator’s determinism and disk-comparison checks locates drift.
- **Decimal constraint surprises.** Whole-unit minima become integers; fractional minima become floats. Adjust downstream validators accordingly.

**Section sources**
- [generator.ex:120-215](file://lib/ash_desk/agentic_web/generator.ex#L120-L215)
- [generator.ex:379-525](file://lib/ash_desk/agentic_web/generator.ex#L379-L525)
- [agentic_generator_test.exs:15-120](file://test/ash_desk_web/agentic_generator_test.exs#L15-L120)

## Conclusion
The generator derives input schemas directly from compiled Ash metadata with no mutable state. `schema_object/2` centralizes the common object contract, `submit_offer_schema/1` filters private caller data and translates nilability into required fields, `argument_schema/1` attaches safe boolean defaults and description fallbacks, and `argument_type_entries/1` produces accurate per-type constraints including precise Decimal rounding. Routing decisions affect only booking identifiers, while search facilities remain a simple constrained query form. The test suite documents and enforces the exact shape consumers can rely on.