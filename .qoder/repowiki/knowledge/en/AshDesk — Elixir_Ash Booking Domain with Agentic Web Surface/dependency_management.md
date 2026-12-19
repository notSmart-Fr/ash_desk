## What system/approach is used

AshDesk is an Elixir/Phoenix application that uses **Mix** (the Elixir build tool) as its only dependency manager for backend code, declared in `ash_desk/mix.exs`. Third-party packages are resolved from the **Hex.pm registry** (`:hexpm`) and cached under `ash_desk/deps/`, which functions as a vendored tree (source checked into the repository). Version pinning is enforced by `ash_desk/mix.lock`, which records the exact resolved version, commit hash, and transitive dependency graph.

For static front-end assets (CSS/JS), AshDesk does **not** use `package.json` / npm. Instead it delegates to two Mix tools — `esbuild` (`~> 0.10`) and `tailwind` (`~> 0.5`) — whose own Node/npm toolchains handle asset bundling, but whose versions inside this repo are pinned via Mix. The client-side TypeScript config (`ash_desk/assets/tsconfig.json`) explicitly notes it assumes "a basic esbuild setup without node_modules" and instead aliases `* -> ../deps/*`, so the Phoenix/LiveView JS bundles are pulled through the vendor tree rather than an NPM manifest.

## Key files and packages

- `ash_desk/mix.exs` — project metadata, `project/0` alias list, `application/0`, and the authoritative `deps/0` function declaring every backend and runtime dependency; also defines `aliases/0` tasks.
- `ash_desk/mix.lock` — canonical version-lock file recording exact versions (e.g. `ash` 3.40.1, `phoenix` 1.8.16, `postgrex`, `oban`, etc.) plus git sources.
- `ash_desk/deps/` — vendored source of all resolved packages (Erlang/Elixir libraries + `esbuild`, `tailwind`, and two git-sourced CSS libs).
- `ash_desk/assets/tsconfig.json` — editor-only TS config mirroring the `deps/` layout.
- `AGENTS.md` — documents usage rules enforced at compile-time for `ash_framework` and `phoenix_framework`.

## Architecture and conventions

**Package declaration patterns (observed):**

1. **Hex releases with caret ranges.** Most dependencies use Hex ranges such as `"~> 3.0"` for `ash`, `"~> 1.0"` for `gettext`/`jason`/`telemetry_metrics`, `">= 0.0.0"` for `postgrex`, and more precise lower-bounds like `phoenix = ">= 0.0.0"` or `{phoenix, "~> 1.8.16"}`.
2. **Git-hosted CSS bundles, not Hex.** Two packages are fetched directly from GitHub with no Hex entry:
   - `heroicons` → `tailwindlabs/heroicons`, tag `v2.2.0`, sparse clone of `optimized`, `app: false, compile: false, depth: 1`
   - `daisyui` → `saadeghi/daisyui`, tag `v5.5.20`, sparse clone of `packages/bundle`, `app: false, compile: false, depth: 1`
   Both resolve into `ash_desk/deps/heroicons` / `deps/daisyui` and produce the compiled CSS consumed at build time.
3. **Environment-scoped dependencies.** Dev/test-only packages use `only: [:dev]` (`sourceror`, `usage_rules`, `tidewave`), `only: [:dev, :test]` (`igniter`, `sourceror`), or `only: :dev` (`phoenix_live_reload`). Test-only includes `lazy_html = ">= 0.1.0", only: :test`.
4. **Runtime-gated dependencies.** `esbuild` and `tailwind` both use `runtime: Mix.env() == :dev`, so their NPM artifacts are not required in production builds.
5. **Dev-only compiler & protocols flags:** `compilers: [:phoenix_live_view] ++ Mix.compilers()`, `consolidate_protocols: Mix.env() != :dev`, `start_permanent: Mix.env() == :prod`.
6. **Dependency resolution flow via aliases:**
   - `setup` → `deps.get`, `ash.setup`, `assets.setup`, `assets.build`, then seeds.
   - `assets.setup` → `tailwind.install --if-missing`, `esbuild.install --if-missing`.
   - `assets.build` → `compile`, `tailwind ash_desk`, `esbuild ash_desk`.
   - `assets.deploy` → minify tailwind/esbuild + `phx.digest`.
   - `precommit` → `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test`.
7. **No private registries configured.** No `MIX_REPO` override or `mix.exs` `repo:` options beyond Hex default; all non-Hex sources are direct GitHub URLs.
8. **Build toolchain for static assets only.** There is no `Gemfile`, `go.mod`, `requirements.txt`, or `pnpm-lock.yaml`; the only Node-related metadata besides the `tsconfig.json` path hints lives inside `deps/esbuild` / `deps/tailwind` themselves.

## Conventions and constraints

- Dependencies are declared in one place: `ash_desk/mix.exs` → `defp deps do [...] end`.
- Lock fidelity is maintained via `ash_desk/mix.lock`; commits check in the full vendored `deps/` tree alongside the lock file.
- Versions are pinned with semantic Hex range syntax; explicit tags are used for git-sourced CSS libs (`tag: "v2.2.0"`, `tag: "v5.5.20"`) with sparse clones to minimize checkout size.
- Dev/test/runtime scope gates are applied with `only:` / `runtime:` booleans, documented by the `runtime: Mix.env() == :dev` pattern on build-time-only deps.
- Usage rules are enforced at compile-time via the `usage_rules` key pointing at `AGENTS.md`, scoped to the `ash_framework` and `phoenix_framework` skill patterns (`[:ash, ~r/^ash_/]` and `[:phoenix, ~r/^phoenix_/]`).
- The `precommit` alias runs `mix deps.unlock --unused`, providing a lightweight automated cleanup pass for orphaned entries.
- Client-side JS imports intentionally mirror the vendored structure (`baseUrl: ".", paths: { "*": ["../deps/*"] }`) as documented in `assets/tsconfig.json`.
- No evidence of Docker/pip/Gem/Golang module manifests exists in this repository.