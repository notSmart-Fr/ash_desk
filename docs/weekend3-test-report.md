# AshDesk Weekend 3 — Independent Acceptance Report

- **Date:** 2026-12-19
- **Target:** `D:\OpenAgenticWeb\ash_desk` @ HEAD `54f463a1f91cbfe88ee52c16fc04a03d7a089fe6` (`54f463a`, "feat(weekend-2)…"). All Weekend 3 work is uncommitted working-tree changes; no new commits exist. The pre-existing `D Architecture..md` / `?? Architecture.md` working-tree state was left untouched.
- **Verifier actions:** read-only inspection of implementation, tests, docs and diffs; `mix compile --warnings-as-errors --force` (dev + test), `mix format --check-formatted`, `mix ash_agentic_web.gen --check`, hash-before/after idempotence run of `mix ash_agentic_web.gen`, full `MIX_ENV=test mix test` (twice), traced new test files, independent `mix run` Ash/AshJsonApi introspection, reference `build_network.mjs --check`, both Node harnesses, temp-copy mutation checks (temp dir removed), static/secret scans, live curl checks against a dev server on `127.0.0.1:4000` (server stopped, port 4000 free). **No `lib/`, `priv/`, `test/` or config file was edited; no commit/push; only `docs/` was written.** Env loaded with `set -a; . ./.env; set +a`; no `.env` contents, DB URLs or floor amounts were printed. The only POST was an intentionally empty invalid `{"data":{}}` body → `400`, so no rows were created.
- **Raw evidence:** [`test-evidence/weekend3-tree-integrity.txt`](test-evidence/weekend3-tree-integrity.txt), [`weekend3-compile-dev.txt`](test-evidence/weekend3-compile-dev.txt), [`weekend3-compile-test.txt`](test-evidence/weekend3-compile-test.txt), [`weekend3-format.txt`](test-evidence/weekend3-format.txt), [`weekend3-generator-determinism.txt`](test-evidence/weekend3-generator-determinism.txt), [`weekend3-harnesses.txt`](test-evidence/weekend3-harnesses.txt), [`weekend3-secret-static-scan.txt`](test-evidence/weekend3-secret-static-scan.txt), [`weekend3-ash-fidelity.txt`](test-evidence/weekend3-ash-fidelity.txt), [`weekend3-negative-mutations.txt`](test-evidence/weekend3-negative-mutations.txt), [`weekend3-test-run.txt`](test-evidence/weekend3-test-run.txt) (first run, 1 infra timeout), [`weekend3-retest-negotiation.txt`](test-evidence/weekend3-retest-negotiation.txt), [`weekend3-test-run-rerun.txt`](test-evidence/weekend3-test-run-rerun.txt), [`weekend3-trace-new-tests.txt`](test-evidence/weekend3-trace-new-tests.txt), [`weekend3-live-checks.txt`](test-evidence/weekend3-live-checks.txt), [`weekend3-hygiene-final.txt`](test-evidence/weekend3-hygiene-final.txt)

## Verdict

**PASS** — all nine acceptance gates pass on the current working tree. No blocking defect (D) was found. One non-blocking observation (O1: a remote-DB timeout in a pre-existing, untouched test on the first full-suite run) was retested and does not reproduce; the clean full-suite rerun is **100 passed, 0 failures**.

## Gate results

