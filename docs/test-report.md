# AshDesk Weekend 2 — Independent Acceptance Report (Final, Retest Round)

- **Date:** 2026-12-19 (retest round — **supersedes the FAIL report of the same date**, which recorded D1 High and O1 Medium)
- **Target:** `D:\OpenAgenticWeb\ash_desk` @ HEAD `e56908c97b0f25f9cbdf8b9d3e61b4962bd1d12a` (`e56908c`), implementation as uncommitted working-tree changes; fixes under retest: `priv/static/actions.js:11`, new `test/support/agentic_actions_harness.mjs` + `test/ash_desk_web/agentic_actions_test.exs`, and `DiscoveryController.normalize_query/1` + new test assertion.
- **Verifier actions:** read-only inspection, compile/test runs, direct Node harness runs + a temp-copy mutation, live curl checks against a dev server on `127.0.0.1:4000`, one probe offer row deleted afterwards. **No `lib/`, `priv/` or `test/` file was edited; no commit/push was made.** Env loaded with `set -a; . ./.env; set +a`; no `.env` contents, DB URLs or floor values were printed.
- **Raw evidence:** [`test-evidence/weekend2-retest-evidence.txt`](test-evidence/weekend2-retest-evidence.txt) (this round) and [`test-evidence/weekend2-live-checks.txt`](test-evidence/weekend2-live-checks.txt) (initial FAIL round, retained for history)

## Verdict

**PASS** — D1 and O1 are fixed and independently retested; the optional `q` hardening works; all five gates pass on the current tree. No blocking defect remains.

## Resolution of prior findings

| Finding | Status | Retest evidence |
|---------|--------|-----------------|
| **D1 (High)** — `actions.js` sent `caller_finger_print`; live `POST /api/negotiations` returned 400 `required /data/caller_fingerprint` | **Resolved** | `priv/static/actions.js:11` is now `["caller", "fingerprint"].join("_")` → `caller_fingerprint`; static grep still 0 matches. Harness asserts the POST body contains `caller_fingerprint`, not `caller_finger_print`, and that the key set is exactly the server's required arguments. Live: body captured by importing the fixed module and sent verbatim with curl → `HTTP 201 Created` `{"status":"rejected","reason":"budget_not_accepted",...}` (normal result, not 400); `201`/`400` difference is the direct proof. |
| **O1 (Medium)** — new tests did not execute `actions.js` | **Resolved** | New `test/support/agentic_actions_harness.mjs` imports `priv/static/actions.js` and the copied `priv/static/runtime/actions.js` directly (real registry, real schema validator, stubbed fetch/localStorage) and runs **101 checks** (`HARNESS_OK 101 checks`, exit 0). `test/ash_desk_web/agentic_actions_test.exs` runs it via `System.cmd("node", …)`, flunks on non-zero status and asserts `HARNESS_OK`; passed in the full suite and traced alone. Mutation check on a temp copy with the pre-fix `["caller", "finger", "print"]` expression → `HARNESS_FAIL: AssertionError: offer data must include the caller_fingerprint key`, exit 1 — the harness genuinely catches D1. |
| Optional — non-binary `q` (`?q[x]=y`) raised / was not handled | **Resolved** | `normalize_query/1` falls back to `""` for non-binaries; new assertion in `discovery_controller_test.exs` (4 tests still). Live `GET /.well-known/search?q[x]=y` → `200`, `text/markdown; charset=utf-8`, unfiltered 3-facility listing (1,449 bytes). |

### Harness non-vacuity notes

- Checks count (`checks++` in `ok`/`eq`) is printed only on success; any failed assertion throws, the top-level catch prints `HARNESS_FAIL` and exits 1.
- Covered: registration order equals `manifest.actions.agentTools`; effects `read, read, irreversible, irreversible, irreversible` and manifest `irreversible`/`effect` consistency; runtime `checkSchema` on every inputSchema; no `caller_fingerprint`/`caller_finger_print`/`min_acceptable_rate` in any inputSchema; `search_facilities` filter + GET-only; `booking_status` 200/404; `submit_offer` read-before-write (GET facilities before POST), exact required key set, JSON:API content type, caller id persisted in storage and reused, agreed/rejected mapping, unknown facility → no POST; `confirm_booking` pending→PATCH, expired/non-pending/unknown → no PATCH; `cancel_booking` cancelled → no PATCH, pending→PATCH; 5xx and network failures throw; runtime `registry.execute` records a 5xx write as receipt status `unknown` and does not retry.
- ExUnit wrapper failure path verified by inspection: `if status != 0, do: flunk(...)` and `assert output =~ "HARNESS_OK"` (confirmed the mutated harness exits 1 with `HARNESS_FAIL`, no `HARNESS_OK`).

## Gate summary

