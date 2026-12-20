# Troubleshooting & Diagnostics

<cite>
**Referenced Files in This Document**   
- [mix.exs](file://mix.exs)
- [config/config.exs](file://config/config.exs)
- [config/dev.exs](file://config/dev.exs)
- [config/prod.exs](file://config/prod.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/repo.ex](file://lib/ash_desk/repo.ex)
- [lib/ash_desk/mailer.ex](file://lib/ash_desk/mailer.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex)
- [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [priv/repo/migrations/20261210052848_add_oban.exs](file://priv/repo/migrations/20261210052848_add_oban.exs)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json)
- [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs)
- [test/ash_desk_web/agentic_assets_test.exs](file://test/ash_desk_web/agentic_assets_test.exs)
- [test/ash_desk_web/discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs)
- [test/ash_desk_web/live/schedule_board_live_test.exs](file://test/ash_desk_web/live/schedule_board_live_test.exs)
- [docs/test-report.md](file://docs/test-report.md)
- [docs/weekend3-test-report.md](file://docs/weekend3-test-report.md)
</cite>

## Table of Contents

1. [Introduction](#introduction)
2. [Project Structure](#project-structure)
3. [Core Components](#core-components)
4. [Architecture Overview](#architecture-overview)
5. [Symptom Index: Startup Problems](#symptom-index-startup-problems)
6. [Symptom Index: Database and Schema](#symptom-index-database-and-schema)
7. [Symptom Index: Assets](#symptom-index-assets)
8. [Symptom Index: HTTP, API, CORS, and SwaggerUI](#symptom-index-http-api-cors-and-swaggerui)
9. [Symptom Index: LiveView Board](#symptom-index-liveview-board)
10. [Symptom Index: Agent Assets and Generator Check](#symptom-index-agent-assets-and-generator-check)
11. [Symptom Index: Job Processing and Expired Bookings](#symptom-index-job-processing-and-expired-bookings)
12. [Diagnostics Tooling Available in the Repository](#diagnostics-tooling-available-in-the-repository)
13. [Decision Tree for Narrowing a Reproduction](#decision-tree-for-narrowing-a-reproduction)
14. [Collecting Actionable Diagnostics Before Filing an Issue](#collecting-actionable-diagnostics-before-filing-an-issue)
15. [Conclusion](#conclusion)

## Introduction

This guide is organized by **symptom surface**: rather than listing every file at once, it starts from what you observe — for example, `mix phx.server` crashing, PostgreSQL refusing connections, missing static assets, CORS blocking a preflight, or bookings remaining pending after their expiry. Each symptom entry states:

| Field | Purpose |
|-------|---------|
| Symptom | What you see in the browser, terminal, test output, or log. |
| Likely cause | The most probable code, configuration, migration, or environment explanation. |
| Inspect | The exact command, log filter, table, or endpoint to examine. |
| Fix | The concrete next action. |

The project defines itself as AshDesk 0.1.0, an Elixir/Phoenix + Ash booking system that serves discovery documents, public agentic assets, JSON:API endpoints, and a Phoenix LiveView schedule board. Version and dependency metadata are in [mix.exs](file://mix.exs), runtime settings are split across [config/config.exs](file://config/config.exs), [config/dev.exs](file://config/dev.exs), [config/prod.exs](file://config/prod.exs), and [config/runtime.exs](file://config/runtime.exs), and the OTP supervision tree is defined in [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex).

## Project Structure

```mermaid
graph TB
    Mix["mix.exs"] --> AppConf["config/config.exs"]
    AppConf --> DevConf["config/dev.exs"]
    AppConf --> ProdConf["config/prod.exs"]
    AppConf --> Runtime["config/runtime.exs"]
    AppConf --> RepoConf["lib/ash_desk/repo.ex"]
    AppConf --> MailerConf["lib/ash_desk/mailer.ex"]
    AppConf --> EndpointConf["lib/ash_desk_web/endpoint.ex"]
    EndpointConf --> Router["lib/ash_desk_web/router.ex"]
    Router --> Discovery["controllers/discovery_controller.ex"]
    Router --> CJSRouter["ash_json_api_router.ex"]
    Router --> BoardLive["live/schedule_board_live.ex"]
    EndpointConf --> CorsPlug["plugs/agentic_cors.ex"]
    AppConf --> Application["lib/ash_desk/application.ex"]
    Application --> Oban["Oban supervisor"]
    Application --> DNS["DNSCluster"]
    Application --> PubSub["Phoenix.PubSub"]
    Application --> EndpointNode["Endpoint"]
```

**Diagram sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)

## Core Components

### Supervision tree

On startup, [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex) starts telemetry, the Ecto/AshPostgres repo, an Oban worker configured with `AshOban.config`, `DNSCluster`, `Phoenix.PubSub` named `AshDesk.PubSub`, and finally `AshDeskWeb.Endpoint`. The default strategy is `:one_for_one`, meaning a single crashed child restarts only that child.

Any child failure therefore appears in your terminal under the process responsible for it — often `DNSCluster`, the Postgres pool (`AshDesk.Repo`), `Oban`, or `AshDeskWeb.Endpoint`. Keep the supervision tree order in mind when isolating startup failures: earlier children must be healthy before later children can finish starting.

### Database layer

[AshDesk.Repo](file://lib/ash_desk/repo.ex) is an AshPostgres repository requiring PostgreSQL 16+. Its `installed_extensions/0` callback currently registers `ash-functions`; the generated extension list stored by `ash_postgres` lives at [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json). The explicit `ash_elixir_or`, `ash_elixir_and`, `ash_trim_whitespace`, `ash_raise_error`, `ash_required`, and `uuid_generate_v7` functions come from the generated initializer migration [priv/repo/migrations/20261210052951_initialize_extensions_1.exs](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs). Overlap prevention uses `btree_gist` plus a GIST `EXCLUDE` constraint on `bookings_no_overlap` created in [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs).

### HTTP stack

[lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex) installs the CORS plug, static asset serving, optional dev plugins, request ID logging, telemetry injection, parsers, session handling, and finally the router. Static files are served from `:ash_desk`, so files under [priv/static](file://priv/static) — including [priv/static/.well-known](file://priv/static/.well-known), agent manifests, actions, and runtime assets — become top-level paths.

[lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex) registers:

- `/api/json/swaggerui` pointing at the generated OpenAPI spec.
- `/api/json/` and `/api/` forwarding into the AshJsonApi routing for resources such as facilities, bookings, and negotiations.
- `GET /.well-known/search` and `GET /llms.txt` implemented by [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex).
- The root LiveView route.
- A development-only `/dev/dashboard` and `/dev/mailbox`.

### Asset generation scope

The weekend acceptance reports document a generator task referenced as `mix ash_agentic_web.gen --check`. In this snapshot, the generated artifacts reside under `priv/static`. Because these are compiled/built outputs, they should generally not be edited by hand; regeneration must recreate checksums, tool listings, and network metadata.

**Section sources**
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [priv/resource_snapshots/repo/extensions.json:1-6](file://priv/resource_snapshots/repo/extensions.json#L1-L6)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs:1-154](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs#L1-L154)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [docs/weekend3-test-report.md:1-77](file://docs/weekend3-test-report.md#L1-L77)

## Architecture Overview

```mermaid
graph TB
    Client["Browser or Agent Client"] --> Endpoint["Bandit endpoint"]
    Endpoint --> Router["Phoenix Router"]
    Router --> Discovery["DiscoveryController<br/>search, llms"]
    Router --> CORS["AgenticCors plug"]
    Router --> Assets["Plug.Static<br/>priv/static"]
    Router --> Api["AshJsonApi router"]
    Router --> Board["ScheduleBoardLive"]
    Board --> PubSub["Phoenix.PubSub<br/>bookings:changes"]
    Api --> Domain["BookingDomain resources"]
    Discovery --> Domain
    Domain --> Repo["AshDesk.Repo"]
    Repo --> Postgres["PostgreSQL 16+<br/>extensions, tables, indexes"]
    Domain --> Oban["Oban engine"]
    Oban --> Postgres
```

**Diagram sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L200)
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)

## Symptom Index: Startup Problems

### Missing dependencies or outdated node tooling

**Symptom**

`mix deps.get`, `mix assets.setup`, `mix assets.build`, or `mix setup` fails while downloading or invoking `esbuild` or `tailwind`.

**Likely cause**

One of these has changed since the last successful run:

- A lockfile is out of date relative to `mix.exs`.
- Node tooling was installed for another architecture or version.
- The build cache contains stale artifacts.
- The Node toolchain is unavailable where the mix task expects it.

**Inspect**

- `mix do deps.unlock --unused, deps.get, deps.compile` — verify the dependency set matches `mix.exs`.
- `mix help assets.setup` then repeat `mix assets.setup` and inspect any `--if-missing` resolution messages.
- `mix do compile, assets.build` separately so compilation output does not hide asset output.

**Fix**

1. Remove the lockfile and local dependency state if corruption is suspected, then fetch dependencies again.
2. Reinstall both asset toolchains through the configured alias tasks: `mix assets.setup` followed by `mix assets.build`.
3. If production builds fail without a Node binary, supply the required toolchain in the same environment where `mix assets.deploy` runs.

### Postgres connection refused or authentication error

**Symptom**

The server starts but repeatedly logs pool checkout errors, or `mix ash.setup` and migrations raise connection/connection-error exceptions.

**Likely cause**

Ecto/AshPostgres could not establish a Postgres connection. Under development, credentials may come from `DATABASE_URL` or from the hardcoded defaults in [config/dev.exs](file://config/dev.exs); in production, [config/runtime.exs](file://config/runtime.exs) requires `DATABASE_URL`, and a missing value raises immediately during runtime configuration.

**Inspect**

- Confirm the running database process responds on the hostname/port used by the current environment.
- For development, print or compare the effective repository URL against the expectation for `ash_desk_dev`.
- For production, validate that `DATABASE_URL` and `POOL_SIZE` are present in the launching environment.
- Verify the server actually reaches the expected minimum version, since [AshDesk.Repo.min_pg_version](file://lib/ash_desk/repo.ex) declares 16.0.0.

**Fix**

- Start or connect the correct Postgres instance.
- Export `DATABASE_URL` instead of relying on local `.env`-style secrets.
- If you reset the database, use `mix ecto.reset`, which drops, recreates, migrates, seeds, and rebuilds related artifacts in its documented order.

### DNS cluster join failure

**Symptom**

A multi-node or release process cannot communicate over the cluster, or the application complains about a failed `DNSCluster` query.

**Likely cause**

[lib/ash_desk/application.ex](file://lib/ash_desk/application.ex) passes `Application.get_env(:ash_desk, :dns_cluster_query)` into `DNSCluster`, falling back to `:ignore`. In production, [config/runtime.exs](file://config/runtime.exs) sets `:dns_cluster_query` from `DNS_CLUSTER_QUERY`. A missing or malformed value makes DNS cluster initialization report a problem while the rest of the process tree may still start.

**Inspect**

- Print the runtime environment variable `DNS_CLUSTER_QUERY`.
- Inspect `[ash_desk, :dns_cluster_query]` from an interactive shell.
- Compare node names and port bindings between instances.
- Review the initial line of the supervised tree in [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex) for ordering.

**Fix**

- Supply a valid `DNS_CLUSTER_QUERY` value for the deployment target.
- If a single-node or isolated deployment does not use Erlang distribution, ensure `DNS_CLUSTER_QUERY` expands to a value the module accepts.
- Restart affected nodes so `DNSCluster` reinitializes with updated configuration.

### Supervisor crashed

**Symptom**

The terminal shows a crash report, a link call failure, or a one-for-one restart loop shortly after startup.

**Likely cause**

Because the application uses `:one_for_one`, exactly one child started first. Typical failures are:

- `DNSCluster` initialization with invalid cluster options.
- `AshDesk.Repo` failing to load or connect to Postgres.
- `Oban` failing because its notifier/engine or database schema is not ready.
- `AshDeskWeb.Endpoint` failing because assets, config, ports, or a required dependency did not initialize.

**Inspect**

Read the last few lines before the crash. Then isolate the first failed child in this order:

1. Telemetry and Repo.
2. Oban with Ash domains and shared Oban configuration.
3. `DNSCluster`.
4. `Phoenix.PubSub`.
5. `AshDeskWeb.Endpoint`.

**Fix**

Resolve the first failing child rather than restarting blindly. If Oban is the culprit, confirm its queue configuration, Postgres availability, and migrations (see the Job Processing section). If the endpoint is the culprit, check ports, secret key base, and static asset readiness. Avoid changing the default supervision strategy unless you understand the restart implications.

### Health checks do not exist outside development

**Symptom**

An external orchestrator expects `GET /health` or a stable diagnostic path and receives 404.

**Likely cause**

The repository registers discovery endpoints under `/.well-known` and a JSON:API router, but no explicit `GET /health`. Development routes, including dashboard and mailbox, are gated behind the `:dev_routes` flag.

**Inspect**

- List active routes for the live environment.
- Confirm whether `:dev_routes` is enabled via the compile-time setting imported in [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex).
- Check [config/prod.exs](file://config/prod.exs), which notes a health exclusion pattern around `force_ssl` that is commented out by default.

**Fix**

Add a dedicated lightweight health handler if the orchestrator requires one. Treat `/health` as deployment-specific; do not rely on development-only routes being available in non-dev environments.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)

## Symptom Index: Database and Schema

### Migration fails because an extension or index is missing

**Symptom**

Running migrations raises an error mentioning `btree_gist`, a GIST operator class, or a unique/primary-key conflict.

**Likely cause**

Overlap protection needs both the `btree_gist` extension and the GIST-based exclusion constraint defined in [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs). If extensions were previously disabled or the DB was partially migrated, the GIST constraint creation can fail.

**Inspect**

- Show the extension status of the target Postgres database.
- Check whether `bookings_no_overlap`, `negotiation_offers_unique_offer_attempt_index`, and other foreign keys exist before retrying migrations.
- Compare installed resources in [priv/resource_snapshots/repo/extensions.json](file://priv/resource_snapshots/repo/extensions.json) with the repository’s declared `installed_extensions/0`.

**Fix**

1. Use the migration that intentionally installs the `ash-functions` family and utility functions as well as extensions referenced by the repository’s extension snapshot.
2. Run migrations against a clean or correctly initialized database.
3. Do not manually drop or rename extension objects unless you also restore them to match the generated snapshot.

### Snapshot drift against `mix ash.setup`

**Symptom**

`ash.setup` warns or behaves differently than expected, or schema generation suggests changes that look out of sync with the migration history.

**Likely cause**

Ash resource snapshots and the migration history should describe the same intended schema. Drift usually occurs when an Ash resource changed without regenerating migration expectations, or when manual edits were applied to migration or snapshot files.

**Inspect**

- Review the ordered sequence under [priv/repo/migrations](file://priv/repo/migrations).
- Compare the current snapshot directory with the extension snapshot under [priv/resource_snapshots/repo](file://priv/resource_snapshots/repo).
- Run the documented setup pipeline and review warnings rather than assuming a silent mismatch.

**Fix**

Regenerate migrations from the authoritative Ash resources and reapply them in a fresh repository context. Prefer `mix ash.setup` as the canonical bootstrap operation described by the project's setup alias.

### Postgres version too old

**Symptom**

Repository or Ash operations fail with version-related errors, even when connectivity works.

**Likely cause**

[AshDesk.Repo.min_pg_version](file://lib/ash_desk/repo.ex) requires PostgreSQL 16.0.0 or later. Older servers will not satisfy this constraint.

**Inspect**

Print the connected server version and compare it with the repository requirement.

**Fix**

Upgrade the Postgres server to 16 or later, or change the requirement only after understanding the features assumed by the generated SQL and overlap constraints.

### Ecto resets everything

**Symptom**

Data disappears after a maintenance command.

**Likely cause**

`mix ecto.reset` calls `ecto.drop`, so it drops the database before recreating it.

**Inspect**

Review the reset alias in [mix.exs](file://mix.exs) before running it against anything except your own temporary database.

**Fix**

Use `mix ecto.setup` for idempotent creation, migration, and seeding. Only use `mix ecto.reset` when you explicitly want a fresh database.

**Section sources**
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)
- [priv/repo/migrations/20261210052951_initialize_extensions_1.exs:1-154](file://priv/repo/migrations/20261210052951_initialize_extensions_1.exs#L1-L154)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/resource_snapshots/repo/extensions.json:1-6](file://priv/resource_snapshots/repo/extensions.json#L1-L6)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Symptom Index: Assets

### esbuild or tailwind fails

**Symptom**

`mix assets.build` or `mix assets.deploy` prints Node parser errors, unresolved paths, or unknown flags.

**Likely cause**

Asset toolchains are configured in [config/config.exs](file://config/config.exs): `esbuild` targets `assets/js/app.js` and outputs to `priv/static/assets/js`, while Tailwind compiles `assets/css/app.css`. Build failures commonly mean Node was not found, tool versions differ from the configured versions, `deps` is incomplete, or output permissions are incorrect.

**Inspect**

- Confirm the Node version and PATH used by your shell.
- Run the two tasks individually: `mix esbuild.ash_desk` then `mix tailwind.ash_desk`.
- Check whether `priv/static/assets/css/app.css` and `priv/static/assets/js` exist after a build.

**Fix**

1. Reinstall tools using `mix assets.setup`.
2. Clean stale artifacts and rebuild with `mix compile` followed by the asset task.
3. Ensure the Node dependency directories pointed to by `NODE_PATH` exist during the build.

### Tailwind classes appear missing

**Symptom**

LiveView renders HTML but styles do not apply.

**Likely cause**

Tailwind scans inputs according to its configuration and writes to `priv/static/assets/css/app.css`. If the input file path, class naming, or generated CSS file does not reach the browser, the effect is a style-less page.

**Inspect**

Confirm Tailwind is running in development watchers and that the generated stylesheet exists. Confirm that `assets/build` produces output under `priv/static/assets/css`.

**Fix**

Rebuild the asset bundle and reload. Do not edit generated Tailwind output by hand.

### Stale digest prevents new CSS/JS from loading

**Symptom**

Changes are written to `priv/static`, but the browser continues serving the previous file.

**Likely cause**

Production serves digested assets from `priv/static/cache_manifest.json`, which [config/prod.exs](file://config/prod.exs) configures as `cache_static_manifest`. That manifest is produced by `phx.digest`, part of `mix assets.deploy`.

**Inspect**

Check whether the URL requested by the browser matches the filename recorded in the manifest.

**Fix**

Run `mix assets.deploy` after rebuilding, then redeploy the resulting `priv/static` tree. When debugging locally, use the development watcher mode rather than relying on cached digests.

### Assets deployed but browser does not pick them up

**Symptom**

Deployment reports success and `mix assets.deploy` finishes, yet the old asset loads.

**Likely cause**

Possibilities include a proxy cache, browser cache, missing digest regeneration, or the manifest still referencing an older filename.

**Inspect**

Verify the browser-requested filename, the manifest entries, and any intermediary cache headers.

**Fix**

Redeploy the full digested static tree and invalidate caches. Treat `mix assets.deploy` as a unit: minified assets plus regenerated digest are both required for deterministic production serving.

### Static assets have wrong content type

**Symptom**

A vendor JSON endpoint returns unexpected MIME text, or the browser rejects a vendor response.

**Likely cause**

Configuration in [config/config.exs](file://config/config.exs) maps `"json"` to `application/json` and maps `application/vnd.api+json` to the accepted `"json"` extension. Public `.json` assets in `priv/static` are served directly by `Plug.Static`, while JSON:API responses go through the AshJsonApi stack.

**Inspect**

Compare the browser-reported content type for `/links.json` or `/agent-manifest.json` with the content type returned for `/api/facilities`.

**Fix**

Adjust the MIME mapping only after confirming whether the path is handled by `Plug.Static` or by the JSON:API pipeline. Most content-type mismatches are caused by requesting the wrong path rather than by changing MIME configuration.

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

## Symptom Index: HTTP, API, CORS, and SwaggerUI

### 404 on `/.well-known/search`

**Symptom**

Agent discovery tools receive a 404 for `/.well-known/search`, even though the rest of the site appears to work.

**Likely cause**

The endpoint is registered in [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex) under the public scope. A 404 here usually means the router did not compile, the endpoint did not bind successfully, or a deployment does not include `priv/static/.well-known/agent-facts.json` even though the search route reads live data from the domain.

**Inspect**

- Request both `/.well-known/search?q=` and a filtered search.
- Request `/llms.txt` to distinguish a route-scoped failure from a general server failure.
- Confirm `text/markdown; charset=utf-8` is present for `search`, as asserted by [test/ash_desk_web/discovery_controller_test.exs](file://test/ash_desk_web/discovery_controller_test.exs).
- Inspect the domain read used in [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex).

**Fix**

Recompile and redeploy if the router did not include the development/public routes. If the endpoint is reachable but the response is empty, investigate the underlying facility read and actor authorization.

### CORS preflight blocked

**Symptom**

A browser console shows a CORS preflight block, especially for agentic assets, while a direct GET succeeds.

**Likely cause**

CORS logic lives in [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex). It adds `access-control-allow-origin: *` to exact agentic paths, `<name>.network.json` files, `/.well-known/*` URLs, and answers `OPTIONS` requests with `204 No Content`. Requests to `/api/*` and `/` are deliberately left untouched.

**Inspect**

Send an `OPTIONS` request to the failing path and capture:

| Header to inspect | Expected on covered paths |
|-------------------|---------------------------|
| `access-control-allow-origin` | `*` |
| `access-control-allow-methods` | `GET, HEAD, OPTIONS` |
| `access-control-allow-headers` | `Content-Type` |
| `access-control-max-age` | `86400` |
| Status | `204` |

**Fix**

Verify the actual `request_path` exactly. Path patterns in the CORS plug are case-sensitive and prefix-based, so nested files such as `/nested/other.network.json` are not treated as root-level `<name>.network.json`. If a path is genuinely supposed to be public, extend the path matching in [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex).

### SwaggerUI cannot load the OpenAPI spec

**Symptom**

`/api/json/swaggerui` loads, but the UI shows an error about fetching its spec.

**Likely cause**

The swagger route is wired to `path: "/api/open_api"` in [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex). A mismatch between the configured spec path and the real published spec path causes the UI to fetch 404 or an incompatible document.

**Inspect**

Fetch the path advertised by the SwaggerUI configuration and check its status and media type. Compare it with the actual JSON:API spec path exposed by the mounted router.

**Fix**

Ensure the `OpenApiSpex.Plug.SwaggerUI` path equals the path returning the OpenAPI document, and that the calling origin is not blocked by CORS when SwaggerUI is hosted externally.

### Generic 404 elsewhere on the API

**Symptom**

`GET /api/bookings/<unknown-id>/status` returns 404 JSON instead of an HTML page.

**Likely cause**

This is expected behavior for a missing booking under the JSON:API stack. The tests assert a JSON:API 404 body rather than HTML.

**Inspect**

Check the response media type and presence of the JSON:API error envelope rather than assuming a routing failure.

**Fix**

Treat a 404 as a not-found result for known paths, and investigate routing/compiler issues only if common paths such as `/api/facilities` fail.

**Section sources**
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/plugs/agentic_cors.plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-200](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L200)
- [test/ash_desk_web/agentic_assets_test.exs:1-200](file://test/ash_desk_web/agentic_assets_test.exs#L1-L200)
- [test/ash_desk_web/discovery_controller_test.exs:1-173](file://test/ash_desk_web/discovery_controller_test.exs#L1-L173)

## Symptom Index: LiveView Board

### Board does not show new bookings

**Symptom**

You create, confirm, cancel, or expire a booking, but the open `/` page does not update automatically.

**Likely cause**

[AshDeskWeb.ScheduleBoardLive.mount](file://lib/ash_desk_web/live/schedule_board_live.ex) subscribes to the `"bookings:changes"` topic only when the socket is connected. The board also computes today's range and re-reads facilities and bookings on each refresh.

**Inspect**

1. Confirm the WebSocket connection was established.
2. Confirm the page received a `booking_changed` broadcast.
3. Check whether the booking falls inside today's UTC range as computed by `load_board/1`.
4. Check whether `actor: nil` succeeds against Booking, Facility, and policy rules.

**Fix**

If the subscription fails, investigate PubSub availability and whether the same PubSub server name (`AshDesk.PubSub`) is shared by producers and consumers. If only one tab updates, the broadcast producer may be writing through a different actor or not publishing to the same topic. Reload the board if it loaded stale data before the broadcast.

### Subscription errors across tabs

**Symptom**

Two or more boards agree initially, but events stop arriving in one of them.

**Likely cause**

LiveView uses long-polling or WebSockets depending on the client environment, and both modes are configured in [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex). Network proxies, cookies, or sessions can affect socket establishment. Note that caller fingerprints and private fields are rendered from the domain model, not passed as socket parameters.

**Inspect**

- Check browser developer console for socket reconnection activity.
- Check Phoenix pubsub dispatch metrics in [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex).
- Look for `channel_joined.duration`, `socket_connected.duration`, and `channel_handled_in.duration` anomalies.
- Confirm the endpoint logger tag includes the request identifier.

**Fix**

Fix the failing connection first — typically a session cookie issue, proxy upgrade rejection, or firewall rule preventing `/live` sockets. Once the socket connects, subscribe delivery depends on consistent broadcasting to `"bookings:changes"`.

### Live button actions do nothing

**Symptom**

Clicking Confirm or Cancel does not change the card, or displays the generic update failure message.

**Likely cause**

[lib/ash_desk_web/live/schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex) looks up the booking by ID, applies `for_update` with the selected action, and updates it with `actor: nil`. A lookup failure or update error produces the "That booking could not be updated. It may have changed meanwhile." flash.

**Inspect**

Confirm the booking ID exists, is within the displayed day, has not already reached its final state, and is permitted for the anonymous actor used by the LiveView.

**Fix**

Fix the underlying domain policy or data constraint. The generic error is intentionally broad; inspect the corresponding domain logs to find the real cause.

**Section sources**
- [lib/ash_desk_web/live/schedule_board_live.ex:1-200](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L200)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)
- [test/ash_desk_web/live/schedule_board_live_test.exs:1-200](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L200)

## Symptom Index: Agent Assets and Generator Check

### Generator says assets are up to date but something is broken

**Symptom**

`mix ash_agentic_web.gen --check` reports that assets are current, yet the generated asset disagrees with the current Ash resources.

**Likely cause**

The assertion is performed against the committed or built artifact tree under `priv/static`. If a human modified a generated file without regenerating, or if a staging directory differs from the checked tree, the check may pass while the actual runtime sees a different asset.

**Inspect**

- Run the generator again and diff the whole `priv/static` tree instead of assuming the summary output is exhaustive.
- Compare checksums of every generated file before and after regeneration.
- Compare the manifest against the independent introspection of Ash resources described in [docs/weekend3-test-report.md](file://docs/weekend3-test-report.md).

**Fix**

Regenerate assets instead of editing generated files. Treat `--check` as a compatibility gate and regenerate as part of the same pipeline that changes Ash resource definitions.

### Generator checksum mismatch

**Symptom**

`mix ash_agentic_web.gen --check` reports a mismatch, or a determinism comparison shows differences.

**Likely cause**

One of several things changed:

- An Ash resource definition now exposes a different public action or schema.
- Hand-written assets like `actions.js` no longer match manifest metadata.
- The reference builder or network metadata changed.
- Timestamps, comments, or formatting introduced variation.

**Inspect**

Perform a before/after hash check exactly as described in the Weekend 3 report gates for compile, format, generator determinism, and byte-identical regenerations.

**Fix**

Update the authorizing Ash definitions or the hand-written integration piece and rerun the generator. Preserve the invariant described in [docs/weekend3-test-report.md](file://docs/weekend3-test-report.md): repeated generation must be deterministic.

### Malformed manifest

**Symptom**

Agents reject the manifest, or the runtime cannot register an action.

**Likely cause**

The runtime expects the agent manifest and network metadata to match the tool definitions. A malformed object or inconsistent `agentTools`/`toolMetadata` pair fails registration and may break all tools derived from that entry.

**Inspect**

Parse the relevant asset as JSON and compare its `agentTools` list, tool metadata, and module references with the values asserted by the asset tests.

**Fix**

Regenerate managed assets. Where a field is intentionally omitted, preserve documented fallback behavior rather than patching the static file manually.

**Section sources**
- [docs/weekend3-test-report.md:1-77](file://docs/weekend3-test-report.md#L1-L77)
- [test/ash_desk_web/agentic_assets_test.exs:1-200](file://test/ash_desk_web/agentic_assets_test.exs#L1-L200)
- [mix.exs:1-139](file://mix.exs#L1-L139)

## Symptom Index: Job Processing and Expired Bookings

### Pending booking stays pending after `expires_at`

**Symptom**

A booking remains `pending` even though `expires_at` is in the past.

**Likely cause**

The expiration flow is verified by [test/ash_desk/booking_expiration_test.exs](file://test/ash_desk/booking_expiration_test.exs). Tests assert that creating a pending booking enqueues an `ExpireWorker` job, that scheduling happens at `expires_at`, that the job attempts only once, and that performing it changes a past-due pending booking to `expired`. If the job is never scheduled, Oban is stopped, or the scheduling window missed the event, the booking will remain pending.

**Inspect**

- Inspect the queued jobs for `AshDesk.BookingDomain.Booking.ExpireWorker`.
- Compare `job.scheduled_at` with the booking's `expires_at`.
- Check the Oban `default` queue length and its configured `limit` and `poll_interval`.
- Review Pruner and lifeline settings for jobs older than one day or two hours.

**Fix**

Restart the runtime so Oban begins polling, confirm the `default` queue is processing jobs, and ensure the environment variable configuration used by the deployed runtime includes the same queues and poll interval declared in [config/config.exs](file://config/config.exs).

### Oban queue not running

**Symptom**

Background work is not executed; timeouts occur; or scheduled triggers are not triggered.

**Likely cause**

Oban is configured under `:ash_desk, Oban` in [config/config.exs](file://config/config.exs) with the basic engine, PG notifier, and one `default` queue. It is linked as a supervisor child in [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex). A dead process, crashed notifier, misconfigured `repo`, or unsatisfied lifetime/purger policy can prevent execution.

**Inspect**

- Check whether the Oban supervisor is alive.
- Inspect the `default` queue statistics if the environment exposes them through LiveDashboard.
- Check whether the scheduled trigger period overlaps with the poll interval.
- Review `pruner.max_age` and `lifeline.rescue_after` to understand how completed or rescued jobs are retained.

**Fix**

Restore the Oban supervisor and its Postgres notifier. Validate queue limits and poll intervals against workload size. Use the bounded pruner and lifeline settings as capacity guards rather than disabling retention.

### Booking overlap is enforced only for the right states

**Symptom**

Insertion fails unexpectedly, or duplicate overlapping bookings succeed.

**Likely cause**

The `bookings_no_overlap` exclusion applies only to rows whose `status` is `pending` or `confirmed`. This is intentional, as shown in [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs).

**Inspect**

Check the `status` column of the conflicting row.

**Fix**

Do not try to remove the constraint as a workaround. Instead, transition the conflicting booking to a non-covered state or adjust the business rule that allows two future slots.

### Probe attempts should not accumulate aggressively

**Symptom**

Repeated negotiation offers fill the database, particularly for identical caller, facility, time, and duration combinations.

**Likely cause**

The `negotiation_offers_unique_offer_attempt_index` constraint bounds duplicates in [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs). A later migration added `counts_as_probe` in [priv/repo/migrations/20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs) for distinguishing probes from accepted attempts.

**Inspect**

Query rows under the unique offer attempt index and the `counts_as_probe` flag.

**Fix**

Investigate callers sending indistinguishable probing payloads. Adjust caller fingerprinting or rate-limiting in the domain layer rather than removing the uniqueness constraint.

```mermaid
flowchart TD
    Start(["Expired booking observed"]) --> Exists{"Does the ExpiryJob exist?"}
    Exists -->|No| InspectQueue["Inspect Oban default queue and scheduled jobs"]
    InspectQueue --> QueueHealthy{"Is the Oban supervisor healthy?"}
    QueueHealthy -->|No| RestoreOban["Restart Oban and check Postgres notifier"]
    QueueHealthy -->|Yes| RecheckSchedule["Check whether expires_at lies in the past"]
    Exists -->|Yes| JobRunnable{"Was the job attempted before expires_at?"}
    JobRunnable -->|No| PollConfig["Check Oban poll_interval and scheduling window"]
    JobRunnable -->|Yes| JobSuccess{"Did the job set status to expired?"}
    JobSuccess -->|No| InspectError["Inspect worker arguments and per-attempt error log"]
    JobSuccess -->|Yes| Done([Fixed])
    RecheckSchedule --> Done
    RestoreOban --> RecheckSchedule
    PollConfig --> RecheckSchedule
    InspectError --> Done
```

**Section sources**
- [test/ash_desk/booking_expiration_test.exs:1-124](file://test/ash_desk/booking_expiration_test.exs#L1-L124)
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [lib/ash_desk/application.ex:1-39](file://lib/ash_desk/application.ex#L1-L39)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)
- [lib/ash_desk/repo.ex:1-22](file://lib/ash_desk/repo.ex#L1-L22)

## Diagnostics Tooling Available in the Repository

### Structured log format

Logger is configured globally in [config/config.exs](file://config/config.exs) with a `$time $metadata[$level] $message\n` formatter. Development overrides this to a simpler level/message format in [config/dev.exs](file://config/dev.exs), while production reduces log level to `:info` in [config/prod.exs](file://config/prod.exs). The request ID is included as logger metadata throughout the endpoint middleware.

### Domain action diagnostics

Structured behavior for domain actions can be inspected through three channels:

- Logger output captured in the terminal or centralized collector.
- Ecto telemetry emitted under `ash_desk.repo.query.*`, including total, decode, query, queue, and idle times.
- LiveDashboard, enabled in development by the `:dev_routes` setting.

For performance questions about bookings or negotiation actions, correlate request-level logs with `ash_desk.repo.query.total_time` and `ash_desk.repo.query.queue_time`.

### Dev-only diagnostic routes

[lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex) conditionally enables:

- `GET /dev/dashboard` using `Phoenix.LiveDashboard.Router.live_dashboard/2`.
- `GET /dev/mailbox` using `Plug.Swoosh.MailboxPreview`.

Both require `:dev_routes` to be compiled as true, which [config/dev.exs](file://config/dev.exs) sets. The dashboard telemetry reporter is wired to [lib/ash_desk_web/telemetry.ex](file://lib/ash_desk_web/telemetry.ex).

### Mailbox preview

[Mailer](file://lib/ash_desk/mailer.ex) uses Swoosh, and [config/config.exs](file://config/config.exs) selects `Swoosh.Adapters.Local`. In development, send any mail through the mailer, then view it at `/dev/mailbox`. In production, [config/runtime.exs](file://config/runtime.exs) disables the local adapter and expects a real SMTP or API adapter.

### Telemetry metrics collected for the dashboard

| Metric group | Example metric | Diagnostic use |
|--------------|----------------|----------------|
| Phoenix endpoint | `phoenix.endpoint.start.system_time` | Overall endpoint latency. |
| Router dispatch | `phoenix.router_dispatch.stop.duration` | Route selection and handler latency. |
| Socket | `phoenix.socket_connected.duration` | LiveView socket establishment delay. |
| Channel | `phoenix.channel_joined.duration` | PubSub channel joining cost. |
| Repo | `ash_desk.repo.query.total_time` | End-to-end database call duration. |
| Repo | `ash_desk.repo.query.queue_time` | Connection wait, useful for Postgres exhaustion. |
| VM | `vm.memory.total` | Memory pressure baseline. |

**Section sources**
- [config/config.exs:1-145](file://config/config.exs#L1-L145)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [lib/ash_desk_web/router.ex:1-67](file://lib/ash_desk_web/router.ex#L1-L67)
- [lib/ash_desk_web/telemetry.ex:1-93](file://lib/ash_desk_web/telemetry.ex#L1-L93)
- [lib/ash_desk/mailer.ex:1-3](file://lib/ash_desk/mailer.ex#L1-L3)

## Decision Tree for Narrowing a Reproduction

```mermaid
flowchart TD
    Problem(["Observed failure"]) --> Started{"Does `mix phx.server` start?"}
    Started -->|No| StartupBranch["Startup failure"]
    Started -->|Yes| Healthy{"Can `/` and `/api/facilities` respond?"}
    Healthy -->|No| ScopeFailure["Endpoint or router is unreachable"]
    Healthy -->|Yes| Category{"Which category matches?"}
    Category -->|Database/Migration| DBProblem["Postgres, extensions, or migration failure"]
    Category -->|Assets| AssetProblem["Build, digest, or static-serving failure"]
    Category -->|HTTP/API| HttpProblem["Route, CORS, or JSON:API failure"]
    Category -->|LiveView| LiveProblem["Socket or PubSub failure"]
    Category -->|Agent assets| GeneratorProblem["Generator or manifest mismatch"]
    Category -->|Jobs| JobProblem["Oban or scheduled expiry failure"]
```

Follow the branch chosen above to the corresponding symptom section. At every step record:

1. Exact command or URL.
2. Environment label: `dev`, `test`, or release.
3. Command exit code or HTTP status.
4. First meaningful error line or response header.

Do not add retries without recording the original failure. If a reproduction flakes, prefer a reduced dataset created by `mix setup` plus the smallest fixture or curl payload, rather than replaying arbitrary traffic.

## Collecting Actionable Diagnostics Before Filing an Issue

Before opening an issue, collect enough evidence for someone else to reproduce the behavior without guessing.

### Required information

| Item | Why it matters | Where to get it |
|------|----------------|-----------------|
| Project version | Confirms whether the bug belongs to a released or working-tree commit. | `mix.exs` project version and Git HEAD. |
| Elixir and OTP versions | Dependency resolution and runtime behavior depend on major versions. | `elixir -v` and `erl -eval 'init:stop().' -noshell`. |
| PostgreSQL version | The repository requires 16+. | `\select version();` or server status. |
| Mix env | Determines which config files and development routes apply. | The `MIX_ENV` used to reproduce. |
| Reproduced command | Lets the responder repeat the exact failure. | Copy the terminal command verbatim, including flags. |
| Error output | Isolate the first failure line, not the whole stack trace. | Capture stdout/stderr before retrying. |
| Relevant logs | Shows the boundary between Phoenix, Ash, Ecto, Postgres, Oban, and browser. | Terminal logs, request IDs, or centralized collector. |
| Expected vs actual | Distinguishes configuration mistakes from code defects. | Your intended result versus the captured output. |

### Logs to collect

1. Full terminal output from the reproduced command.
2. Endpoint logs containing the request ID.
3. Repo query totals and queue durations from LiveDashboard when timing is involved.
4. Oban queue length or worker status when background execution is involved.
5. Browser console output for asset, CORS, or WebSocket failures.
6. Server log lines marked as errors or exceptions.

### Useful commands for gathering evidence safely

- `mix compile --warnings-as-errors` — verify compilation in the active environment.
- `mix test` — reproduce framework-level behavior without mutating shared state.
- `mix ash.setup` — bootstrap schema and assets through the project-defined setup alias.
- `mix assets.setup` and `mix assets.build` — reproduce asset builds.
- `mix assets.deploy` — reproduce digests and production static output.
- `curl` or `httpie` against known endpoints to record status, headers, and response types.
- `mix do ecto.migrate, run priv/repo/seeds.exs` to return a known seeded state after diagnosis.

### Evidence format modeled by the repository

The acceptance reports in `docs/test-report.md` and `docs/weekend3-test-report.md` show a structured diagnosis convention worth following:

- State the exact target commit and environment.
- Record verifier actions without printing secrets.
- Provide a verdict table of gates.
- Include raw evidence filenames and commands that produce them.
- Separate blocking findings from observations.
- Note whether a flaky failure was retried and whether the clean rerun reproduces.

When filing an issue, copy the equivalent structure: target commit, command, environment, logs, evidence file links, verdict, and reproduction steps that avoid sensitive data.

**Section sources**
- [mix.exs:1-139](file://mix.exs#L1-L139)
- [config/dev.exs:1-92](file://config/dev.exs#L1-L92)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)
- [config/runtime.exs:1-147](file://config/runtime.exs#L1-L147)
- [docs/test-report.md:1-95](file://docs/test-report.md#L1-L95)
- [docs/weekend3-test-report.md:1-77](file://docs/weekend3-test-report.md#L1-L77)

## Conclusion

Most problems fall into a small number of boundaries:

1. **Startup boundary** — dependencies, Postgres, DNS cluster, Oban, PubSub, or the endpoint.
2. **Schema boundary** — extensions, tables, indices, snapshots, and `ash.setup`.
3. **Asset boundary** — Node tooling, Tailwind/esbuild, digests, and static-serving paths.
4. **HTTP boundary** — router scopes, CORS path matching, OpenAPI spec path, and JSON:API conventions.
5. **LiveView boundary** — socket, PubSub, and the `bookings:changes` topic.
6. **Agent boundary** — generator determinism and manifest integrity.
7. **Job boundary** — Oban lifecycle, schedules, and the expiry worker.

Use the symptom index to locate your surface, collect the commands and logs listed there, and follow the decision tree before escalating. The weekend acceptance reports demonstrate the standard evidence discipline: precise commit, environment, verifiable commands, structured results, and separate handling of observations. Apply that same discipline to operational issues so that a reviewer can reproduce the failure without guessing your environment.