| # | Gate | Result | Evidence |
|---|------|--------|----------|
| 1 | Tree integrity (status/diff, tests untouched, no commits, runtime byte-identical) | **PASS** | HEAD unchanged `54f463a`; `git diff HEAD -- test/` empty; `git status --short` shows only 2 new test files + 1 new harness under `test/`; `diff -r priv/static/runtime _reference/.../runtime` exit 0. |
| 2 | Compile (dev+test, `--force`, `--warnings-as-errors`) + format + generator `--check` + determinism | **PASS** | dev/test compile exit 0 (`Compiling 28/31 files (.ex)`), format exit 0; `mix ash_agentic_web.gen --check` → "Agentic web assets are up to date." exit 0; `files()` returns 11; sha256 of every file under `priv/static` identical before / after first write / after second write (diff exit 0). |
| 3 | Full test suite + test review | **PASS** (after retest; see O1) | First run 99/100 (1 remote-DB sandbox timeout, pre-existing test); failing file retest 25/25; full rerun **100 passed**, 116.9 s, exit 0; new files traced **11 passed** (8 + 3). |
| 4 | Reference conformance (`build_network.mjs --check`) | **PASS** | `OK: these files are up to date:` for 6 managed files, exit 0, no WARN lines; instruction lengths 3749/2106/2140/2745 vs 5000 budget; no TODO/placeholder tokens. |
| 5 | Secret/static scan & asset validity | **PASS** | `grep -rniE "min_acceptable_rate\|caller_fingerprint" priv/static/` → 0 matches; all 8 generated JSON parse as objects; no timestamps in `agent-facts.json`; `universal-bridge.js` has no static imports/requires, syntax-checks as ES module; docs match code. |
| 6 | Harnesses + negative/mutation check | **PASS** | `node test/support/agentic_actions_harness.mjs` → `HARNESS_OK 101 checks` exit 0; `node test/support/universal_bridge_harness.mjs` → `UNIVERSAL_BRIDGE_OK 83 checks` exit 0; 3 of 4 temp-copy mutations fail the harness with exit 1 (4th is a documented optional-metadata fallback, see O4). |
| 7 | Generator fidelity to Ash | **PASS** | Independent `Ash.Resource.Info` / `AshJsonApi.Resource.Info.routes/2` dump matches manifest `toolMetadata` + `inputSchemas`, network descriptions, and `actions.js`; admin/private actions and caller argument excluded; see fidelity section. |
| 8 | MIME & live serving | **PASS** | 7 static `.json` + bridge manifest → 200 `application/json`; `/universal-bridge.js`, `/actions.js` → 200 `text/javascript`; `/api/*` → `application/vnd.api+json` (incl. 404 body, invalid POST 400); CORS `*` on all required agentic/well-known paths incl. `universal-bridge.js` and `agent-mcp.json`, absent on `/`, `/api/*`, nested `.network.json`; OPTIONS preflight 204; `/.well-known/search`, `/llms.txt` 200; all `/llms.txt` links resolve 200; server stopped, port free. |
| 9 | Docs & hygiene | **PASS** | `docs/universal-bridge.md` and `docs/mime-static-json.md` accurate (one minor precedence nuance, O2); no stray temp/log/bak files; only `docs/` written by verifier; temp dirs/files removed. |

## Findings

