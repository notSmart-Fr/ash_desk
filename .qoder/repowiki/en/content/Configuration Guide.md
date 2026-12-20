# Configuration Guide

<cite>
**Referenced Files in This Document**
- [config/config.exs](file://config/config.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/test.exs](file://config/test.exs)
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [mix.exs](file://mix.exs)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [lib/ash_desk/mailer.ex](file://lib/ash_desk/mailer.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
</cite>

## Table of Contents

1. Introduction
2. Mix Environment Selection and Loading Order
3. Shared Base Configuration
4. Environment Overrides
5. Runtime Configuration
6. Configuration Source Mapping
7. Practical Walkthrough
8. Troubleshooting Guide
9. Conclusion

## Introduction

AshDesk is a Phoenix-based booking system that uses Ash, AshPostgres, Oban, LiveView, and Swoosh. Its behavior differs significantly across development, testing, and production environments because configuration is split into compile-time base files and runtime-only secrets.

The most important operational rule for this project is:

| Concern | Where it belongs |
|---|---|
| MIME types, application defaults, logger formatter, asset pipeline definitions, domain and OTP metadata | `config/config.exs` |
| Development debugging, code reloading, watchers, development database pool settings | `config/dev.exs` |
| Test partitioning, sandbox pooling, test mailer, suppressed logs | `config/test.exs` |
| SSL enforcement, digest manifest reference, Swoosh client selection, info-level logging | `config/prod.exs` |
| Server startup, secret loading, production database URL, IPv6 socket options, DNS cluster key | `config/runtime.exs` |

This guide explains when each file runs, what keys it owns, how Mix environment selection applies, and how to override values safely with environment variables.

## Mix Environment Selection and Loading Order

Mix determines the current environment from `Mix.env()`. The shared base file always imports the environment-specific file at the end using `#{config_env()}.exs`.

```mermaid
flowchart TD
  Start["Elixir starts"] --> LoadBase["Load config/config.exs"]
  LoadBase --> SetEnv["Resolve Mix.env"]
  SetEnv --> CompileDev{"Environment is dev?"}
  SetEnv --> CompileTest{"Environment is test?"}
  SetEnv --> CompileProd{"Environment is prod?"}
  CompileDev --> IncludeDev["Include config/dev.exs"]
  CompileTest --> IncludeTest["Include config/test.exs"]
  CompileProd --> IncludeProd["Include config/prod.exs"]
  IncludeDev --> ApplicationStart["Application.start"]
  IncludeTest --> ApplicationStart
  IncludeProd --> ApplicationStart
  ApplicationStart --> LoadRuntime["Load config/runtime.exs"]
  LoadRuntime --> Secrets["Read PHX_*, PORT, DATABASE_URL, SECRET_KEY_BASE"]
  Secrets --> ServicesStart["Start supervised services"]
```

The lifecycle has two distinct phases:

1. **Compile-time phase.** `config/config.exs` is loaded before any dependency, after which `import_config "#{config_env()}.exs"` includes exactly one environment file. These files are evaluated when the Mix task compiles or loads the environment.
2. **Runtime phase.** `config/runtime.exs` is loaded after compilation and immediately before `Application.start`. It is therefore available during releases and can safely read environment variables. Values set here can replace previously compiled values for processes configured at runtime.

The shared base file deliberately places the `import_config` call last so it overrides earlier values defined within the same base file.

`mix.exs` contributes several compile-time behaviors used by configuration:

- `elixirc_paths` excludes test helpers from normal builds.
- `start_permanent` is true only for production.
- `usage_rules` points to the `AGENTS.md` usage rules consumed by development tooling.
- Aliases such as `setup`, `assets.build`, and `assets.deploy` drive dependency setup, migrations, assets, seeds, and static digest generation.
- Developer-only dependencies include live reload, Sourceror, Igniter, Tidewave, Usage Rules, and test-only LazyHTML.

**Section sources**
- [config/config.exs:140-145](file://config/config.exs#L140-L145)
- [mix.exs:5-43](file://mix.exs#L5-L43)
- [mix.exs:76-87](file://mix.exs#L76-L87)
- [mix.exs:111-139](file://mix.exs#L111-L139)

## Shared Base Configuration

### MIME type registration

The base configuration registers standard JSON and declares `application/vnd.api+json` as an accepted Phoenix and AshJsonApi media type. This keeps `"json"` usable as an extension while Phoenix accepts explicitly tagged vendor JSON responses.

### AshOban defaults

The base sets AshOban off by default and defines a global Oban topology under `config :ash_desk, Oban`:

| Key | Value | Effect |
|---|---:|---|
| `engine` | `Oban.Engines.Basic` | Uses the built-in process scheduler instead of external storage engines |
| `notifier` | `Oban.Notifiers.PG` | Uses PostgreSQL pub-sub-style notification between workers |
| `queues` | `[default: [limit: 5]]` | A single default queue limited to five concurrent jobs |
| `poll_interval` | `45_000` | Polls every 45 seconds |
| `lifeline.rescue_after` | `{2, :hours}` | Allows rescue processing up to two hours later |
| `pruner.max_age` | `{1, :day}` | Prunes old job history after one day |
| `repo` | `AshDesk.Repo` | Routes job metadata through the main Ecto repository |
| `cron` | `[crontab: []]` | No scheduled tasks by default |

Note that the effective Oban configuration also depends on `Application.fetch_env!(:ash_desk, Oban)` in the application supervisor.

### Global Ash settings

The base opts into several future Ash defaults, including forbidden-field relationship handling, embedded source exclusion, keyset pagination, atomic default actions, ordering of read action hooks, bulk action error defaults, transaction rollback behavior, sensitive-value redaction, Unicode-aware string length counting, reactive inference disablement, many-to-many match destroy behavior, and explicit timestamp microsecond types.

### Spark formatter and section ordering

Spark receives a formatter configuration that removes parentheses and enforces resource section order. Domain sections are ordered from JSON API through execution. These affect formatting tooling rather than runtime behavior.

### Application OTP metadata

The base lists the Ecto repos, generator defaults, and domains:

| Key | Value | Used by |
|---|---|---|
| `ash_desk.ecto_repos` | `[AshDesk.Repo]` | Ecto supervision and migration tooling |
| `ash_desk.generators.timestamp_type` | `:utc_datetime` | Generated schema timestamps |
| `ash_desk.ash_domains` | `[AshDesk.BookingDomain]` | Oban domain discovery and domain resolution |

`AshDesk.BookingDomain` enables JSON API authorization, exposes facilities and bookings tools, includes its resources, and authorizes operations through its authorization layer.

### Endpoint defaults

Base endpoint defaults include:

| Key | Value |
|---|---|
| `url.host` | `localhost` |
| `adapter` | `Bandit.PhoenixAdapter` |
| `render_errors.formats.html` | `AshDeskWeb.ErrorHTML` |
| `render_errors.formats.json` | `AshDeskWeb.ErrorJSON` |
| `render_errors.layout` | `false` |
| `pubsub_server` | `AshDesk.PubSub` |
| `live_view.signing_salt` | `GF2OrWTr` |

The endpoint module itself signs cookies using its own session options, adds CORS, serves static content, attaches request ID and telemetry, parses URL-encoded, multipart, plain JSON, and AshJsonApi bodies, and delegates routing to `AshDeskWeb.Router`.

### Mailer, LiveView, Logger, and JSON library

The base selects the local Swoosh adapter, sets a LiveView root tag attribute, configures `$request_id` in the default logger format, and selects Jason as Phoenix’s JSON library.

### Asset pipelines

Esbuild and Tailwind receive fixed version numbers, build arguments, working directories, and injected `NODE_PATH` values. Asset configuration is intentionally environment-neutral here; per-environment watchers are added by `dev.exs` and minification by `assets.deploy`.

**Section sources**
- [config/config.exs:9-12](file://config/config.exs#L9-L12)
- [config/config.exs:14-27](file://config/config.exs#L14-L27)
- [config/config.exs:29-33](file://config/config.exs#L29-L33)
- [config/config.exs:35-53](file://config/config.exs#L35-L53)
- [config/config.exs:55-77](file://config/config.exs#L55-L77)
- [config/config.exs:79-83](file://config/config.exs#L79-L83)
- [config/config.exs:85-95](file://config/config.exs#L85-L95)
- [config/config.exs:97-101](file://config/config.exs#L97-L101)
- [config/config.exs:103-115](file://config/config.exs#L103-L115)
- [config/config.exs:117-138](file://config/config.exs#L117-L138)
- [lib/ash_desk/booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [lib/ash_desk/mailer.ex:1-3](file://lib/ash_desk/mailer.ex#L1-L3)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

## Environment Overrides

### Development

Development enables policy breakdowns, assigns a hardcoded development keyset signing secret, and chooses a local PostgreSQL database unless `DATABASE_URL` is present. When `DATABASE_URL` exists, SSL is enabled even though the credentials default to local values.

Key development behaviors:

| Configuration area | Setting | Purpose |
|---|---|---|
| Ash policies | `show_policy_breakdowns?: true` | Shows detailed authorization failures locally |
| Ash keyset | Hardcoded secret | Keeps dev builds deterministic without requiring a generated key |
| Repo stacktrace | `true` | Prints connection errors with full diagnostics |
| Repo sensitivity | `show_sensitive_data_on_connection_error: true` | Helps diagnose connection problems locally |
| Repo pool size | `10` | Matches typical developer machine capacity |
| Endpoint IP | `{127, 0, 0, 1}` | Prevents accidental exposure beyond the local machine |
| Origin check | `false` | Accepts cross-origin requests for local tooling |
| Code reloader | `true` | Reloads modules and LiveView state on change |
| Debug errors | `true` | Shows server-side error details during development |
| Endpoint secret | Hardcoded value | Required by Phoenix even when not encrypting user data |
| Watchers | esbuild and Tailwind in watch mode | Compiles assets incrementally |
| Dev routes | `true` | Enables dashboard and mailbox-related development routes |
| Default log format | Minimal level-line form | Removes noisy timestamp and metadata output |
| Stacktrace depth | `20` | Increases stack depth for debugging |
| Plug init mode | `:runtime` | Improves development recompilation speed |
| LiveView debug | Annotations and expensive checks enabled | Supports rendering diagnostics |
| Swoosh API client | Disabled | Avoids unnecessary network initialization |

### Test

Test configuration isolates tests from production-like behavior:

| Configuration area | Setting | Purpose |
|---|---|---|
| Oban testing | `testing: :manual` | Disables automatic background processing |
| Ash policies | Breakdowns enabled | Makes authorization failures visible in tests |
| Ash async | `disable_async?: true` | Avoids asynchronous execution across unit test isolation boundaries |
| Test database URL | Reads `DATABASE_URL_TEST` | Enables CI or dedicated test databases |
| Test database name | Defaults to `ash_desk_test` with optional partition suffix | Supports parallel test sharding |
| Repo pool | `Ecto.Adapters.SQL.Sandbox` | Requires transaction ownership from tests |
| Pool size | Calculated from online schedulers but minimum 10 | Scales test concurrency |
| Queue targets | `queue_target: 5_000`, `queue_interval: 10_000` | Adjusts adapter scheduling behavior |
| Ownership timeout | `120_000` milliseconds | Reduces flaky ownership timeouts |
| Endpoint port | `4002` | Avoids conflicting with development |
| Endpoint server | `false` | Tests do not start the Phoenix HTTP server |
| Mailer adapter | `Swoosh.Adapters.Test` | Captures emails in memory for assertions |
| Swoosh API client | Disabled | Prevents production mailer clients from initializing |
| Logger level | `warning` | Suppresses normal log noise |
| Plug init mode | `:runtime` | Accelerates recompilation |
| LiveView expensive checks | Enabled | Validates template and state assumptions |
| Route query param sorting | Enabled | Produces stable URL strings for assertions |

### Production

Production configuration is intentionally small and security-focused:

| Configuration area | Setting | Purpose |
|---|---|---|
| Endpoint cache manifest | `priv/static/cache_manifest.json` | Resolves digested static assets |
| SSL enforcement | Rewrite based on `x_forwarded_proto`; excludes localhost hosts | Enforces HTTPS at the proxy boundary |
| Swoosh API client | `Swoosh.ApiClient.Req` | Sends outgoing mail via Req |
| Swoosh local storage | Disabled | Prevents email caching in process memory |
| Logger level | `:info` | Records meaningful runtime events |

The file explicitly defers environment variable reading to `runtime.exs`. This preserves the compile-time / runtime contract described below.

**Section sources**
- [config/dev.exs:1-3](file://config/dev.exs#L1-L3)
- [config/dev.exs:5-21](file://config/dev.exs#L5-L21)
- [config/dev.exs:23-48](file://config/dev.exs#L23-L48)
- [config/dev.exs:54-56](file://config/dev.exs#L54-L56)
- [config/dev.exs:58-74](file://config/dev.exs#L58-L74)
- [config/dev.exs:76-92](file://config/dev.exs#L76-L92)
- [config/test.exs:1-28](file://config/test.exs#L1-L28)
- [config/test.exs:30-62](file://config/test.exs#L30-L62)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)

## Runtime Configuration

`runtime.exs` executes for every environment, including releases, after compilation and before the application starts. It should never define compile-only configuration.

### Server enablement

A release only enables the HTTP server when `PHX_SERVER` is present. Without this variable, `server: true` is not applied by the guarded block.

The endpoint’s default HTTP port is read from `PORT` and defaults to `4000`.

### Development live reload pattern list

When `config_env()` equals `:dev`, live reload watches static assets except uploads, Gettext `.po` translation files, the router, and web controllers, LiveViews, or components ending in `.ex` or `.heex`. This list does not rebuild compiled Erlang/Elixir modules; Phoenix’s reloader handles those separately.

### Production database configuration

In production, `DATABASE_URL` is mandatory and will raise with an explanatory message if missing. Optional behavior includes:

| Variable | Role |
|---|---|
| `DATABASE_URL` | Primary Postgres connection string for both application and Oban repositories |
| `ECTO_IPV6` | Enables IPv6 sockets when set to `true` or `1` |
| `POOL_SIZE` | Integer pool size parsed at runtime; defaults to `10` |
| `DNS_CLUSTER_QUERY` | DNS Cluster service-discovery target passed to `dns_cluster_query` |

The repo uses the resolved URL and pool size, then appends IPv6 socket options when requested.

### Production secrets

| Secret | Required? | Notes |
|---|---:|---|
| `SECRET_KEY_BASE` | Yes | Used for endpoint cookies and derived into an HMAC keyset secret |
| `PHX_HOST` | No | Defaults to `example.com` |
| `PORT` | No | Defaults to `4000` |
| `PHX_SERVER` | Yes in manual releases | Enables `server: true` for the endpoint |

The endpoint is configured with HTTPS host semantics, a wildcard IPv6 address, and the provided `SECRET_KEY_BASE`. Deriving the Ash keyset secret from `SECRET_KEY_BASE` with a constant label produces reproducible keys across deployments sharing the same secret without embedding environment names in the signed token.

### Oban, domain, DNS, and PubSub resolution

The application supervisor reads domain configuration and Oban environment configuration directly from the application environment. Because the shared base sets domain and Oban environment keys, runtime configuration can fully control Oban behavior without changing compiled OTP metadata.

The DNS cluster entry comes from `:dns_cluster_query` and falls back to `:ignore` when absent.

**Section sources**
- [config/runtime.exs:1-25](file://config/runtime.exs#L1-L25)
- [config/runtime.exs:27-53](file://config/runtime.exs#L27-L53)
- [config/runtime.exs:55-113](file://config/runtime.exs#L55-L113)
- [config/runtime.exs:115-147](file://config/runtime.exs#L115-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)

## Configuration Source Mapping

The table below maps every significant configurable key to its source module or file, primary role, and effective environment.

| Configured key | Defined in | Default value or source | Effective environment |
|---|---|---|---|
| `ash_oban.pro?` | `config/config.exs` | `false` | All environments |
| `ash_desk.Oban.engine` | `config/config.exs` | `Oban.Engines.Basic` | All environments unless overridden |
| `ash_desk.Oban.notifier` | `config/config.exs` | `Oban.Notifiers.PG` | All environments unless overridden |
| `ash_desk.Oban.queues` | `config/config.exs` | `[default: [limit: 5]]` | All environments unless overridden |
| `ash_desk.Oban.poll_interval` | `config/config.exs` | `45_000` | All environments unless overridden |
| `ash_desk.Oban.lifeline.rescue_after` | `config/config.exs` | `{2, :hours}` | All environments unless overridden |
| `ash_desk.Oban.pruner.max_age` | `config/config.exs` | `{1, :day}` | All environments unless overridden |
| `ash_desk.Oban.repo` | `config/config.exs` | `AshDesk.Repo` | All environments unless overridden |
| `ash_desk.Oban.cron.crontab` | `config/config.exs` | `[]` | All environments unless overridden |
| `mime.extensions.json` | `config/config.exs` | `application/json` | All environments |
| `mime.types.application/vnd.api+json` | `config/config.exs` | `["json"]` | All environments |
| `ash_json_api.show_public_calculations_when_loaded?` | `config/config.exs` | `false` | All environments |
| `ash_json_api.authorize_update_destroy_with_error?` | `config/config.exs` | `true` | All environments |
| Ash forward-compatibility flags | `config/config.exs` | Future-default behaviors | All environments |
| `spark.formatter` | `config/config.exs` | Section ordering for resources and domains | All environments |
| `ash_desk.ecto_repos` | `config/config.exs` | `[AshDesk.Repo]` | All environments |
| `ash_desk.generators.timestamp_type` | `config/config.exs` | `:utc_datetime` | All environments |
| `ash_desk.ash_domains` | `config/config.exs` | `[AshDesk.BookingDomain]` | All environments |
| `ash_desk.AshDeskWeb.Endpoint.url.host` | `config/config.exs` | `localhost` | Overridden by dev, test, or runtime |
| `ash_desk.AshDeskWeb.Endpoint.adapter` | `config/config.exs` | `Bandit.PhoenixAdapter` | All environments |
| `ash_desk.AshDeskWeb.Endpoint.pubsub_server` | `config/config.exs` | `AshDesk.PubSub` | All environments |
| `ash_desk.AshDeskWeb.Endpoint.live_view.signing_salt` | `config/config.exs` | `GF2OrWTr` | All environments |
| `ash_desk.Mailer.adapter` | `config/config.exs` | `Swoosh.Adapters.Local` | Base overridden by dev, test, and optionally production adapters |
| `phoenix_live_view.root_tag_attribute` | `config/config.exs` | `phx-r` | All environments |
| `logger.default_formatter.format` | `config/config.exs` | Time + request_id + message | Base; overridden in dev and test |
| `logger.default_formatter.metadata` | `config/config.exs` | `[:request_id]` | All environments |
| `phoenix.json_library` | `config/config.exs` | `Jason` | All environments |
| `ash.policies.show_policy_breakdowns?` | `config/dev.exs`, `config/test.exs` | `true` in dev and test; false otherwise | Dev, Test |
| `ash.keyset_signing_secret` | `config/dev.exs`, `config/test.exs`, `config/runtime.exs` | Hardcoded in dev and test; HMAC-derived from `SECRET_KEY_BASE` in production | Dev, Test, Production |
| `ash.disable_async?` | `config/test.exs` | `true` | Test |
| `ash_desk.AshDesk.Repo` database | `config/dev.exs` | `DATABASE_URL` with SSL or local credentials | Dev |
| `ash_desk.AshDesk.Repo.stacktrace` | `config/dev.exs` | `true` | Dev |
| `ash_desk.AshDesk.Repo.show_sensitive_data_on_connection_error` | `config/dev.exs` | `true` | Dev |
| `ash_desk.AshDesk.Repo.pool_size` | `config/dev.exs` | `10` | Dev |
| `ash_desk.AshDesk.Repo.pool` | `config/test.exs` | `Ecto.Adapters.SQL.Sandbox` | Test |
| `ash_desk.AshDesk.Repo.queue_target` | `config/test.exs` | `5_000` | Test |
| `ash_desk.AshDesk.Repo.queue_interval` | `config/test.exs` | `10_000` | Test |
| `ash_desk.AshDesk.Repo.ownership_timeout` | `config/test.exs` | `120_000` | Test |
| `ash_desk.AshDesk.Repo.ssl` | `config/dev.exs` | `true` when `DATABASE_URL` is present | Dev |
| `ash_desk.AshDesk.Repo.pool_size` | `config/runtime.exs` | `POOL_SIZE` or `10` | Production |
| `ash_desk.AshDesk.Repo.socket_options` | `config/runtime.exs` | `:inet6` when `ECTO_IPV6` matches | Production |
| `ash_desk.dev_routes` | `config/dev.exs` | `true` | Dev |
| `ash_desk.AshDeskWeb.Endpoint.http.ip` | `config/dev.exs`, `config/test.exs`, `config/runtime.exs` | Loopback in dev and test; wildcard in production | Dev, Test, Production |
| `ash_desk.AshDeskWeb.Endpoint.http.port` | `config/runtime.exs` | `PORT` or `4000` | All environments running runtime configuration |
| `ash_desk.AshDeskWeb.Endpoint.server` | `config/test.exs`, `config/runtime.exs` | `false` in test; conditionally `true` in release | Test, Release |
| `ash_desk.AshDeskWeb.Endpoint.secret_key_base` | `config/dev.exs`, `config/test.exs`, `config/runtime.exs` | Hardcoded in dev and test; required in production | Dev, Test, Production |
| `ash_desk.AshDeskWeb.Endpoint.code_reloader` | `config/dev.exs` | `true` | Dev |
| `ash_desk.AshDeskWeb.Endpoint.debug_errors` | `config/dev.exs` | `true` | Dev |
| `ash_desk.AshDeskWeb.Endpoint.check_origin` | `config/dev.exs` | `false` | Dev |
| `ash_desk.AshDeskWeb.Endpoint.watchers` | `config/dev.exs` | esbuild and Tailwind watchers | Dev |
| `ash_desk.AshDeskWeb.Endpoint.cache_static_manifest` | `config/prod.exs` | `priv/static/cache_manifest.json` | Production |
| `ash_desk.AshDeskWeb.Endpoint.force_ssl` | `config/prod.exs` | Rewrite on `x_forwarded_proto` | Production |
| `ash_desk.AshDeskWeb.Endpoint.live_reload.patterns` | `config/runtime.exs` | Static, Gettext, router, controller, LiveView, and component patterns | Dev |
| `ash_desk.AshDeskWeb.Endpoint.url.scheme` | `config/runtime.exs` | `https` | Production |
| `ash_desk.AshDeskWeb.Endpoint.url.port` | `config/runtime.exs` | `443` | Production |
| `ash_desk.dns_cluster_query` | `config/runtime.exs` | `DNS_CLUSTER_QUERY` | Production |
| `phoenix.stacktrace_depth` | `config/dev.exs` | `20` | Dev |
| `phoenix.plug_init_mode` | `config/dev.exs`, `config/test.exs` | `:runtime` | Dev, Test |
| `phoenix.sort_verified_routes_query_params` | `config/test.exs` | `true` | Test |
| `phoenix_live_view.debug_heex_annotations` | `config/dev.exs` | `true` | Dev |
| `phoenix_live_view.debug_attributes` | `config/dev.exs` | `true` | Dev |
| `phoenix_live_view.enable_expensive_runtime_checks` | `config/dev.exs`, `config/test.exs` | `true` | Dev, Test |
| `swoosh.api_client` | `config/dev.exs`, `config/test.exs`, `config/prod.exs` | Disabled in dev and test; Req in production | Dev, Test, Production |
| `ash_desk.Mailer.adapter` | `config/config.exs`, `config/test.exs` | Local in base; `Swoosh.Adapters.Test` in test | Dev, Test, Production |

The endpoints themselves use these values to sign sessions, select a JSON decoder, parse AshJsonApi request bodies, attach request IDs, route requests through CORS and LiveDashboard, and serve gzip-compressed static content when not reloading.

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/test.exs:1-62](file://config/test.exs#L1-L62)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)

## Practical Walkthrough

### Starting development

For ordinary development:

1. Run `mix setup`. This installs dependencies, prepares Ash schemas and extensions, builds assets, and seeds the database.
2. Run `mix phx.server`.
3. Visit `http://localhost:4000`.

The server binds to loopback, reloads code and selected web files, compiles assets in watch mode, and prints short logs.

### Overriding the database in development

If a container or environment provides a Postgres connection string, set `DATABASE_URL` before starting Mix. The repository configuration becomes `url` plus `ssl: true` and merges over the development pool and stacktrace settings.

When `DATABASE_URL` is absent, the repository uses local development credentials and database `ash_desk_dev`.

### Configuring a remote test database

Set `DATABASE_URL_TEST` before running tests. Tests append `MIX_TEST_PARTITION` to the database name, enabling parallel CI shards. If no URL is supplied, tests fall back to `ash_desk_test` with optional partition numbering.

Because the test repository uses `Ecto.Adapters.SQL.Sandbox`, tests must take connection ownership. Standard Phoenix conn case and data case helpers usually handle this, while `pool_size` scales with available schedulers.

### Running a release

To start a Phoenix release manually, set `PHX_SERVER=true` along with the required runtime variables:

| Variable | Example purpose |
|---|---|
| `PHX_SERVER` | Enables the HTTP server inside the release |
| `PORT` | Selects the bind port |
| `DATABASE_URL` | Supplies production credentials |
| `SECRET_KEY_BASE` | Signs cookies and derives the Ash keyset secret |
| `PHX_HOST` | Sets the public hostname |
| `POOL_SIZE` | Controls Ecto pool sizing |
| `ECTO_IPV6` | Requests IPv6 sockets when required by the network |
| `DNS_CLUSTER_QUERY` | Enables service discovery |

If `SECRET_KEY_BASE` is missing in production, runtime configuration raises with instructions for generating one. If `DATABASE_URL` is missing in production, runtime configuration raises before starting the application.

### Validating configuration at startup

Valid configuration means:

1. `DATABASE_URL` exists before production starts.
2. `SECRET_KEY_BASE` exists before production starts.
3. `PORT` parses as an integer.
4. `POOL_SIZE` parses as an integer.
5. `ECTO_IPV6` is either unset or equal to `true` or `1`.
6. In releases, `PHX_SERVER` is present when the HTTP server must start.
7. `DATABASE_URL_TEST` exists only when a separate test database is desired.
8. The static cache manifest exists when deploying assets produced by `mix assets.deploy`.

Validation failures raise immediately during `Application.start`, which makes missing secrets obvious before a worker or controller attempts database access.

**Section sources**
- [mix.exs:111-139](file://mix.exs#L111-L139)
- [config/dev.exs:5-21](file://config/dev.exs#L5-L21)
- [config/test.exs:10-28](file://config/test.exs#L10-L28)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-113](file://config/runtime.exs#L1-L113)

## Troubleshooting Guide

### Mixing runtime configuration into compile-time files

Do not put environment variable lookups in `config/config.exs`. That file is evaluated early and may be precompiled or cached in ways that prevent late-resolution behavior. Use `config/runtime.exs` for secrets, ports, URLs, and release behavior.

The production override demonstrates this contract by setting SSL and logger level at compile time while deferring `DATABASE_URL`, `POOL_SIZE`, `SECRET_KEY_BASE`, and endpoint binding to runtime.

### Forgetting `PHX_SERVER` in containers

A Phoenix release does not start the HTTP server automatically. Missing `PHX_SERVER` causes the endpoint to remain stopped even if all other configuration looks correct. The guard is intentional because long-running releases frequently embed their own server wrapper.

### Referencing secrets too early

Reading `System.get_env("SECRET_KEY_BASE")` during asset building, dependency resolution, or module compile should be avoided. Only use environment variables in `config/runtime.exs`, application callbacks, or code explicitly intended to run after compilation.

### Using different credential shapes across environments

Development and test can merge partial connection keywords with explicit pool and logging options. Production expects a complete `DATABASE_URL`. Switching an environment to use `url` versus separate `username`, `password`, `hostname`, and `database` fields changes how credentials appear in logs and in repository inspection output. Keep shape and SSL intent consistent across deployment stages.

### Assuming `force_ssl` works everywhere

`force_ssl` is set in `config/prod.exs`, which means it is part of the compiled runtime configuration. Removing or moving it changes whether incoming HTTP connections are rewritten to HTTPS. If a load balancer terminates TLS, ensure `rewrite_on: [:x_forwarded_proto]` remains accurate.

### Expecting logs to show sensitive data everywhere

Development enables sensitive connection data display. Production relies on the default secure behavior and the base configuration’s sensitive-value redaction option. Do not copy development logger settings into production.

### Believing asset watchers survive compilation

Watchers declared in `config/dev.exs` exist for interactive development. They do not replace the build step. Use `mix assets.build` for deterministic output and `mix assets.deploy` for minified, digested assets.

### Thinking `config_change` updates runtime secrets

Phoenix’s `config_change` callback propagates endpoint configuration changes when the application updates. It does not make arbitrary `System.get_env` calls safe in compiled files. Secrets should still be sourced at runtime through `runtime.exs`.

### Misplacing test database sharding expectations

The test database name can include `MIX_TEST_PARTITION`. CI configurations must export that variable consistently, or partitions can collide and share tables.

**Section sources**
- [config/config.exs:140-145](file://config/config.exs#L140-L145)
- [config/dev.exs:23-48](file://config/dev.exs#L23-L48)
- [config/test.exs:10-28](file://config/test.exs#L10-L28)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-53](file://config/runtime.exs#L1-L53)
- [lib/ash_desk/application.ex:31-39](file://lib/ash_desk/application.ex#L31-L39)

## Conclusion

AshDesk’s configuration follows a clear three-layer contract. The shared base establishes globally applicable defaults for Ash, MIME types, logging, domains, endpoints, and asset tooling. Each `env.exs` file overrides environment-specific behavior through keyword merging. Finally, `runtime.exs` resolves secrets and deployment-dependent behavior immediately before the application starts.

Successful deployments depend on treating `DATABASE_URL` and `SECRET_KEY_BASE` as runtime-only values, keeping `force_ssl` and manifest paths at compile time where they belong, avoiding sensitive logging in production, and explicitly enabling the release server with `PHX_SERVER`. When environment, compilation stage, and runtime secret source are kept separate, configuration mistakes become easy to locate and fix.