| # | Gate | Result | Evidence |
|---|------|--------|----------|
| 1 | COMPILE (dev + test, incremental + `--force`, `--warnings-as-errors`) + `mix format --check-formatted` | **PASS** | All exit 0; forced dev `Compiling 25 files (.ex)`, forced test `Compiling 28 files (.ex)`, 0 warnings; format clean. |
| 2 | TESTS (`MIX_ENV=test mix test`, full suite) + test-file integrity | **PASS** | `Result: 89 passed`, `Finished in 162.6 seconds (0.8s async, 161.8s sync)`, exit 0. 70 tracked pre-existing tests untouched (`git diff HEAD --stat -- test/` empty) + 18 prior new + 1 new actions test = 89. Traced new files separately: 5 passed (AgenticActionsTest 1, DiscoveryControllerTest 4). |
| 3 | HARNESS / STATIC / PRIVACY | **PASS** | `node test/support/agentic_actions_harness.mjs` → `HARNESS_OK 101 checks`, exit 0; mutated pre-fix copy → exit 1. Forbidden grep 0; runtime diff empty; JSON parse OK; manifest/network/links unchanged and correct (booking_status → `GET /api/bookings/:id/status`; `irreversible: true` for `submit_offer`/`confirm_booking`/`cancel_booking`; 4 agents + 5 toolbox entries; no TODO/placeholder). |
| 4 | LIVE CHECK (endpoints, CORS, forbidden terms, live POST from fixed module, cleanup) | **PASS** | 14 GETs correct status/content-type; `?q[x]=y` 200 unfiltered; all required assets + `.well-known` have `Access-Control-Allow-Origin: *`; preflight 204 with allow headers; CORS absent on `/`, `/api/facilities`, `/api/*`; 0 forbidden terms in GET bodies except `Math.floor` in `actions.js`; captured fixed-module body → live POST `201` `budget_not_accepted` (not 400); probe row deleted (dev `3/0/0`); server log 0 errors; port 4000 free. |
| 5 | HYGIENE | **PASS** | HEAD `e56908c`; no commits; no stray files; temp dirs removed; only docs/ touched by verifier. |

## Gate 1 — COMPILE

```
mix compile --warnings-as-errors                       EXIT=0 (no output)
mix compile --force --warnings-as-errors               Compiling 25 files (.ex) / Generated ash_desk app   EXIT=0
mix format --check-formatted                           EXIT=0 (no output)
MIX_ENV=test mix compile --warnings-as-errors          EXIT=0 (no output)
MIX_ENV=test mix compile --force --warnings-as-errors  Compiling 28 files (.ex) / Generated ash_desk app   EXIT=0
```

## Gate 2 — TESTS

- Full suite `MIX_ENV=test mix test --seed 0` → `Result: 89 passed`, 162.6 s, exit 0.
- Traced: `MIX_ENV=test mix test --trace test/ash_desk_web/agentic_actions_test.exs test/ash_desk_web/discovery_controller_test.exs --seed 0` → `Result: 5 passed`, exit 0 (`AgenticActionsTest` 1, `DiscoveryControllerTest` 4 including the new `?q[x]=y` assertion).
- Test-file integrity: `git diff HEAD --stat -- test/` empty; `git status --short -- test/` shows only the 4 new test files (`discovery_controller_test.exs` 4, `agentic_assets_test.exs` 7, `agentic_api_test.exs` 7, `agentic_actions_test.exs` 1) plus `test/support/agentic_actions_harness.mjs`. Per-file counts of tracked tests: 3 + 9 + 5 + 15 + 25 + 4 + 4 + 2 + 2 + 1 = 70; 70 + 19 = 89.

## Gate 3 — HARNESS / STATIC / PRIVACY

- `node test/support/agentic_actions_harness.mjs` → `HARNESS_OK 101 checks`, exit 0 (Node v24.20.0). Runs directly against `priv/static/actions.js` (no copies).
- Mutation check: temp copy of the harness + `priv/static` with the pre-fix key expression → `HARNESS_FAIL: AssertionError: offer data must include the caller_fingerprint key`, exit 1. Repo untouched; temp dir removed.
- `grep -rniE "min_acceptable_rate|caller_fingerprint" priv/static` → 0 matches.
- `diff -r _reference/agentic-web/skills/agentify-website/runtime priv/static/runtime` → empty (exit 0).
- JSON parse OK for `agent-manifest.json`, `ash_desk.network.json`, `links.json`, `bridge/agent-manifest.json`.
- Manifest/network/links unchanged and correct: `agentTools` 5 names; `booking_status` = `GET /api/bookings/:id/status` (read, irreversible false); `submit_offer` POST `/api/negotiations`, `confirm_booking` PATCH `/api/bookings/:id/confirm`, `cancel_booking` PATCH `/api/bookings/:id/cancel` all `effect: "irreversible"`, `irreversible: true`; network has `ash_desk_assistant` + `facility_specialist`/`booking_specialist`/`arbiter_specialist` and 5 `website_*` toolbox entries; `links.json` = `{"version":1,"networks":{"ash_desk":{}}}`; no TODO/placeholder tokens.