| ID | Severity | Finding | Status / retest |
|----|----------|---------|-----------------|
| O1 | Observation (non-blocking, environment) | First full-suite run: 1 failure — pre-existing `AshDesk.NegotiationOfferTest` "agrees at the listed rate when the budget covers the published quote" (`test/ash_desk/negotiation_offer_test.exs:53`) `ExUnit.TimeoutError` after 60000 ms; Postgrex logged sandbox-owner connection timeout at 120000 ms (`ownership_timeout`) on the remote Neon test branch. | **Retested, not reproducible.** Isolated file retest: 25 passed (78.3 s, exit 0). Full rerun on an idle machine: 100 passed (116.9 s, exit 0, seed 570875). Test file is untouched (`git diff HEAD -- test/` empty) and no booking/negotiation code is in the Weekend 3 diff. |
| O2 | Observation (non-blocking, docs wording) | `docs/universal-bridge.md` says actions with `effect: "irreversible"` **or** `irreversible: true` are confirmed. Code (`universal-bridge.js:95-100`) gives an explicit boolean `irreversible` on the action definition precedence over `effect` (so a custom definition with `effect: "irreversible"` **and** explicit `irreversible: false` would not be confirmed). | No retest needed: generated `actions.js` omits `irreversible`, manifest `toolMetadata` sets `irreversible: true` for the 3 write tools, and the harness verifies confirmation for `submit_offer`/`cancel_booking`. Delivered behavior matches the doc; only a hypothetical custom host definition could diverge. |
| O3 | Observation (non-blocking) | `/bridge/agent-manifest.json` and `/bridge/action-bridge.html` are served without CORS (not in the CORS plug path list). | Not required by the gates (CORS is required on `agent-manifest.json`, `*.network.json`, `links.json`, `actions.js`, `agent-mcp.json`, `universal-bridge.js`, `/.well-known/*` — all verified). Consistent with `/runtime/*` having no CORS in Weekend 2. |
| O4 | Observation (harness coverage boundary) | In a temp copy, deleting `actions.toolMetadata` from the manifest still yields `UNIVERSAL_BRIDGE_OK 83 checks`: `toolMetadata` is documented optional and the bridge falls back to the definition's `effect` and derived `irreversible`. | By design; not a defect. The other three mutations were caught (see mutation table). |
| O5 | Observation (acceptable hardcoding) | Generator keeps some structural/fixed content: `search_facilities` (`GET /api/facilities`, `q` maxLength 200; Facility has no JSON:API route), `booking_id` schema mapped from `:id` routes (string 1..64), per-argument descriptions (`@argument_descriptions`), brand/description/sample queries/llm_router/theme and agent prompt text. Effect is derived from Ash action type (`:read` → `read`, any other type → `irreversible`), not a per-action annotation. | Acceptable per gate (structural template/static fields allowed). Names, the 4 Ash action descriptions, argument names/types/constraints/required/defaults, methods, paths and the 5-tool list are introspected and verified independently. |
| O6 | Observation (scan note) | The private-value-like scan found 2 matches for the word "password" — `ash_desk.network.json:23` and `ash_desk.hocon:26`, both the grounding-rule text "Never ask for passwords or payment card details." | Benign. No DB URLs, connection strings, secret values or floor amounts in any generated/static file. |

No D (blocking) findings.

## Generator fidelity to Ash (Gate 7)

Independent introspection dump: [`test-evidence/weekend3-ash-fidelity.txt`](test-evidence/weekend3-ash-fidelity.txt).

