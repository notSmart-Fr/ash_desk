# Determinism, Ordering, and CI Check Mode

<cite>
**Referenced Files in This Document**
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
- [ordered_json.ex](file://lib/ash_desk/agentic_web/ordered_json.ex)
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [agentic_generator_test.exs](file://test/ash_desk_web/agentic_generator_test.exs)
- [mix.exs](file://mix.exs)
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

This project generates browser-facing agentic web assets from a compiled Ash domain model. Because the generated files are committed to version control and compared against them during testing and CI, determinism is not optional: two successive code runs with identical inputs must produce byte-identical outputs. Any nondeterministic data-building function breaks that guarantee, prevents reliable regression checks, and allows stale artifacts to enter branches unnoticed.

The design enforces a clear boundary:

| Concern | Responsibility |
|---|---|
| Pure data building | All introspection, tool definition, schema construction, and JSON building functions. They receive inputs and return Elixir terms without filesystem, network, clock, random, or process state side effects. |
| Ordered data representation | `OrderedJson` uses `{:object, [{key, value}, ...]}` so generated keys keep their insertion order. |
| Deterministic serialization | `OrderedJson.encode/1` produces stable pretty-printed output with LF line endings, no carriage returns, and precise string escaping. |
| File I/O | Reserved exclusively for `Generator.write!/1`, which creates directories, writes bytes, and returns written paths. |
| Verification | `Generator.check/1` compares every fresh file on disk byte-for-byte against current generator output and returns failure paths instead of rewriting anything. |
| Task orchestration | The Mix task parses flags and delegates to either write mode or check mode. |
| Proof | Tests call `Generator.files(root:)` repeatedly, assert equality and unique relative paths, and integrate `build_network.mjs --check`. |

The practical consequence for developers is simple: add business logic inside pure functions, pass their results into the deterministic encoder, then emit files through `write!`. Editing checked-in assets by hand fails verification, which keeps the generator as the single source of truth.

## Project Structure

The deterministic generation surface lives under three library modules plus one Mix task:

- `lib/ash_desk/agentic_web/generator.ex` exposes `files/1`, `write!/1`, `check/1`, `static_dir/1`, and `tool_definitions/1`, while keeping all helper functions private.
- `lib/ash_desk/agentic_web/ordered_json.ex` defines the ordered object term type and the encoder implementation.
- `lib/mix/tasks/ash_agentic_web.gen.ex` integrates `Mix.Task`, compiles dependencies first, parses `--check`, and routes to `write!/1` or `check/1`.
- `test/ash_desk_web/agentic_generator_test.exs` asserts byte stability, LF-only output, newline termination, path uniqueness, checker behavior, schema correctness, and conformance against the reference Node script.

```mermaid
graph TB
  MixTask["Mix.Tasks.AshAgenticWeb.Gen"]
  Generator["AshDesk.AgenticWeb.Generator"]
  OrderedJson["AshDesk.AgenticWeb.OrderedJson"]
  Static["priv/static Generated Files"]
  Test["AgenticGeneratorTest"]

  MixTask --> Generator
  MixTask --> Static
  Generator --> OrderedJson
  Generator --> Static
  Test --> Generator
  Test --> OrderedJson
  Test --> Static
```

**Diagram sources**
- [generator.ex:1-100](file://lib/ash_desk/agentic_web/generator.ex#L1-L100)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [agentic_generator_test.exs:1-80](file://test/ash_desk_web/agentic_generator_test.exs#L1-L80)

**Section sources**
- [generator.ex:1-100](file://lib/ash_desk/agentic_web/generator.ex#L1-L100)
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [agentic_generator_test.exs:1-80](file://test/ash_desk_web/agentic_generator_test.exs#L1-L80)

## Core Components

### Pure data-generation contract

`Generator.files/1` is documented as returning `{relative_path, content}` pairs relative to `priv/static` and explicitly performing no file writes. It builds network definitions, manifest definitions, HOCON source, links data, JavaScript action scaffolding, MCP metadata, agent facts, bridge HTML, and bridge manifest, then encodes every JSON-producing definition through `OrderedJson.encode/1`. Non-JSON artifacts such as `.hocon`, `.js`, and `.html` are produced by dedicated functions in the same module rather than through arbitrary I/O.

The write layer does not construct content; it only receives already-encoded binaries and persists them. Each entry creates its parent directory with `File.mkdir_p!/1`, joins it to the static root, and writes the binary with `File.write!/1`. No hashes, timestamps, randomized UUIDs, absolute hostnames, or process-local paths appear in that flow unless they come from deterministic input values.

**Section sources**
- [generator.ex:60-115](file://lib/ash_desk/agentic_web/generator.ex#L60-L115)

### Ordered JSON representation

`OrderedJson` represents an object as `{:object, [{String.t(), value()}, ...]}`. Unlike an Erlang/OTP map or a plain list of tuples passed directly to the default JSON encoder, this triple preserves exact key insertion order because the encoder recurses over the list exactly in sequence. The public `object/1` function constructs the tagged tuple, and `to_plain/1` converts it back into an ordinary map after encoding for comparison purposes.

Every encoder method accepts the depth argument so that array and object indentation grows by two spaces per nesting level. An empty object yields `{}`, and an empty array yields `[]`. Primitive cases handle nil, boolean, integer, float, and binary values without any hash-based transformation.

**Section sources**
- [ordered_json.ex:1-45](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L45)

### Pretty-print algorithm

The encoded string is assembled from an iodata list containing the encoded value followed by a literal newline character. `IO.iodata_to_binary/1` concatenates those parts efficiently into one binary. Object encoding places the opening brace and newline, maps each `{key, value}` pair into `inner + escaped_key + ": " + value`, joins them with `",\n"`, then appends the closing newline and indented closing brace. Array encoding follows the same depth-driven pattern with `[`, comma-newline separators, and `]`.

Because spacing derives solely from the recursive depth argument, repeated calls with identical structures produce bit-for-bit identical strings. This is why the module documentation states that the result matches `JSON.stringify(value, null, 2)` plus a trailing newline—the same human-readable structure that Node’s default JSON serializer uses at indentation two.

**Section sources**
- [ordered_json.ex:20-90](file://lib/ash_desk/agentic_web/ordered_json.ex#L20-L90)

### String escaping rules

`encode_string/1` converts the binary to charlists once and escapes each code point before wrapping the result in double quotes. The rules apply in well-defined priority:

| Character class | Output form |
|---|---|
| Literal double-quote | Backslash followed by quote |
| Literal backslash | Two backslashes |
| Backspace | `\b` |
| Form feed | `\f` |
| Line feed | `\n` |
| Carriage return | `\r` |
| Horizontal tab | `\t` |
| Control character below `0x20` | `\u` followed by four lowercase hexadecimal digits |
| Other UTF-8 character | Raw UTF-8 bytes |

Control characters below `0x20` are therefore emitted as Unicode escape sequences rather than raw bytes. Only actual quote, backslash, named whitespace control characters, and other complete UTF-8 characters pass through unchanged. The final `<<character::utf8>>` clause ensures multibyte UTF-8 payloads remain valid while still receiving quote and backslash protection.

Note that line feeds and tabs are escaped when they appear inside generated JSON string values. This protects both consumers expecting strict JSON and downstream comparisons that would otherwise treat embedded newlines as unexpected content differences.

**Section sources**
- [ordered_json.ex:67-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L67-L97)

### Contrast with the default Erlang/OTP encoder

The Erlang/OTP default JSON encoder operates over native maps, where iteration order is unspecified. Rebuilding the same logical object across different OTP versions, memory layouts, compiler optimizations, or build environments can reorder keys, break cached checksums, and fail byte-comparison tests even though the semantics are unchanged.

By contrast, `OrderedJson` receives a programmer-controlled list of key–value pairs. As long as data-building functions sort keys intentionally or rely on deterministic insertion order, the encoder outputs that order literally. Every JSON artifact built by the generator passes through this encoder, so the committed files retain explicit, reviewable ordering instead of whatever the runtime map traversal currently produces.

## Architecture Overview

```mermaid
sequenceDiagram
    participant Developer as "Developer"
    participant Mix as "Mix Task"
    participant Generator as "Generator"
    participant Json as "OrderedJson"
    participant FileSystem as "Filesystem"
    participant Test as "ExUnit Test"

    Developer->>Mix: "mix ash_agentic_web.gen [--check]"
    Mix->>Mix: "Mix.Task.run(\"compile\")"
    Mix->>Generator: "files() or check()"
    alt Default write mode
      Generator->>Generator: "tool_definitions()"
      Generator->>Json: "encode(json_definition)"
      Json-->>Generator: "pretty JSON binary"
      Generator-->>Mix: "{path, content}"
      Mix->>Generator: "write!()"
      Generator->>FileSystem: "mkdir_p and write!"
    else --check mode
      Generator->>Generator: "files() again"
      Generator->>FileSystem: "read on-disk file"
      FileSystem-->>Generator: "existing content"
      Generator->>Generator: "byte-compare lists"
      Generator-->>Mix: ":ok or {:error, stale_paths}"
    end
    Test->>Generator: "files(root: ...)"
    Generator-->>Test: "deterministic file list"
    Test->>Test: "assert equality and uniqueness"
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [generator.ex:60-115](file://lib/ash_desk/agentic_web/generator.ex#L60-L115)
- [ordered_json.ex:20-90](file://lib/ash_desk/agentic_web/ordered_json.ex#L20-L90)
- [agentic_generator_test.exs:30-80](file://test/ash_desk_web/agentic_generator_test.exs#L30-L80)

## Detailed Component Analysis

### Generator module

The generator exposes five public operations:

| Function | Input | Output | Side effects |
|---|---|---|---|
| `files/1` | Optional keyword option | List of `{relative_path, binary_content}` pairs | None |
| `write!/1` | Optional keyword option | List of written absolute paths | Creates directories and writes files |
| `check/1` | Optional keyword option | `:ok` or `{:error, [relative_path, ...]}` | Reads existing files only |
| `static_dir/1` | Keyword option with optional `:root` | Absolute directory string | None |
| `tool_definitions/1` | none | List of tool maps | None |

`write!/1` derives the static directory, maps every file entry into an absolute path, creates parent directories imperatively, writes the binary, and collects the final written paths. `check/1` recomputes the expected list via `files/1`, reads every on-disk counterpart, filters out the matching entries, and converts the remaining relative paths into `{:error, paths}`. Empty stales become `:ok`.

The test suite verifies this shape explicitly: equal inputs yield equal `files/1` results, the list has exactly eleven entries, relative paths appear once, every content value is a binary, no content contains carriage returns, every file ends with a newline, freshly read file system content equals fresh generator output, check returns `:ok` for the real root, and check does not return `:ok` for `/tmp/definitely-missing-ashdesk-root`.

**Section sources**
- [generator.ex:60-130](file://lib/ash_desk/agentic_web/generator.ex#L60-L130)
- [agentic_generator_test.exs:33-78](file://test/ash_desk_web/agentic_generator_test.exs#L33-L78)

### OrderedJson module

```mermaid
classDiagram
    class OrderedJson {
        +encode(value) String
        +object(entries) Tuple
        +to_plain(value) Term
        -encode_value(value, depth) String
        -encode_string(value) String
        -escape_character(character) String
    }

    class Generator {
        +files(opts) List
        +write!(opts) List
        +check(opts) Result
        +static_dir(opts) String
        +tool_definitions() List
    }

    Generator --> OrderedJson : "encodes every JSON artifact"
    OrderedJson --> OrderedJson : "recursive encode_value calls"
```

**Diagram sources**
- [ordered_json.ex:1-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L97)
- [generator.ex:1-115](file://lib/ash_desk/agentic_web/generator.ex#L1-L115)

#### Encoding decision flow

```mermaid
flowchart TD
    Start(["encode(value)"]) --> AppendNewline["Append trailing LF to encoded value"]
    AppendNewline --> Concatenate["Convert iodata to binary"]
    Concatenate --> EncodeValue(["encode_value(value, depth)"])
    EncodeValue --> IsEmptyObject{"Empty object?"}
    IsEmptyObject -->|Yes| ReturnEmptyObject["Return '{}'"]
    IsEmptyObject -->|No| IsList{"Is list?"}
    IsList -->|No| IsObject{"Is ordered object?"}
    IsObject -->|Yes| RenderObject["Indent inner lines<br/>Escape each key<br/>Join with comma-newline"]
    IsObject -->|No| IsPrimitive{"Primitive?"}
    IsPrimitive -->|Boolean| EmitBoolean["Emit 'true' or 'false'"]
    IsPrimitive -->|Nil| EmitNull["Emit 'null'"]
    IsPrimitive -->|Number| EmitNumber["Emit decimal string"]
    IsPrimitive -->|Binary| EmitEscaped["Encode string"]
    IsList -->|Yes| RenderArray["Indent inner items<br/>Join with comma-newline"]
    RenderObject --> Done(["Return concatenated binary"])
    RenderArray --> Done
    EmitBoolean --> Done
    EmitNull --> Done
    EmitNumber --> Done
    EmitEscaped --> Done
    ReturnEmptyObject --> Done
```

**Diagram sources**
- [ordered_json.ex:24-97](file://lib/ash_desk/agentic_web/ordered_json.ex#L24-L97)

### Mix task workflow

```mermaid
sequenceDiagram
    participant Shell as "Shell"
    participant Mix as "Mix.Tasks.AshAgenticWeb.Gen"
    participant Parser as "OptionParser"
    participant Gen as "Generator"

    Shell->>Mix: "run([args])"
    Mix->>Mix: "Mix.Task.run(\"compile\")"
    Mix->>Parser: "parse(args, strict: [check: :boolean])"
    alt Valid single-flag result
      Parser-->>Mix: "{opts, [], []}"
      alt "--check present"
        Mix->>Gen: "check()"
        Gen-->>Mix: ":ok or {:error, stale_paths}"
        alt Up to date
          Mix->>Mix: "info('up to date')"
        else Stale
          Mix->>Mix: "raise message with filenames"
        end
      else Write mode
        Mix->>Gen: "write!()"
        Gen-->>Mix: "written paths"
        Mix->>Mix: "info(total written)"
      end
    else Unexpected argument shape
      Parser-->>Mix: "_other"
      Mix->>Mix: "Mix.raise('Usage: mix ash_agentic_web.gen [--check]')"
    end
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)

The task requires compilation first, ensuring that domain introspection reflects a fresh build. Without flags it writes files and reports the number created. With `--check` it emits a success message when everything matches and raises a user-friendly error listing stale relative paths immediately followed by the instruction to regenerate with `mix ash_agentic_web.gen`. Unknown flag combinations fall through to a usage message.

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

### End-to-end `--check` workflow

1. A developer or CI runner executes `mix ash_agentic_web.gen --check`.
2. The task compiles the application and environment.
3. It invokes `Generator.check/1` with the default `:root`, which resolves under `priv/static`.
4. The generator computes a fresh list of expected files through `files/1`.
5. For each relative path, it reads the corresponding file from disk.
6. Mismatches are collected into a list of relative paths.
7. The task prints “Agentic web assets are up to date.” if the list is empty.
8. If stale paths exist, it raises an error whose body includes every stale filename and instructs regeneration.
9. CI treats any nonzero exit status as failure.

The test also drives the Node-side verifier. It locates `_reference/agentic-web/skills/agentify-website/scripts/build_network.mjs`, invokes `node` with the HOCON source, manifest path, and `--check`, and asserts zero exit status, the confirmation prefix about updated files, and absence of warning markers. This makes the check chain stronger than comparing only Erlang-generated text: both language sides must agree with committed expectations.

**Section sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [agentic_generator_test.exs:81-115](file://test/ash_desk_web/agentic_generator_test.exs#L81-L115)

### Determinism proof in tests

The test module disables async test execution for the affected cases because the generator touches `priv/static` and performs process-wide assertions. Its setup block stores `Generator.files(root: @project_root)` once under a shared key, allowing multiple tests to compare the same snapshot.

The core assertion invokes `Generator.files(root: @project_root)` twice in immediate succession and asserts equality. It then confirms that the list length is eleven and that mapping relative paths produces the same collection as `Enum.uniq/1`, proving that duplicate filenames cannot silently collapse into fewer artifacts. A further loop asserts every content value is a binary, rejects carriage returns, insists on a trailing newline, compares the on-disk file against fresh generator output, asserts `check/1` returns `:ok` for the real root, and asserts that checking a nonexistent root does not return `:ok`.

Finally, the HOCON output is asserted to contain its own header comment and to embed the generated network JSON, tying separate generated outputs together into a single deterministic artifact stream.

**Section sources**
- [agentic_generator_test.exs:1-80](file://test/ash_desk_web/agentic_generator_test.exs#L1-L80)

### Missing-directory case

The assertion `Generator.check(root: Path.expand("/tmp/definitely-missing-ashdesk-root")) != :ok` establishes that stale detection is not limited to partially changed files. When the root directory lacks `priv/static`, reading any expected relative path does not succeed as a regular file, the comparison fails, and the resulting stale list is non-empty. The caller pattern becomes `{:error, paths}` rather than `:ok`.

The Mix task converts that tuple into an explicit raise, so integration tests can observe either `:ok` for healthy roots or an actionable message including stale filenames.

**Section sources**
- [agentic_generator_test.exs:68-76](file://test/ash_desk_web/agentic_generator_test.exs#L68-L76)
- [ash_agentic_web.gen.ex:41-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L41-L52)

## Dependency Analysis

```mermaid
graph LR
  Generator["Generator.files / write! / check"]
  ToolDefs["tool_definitions / asset builders"]
  Ordered["OrderedJson.encode"]
  Mixed["Mixed JSON and non-JSON artifacts"]
  Task["Mix Tasks.AshAgenticWeb.Gen"]
  ExUnit["AgenticGeneratorTest"]

  Task --> Generator
  Generator --> ToolDefs
  ToolDefs --> Mixed
  Generator --> Ordered
  Ordered --> Mixed
  ExUnit --> Generator
  ExUnit --> Ordered
  ExUnit --> Task
```

**Diagram sources**
- [generator.ex:60-115](file://lib/ash_desk/agentic_web/generator.ex#L60-L115)
- [ordered_json.ex:20-45](file://lib/ash_desk/agentic_web/ordered_json.ex#L20-L45)
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [agentic_generator_test.exs:30-115](file://test/ash_desk_web/agentic_generator_test.exs#L30-L115)

The strongest coupling point is `Generator.files/1`. It is the only place where both pure computation and the full set of generated file names converge. Adding, removing, renaming, or reordering artifacts must be accompanied by updates to the list returned by that function; otherwise `write!/1`, `check/1`, and every path-based assertion diverge.

`ToolDefinitions` depends on domain introspection and route information but returns deterministic structs. That dependency is compile-time and configuration-driven rather than time- or environment-dependent, which preserves the equality property across repeated runs.

**Section sources**
- [generator.ex:60-155](file://lib/ash_desk/agentic_web/generator.ex#L60-L155)
- [ordered_json.ex:1-45](file://lib/ash_desk/agentic_web/ordered_json.ex#L1-L45)

## Performance Considerations

Determinism adds a small predictable overhead compared with direct map serialization, but the dominant cost remains file I/O rather than JSON formatting.

| Operation | Characteristics |
|---|---|
| Object and array pretty printing | O(n) over nodes plus proportional space for indentation strings. |
| Key and value recursion | Each node is visited once; total work scales linearly with serialized size. |
| String escaping | One binary-to-charlist conversion plus per-character map and constant-length concatenation. |
| Binary assembly | Iodata avoids intermediate string creation before `IO.iodata_to_binary/1`. |
| `write!/1` | Sequential directory creation and file writes; not parallelized by design. |
| `check/1` | One additional read per existing artifact compared with `files/1`. |

Because `files/1` is pure, caching should occur only in layers above the generator if needed. The ExUnit setup block demonstrates an acceptable cache scope: compute once per test module and reuse snapshots while retaining fresh calls for freshness assertions.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Stale generated artifacts

Symptoms include the task raising a message listing stale filenames followed by `Run mix ash_agentic_web.gen.`, or the reference conformance invocation failing.

Resolution steps:

1. Regenerate using `mix ash_agentic_web.gen`.
2. Re-run the generator in check mode with `mix ash_agentic_web.gen --check`.
3. If failures persist, determine whether the difference originates in:
   - a manual edit to a checked-in JSON, HOCON, JavaScript, HTML, or `.well-known` file;
   - a change in the underlying Ash resource, attribute, argument, public action, or route;
   - a newly introduced nondeterministic operation elsewhere in the data pipeline;
   - a missing asset that causes the generated descriptor to change shape.
4. Review diffs in every committed artifact rather than only the first listed stale path.
5. Commit the regenerated tree only if the generated content reflects intentional domain changes.

A deliberately absent root path returns `{:error, paths}` rather than `:ok`, confirming that the check path correctly distinguishes missing content from matching content.

**Section sources**
- [ash_agentic_web.gen.ex:41-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L41-L52)
- [agentic_generator_test.exs:68-76](file://test/ash_desk_web/agentic_generator_test.exs#L68-L76)

### Editor line-ending normalization introducing CRLF

`Generator.files/1` itself emits pure Elixir binaries containing only LF. However, editors, Git autocrlf policies, or platform copy tools can replace `0x0a` with `0x0d 0x0a` when saving or checking in generated files. The test explicitly rejects carriage returns in every generated content string, so any editor-induced normalization will fail determinism before a human suspects a newline problem.

Recommended prevention:

| Action | Rationale |
|---|---|
| Set the editor to use LF for project files | Prevents automatic conversion on save. |
| Configure Git autocrlf to avoid normalizing `0x0a` to CRLF for these files | Keeps committed bytes identical to generator output. |
| Run the file ending assertion locally | Fails fast on commit rather than after merge. |
| Regenerate after switching OS or branch workflows | Recovers files modified by another platform’s line-ending rules. |

If a mismatch appears only in CI or on Windows workstations, inspect `git diff --text` because binary-equivalent output can look like harmless whitespace changes under CRLF conversion.

**Section sources**
- [agentic_generator_test.exs:55-72](file://test/ash_desk_web/agentic_generator_test.exs#L55-L72)

### `actions.js` drift when JS source changes

`Generator.files/1` returns an `actions.js` artifact derived from deterministic input, while the repository also contains a committed JavaScript actions source beneath the static tree. A subsequent JS source change should not force regenerated Elixir output unless it affects inputs consumed by the generator. Drift usually indicates one of three conditions:

1. The committed `actions.js` was edited manually instead of being regenerated.
2. A generator input changed without regenerating the JavaScript scaffold.
3. A formatter, template, or import resolver added ordering-sensitive comments or whitespace.

Diagnosis flow:

```mermaid
flowchart TD
  Change["JavaScript source changes"] --> Compare{"Did Generator.files() change?"}
  Compare -->|No| CommitCheck["Commit JS changes only"]
  Compare -->|Yes| Investigate["Find changed input:<br/>tool definition, route, attribute, argument, schema"]
  Investigate --> Regenerate["Run mix ash_agentic_web.gen"]
  Regenerate --> Verify{"Check mode passes?"}
  Verify -->|No| InspectDiff["Review byte-level diff"]
  InspectDiff --> ManualFix["Fix data-ordering bug or stray format change"]
  ManualFix --> Verify
  Verify -->|Yes| CommitArtifacts["Commit only changed artifacts"]
```

**Diagram sources**
- [generator.ex:60-95](file://lib/ash_desk/agentic_web/generator.ex#L60-L95)
- [agentic_generator_test.exs:55-78](file://test/ash_desk_web/agentic_generator_test.exs#L55-L78)

### Conflicting references between Erlang and Node checkers

If `build_network.mjs --check` passes while Elixir assertion code differs, verify which side owns the expectation. The Elixir test inspects decoded manifests, tool metadata, schemas, network definitions, endpoint mappings, and descriptions. The Node script validates HOCON and manifest content and reports managed-file counts and warnings. Both must reflect the same committed artifacts.

When updating behavior, update both generators and regenerate every dependent artifact before adding new assertion rows. Partial updates commonly cause confusing discrepancies across language boundaries.

**Section sources**
- [agentic_generator_test.exs:81-115](file://test/ash_desk_web/agentic_generator_test.exs#L81-L115)

### Integrating check mode into pre-commit hooks and pipelines

The Mix task is safe for automation because it does not rewrite on failure. A robust integration strategy is:

| Stage | Command | Expected outcome |
|---|---|---|
| Pre-commit hook | Generate once before commit | Ensures uncommitted domain changes produce committed artifacts. |
| Lint stage | `mix ash_agentic_web.gen --check` | Fails when checked-in artifacts drift from current generation logic. |
| Test stage | ExUnit suite | Asserts purity, equality, uniqueness, LF-only output, newline termination, schema correctness, and reference conformance. |
| Build stage | Full `mix test` plus reference conformance | Blocks deployment if generated descriptors disagree with HOCON and manifest. |

For continuous integration, capture the task’s stderr/stdout when stale files are detected. The raised message already enumerates relative file paths and ends with a regeneration instruction, making it suitable for both terminal display and machine-parsable logs. The reference conformance command reports “OK: these files are up to date” when nothing has drifted, which can be parsed separately from plain Mix errors.

```mermaid
stateDiagram-v2
    [*] --> Compile
    Compile --> GenerateOrCheck
    GenerateOrCheck --> Write : "default mode"
    GenerateOrCheck --> Validate : "--check"
    Write --> Success
    Validate --> Success : "all files match"
    Validate --> Failure : "stale relative paths"
    Success --> [*]
    Failure --> Regenerate : "follow raised instructions"
    Regenerate --> GenerateOrCheck
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L53)
- [agentic_generator_test.exs:33-115](file://test/ash_desk_web/agentic_generator_test.exs#L33-L115)

[No sources needed since this subsection summarizes integration patterns rather than analyzing a specific code section]

## Conclusion

Determinism in this generator is enforced by composition rather than by comment. Pure data-building functions, an insertion-ordered object representation, deterministic pretty-printing, controlled string escaping, exclusive write access in `write!/1`, byte-for-byte verification in `check/1`, and a Mix task that refuses ambiguous arguments create a closed pipeline. Repeated calls to `Generator.files(root:)` return equal values given equal inputs, which makes version-controlled generated assets trustworthy and CI failures meaningful.

`OrderedJson` bridges Elixir’s expressive data model with Node-style pretty formatting while fixing the nondeterminism inherent in unordered maps. The combination allows teams to compare generated JSON byte-for-byte with the standard JavaScript serializer, compare generated assets on disk with freshly computed ones, and reject accidental edits before they reach release. Stale artifacts, CRLF normalization, and JS drift have distinct diagnostics precisely because the boundary between pure generation and file I/O is explicit. Keeping that boundary intact ensures that future changes to the Ash domain propagate safely into deterministic, verifiable browser assets.