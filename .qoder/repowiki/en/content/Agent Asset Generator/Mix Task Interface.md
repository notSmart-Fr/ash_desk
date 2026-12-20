# Mix Task Interface

<cite>
**Referenced Files in This Document**
- [ash_agentic_web.gen.ex](file://lib/mix/tasks/ash_agentic_web.gen.ex)
- [generator.ex](file://lib/ash_desk/agentic_web/generator.ex)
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

The `mix ash_agentic_web.gen` task is the single, public CLI entry point for regenerating AshDesk's agentic web assets. It is defined as a Mix task module that delegates all actual logic to the pure, side-effect-free `AshDesk.AgenticWeb.Generator` module. Users call the task from a terminal; under the hood it runs compilation, parses flags, and either writes files or verifies that they are already up to date.

This document describes the task's contract, its two supported invocations, its exact error behavior on unknown input, its integration with CI, and common pitfalls. For implementation depth of the file-generation pipeline itself, see the related **Generator Internals** document.

## Project Structure

The task lives alongside the code it inspects:

- `lib/mix/tasks/ash_agentic_web.gen.ex` — the Mix task implementation (53 lines).
- `lib/ash_desk/agentic_web/generator.ex` — the pure generator module (`write!/0`, `check/0`, `files/0`, `static_dir/0`).
- Generated outputs are written below `priv/static/`.

```mermaid
graph TB
    CLI["Terminal<br/>mix ash_agentic_web.gen"] --> Task["Mix.Tasks.AshAgenticWeb.Gen<br/>run(args)"]
    Task --> Compile["Mix.Task.run('compile')"]
    Task --> Parser["OptionParser.parse(args,<br/>strict: [check: :boolean])"]
    Parser -->|no flag| Writer["write!<br/>(side effect)"]
    Parser -->|--check| Checker["check!<br/>(verify only)"]
    Writer --> GenWrite["Generator.write!(root: CWD)<br/>File.write! per file"]
    Checker --> GenCheck["Generator.check()<br/>File.read != content"]
    GenWrite --> Static["priv/static/*"]
    GenCheck --> Static
```

**Diagram sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)

## Core Components

The task module exposes three responsibilities:

1. **Compilation dependency** — the first statement of `run/1` calls `Mix.Task.run("compile")`, ensuring the compiled domain is fresh before introspection.
2. **Flag parsing and dispatch** — `OptionParser.parse/2` accepts exactly one strict flag, `--check`. Known option tuples branch to `write!/1` or `check!()`. Any other input pattern falls through to `Mix.raise/1` with the usage message.
3. **Delegation to the Generator** — `write!()` calls `Generator.write!()`, and `check!()` calls `Generator.check()`. Both then surface results via `Mix.shell().info/1` or `Mix.raise/1`.

### Supported Invocations

| Invocation | Behaviour | Output on disk | Exit behaviour |
|---|---|---|---|
| `mix ash_agentic_web.gen` | Compiles, generates, writes | Regenerates everything under `priv/static/` | Success (exit 0) |
| `mix ash_agentic_web.gen --check` | Compiles, verifies only | No changes | Exits non-zero when stale; success when clean |

The shortdoc (`@shortdoc`) states "Generates AshDesk's agentic web assets from the Ash domain". The module-level `@moduledoc` documents the two invocations inline and explains that without flags deterministic files are written under `priv/static/`, while `--check` fails if any on-disk file differs from freshly generated output. These docstrings make the task discoverable through `mix help`.

### Unknown Flags Raise an Immediate Usage Error

The parser is strict (`strict: [check: :boolean]`). If *any* argument does not match the `{[opts], [], []}` shape — including misspelled flags such as `--chech` — the catch-all `_other` branch executes `Mix.raise("Usage: mix ash_agentic_web.gen [--check]")`. This halts the process immediately and prints the usage line. That same function also guarantees exit status 1, which is what CI pipelines treat as failure.

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

## Architecture Overview

The task is a thin, declarative façade over a pure generator. The design keeps CLI concerns (compilation, arguments, shell messages) separate from asset derivation (introspecting the Ash domain, building tool definitions, rendering JSON/JS/HTML).

```mermaid
flowchart TD
    Start(["run(args)"]) --> Compile["Mix.Task.run('compile')"]
    Compile --> Parse["OptionParser.parse(args, strict: [check: :boolean])"]
    Parse --> Shape{"{opts, [], []}?"}
    Shape -->|No| Raise["Mix.raise('Usage: ...')<br/>exit 1"]
    Shape -->|Yes| CheckOpt{"Keyword.get(:check, false)"}
    CheckOpt -->|true| DoCheck["check!()"]
    CheckOpt -->|false| DoWrite["write!()"]
    DoCheck --> GenCheck["Generator.check()"]
    GenCheck --> GenOk{":ok ?"}
    GenOk -->|"yes"| InfoOK["Mix.shell.info 'up to date'"]
    GenOk -->|"no"| RaiseStale["Mix.raise '... out of date ...'"]
    DoWrite --> GenWrite["Generator.write!(root: CWD)"]
    GenWrite --> InfoGen["Mix.shell.info 'Generated N files'"]
    InfoOK --> End(["Exit 0"])
    Raise --> End
    RaiseStale --> End
    InfoGen --> End
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L52)
- [generator.ex:95-140](file://lib/ash_desk/agentic_web/generator.ex#L95-L140)

## Detailed Component Analysis

### Mix.Tasks.AshAgenticWeb.Gen

The module is intentionally minimal. Every line is part of the public contract:

- **Module attributes.** `@shortdoc` and `@moduledoc` document discovery and usage; `use Mix.Task` registers the task.
- **`run(args)` — `@impl Mix.Task`.** First calls `Mix.Task.run("compile")`, then parses flags. A `case` on the parser result branches to `write!/1` (default path) or `check!()` (flagged path), otherwise raises the usage string.
- **`write!/1` — private.** Calls `Generator.write!()`, captures the list of written relative paths, and reports `Generated #{length(paths)} agentic web asset files under priv/static.`
- **`check!/0` — private.** Calls `Generator.check()` and maps `:ok` to a friendly "up to date" info line, or `{:error, stale}` to `Mix.raise(...)` naming the stale files and instructing the user to run the normal task.

Note: although `write!/1` declares a parameter, it is called from `run/1` with no argument; `Generator.write!/0` uses the default working directory (`:root` defaults to `File.cwd!()`). The task therefore always targets the project root's `priv/static/`.

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)