| Generated item | Ash source | Match |
|---|---|---|
| Tool list (`agentTools`) | `Ash.Resource.Info.public_actions/1` on `Facility`, `Booking`, `NegotiationOffer` (5 public agent actions) | `search_facilities`, `booking_status`, `submit_offer`, `confirm_booking`, `cancel_booking`. Excluded: `create`, `update`, `destroy`, `read`, `read_floor`, `expire` (not emitted in manifest/network/actions.js). |
| `booking_status` | Booking action `:booking_status`, description "Public status lookup for a booking: id, status and expires_at."; JSON:API route `GET /bookings/:id/status` | description, `GET`, `/api/bookings/:id/status`, `effect: read`, `irreversible: false`, schema `booking_id` required. |
| `confirm_booking` / `cancel_booking` | Booking actions `:confirm` / `:cancel` (type `:update`); routes `patch /bookings/:id/confirm`, `patch /bookings/:id/cancel` | descriptions, `PATCH`, paths, `effect: irreversible`, `irreversible: true`. |
| `submit_offer` | NegotiationOffer action `:submit_offer` (type `:action`), description "Deterministically evaluate a negotiation offer against a facility's pricing rules."; route `post /negotiations` | description, `POST /api/negotiations`, `irreversible: true`. Arguments introspected: `facility_id` (uuid → string 1..64), `start_time` (utc_datetime_usec → string 10..64), `hours` (integer, min 1, max 720), `max_budget` (decimal, min 0 → number), `include_flexible_cancellation` (boolean, default false); required = `facility_id`, `start_time`, `hours`, `max_budget` (derived from `allow_nil? == false` and no default). `caller_fingerprint` argument excluded from the schema; `additionalProperties: false` on every schema. |
| `search_facilities` | Facility `:read` action and `public_attributes/1` (id, name, category, listed_hourly_rate, capacity, required_tier, cancellation_policy, cancellation_premium) | description lists the humanized public attributes from introspection; `effect: read`; `GET /api/facilities` (custom controller; fixed). |
| `agent-manifest.json` | Generated from tool definitions | `toolMetadata` exact (`method`, `path`, `effect`, `irreversible`), `inputSchemas` added separately as a sibling under `actions`; existing manifest fields preserved. |
| `ash_desk.network.json` / `.hocon` | Generated network JSON embedded in HOCON; reference builder `--check` passes byte-for-byte | 4 agents + 5 `website_*` toolbox agents; Ash descriptions embedded in specialist descriptions/instructions; returns "OK" with 0 warnings; max instruction length 3749 chars (budget 5000). |
| `.well-known/agent-facts.json` | Built from the same introspected tool definitions | `nanda-agent-facts-card/v1`, name/description/provider/network/endpoints, `capabilities` == `tools` (5 entries with name, description, effect, irreversible, method, path, inputSchema); no timestamps; no forbidden identifiers. |
| `actions.js` | Tool names/schemas/descriptions from tool definitions; execute functions are hand-written same-origin JSON:API calls | 5 action definitions in manifest order; `CALLER_KEY = ["caller","fingerprint"].join("_")` keeps the identifier out of static text; read-before-write for `submit_offer`/`confirm_booking`/`cancel_booking`. Existing `agentic_actions_harness.mjs` passes 101 checks. |

Allegedly "Ash-derived" values checked against the introspection dump: all 4 action descriptions, all route methods/paths, all `submit_offer` argument constraints/defaults/required set and all 5 tool effects match exactly.

## Universal bridge and NANDA card assessment (Gates 5–6)

- `priv/static/universal-bridge.js` (11,486 bytes): ES module, no static `import`/`require` statements (`grep` exit 1); only dynamic `import(url)` for the manifest-declared actions module; `import.meta.url` used only as a URL fallback base; syntax-checks with `node --input-type=module --check`. Framework-agnostic plain DOM/browser globals, safe auto-init (no-op outside a browser; opt-out via `globalThis.__UNIVERSAL_BRIDGE_AUTO_INIT__ = false`).
- Runtime integration matches the reference runtime: `window.__nsweb = { engine, trace }` exists in `priv/static/runtime/index.js:113`, `engine.actions` is an `ActionRegistry` whose `register(scope, definition, execute = definition.execute)` has arity 2 (so the bridge correctly detects the scoped form, `runtime/actions.js:94-96`), and `boot()`'s `actions.register(definition)` wrapper matches the single-argument branch. WebMCP detection supports both `registerTool(tool)` and `provideContext({ tools })`.
- Confirmation guard: irreversible tools route through `options.confirm` → `globalThis.confirm` → refuse `{ ok: false, reason: "confirmation_unavailable" }`; declined → `{ ok: false, reason: "not_confirmed" }`; confirmed → action executes with `{ requestId, slyData[, signal] }`.
- Harness non-vacuity (temp copy, removed afterwards — [`weekend3-negative-mutations.txt`](test-evidence/weekend3-negative-mutations.txt)):

| Mutation (temp copy) | Harness result |
|---|---|
| Baseline | `UNIVERSAL_BRIDGE_OK 83 checks`, exit 0 |
| Disable `registerTool` feature detection in bridge | FAIL exit 1 ("WebMCP result": skipped, count 0) |
| Disable irreversible confirmation guard | FAIL exit 1 ("irreversible action refuses when confirmation is declined") |
| Change `submit_offer` effect to `read` in `actions.js` | FAIL exit 1 ("confirmation request carries effect": read vs irreversible) |
| Remove `actions.toolMetadata` from manifest | PASS (by design, see O4) |
| Restore | `UNIVERSAL_BRIDGE_OK 83 checks`, exit 0 |

