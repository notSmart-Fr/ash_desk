## What system/approach is used

AshDesk uses the standard Elixir/Phoenix `config/` tree driven by Mix's three-phase configuration loading:
1. `config/config.exs` — shared compile-time defaults for every environment.
2. `config/{dev,test,prod}.exs` — per-environment overrides imported at the bottom of `config.exs` via `import_config "#{config_env()}.exs"`.
3. `config/runtime.exs` — executed **after compilation and before the system starts** for all environments (including releases); this is where secrets are read from environment variables and production-only runtime settings are applied.

Secrets and per-deploy values come exclusively from environment variables via `System.get_env/2` (with no default fallback or an explicit `raise` for required vars). The project also depends on `dotenvy` in the dependency tree, but no `.env*` files or `Dotenvy` usage appears in the source under inspection.

A `phx.gen.secret`-style `SECRET_KEY_BASE` pattern is enforced, plus a derived `ash keyset signing secret` built with HMAC-SHA256.

## Key files and packages

- `ash_desk/config/config.exs` — global defaults: Ash backward-compatibility opts, Spark formatter section ordering, Oban (`engine: Basic`, notifier `PG`, queues), MIME types (`application/vnd.api+json` → `json`), Phoenix/LiveView/mailer/esbuild/tailwind/logger/Jason setup, Repo domain registration.
- `ash_desk/config/dev.exs` — DB URL env-fallback then `postgres`/`localhost`/`ash_desk_dev`; code reloader; watchers; dev logger format; `plug_init_mode: :runtime`; HEEx debug annotations; Swoosh API client disabled.
- `ash_desk/config/prod.exs` — `cache_static_manifest` path, `force_ssl` with HSTS (exclude `localhost`/`127.0.0.1` hosts), Swoosh `api_client: Req`, local storage disabled, logger level `:info`. Notes that runtime config lives in `runtime.exs`.
- `ash_desk/config/test.exs` — Oban `testing: :manual`, Ash `disable_async?: true`, test DB via `DATABASE_URL_TEST` else `ash_desk_test#{MIX_TEST_PARTITION}`, `Ecto.Adapters.SQL.Sandbox`, `port: 4002`, `server: false`, `Swoosh.Adapters.Test`, logger `:warning`.
- `ash_desk/config/runtime.exs` — conditional server enablement via `PHX_SERVER`, port from `PORT` (default 4000), dev live-reload patterns, prod branch raising on missing `DATABASE_URL` / `SECRET_KEY_BASE`, IPv6 via `ECTO_IPV6`, pool size from `POOL_SIZE`, DNS cluster query from `DNS_CLUSTER_QUERY`, ASH keyset signing secret derived from `SECRET_KEY_BASE`.

## Architecture and conventions

**Layering order** (enforced by Mix): `config.exs` → `config_<env>.exs` → `runtime.exs`. The import order at the end of `config.exs` guarantees env-specific files override shared defaults; `runtime.exs` runs last and therefore supersedes both.

**Environment-scoped concerns:**
| Layer | Purpose | Enforced mechanism |
|---|---|---|
| `config.exs` | Compile-time & shared defaults (deps, Phoenix core, static asset pipelines) | `import Config` + `import_config "#{config_env()}.exs"` |
| `dev.exs` | Dev-only: reloaders, watchers, relaxed auth policy output, `show_sensitive_data_on_connection_error: true` | Env var `database_url` first, otherwise hard-coded fallback credentials |n| `test.exs` | Test isolation: Sandbox pool, partition-aware db name, manual Oban, disable async | `MIX_TEST_PARTITION` enforces separate per-parallel-test dbs |
| `prod.exs` | Compile-time prod overrides only (`force_ssl`, cache manifest, log level, Swoosh client) | Documented as “compile-time only”; runtime stuff belongs below |
| `runtime.exs` | Any process-startup value read from OS env, including `PHX_SERVER`, `PORT`, `POOL_SIZE`, `DATABASE_URL`, `SECRET_KEY_BASE`, `ECTO_IPV6`, `DNS_CLUSTER_QUERY` | Conditional blocks keyed on `config_env()`; `raise` on missing required vars |

**Required secrets convention.** In prod, both `DATABASE_URL` and `SECRET_KEY_BASE` are read with no default and raise if absent — this is an effective rule that startup will fail loudly rather than guess. The `keyset_signing_secret` for Ash is recomputed per-process via `:crypto.mac(:hmac, :sha256, System.get_env("SECRET_KEY_BASE") || raise(...), "ash keyset signing")`, ensuring it never leaks into a file.

**Database selection convention.** Both dev and test use the same shape: prefer `System.get_env("DATABASE_URL")` (then `ssl: true`) over a hard-coded host/user/password/db block. Tests additionally append `MIX_TEST_PARTITION` to the database name to support parallel CI partitions. Prod reads `DATABASE_URL` without a fallback — a distinct stricter rule.

**Static assets pipeline.** esbuild and Tailwind versions and commands are declared centrally in `config.exs`; their node paths point at `deps` and `Mix.Project.build_path()`. In `dev.exs` they are wired as LiveView watchers, while `prod.exs` points `cache_static_manifest` at `priv/static/cache_manifest.json` produced by `mix assets.deploy`.

**Mailer.** Local adapter in `config.exs`, overridden to `Swoosh.Adapters.Test` in tests; the prod mailer is intentionally left unconfigured (commented Mailgun example), requiring operators to set up Swoosh at runtime — consistent with the rule “production configuration…is done on config/runtime.exs.”

**Observability/logging layering.** Default formatter uses `[request_id]` metadata; dev flattens to `[$level] $message`, test downgrades to `:warning`, prod sets `:info`. `phoenix_live_view.debug_heex_annotations` and `enable_expensive_runtime_checks` are flipped on in dev/test.

**Conventions and constraints observed**
- Runtime config must not be placed in `config/ex` env files because it is not applied after compilation; `runtime.exs` is the correct place. (Statement documented in the header comment of `config/runtime.exs`.)
- `PHX_SERVER=true` is required when using `mix release` to auto-enable the endpoint server; generated `bin/server` scripts set this automatically. (Documented in `runtime.exs` comments.)
- `DATABASE_URL` and `SECRET_KEY_BASE` are mandatory at runtime in production — startup raises with a hint including `mix phx.gen.secret` output when missing.
- `POOL_SIZE` defaults to `10` if unset; `MIX_TEST_PARTITION` affects the test database name suffix.
- `ECTO_IPV6=1` (or `true`) switches Postgres socket options to `[:inet6]`.
- The application registers `AshDesk.Repo` in `ecto_repos` and `AshDesk.BookingDomain` in `ash_domains` centrally, so resources/resources domains must declare themselves against these registries rather than being registered ad hoc.
- Ash forward-compatibility opts (`allow_forbidden_field_for_relationships_by_default`, `include_embedded_source_by_default?`, `default_page_type: :keyset`, etc.) are pinned centrally to match the next major Ash release — a forward-looking convention rather than a per-file choice.