### Generator Integration

The task depends on three public surfaces of `AshDesk.AgenticWeb.Generator`:

| Function | Type | Effect | Used by |
|---|---|---|---|
| `write!(opts \\ [])` | returns `[String.t()]` | Creates directories, writes every generated file, returns written paths | `write!/1` |
| `check(opts \\ [])` | returns `:ok \| {:error, [String.t()]}` | Reads each on-disk file and compares byte-for-byte against fresh output | `check!()` |
| `static_dir(opts \\ [])` | returns `String.t()` | Resolves `priv/static` rooted at `:root` | Both above (and tests) |

`files/0` enumerates all candidate artifacts (manifests, HOCON, network JSON, links, JS, MCP bridge templates, well-known cards). `OrderedJson.encode/1` ensures the same inputs always produce byte-identical files with LF endings, which is precisely what makes the check comparison reliable and deterministic.

#### Class / Module Relationship Diagram

```mermaid
classDiagram
    class MixTask_AshAgenticWeb_Gen {
        +shortdoc
        +moduledoc
        +run(args)
        -write!()
        -check!()
    }
    class Generator {
        +files(opts) [generated_file()]
        +write!(opts) [String.t()]
        +check(opts) :ok | {:error, paths}
        +static_dir(opts) String.t()
        +tool_definitions() map[]
    }
    class OrderedJson {
        +encode(value) String.t()
    }
    MixTask_AshAgenticWeb_Gen --> Generator : "calls write!/check/"
    Generator --> OrderedJson : "uses for deterministic JSON"
```

**Diagram sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)

### Sequence: Write Path

```mermaid
sequenceDiagram
    participant Shell as "Shell"
    participant MixTask as "Mix.Tasks.AshAgenticWeb.Gen"
    participant Compiler as "Mix.Task 'compile'"
    participant Gen as "AshDesk.AgenticWeb.Generator"
    participant FS as "Filesystem"

    Shell->>MixTask: mix ash_agentic_web.gen
    MixTask->>Compiler: Mix.Task.run("compile")
    Compiler-->>MixTask: done
    MixTask->>MixTask: OptionParser.parse(strict: [check: :boolean])
    MixTask->>Gen: Generator.write!(root: CWD)
    Gen->>Gen: files() -> [{path, content}, ...]
    loop every generated file
        Gen->>FS: File.mkdir_p!(dir)
        Gen->>FS: File.write!(path, content)
    end
    Gen-->>MixTask: [written_paths]
    MixTask->>Shell: Mix.shell.info("Generated N files")
    MixTask-->>Shell: exit 0
```