- NANDA card (`/.well-known/agent-facts.json`, 9,738 bytes): sensible deterministic card derived from Ash metadata — 5 capabilities/tools with descriptions, effects, methods, paths, schemas; endpoints map including new assets; no timestamps/generated markers/forbidden identifiers; served as `application/json` with CORS `*`.
- `docs/universal-bridge.md` reviewed against code: quick start, options table, manifest expectations, registration behavior, irreversible handling and limitations are accurate (minor precedence nuance in O2).

## New-test non-vacuity review (Gate 3)

- `test/ash_desk_web/agentic_generator_test.exs` (8 tests): compares generator output to compiled Ash via `Ash.Resource.Info.action/2`, `Ash.Resource.Info.public_attributes/1`, `AshJsonApi.Resource.Info.routes/2` (descriptions, methods, paths, required/constraints, effects, excluded admin actions); determinism (`files()` twice) and byte-match with files on disk; LF + trailing newline; forbidden-identifier scan; executes `node build_network.mjs --check` and asserts exit 0 + `"OK:"` + no `WARN`; manifest `toolMetadata`/`inputSchemas` consistency; NANDA card shape and endpoints; network agent ordering and embedded Ash descriptions. Weak spots (non-blocking): the manifest test compares the file to the generator function itself (self-consistency; Ash fidelity comes from the separate test), and the `search_facilities` description assertion is partly a `is_binary` check before content checks; the Mix task test is a load/export smoke check only (`--check` was verified manually here).
- `test/ash_desk_web/universal_bridge_test.exs` (3 tests): ConnCase checks for CORS + preflight on 5 new paths, static JSON vs API content types (incl. `MIME.from_path/1`, `MIME.type/1`, `MIME.extensions/1`), and a Node harness invocation that flunks on non-zero exit and asserts `UNIVERSAL_BRIDGE_OK`. Non-vacuity confirmed by the mutation checks above.

## Test counts and integrity (Gate 3)

- Pre-existing tracked tests unchanged: `git diff HEAD -- test/` empty; 89 tests before Weekend 3.
- New tests: 8 (`agentic_generator_test.exs`) + 3 (`universal_bridge_test.exs`) = 11; new harness `test/support/universal_bridge_harness.mjs` only.
- First run (`mix test`, seed 518510): **99/100 passed**, 258.9 s, exit 2 — single timeout in untouched `NegotiationOfferTest` (O1).
- Isolated retest `mix test test/ash_desk/negotiation_offer_test.exs --trace`: **25 passed**, 78.3 s, exit 0.
- Clean full rerun (`mix test`, seed 570875): **100 passed**, 116.9 s, exit 0.
- New files traced (`--trace --seed 0`): **11 passed** (8 + 3), 0.8 s, exit 0.
- Total active tests = 100 = 89 existing + 11 new, matching the implementer's claim.

## Live serving check (Gate 8)

Dev server `mix phx.server` on `127.0.0.1:4000`; full headers/bodies in [`weekend3-live-checks.txt`](test-evidence/weekend3-live-checks.txt). Server log contained 0 errors; stopped afterwards, port 4000 free.

