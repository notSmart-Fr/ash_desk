## Approach

AshDesk is a Phoenix + Ash Framework application. Error handling follows three layered conventions: (1) business logic uses `{:ok, result}` / `{:error, reason}` tuples and `with` chains; (2) domain validation failures are modeled as structured `Ash.Error.*` exceptions carrying nested `Ash.Error.Changes.InvalidAttribute` fields; (3) the web layer delegates HTML/JSON error rendering to Phoenix's default `ErrorHTML` / `ErrorJSON` modules with no custom error controller or endpoint-level exception handler.

## Key files

- `lib/ash_desk_web/controllers/error_html.ex` — returns a plain-text status message from the template name; templates under `lib/ash_desk_web/controllers/error_html/*` would be used if `embed_templates` were uncommented.
- `lib/ash_desk_web/controllers/error_json.ex` — returns `{errors: %{detail: <status_message>}}`; custom status codes can be added by defining additional `render("NNN.json", _assigns)` clauses (commented example included).
- `lib/ash_desk_web/router.ex` — pipelines (`:browser`, `:api`) define auth/plug stack but contain no `handle_errors_with` clause; error routing falls back to Phoenix defaults.
- `lib/ash_desk_web/endpoint.ex` — standard Phoenix endpoint pipeline (`Plug.RequestId`, `Plug.Telemetry`, `Plug.Parsers`, `Plug.Session`, `AshDeskWeb.Router`). No `plug Phoenix.Endpoint.Silwerware`, no `on_unhandled_exception`, no custom `ErrorHandler`.
- `lib/ash_desk_web/plugs/agentic_cors.ex` — plugs do not rescue exceptions; the `call/2` body only manipulates response headers and may call `send_resp(204, "") |> halt()` for `OPTIONS` preflights.
- `lib/ash_desk_web/ash_json_api_router.ex` — forwards to `AshJsonApi.Router`, which renders Ash error results through the API pipeline; no route-level `rescue` blocks.
- `lib/ash_desk/booking_domain/negotiation_offer.ex` — the reference implementation of Ash.Error construction and Postgrex-error classification (see below).
- `AGENTS.md` — documents the project-wide error-convention policy (see Rules).

## Architecture & Conventions

### Business layer: tuples over exceptions

Business functions return `{:ok, value}` / `{:error, reason}` and are composed with `with`. The canonical example is `perform_submit_offer/1` in `negotiation_offer.ex`, which chains `fetch_facility/1`, `check_duplicate/1`, and `claim_attempt/1` and translates non-`:ok` paths via an `else` branch that maps `{:refuse, response}` to `{:ok, response}` and everything else to `{:error, error}`.

`fetch_facility/1` converts a missing row into a structured query error:
```elixir
{:ok, nil} ->
  {:error,
   Ash.Error.Query.NotFound.exception(resource: Facility, primary_key: [id: facility_id])}
```
This is the consistent way to produce `NotFound` semantics instead of raising.

### Domain errors: `Ash.Error.*` tree

Validation and conflict errors are raised as `Ash.Error.Invalid` trees whose leaves are `Ash.Error.Changes.InvalidAttribute` records carrying a `field:` and `message:`. `negotiation_offer.ex` defines two helpers:

- `duplicate_error/0` — attribute `caller_fingerprint` with `@duplicate_message`.
- `conflict_error/0` — attribute `start_time` with `@conflict_message`.

The module also inspects raw `Postgrex.Error` values inside `rescue` blocks to classify database violations:

- `duplicate_attempt?(%Postgrex.Error{postgres: %{code: :unique_violation}})` — matches unique-constraint breaches.
- `booking_conflict_error?(%Postgrex.Error{postgres: %{code: :exclusion_violation}})` — matches overlap-exclusion breaches.
- Both fall back to `flatten_errors/1` to walk `Ash.Error.Invalid` trees looking for `private_vars` keys like `:constraint_type` or messages containing `has already been taken` / `bookings_no_overlap`.

These classifiers let callers map low-level DB errors back onto the structured Ash.Error surface.

### Web layer: unhandled exceptions → Phoenix error pages

There is no application-wide error middleware. Uncaught exceptions propagate out of controllers/LiveViews into Phoenix's `Phoenix.Endpoint.RenderErrors`, which dispatches to `ErrorHTML` (HTML) or `ErrorJSON` (JSON). Because `router.ex` does not pipe through a custom error handler, malformed JSON bodies are handled by `Plug.Parsers` (configured with `parsers: [:urlencoded, :multipart, :json, AshJsonApi.Plug.Parser]`), not by any project code.

LiveView routes (`live "/", ScheduleBoardLive`) inherit `pipeline :browser`, so their errors are rendered by Phoenix LiveView's own error rendering path.

### Tests exercise error shapes explicitly

Tests assert on the exact `Ash.Error` structure rather than generic strings, e.g. `assert %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidAttribute{...}]}`, confirming the structured-error contract is treated as part of the public API.

## Conventions & Constraints

Observed in this repository (descriptive):

1. **Control flow uses `{:ok, :error}` tuples.** `AGENTS.md` states the convention verbatim: use `{:ok, result}` and `{:error, reason}` tuples for operations that can fail; avoid raising exceptions for control flow; use `with` for chaining `{:ok, _}` / `{:error, _}` returns.
2. **Domain errors are `Ash.Error.*` trees.** `Ash.Error.Query.NotFound`, `Ash.Error.Invalid`, and `Ash.Error.Changes.InvalidAttribute` are constructed directly, never arbitrary structs or atoms.
3. **Missing resources use `Ash.Error.Query.NotFound.exception(resource:, primary_key:)`** rather than `raise ArgumentError`.
4. **Database constraint errors are reclassified into Ash.Error shapes** via `defp duplicate_attempt?/1` and `defp booking_conflict_error?/1` plus `flatten_errors/1`, so callers match against the structured domain types.
5. **No custom exception handler exists at the endpoint level.** `endpoint.ex` and `router.ex` do not register a Plug that implements `handle_errors/2` or overrides `render/2` from `Phoenix.Endpoint.Silwerware`; the default Phoenix behavior is retained.
6. **HTML error responses render status text.** `ErrorHTML.render(template, _assigns)` returns `Phoenix.Controller.status_message_from_template(template)`.
7. **JSON error responses wrap `detail`.** `ErrorJSON.render(template, _assigns)` returns `%{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}`; per-status overrides are added by defining additional `render("NNN.json", _)` clauses.
8. **CORS plug does not swallow exceptions.** `AgenticCors.call/2` only writes response headers and halts for OPTIONS; it has no `try/rescue` around upstream calls.
9. **Plugging style:** plugs declare `@behaviour Plug` with explicit `init(opts)`/`call(conn, opts)` callbacks rather than macro-based helpers.
10. **Test-side rule:** `AGENTS.md` prescribes `assert_raise` (with expected exception type and a function) for testing unexpected exceptions.

These rules originate from `AGENTS.md` documentation plus the concrete implementations in `negotiation_offer.ex`, `error_html.ex`, `error_json.ex`, and `agentic_cors.ex`.