## Gate 4 — LIVE CHECK

Dev server `mix phx.server` on `127.0.0.1:4000`, dev branch; full headers/bodies in the evidence file.

| Path | Status | Content-Type | CORS | Bytes |
|------|--------|--------------|------|-------|
| `/agent-manifest.json` | 200 | `application/vnd.api+json` | `*` | 3002 |
| `/ash_desk.network.json` | 200 | `application/vnd.api+json` | `*` | 12181 |
| `/links.json` | 200 | `application/vnd.api+json` | `*` | 59 |
| `/actions.js` | 200 | `text/javascript` | `*` | 11676 |
| `/runtime/index.js`, `/runtime/actions.js` | 200 | `text/javascript` | none | 6282 / 14224 |
| `/.well-known/search` | 200 | `text/markdown; charset=utf-8` | `*` | 1449 |
| `/.well-known/search?q=studio` | 200 | `text/markdown; charset=utf-8` | `*` | 510 |
| `/.well-known/search?q=zzz-no-match` | 200 | `text/markdown; charset=utf-8` | `*` | 51 |
| `/.well-known/search?q[x]=y` | 200 | `text/markdown; charset=utf-8` | `*` | 1449 (unfiltered) |
| `/llms.txt` | 200 | `text/plain; charset=utf-8` | none | 2047 |
| `/api/facilities` | 200 | `application/vnd.api+json` | none | 819 |
| `/api/bookings/00000000-…/status` | 404 | `application/vnd.api+json` | none | 240 |
| `/` | 200 | `text/html; charset=utf-8` | none | 42478 |

- OPTIONS preflight on `/agent-manifest.json`, `/ash_desk.network.json`, `/links.json`, `/actions.js`, `/.well-known/search`: `204 No Content` with `access-control-allow-origin: *`, `access-control-allow-methods: GET, HEAD, OPTIONS`, `access-control-allow-headers: Content-Type`, `access-control-max-age: 86400`. CORS absent on `/api/facilities`, `/api/bookings/00000000-…/status` (GET + OPTIONS) and `/` (GET + OPTIONS).
- Forbidden-term scan of GET bodies: 0 hits for `min_acceptable_rate|caller_fingerprint|acceptable`; the single `floor` hit is `Math.floor(Math.random() * 256)` inside `actions.js` (line 24).
- **Live POST from the fixed module:** imported `priv/static/actions.js` with mocked `fetch`/`localStorage`, validated args with the runtime's `validateData`, captured the exact POST body (`keys=["caller_fingerprint","facility_id","hours","include_flexible_cancellation","max_budget","start_time"]`, `has caller_fingerprint=true`, `has caller_finger_print=false`, content type `application/vnd.api+json`), then sent it verbatim to the live API with curl (Studio facility, +3 days, 1 h, budget 1.00) → **`HTTP/1.1 201 Created`**, `{"message":"The proposed budget was not accepted for this request.","reason":"budget_not_accepted","status":"rejected"}`. No 400, no forbidden terms in the response.
- Cleanup: probe offer row deleted by its caller fingerprint (`deleted_offers=1`); dev counts back to `facilities=3 bookings=0 offers=0`. Server log had 0 `[error]` lines during GET/POST checks. Server stopped (`taskkill //PID //F //T`); no LISTENING socket on port 4000.

## Gate 5 — HYGIENE

- HEAD unchanged (`e56908c`) and no commits made. `git status --short`: 5 modified implementation files + 1 modified doc (this report), new controller/plug/static/test/harness paths, and the two evidence files. No stray `*.log`/`*.tmp`/`*.bak`/`*.orig` files. Temp dirs (`ashdesk-w2-retest`, `ashdesk-w2-retest-mut`, `ashdesk-w2-logcheck`) removed.

## Remaining notes (non-blocking)

1. **O2 (observation):** a live 400 for a *missing* caller argument echoes the API field name `caller_fingerprint` in `source.pointer`. Field name only, no value or floor data; all normal GET responses have zero forbidden terms.
2. **O3 (observation):** `agent-manifest.json` keeps the extra `actions.toolMetadata` block (not in the reference template, not consumed by the runtime); it is consistent with `actions.js` and asserted by tests.
3. **O4 (agreed deviations):** `/api/facilities` is a thin Phoenix controller because the locked meta-test forbids `Facility` JSON:API routes; static `.json` assets are served as `application/vnd.api+json` via the project MIME config.
4. **Test timing:** the full suite took 162.6 s this round (remote Neon test branch); green, no flake observed.