| Path | Status | Content-Type | CORS | Bytes |
|---|---|---|---|---|
| `/agent-manifest.json` | 200 | `application/json` | `*` | 5873 |
| `/ash_desk.network.json` | 200 | `application/json` | `*` | 13727 |
| `/links.json` | 200 | `application/json` | `*` | 59 |
| `/agent-mcp.json` | 200 | `application/json` | `*` | 216 |
| `/.well-known/agent-facts.json` | 200 | `application/json` | `*` | 9738 |
| `/.well-known/nsdeploy.json` | 200 | `application/json` | `*` | 310 |
| `/.well-known/nsdeploy-agent.json` | 200 | `application/json` | `*` | 216 |
| `/bridge/agent-manifest.json` | 200 | `application/json` | none | 98 |
| `/universal-bridge.js` | 200 | `text/javascript` | `*` | 11486 |
| `/actions.js` | 200 | `text/javascript` | `*` | 11504 |
| `/.well-known/search` | 200 | `text/markdown; charset=utf-8` | `*` | 1449 |
| `/llms.txt` | 200 | `text/plain; charset=utf-8` | none | 2443 |
| `/runtime/index.js` | 200 | `text/javascript` | none | 6282 |
| `/` | 200 | `text/html; charset=utf-8` | none | 42478 |
| `/api/facilities` | 200 | `application/vnd.api+json` | none | 819 |
| `/api/bookings/{missing-id}/status` | 404 | `application/vnd.api+json` | none | 240 |
| `POST /api/negotiations` (`{"data":{}}`) | 400 | `application/vnd.api+json` | none | 1089 |
| `/bridge/ash_desk.network.json` (nested) | 404 | `text/html; charset=utf-8` | none | 72724 |
| `/assets/ash_desk.network.json` (nested) | 404 | `text/html; charset=utf-8` | none | 72724 |

- 404 status body is JSON:API: `{"errors":[{"code":"not_found",…,"title":"Entity Not Found",…}],"jsonapi":{"version":"1.0"}}`. Invalid POST body returns JSON:API `required` errors (`/data/caller_fingerprint`, `/data/facility_id`, …) with `application/vnd.api+json`.
- OPTIONS preflight: `204` with `Access-Control-Allow-Origin: *`, `Access-Control-Allow-Methods: GET, HEAD, OPTIONS`, `Access-Control-Allow-Headers: Content-Type` on all 10 covered paths tested (manifest, network, links, actions, agent-mcp, universal-bridge, 3 well-known, search). OPTIONS on `/`, `/api/facilities`, `/bridge/ash_desk.network.json` → 404, no CORS headers.
- Discovery links in `/llms.txt`: every non-template link resolves 200 (`/.well-known/agent-facts.json`, `/.well-known/search`, `/actions.js`, `/agent-manifest.json`, `/agent-mcp.json`, `/api/facilities`, `/ash_desk.network.json`, `/links.json`, `/llms.txt`, `/universal-bridge.js`); `/api/bookings/:id/status` is a documented template, skipped.

## Hygiene

- HEAD `54f463a` unchanged; no commits created.
- Final `git status --short` equals the initial state plus this report and `docs/test-evidence/weekend3-*.txt`; `priv/static` hashes unchanged after the idempotence generator run (content identical; file bytes untouched).
- No stray `.bak`/`.log`/`.tmp`/`.orig` files in the repo; temp mutation directory and `/tmp` helper files removed; no servers/processes left running (port 4000 free).
- `Architecture..md` deletion / `Architecture.md` addition left exactly as found.

## Known non-blocking observations

1. **O1** Remote Neon test-branch timeout in a pre-existing test on the first full run; not reproducible (retest + clean rerun 100/100). If CI sees similar 60 s timeouts, consider a longer `ownership_timeout`/test timeout or fewer concurrent connections — not a Weekend 3 defect.
2. **O2** `docs/universal-bridge.md` irreversible-precedence wording nuance (explicit `irreversible: false` on a custom definition would override `effect: "irreversible"`); delivered assets unaffected.
3. **O3** `/bridge/*` and `/runtime/*` are intentionally not CORS-exposed.
4. **O4** Harness intentionally tolerates a manifest without `toolMetadata` (metadata is optional; fallback works).
5. **O5** Some generator content is structural/fixed (search tool endpoint/schema, booking id schema, argument descriptions, prompts/branding); all Ash metadata that exists is introspected.
6. **O6** "password" matches in HOCON/network JSON are benign grounding-rule text.