**Diagram sources**
- [ash_agentic_web.gen.ex:20-42](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L42)
- [generator.ex:95-120](file://lib/ash_desk/agentic_web/generator.ex#L95-L120)

### Flowchart: Check Path

```mermaid
flowchart TD
    Entry(["check!()"]) --> Call["Generator.check()"]
    Call --> Result{":ok or {:error, stale}?"}
    Result -->|:ok| Info["Mix.shell.info('Assets up to date.')"]
    Info --> Exit0["Exit 0 (CI pass)"]
    Result -->|:error| Raise["Mix.raise('Assets out of date: ... Run mix ash_agentic_web.gen.')"]
    Raise --> Exit1["Exit 1 (CI fail)"]
```

**Diagram sources**
- [ash_agentic_web.gen.ex:44-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L44-L52)

## Dependency Analysis

The dependency direction is strictly one-way: the task depends on the Generator; nothing else in this repository imports the Mix task. This makes the Generator freely testable and reusable independent of Mix.

```mermaid
graph LR
    MixTask["Mix.Tasks.AshAgenticWeb.Gen"]
    Generator["AshDesk.AgenticWeb.Generator"]
    OrderedJson["AshDesk.AgenticWeb.OrderedJson"]
    FS["File system (priv/static)"]
    Domain["Compiled Ash domain (BookingDomain)"]

    MixTask --> Generator
    Generator --> OrderedJson
    Generator --> FS
    Generator --> Domain
```

**Diagram sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)

**Section sources**
- [ash_agentic_web.gen.ex:1-53](file://lib/mix/tasks/ash_agentic_web.gen.ex#L1-L53)
- [generator.ex:1-200](file://lib/ash_desk/agentic_web/generator.ex#L1-L200)

## Performance Considerations

- The `--check` mode reads every generated file once and compares it in memory. This is linear in the number of artifacts and very fast for the small set produced here.
- The `write!` path writes every file unconditionally, even when unchanged, so running it repeatedly performs redundant `File.write!` I/O. Because `OrderedJson.encode/1` is deterministic, re-running produces identical bytes regardless, but the filesystem timestamps still update. Prefer `--check` in CI and `gen` during development where a forced regeneration is desired.
- `Mix.Task.run("compile")` forces recompilation of the whole application graph before introspection. This is intentional for correctness but can be expensive in large apps; keep it unless you have a reason to compile lazily yourself.

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
|---|---|---|
| `Mix.raise("Usage: mix ash_agentic_web.gen [--check]")` after passing a flag | Misspelled or unsupported flag; unknown args fall into the `_other` branch | Re-check spelling: the only accepted flag is `--check` |
| Stale-file error mentioning specific filenames, ending with "Run mix ash_agentic_web.gen." | `priv/static/` contains hand-edited or older output | Run `mix ash_agentic_web.gen` to regenerate |
| `Mix.raise` in CI even though you believe files are correct | Compilation produced different AST than committed output | Ensure the code you checked in was compiled in the same step as the check; do not run the generator outside of CI |
| Generator errors naming a missing public action or route | The domain changed and a required resource/action declaration is absent | Add the missing public action and JSON:API route documented by the generator |
| Confusion about whether the task compiles | The task explicitly calls `Mix.Task.run("compile")` first | No need to compile manually; rely on the implicit dependency |

Key behavioural notes for maintainers:

- `Mix.raise` terminates the process with a non-zero status, which is what turns the `--check` invocation into a failing CI step. This is by design — `--check` exists to fail pipelines when generated artifacts drift.
- Remember the task compiles implicitly. Forgetting to pre-compile separately is harmless here because `run/1` does it, but relying on this behaviour means your own wrapper scripts must invoke the task rather than calling `Generator` directly if you want the compilation step included.

**Section sources**
- [ash_agentic_web.gen.ex:20-52](file://lib/mix/tasks/ash_agentic_web.gen.ex#L20-L52)
- [generator.ex:95-140](file://lib/ash_desk/agentic_web/generator.ex#L95-L140)

## Conclusion

`mix ash_agentic_web.gen` is a deliberately small, explicit entry point. Its entire responsibility is to compile, parse a single `--check` boolean flag, and delegate to `AshDesk.AgenticWeb.Generator` for either writing or verifying assets under `priv/static/`. The strict option parser guarantees a precise, machine-parsable error message for unknown flags, and `Mix.raise` guarantees a non-zero exit code that CI pipelines interpret as failure. When you need to understand *how* the five browser tools and their surrounding manifests are derived, continue to the Generator Internals document.