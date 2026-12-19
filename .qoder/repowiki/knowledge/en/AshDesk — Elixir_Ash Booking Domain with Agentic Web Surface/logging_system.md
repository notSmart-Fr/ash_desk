## What system/approach is used

The project uses Elixir's built-in `:logger` (Builtin) as its only logging subsystem. There is no third-party logger adapter (e.g. `ex_aws_logger`, `lograge`, `sentry`). Output goes to standard IO through the `:default_formatter` configured in `config/config.exs`. The Phoenix stack (Endpoint, LiveView, Bandit server via `bandit`) and Ecto/Oban emit logs; this repository does not add an application-layer logger wrapper or structured-log framework.

No `.ex` files under `lib/` call `Logger.debug/info/warn/error` directly — all application code relies on Phoenix/Echo/Ash-generated logs and the `:request_id` metadata context propagated across requests.

## Key files and packages

- `ash_desk/config/config.exs` — global `:logger` default formatter and `metadata: [:request_id]`
- `ash_desk/config/dev.exs` — overrides format to `"[$level] $message\n"`, sets `stacktrace_depth` 20
- `ash_desk/config/prod.exs` — sets `config :logger, level: :info`
- `ash_desk/config/test.exs` — sets `config :logger, level: :warning`
- `ash_desk/mix.exs` — declares `extra_applications: [:logger, :runtime_tools]`

## Architecture and conventions

### Formatter convention
In `config/config.exs` the base formatter is:
```
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]
```
The `$metadata` token outputs all configured metadata keys before the level. In dev this is replaced with a minimal `[$level] $message\n` line (no timestamp, no metadata), and production inherits the base format with timestamps plus `[request_id:<id>]` metadata when present.

### Level strategy per environment

| Environment | Log level | Source |
|---|---|---|
| `dev` | default (`:debug`) | no override; debug messages are printed via the minimal dev formatter |
| `test` | `:warning` | `config :logger, level: :warning` in `test.exs` |
| `prod` | `:info` | `config :logger, level: :info` in `prod.exs` |

This means test runs suppress `:debug` and `:info` output, while production keeps informational telemetry from Phoenix/Ecto/Oban but hides verbose debug output.

### Request correlation
Only `:request_id` is collected into metadata, so traceability of HTTP requests depends on `Phoenix.Logger.RequestIdPlug` injecting a request ID into the logger metadata pipeline (standard Phoenix behavior). No custom field extraction or JSON-format sink exists.

### Error handling vs logging
Errors surface through Phoenix error pages / `ErrorHTML` + `ErrorJSON` renderers configured on the Endpoint (`render_errors`) rather than explicit `Logger.error` calls at the application boundary. Stacktraces are kept short in production by default and explicitly set to depth 20 in dev.

### Conventions observed

- Application modules in `lib/` do **not** emit their own `Logger.*` calls; observability is delegated to Phoenix, Ecto, and Ash. This is evident from exhaustive grep of `lib/**/*.ex`, which found zero `Logger.*` invocations.
- Structured logging fields are limited to whatever metadata the runtime supplies; `:request_id` is the only one the app asks for.
- Development deliberately strips metadata and timestamps from log lines for human readability, while production retains them.

### Rules that are genuinely enforced / documented

1. Test output is constrained to warnings and above by `config :logger, level: :warning` in `ash_desk/config/test.exs`.
2. Production log level is pinned to `:info` by `config :logger, level: :info` in `ash_desk/config/prod.exs` (with the comment "Do not print debug messages in production").
3. The base `:request_id` metadata key is registered globally in `config/config.exs`; any additional fields would require adding them here.
4. The `:logger` OTP application is declared in `ash_desk/mix.exs` under `extra_applications: [:logger, :runtime_tools]`, so it starts automatically as part of the VM.
5. In dev, `config :phoenix, :stacktrace_depth, 20` enforces a shallow stacktrace size; the surrounding comment warns against configuring large stacktraces in production.