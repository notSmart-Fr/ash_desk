# AshDesk Weekend 1 — Independent Re-Acceptance Report (Round 3)

- **Date:** 2026-12-19 (round 3; this report **supersedes** the round-2 report, which covered the 60-test tree before the review-fix round 2)
- **Target:** `D:\OpenAgenticWeb\ash_desk` @ `master` (`7e44650` initial commit) with the implementation present as uncommitted working-tree changes (14 modified tracked files; untracked source/test/migration/snapshot paths incl. the new `priv/repo/migrations/20261219093135_add_counts_as_probe.exs`; nothing committed by the implementer or by this verification).
- **Runtime:** Elixir 1.20.4 (compiled with Erlang/OTP 29), Erlang/OTP 29 [erts-17.1], Mix 1.20.4; Phoenix 1.8.16, Phoenix LiveView 1.2.16, ash 3.40.1, ash_postgres 2.16.0, ecto_sql 3.15.0, tidewave 0.9.2, Bandit 1.15.0.
- **Database:** Neon project `snowy-hat-01047260`; DEV branch `production` (`br-small-bonus-bi4wg6of`), TEST branch `test` (`br-holy-smoke-biql1rgy`). Connection strings were loaded from `.env` in bash (`set -a; . ./.env; set +a`) and never printed. `min_acceptable_rate` (floor) values were never selected-and-printed; live budgets were computed in-process as the midpoint between the admin-only floor and the public quote and only booleans/agreed rates were printed.
- **Verifier actions:** commands, reads, MCP calls only. **No file under `lib/` or `test/` was edited; no commit/push was made.** Throwaway DB rows created during live verification were deleted (final dev counts: `facilities=3`, `bookings=0`, `negotiation_offers=0`; test branch `0/0/0`). Dev server stopped; port 4000 free; automation Chrome terminated; temp helper dir `%TEMP%\ashdesk-r3` deleted.

## Verdict

**PASS** — all five gates for this round pass against the current tree: COMPILE (0 warnings, format OK), TESTS (two back-to-back runs, `70 passed` each, seed 0, all required suites and new cases present), NEON SCHEMA (both branches), TIDEWAVE EVAL including live High-1/High-2 checks, and LIVE UI/screenshot refresh. No material defect was found.

## What changed since round 2 and how it was re-verified

| Change in fix round 2 | Evidence in this report |
|---|---|
| **High-1:** `start_time` future + 365-day validations moved off the resource-level `validations` block into the `:create` action only, so `:expire`/`:cancel` work after the slot has started | Gate 2 (`BookingLifecycleTest` 9 tests incl. `admin can expire a pending booking whose start_time is in the past`, `a confirmed booking whose start_time is in the past can still be cancelled`); Gate 4 §4.3 live eval (expire + cancel after SQL backdate) |
| **High-2:** below-quote agreed offers now consume the probe budget. New `negotiation_offers.counts_as_probe` boolean (`NOT NULL DEFAULT true`, migration `20261219093135`); claim inserts `counts_as_probe=true`; settlement releases it (`false`) only when `agreed_hourly_rate >= public_hourly_rate` | Gate 2 (`NegotiationOfferTest` 25 tests, incl. `agreed-below-quote offers consume the probe budget`, `agreed-at-or-above-quote offers are free and do not consume the probe budget`, `rows older than the rolling 24-hour window do not count`); Gate 3 column + migration + new snapshot on both branches; Gate 4 §4.2 live eval (3 below-quote agreements → 4th `offer_limit_reached` with no booking; at-quote row `counts_as_probe=false`, probe_count=1 after follow-up) |
| **Medium-1:** atomic claim — single conditional `INSERT INTO negotiation_offers ... SELECT ... WHERE (SELECT count(*) ... counts_as_probe = true AND inserted_at >= window_start) < 3 RETURNING id` inside `Repo.transaction` holding `pg_advisory_xact_lock(hashtextextended("fingerprint:facility_id", 0))` | Gate 2 (`concurrent submissions cannot exceed the probe budget`, `Task.async_stream` burst); Gate 4 §4.2 live sequential budget behaviour (budget is spent by below-quote outcomes, 4th refused with `offer_limit_reached` and zero new rows/bookings) |
| Lows: `hours` max 720 on `Booking`; `caller_fingerprint` arg `max_length: 255`; case+trim normalization (`String.trim() |> String.downcase()`); duplicate check runs before budget; clean error classification (`booking_conflict_error?/1`, `duplicate_attempt?/1`) | Gate 2 (`rejects an overlong caller_fingerprint with a clean validation error`, `normalizes caller_fingerprint case so differently-cased ids share identity and budget`, `trims caller_fingerprint ...`, `rejects hours beyond 720`, `booking_conflict_error?/1 only matches exclusion-constraint errors`, `identical-parameter duplicate after spent`); Gate 3 `schema_migrations`; Gate 4 §4.2 |
| Test suite 60 → 70 tests | Gate 2 per-suite counts (sum = 70: `NegotiationOfferTest` 18→25, `BookingLifecycleTest` 6→9) |

## Gate-by-gate summary

| # | Gate | Result | Key evidence |
|---|------|--------|--------------|
| 1 | COMPILE (`--warnings-as-errors`, dev + test; also `--force`) + `mix format --check-formatted` | **PASS** | plain incremental compile exit 0 in both envs; forced: dev `Compiling 22 files (.ex)` / `Generated ash_desk app`, test `Compiling 25 files (.ex)` / `Generated ash_desk app`, exit 0, 0 warnings; format check exit 0, no output |
| 2 | TESTS (`MIX_ENV=test mix test` twice) + required suites/cases | **PASS** | Run 1 `--seed 0`: `Result: 70 passed`, `Finished in 88.2 seconds (0.7s async, 87.4s sync)`, exit 0; Run 2 `--seed 0 --trace`: `Result: 70 passed`, `Finished in 118.0 seconds (0.8s async, 117.2s sync)`, exit 0. All 10 modules present (70 traced test entries); every requested new case traced (see §Gate 2) |
| 3 | NEON SCHEMA (test + dev branch) | **PASS** | Both branches: `btree_gist` present; `bookings_no_overlap :: EXCLUDE USING gist (facility_id WITH =, tsrange(start_time, end_time, '[)'::text) WITH &&) WHERE ((status = ANY (ARRAY['pending'::text, 'confirmed'::text])))`; `counts_as_probe boolean nullable=NO default=true`; `schema_migrations` contains `20261219081427` **and** `20261219093135`; test counts `0/0/0`, dev counts `3/0/0` |
| 4 | LIVE DEV SERVER + TIDEWAVE EVAL (visibility, High-2, High-1, board HTML, status API) | **PASS** | §4.1 non-admin `read_floor` → `%Ash.Error.Forbidden{}`; floor field → `Ash.ForbiddenField`; non-admin `caller_fingerprint` → `Ash.ForbiddenField` (default + explicit select), admin matches. §4.2 3 below-quote offers `:agreed` (77.50 each, bookings `81ab7c34…`, `80f3afdd…`, `a823fe5d…`) → 4th huge budget `{:ok, %{status: :rejected, reason: "offer_limit_reached", …}}`, bookings 3→3; fp2 at-quote `:agreed` 95.00 with `counts_as_probe=false`, follow-up below-quote agreed, probe_count=1. §4.3 backdated `:expire` → `expired`, backdated confirmed + public `:cancel` → `cancelled`. §4.4 board HTML 3/3/3 names, 0 `fingerprint`/`min_acceptable_rate`/`acceptable`/`floor`; status API 200 with attributes only `id`/`status`/`expires_at`, unknown id 404 |
| 5 | LIVE UI CHECK (Chrome DevTools) + refreshed screenshot | **PASS** | 3 facility cards, no Caller/fingerprint/floor in visible text; live PubSub update without reload (`3/2/1/1`, Pending `12:00–13:00` with `Confirm booking` + `Cancel`, Confirmed `14:00–16:00` with `Cancel`); `list_console_messages(error/warn/assert)` → **no console messages found**; [`test-evidence/schedule-board-live.png`](test-evidence/schedule-board-live.png) refreshed (full page, 1784×1528 px, viewport 1440×1000); post-cleanup `GET /` shows 3 facilities, `No bookings today` ×3, 0 leaked terms |
| 6 | HYGIENE | **PASS** | `.env` untracked/ignored, `.env.example` placeholders only; no stray `.log/.tmp/.bak/.orig` files; implementation diff identical to fix round 2 plus new migration; no `erl`/`beam`/`esbuild`/`tailwind`; port 4000 free; automation Chrome profile processes 0; dev DB `3/0/0`; temp dir removed |

---

## Gate 1 — COMPILE

Env loaded from `.env` in bash. Both the plain command and a forced rebuild were run (forced rebuild defeats incremental caching):

```
$ mix compile --warnings-as-errors              EXIT=0 (no output)
$ mix compile --force --warnings-as-errors
Compiling 22 files (.ex)
Generated ash_desk app                          EXIT=0
$ mix format --check-formatted                  EXIT=0 (no output)
$ MIX_ENV=test mix compile --warnings-as-errors  EXIT=0 (no output)
$ MIX_ENV=test mix compile --force --warnings-as-errors
Compiling 25 files (.ex)
Generated ash_desk app                          EXIT=0
```

No warnings were emitted in either environment.

## Gate 2 — TESTS

### Back-to-back full-suite runs

Env loaded (test branch via `DATABASE_URL_TEST`); the `mix test` alias runs `ash.setup --quiet` first, so the new migration `20261219093135_add_counts_as_probe` was applied to the test branch before the runs (confirmed in Gate 3).

| Run | Command | Result |
|-----|---------|--------|
| 1 | `MIX_ENV=test mix test --seed 0` | `Result: 70 passed`, `Finished in 88.2 seconds (0.7s async, 87.4s sync)`, exit 0 |
| 2 | `MIX_ENV=test mix test --seed 0 --trace` (started immediately after run 1 finished) | `Result: 70 passed`, `Finished in 118.0 seconds (0.8s async, 117.2s sync)`, exit 0; 70 `* test …` entries traced |

No test failure, no sandbox checkout timeout, no retry in either run (two consecutive green runs; the round-1 flake remains resolved).

### Per-suite counts (from the traced run 2; sum = 70)

| File (module) | Tests | Status |
|---------------|-------|--------|
| `test/ash_desk/domain_policy_meta_test.exs` (`AshDesk.DomainPolicyMetaTest`) | 15 | all passed |
| `test/ash_desk/negotiation_offer_test.exs` (`AshDesk.NegotiationOfferTest`) | 25 | all passed |
| `test/ash_desk/booking_lifecycle_test.exs` (`AshDesk.BookingLifecycleTest`) | 9 | all passed |
| `test/ash_desk/booking_overlap_test.exs` (`AshDesk.BookingOverlapTest`) | 5 | all passed |
| `test/ash_desk/booking_expiration_test.exs` (`AshDesk.BookingExpirationTest`) | 3 | all passed |
| `test/ash_desk_web/booking_status_api_test.exs` (`AshDeskWeb.BookingStatusApiTest`) | 4 | all passed |
| `test/ash_desk_web/live/schedule_board_live_test.exs` (`AshDeskWeb.ScheduleBoardLiveTest`) | 4 | all passed |
| `test/ash_desk_web/controllers/error_html_test.exs` (`AshDeskWeb.ErrorHTMLTest`) | 2 | passed |
| `test/ash_desk_web/controllers/error_json_test.exs` (`AshDeskWeb.ErrorJSONTest`) | 2 | passed |
| `test/ash_desk_web/controllers/page_controller_test.exs` (`AshDeskWeb.PageControllerTest`) | 1 | passed |
| **Total** | **70** | **70 passed** |

### Required-test presence (all traced in run 2)

- **DomainPolicyMetaTest (15):** `domain policy coverage …` (7), `booking state machine allows only the bounded pending -> confirmed/cancelled/expired lifecycle`, `… rejects transitions out of terminal states at runtime`, `… cannot expire a confirmed booking`, `min_acceptable_rate is never public …` (4), `caller_fingerprint is private at runtime non-admin reads never expose it while admin reads can load it`.
- **Booking overlap exclusion tests (5):** `rejects an overlapping pending booking for the same facility`, `allows an adjacent booking because the range is half-open`, `a confirmed booking still blocks overlapping pending bookings`, `a cancelled booking frees the slot for a new booking`, `overlapping bookings on different facilities are allowed`.
- **Arbiter anti-probing tests (`NegotiationOfferTest`, 25), including the new ones:**
  - below-quote budget: `probe accounting for agreed offers agreed-below-quote offers consume the probe budget` (line 708; asserted via `offer.counts_as_probe == true`);
  - at-quote free: `probe accounting for agreed offers agreed-at-or-above-quote offers are free and do not consume the probe budget` (line 741; `offer.counts_as_probe == false`);
  - 24h window: `probe accounting for agreed offers probe accounting rows older than the rolling 24-hour window do not count` (line 777);
  - concurrency burst: `concurrent probe claims concurrent submissions cannot exceed the probe budget` (line 825; `Task.async_stream`);
  - overlong fingerprint: `invalid input rejects an overlong caller_fingerprint with a clean validation error` (line 652; 300-char input);
  - case normalization: `invalid input normalizes caller_fingerprint case so differently-cased ids share identity and budget` (line 670);
  - plus `invalid input trims caller_fingerprint …`, `error classification helpers booking_conflict_error?/1 only matches exclusion-constraint errors`, and the earlier probe/rejection/identity/start_time cases.
- **Oban expiration tests (`BookingExpirationTest`, 3; `use AshOban.Test, repo: AshDesk.Repo`):** `creating a pending booking enqueues the expire trigger at expires_at`, `performing the expire job expires a past-due pending booking` (`perform_job(ExpireWorker, job.args)`), `only past-due pending bookings are eligible and a scheduler run expires just those` (`AshOban.Test.schedule_and_run_triggers({Booking, :expire}, …)`).
- **Lifecycle tests (`BookingLifecycleTest`, 9):** creation validations (5: past start_time, >365 days, end_time mismatch, accepts valid near-future slot, `rejects hours beyond the 720-hour maximum`), `transitions after start_time has passed admin can expire a pending booking whose start_time is in the past`, `transitions after start_time has passed a confirmed booking whose start_time is in the past can still be cancelled`, confirm expiry guard (2: rejects expired, still confirms before `expires_at`).
- **JSON API status test (`BookingStatusApiTest`, 4):** `returns only the booking id, status and expires_at`, `reflects status transitions and stays readable for cancelled and expired bookings`, `returns 404 for an unknown booking id`, `the status_url returned by submit_offer resolves to the created booking`.
- **LiveView board test (`ScheduleBoardLiveTest`, 4):** `renders facilities with pricing, policy and today's bookings`, `shows an empty state when there are no bookings today`, `hides the confirm button for pending bookings whose expires_at has passed`, `updates in real time across two mounted board views`.

Meta-test non-vacuity was proven on a scratch copy in round 2 (three mutations each detected by the 15-test meta-suite, see prior report); it was not re-mutated in this round because the assigned gate scope asked for from-scratch execution of the listed checks only, and no meta-test code changed in fix round 2.

## Gate 3 — NEON SCHEMA

Queried through Neon MCP `mcp__Neon__run_sql` (project `snowy-hat-01047260`) with one combined query per branch:

```sql
SELECT 'extension' AS k, extname::text AS v FROM pg_extension WHERE extname = 'btree_gist'
UNION ALL SELECT 'constraint', conname::text || ' :: ' || pg_get_constraintdef(oid)
  FROM pg_constraint WHERE conrelid = 'bookings'::regclass AND conname = 'bookings_no_overlap'
UNION ALL SELECT 'column', column_name::text || ' ' || data_type::text || ' nullable=' || is_nullable::text || ' default=' || coalesce(column_default, '')
  FROM information_schema.columns WHERE table_name = 'negotiation_offers' AND column_name = 'counts_as_probe'
UNION ALL SELECT 'migration', version::text FROM schema_migrations WHERE version IN ('20261219081427','20261219093135')
UNION ALL SELECT 'counts', (SELECT count(*) FROM facilities)::text || ' facilities / ' || (SELECT count(*) FROM bookings)::text || ' bookings / ' || (SELECT count(*) FROM negotiation_offers)::text || ' offers'
ORDER BY 1, 2;
```

**TEST branch `test` (`br-holy-smoke-biql1rgy`)** — 6 rows:

```
column      | counts_as_probe boolean nullable=NO default=true
constraint  | bookings_no_overlap :: EXCLUDE USING gist (facility_id WITH =, tsrange(start_time, end_time, '[)'::text) WITH &&) WHERE ((status = ANY (ARRAY['pending'::text, 'confirmed'::text])))
counts      | 0 facilities / 0 bookings / 0 offers
extension   | btree_gist
migration   | 20261219081427
migration   | 20261219093135
```

**DEV branch `production` (`br-small-bonus-bi4wg6of`)** — 6 rows:

```
column      | counts_as_probe boolean nullable=NO default=true
constraint  | bookings_no_overlap :: EXCLUDE USING gist (facility_id WITH =, tsrange(start_time, end_time, '[)'::text) WITH &&) WHERE ((status = ANY (ARRAY['pending'::text, 'confirmed'::text])))
counts      | 3 facilities / 0 bookings / 0 offers
extension   | btree_gist
migration   | 20261219081427
migration   | 20261219093135
```

Both branches carry the new `counts_as_probe` column with `NOT NULL DEFAULT true`, the exclusion constraint with `EXCLUDE USING gist`, the `btree_gist` extension, and both migrations.

## Gate 4 — LIVE DEV SERVER + TIDEWAVE EVAL

Dev server started with `set -a; . ./.env; set +a; mix phx.server` on `127.0.0.1:4000` (port was free; `GET /` returned HTTP 200). MCP calls were `POST http://127.0.0.1:4000/tidewave/mcp` (`Accept: application/json, text/event-stream`, `Content-Type: application/json`) → `tools/call` / `project_eval`. Server log had **0** `[error]` lines during the session; stopped afterwards, port free.

### 4.1 Visibility — floor and caller fingerprint

`Facility.read_floor` (eval):

```
read_floor non-admin (admin=false): error %Ash.Error.Forbidden{} (inner_errors=1)
read_floor anonymous (actor=nil): error %Ash.Error.Forbidden{} (inner_errors=1)
read_floor admin: ok count=3
read_floor admin detail: all_rows_have_floor=true (floor values redacted)
public Facility.read non-admin: count=3; floor_field=["Ash.ForbiddenField"]; names=["Skyline Glass Boardroom", "Harbor View Podcast Studio", "Aurora Training Loft"]
```

`caller_fingerprint` on the agreed booking `81ab7c34-0f83-48bc-b43d-9ae0394f55ae` (eval, after 4.2):

```
non-admin booking read caller_fingerprint: default=Ash.ForbiddenField explicit_select=Ash.ForbiddenField
admin booking read caller_fingerprint: matches_fp=true
```

- Non-admin and anonymous `read_floor` both return `{:error, %Ash.Error.Forbidden{}}`. Admin `read_floor` returns the 3 rows with `min_acceptable_rate` loaded (values never printed).
- Public `Facility.read` exposes the floor attribute only as `%Ash.ForbiddenField{}` on every row.
- Non-admin `Booking` reads return `%Ash.ForbiddenField{}` for `caller_fingerprint` both by default and with explicit `select([:id, :caller_fingerprint])`; admin explicit select returns the raw value matching the caller that submitted the offer.

### 4.2 LIVE High-2 — below-quote agreed offers consume the probe budget; at-quote is free

Facility: `Harbor View Podcast Studio` (listed 95.00, `non_refundable`). Budget computed in-process as the midpoint between the admin-read floor and the listed quote and asserted `floor < budget < listed` (booleans printed, floor never printed); slots are day+30…day+35 at 1 h each. Raw output:

```
setup: facility=Harbor View Podcast Studio listed=95.00 budget_strictly_between_floor_and_quote=true (floor redacted)
below-quote offer day+30: status=agreed agreed_rate=77.50 total=77.50 booking_id=81ab7c34-0f83-48bc-b43d-9ae0394f55ae status_url=/api/bookings/81ab7c34-0f83-48bc-b43d-9ae0394f55ae/status
below-quote offer day+31: status=agreed agreed_rate=77.50 total=77.50 booking_id=80f3afdd-edaa-4cad-84d6-b6f907790fed status_url=/api/bookings/80f3afdd-edaa-4cad-84d6-b6f907790fed/status
below-quote offer day+32: status=agreed agreed_rate=77.50 total=77.50 booking_id=a823fe5d-81cc-45b4-82d6-e7a3a5dcd615 status_url=/api/bookings/a823fe5d-81cc-45b4-82d6-e7a3a5dcd615/status
4th offer (huge budget, fresh slot): {:ok, %{message: "Too many offer attempts for this facility. Try again later.", reason: "offer_limit_reached", status: :rejected}}
bookings count before=0 after3=3 after4=3 fourth_created_no_booking=true
at-quote offer (fp2, distinct fingerprint): {:ok, %{status: :agreed, hours: 1, expires_at: ~U[2026-12-19 09:58:48.414000Z], cancellation_policy: :non_refundable, total_price: Decimal.new("95.00"), booking_id: "56afb240-f1d3-4c54-a2f3-82e8717a48a9", agreed_rate: Decimal.new("95.00"), agreed_rate_unit: :hourly, status_url: "/api/bookings/56afb240-f1d3-4c54-a2f3-82e8717a48a9/status"}}
fp2 follow-up below-quote offer: {:ok, %{status: :agreed, hours: 1, expires_at: ~U[2026-12-19 09:58:50.572000Z], cancellation_policy: :non_refundable, total_price: Decimal.new("77.50"), booking_id: "395d89fe-7c97-4204-9e65-4b3296b081b5", agreed_rate: Decimal.new("77.50"), agreed_rate_unit: :hourly, status_url: "/api/bookings/395d89fe-7c97-4204-9e65-4b3296b081b5/status"}}
DB rows for fp: count=3 outcomes=[:agreed, :agreed, :agreed] counts_as_probe=[true, true, true]
DB rows for fp2: count=2 outcomes=[:agreed, :agreed] counts_as_probe=[false, true] probe_count=1
```

- Three distinct-slot offers for fresh fingerprint `r3-live-below-…` at a budget strictly between floor and public quote are all `:agreed` at the budget-derived rate 77.50 (below the 95.00 quote) and each row is counted (`counts_as_probe=true`).
- The 4th offer (new slot, fresh fingerprint same caller, budget 100000.00) returns the generic `{:ok, %{status: :rejected, reason: "offer_limit_reached", …}}`; booking count stays 3 (no booking created), and no 4th attempt row exists (`count=3`).
- A different fresh fingerprint's at-quote offer (95.00) is `:agreed` and releases its probe flag (`counts_as_probe=false`); a following below-quote offer for that fingerprint is still allowed and leaves `probe_count=1` — the at-quote outcome was free.

### 4.3 LIVE High-1 — post-start `:expire` and public `:cancel`

Raw output:

```
scenario1 created id=8d903684-2593-4083-bcfb-fe91b5c6d5f4 status=pending start_in_future=true
scenario1 after backdate: start_in_past=true status_before=pending
scenario1 admin :expire result: ok status=expired
scenario2 created id=347e25e8-4ae4-4b5b-bbdf-2007707cb30c public :confirm result: ok status=confirmed
scenario2 after backdate: start_in_past=true status_before=confirmed
scenario2 public :cancel result: ok status=cancelled
h1_booking_ids=8d903684-2593-4083-bcfb-fe91b5c6d5f4,347e25e8-4ae4-4b5b-bbdf-2007707cb30c
```

- Pending booking with a near-future `start_time`, backdated via SQL `UPDATE bookings SET start_time = …, end_time = …` → admin `:expire` succeeds and the booking becomes `:expired` (moved `start_time` validations no longer block the transition).
- Booking created, confirmed via public `:confirm` (`actor: nil`), backdated via SQL → public `:cancel` (`actor: nil`) succeeds and the booking becomes `:cancelled`.

### 4.4 Board HTML and JSON API status endpoint

```
GET / -> HTTP 200 bytes=46796 (pre-cleanup, 5 live bookings + 2 H1 bookings present)
name Skyline Glass Boardroom        count=1
name Harbor View Podcast Studio     count=1
name Aurora Training Loft           count=1
term min_acceptable_rate    count=0
term caller_fingerprint     count=0
term fingerprint            count=0
term acceptable             count=0
term floor                  count=0
term Floor                  count=0
term Caller                 count=0
term caller                 count=39
term 77.50                  count=0
term 77.5                   count=0
```

The 39 `caller` occurrences are dev-only HEEx `@caller` source-annotation comments (e.g. `<!-- @caller lib/ash_desk_web/components/layouts/root.html.heex:1 (ash_desk) -->`, `<!-- @caller lib/ash_desk_web/live/schedule_board_live.ex:NN -->`); there is no Caller row or fingerprint/floor field in rendered markup or visible text. The board query in the server log selects bookings without `caller_fingerprint`.

Status endpoint for the first agreed booking:

```
GET /api/bookings/81ab7c34-0f83-48bc-b43d-9ae0394f55ae/status -> HTTP 200
{"data":{"attributes":{"expires_at":"2026-12-19T09:58:42.587000Z","status":"pending"},"id":"81ab7c34-0f83-48bc-b43d-9ae0394f55ae","links":{},"meta":{},"type":"booking","relationships":{"facility":{"links":{},"meta":{}}}},"links":{"self":"http://127.0.0.1:4000/api/bookings/81ab7c34-0f83-48bc-b43d-9ae0394f55ae/status"},"meta":{},"jsonapi":{"version":"1.0"}}

GET /api/bookings/00000000-0000-0000-0000-000000000000/status -> HTTP 404
{"errors":[{"code":"not_found","id":"09a7b848-814d-4977-8b09-c7b84b2ecea7","meta":{},"status":"404","title":"Entity Not Found","detail":"No booking record found with `id: 00000000-0000-0000-0000-000000000000` ..."}]}
```

Attributes expose only `id`, `status`, `expires_at` (no fingerprint, no floor, no pricing).

### 4.5 Cleanup

Scoped SQL through `AshDesk.Repo` inside `project_eval` removed every row created in this round (all bookings carry `caller_fingerprint LIKE 'r3-live-%'`; offers likewise; the 9 Oban jobs whose args referenced those bookings were deleted too):

```
r3-live bookings found: 9
deleted oban_jobs=9 offers=5 bookings=9
final dev counts: facilities/bookings/offers = ["3", "0", "0"]
oban_jobs scheduled remaining=["6"]
```

Post-cleanup `GET /`: HTTP 200, 42,478 bytes, 3 facility names ×1 each, `No bookings today` ×3, forbidden terms all 0.

## Gate 5 — LIVE UI CHECK AND SCREENSHOT

Browser: Chrome DevTools MCP (`new_page`, `resize_page`, `evaluate_script`, `list_console_messages`, `take_screenshot`, `close_page`), page `http://127.0.0.1:4000/` ("Live schedule board · AshDesk"), viewport 1440×1000.

- **Initial render (after High-1 rows existed):** `{"title":"Live schedule board · AshDesk","urlPath":"/","textLen":1021,"names":{"Skyline Glass Boardroom":1,"Harbor View Podcast Studio":1,"Aurora Training Loft":1},"leaks":{"min_acceptable_rate":0,"caller_fingerprint":0,"fingerprint":0,"floor":0,"Floor":0},"buttons":["","","","",""]}`; header stats `3 FACILITIES / 0 ACTIVE TODAY / 0 PENDING / 0 CONFIRMED`; Harbor View showed the expired and cancelled High-1 cards (`07:49 – 08:49`, `Expired` / `Cancelled`, no action buttons); the other two cards showed "No bookings today".
- **Live PubSub update without reload:** two temporary bookings were created via `project_eval` (pending `12:00–13:00` 1 h at 95.00/hr for Harbor View, id `20b3d72d-817d-47df-b3af-63b0ac33b943`; confirmed `14:00–16:00` 2 h at 240.00/hr for Skyline, id `191d3ccc-8328-46c0-97f2-3938430f43c3`). On the already-open page (no navigation) the board re-rendered to stats `3 FACILITIES / 2 ACTIVE TODAY / 1 PENDING / 1 CONFIRMED`, with the Pending card showing `12:00 – 13:00 · 1h / $95.00/hr · total $95.00 / Pending / Policy / Non-refundable / Expires / 09:59:41 UTC / Confirm booking / Cancel` and the Confirmed card showing `14:00 – 16:00 · 2h / $240.00/hr · total $480.00 / Confirmed / Policy / Flexible 24h / Cancel`; leaks still `0/0/0/0/0`.
- **Console:** `list_console_messages` filtered to `error`/`warn`/`assert` → **`<no console messages found>`**.
- **Screenshot (evidence, refreshed):** [`test-evidence/schedule-board-live.png`](test-evidence/schedule-board-live.png) — full-page capture (1784×1528 px at 1440×1000 viewport, 331,923 bytes) taken from the live dev server board while the two temporary showcase bookings (pending `12:00–13:00` Harbor View with `Confirm booking` + `Cancel`; confirmed `14:00–16:00` Skyline with `Cancel`) and the transient High-1 expired/cancelled cards (`07:49 – 08:49`) were present; stats `3 FACILITIES / 2 ACTIVE TODAY / 1 PENDING / 1 CONFIRMED`; Aurora Training Loft "No bookings today". No Caller row, no fingerprint, no floor/private values visible. All of those throwaway rows were deleted immediately afterwards (§4.5).
- **Post-cleanup:** the curl check in §4.5 confirms the clean board (`No bookings today` ×3, 3 facilities, 0 leaked terms). The screenshot documents the live rendered states; the authoritative observations are the script outputs quoted above.
- **Cleanup of browser:** page closed via `close_page`; Chrome DevTools MCP automation profile processes (7 → 0) terminated via PowerShell filtered on `CommandLine -match 'chrome-devtools-mcp'`; the user's regular Chrome was untouched.

## Gate 6 — HYGIENE

- `git status --short` (implementation diff unchanged from fix round 2 plus the new migration; only verifier deliverable `docs/` refreshed):
  - Modified: `.gitignore`, `AGENTS.md`, `config/config.exs`, `config/dev.exs`, `config/test.exs`, `lib/ash_desk_web/ash_json_api_router.ex`, `lib/ash_desk_web/components/layouts.ex`, `lib/ash_desk_web/components/layouts/root.html.heex`, `lib/ash_desk_web/endpoint.ex`, `lib/ash_desk_web/router.ex`, `mix.exs`, `mix.lock`, `priv/repo/seeds.exs`, `test/ash_desk_web/controllers/page_controller_test.exs`
  - Untracked (implementation): `.env.example`, `lib/ash_desk/booking_domain.ex`, `lib/ash_desk/booking_domain/`, `lib/ash_desk_web/live/`, `priv/repo/migrations/20261219081427_add_booking_domain.exs`, **`priv/repo/migrations/20261219093135_add_counts_as_probe.exs`**, `priv/resource_snapshots/repo/{bookings,facilities,negotiation_offers}/`, `test/ash_desk/`, `test/ash_desk_web/booking_status_api_test.exs`, `test/ash_desk_web/live/`, `test/support/fixtures.ex`
  - Pre-existing untracked (not created by this verification): `.qoder/`, `Architecture..md`
  - Verifier deliverable (untracked): `docs/test-report.md`, `docs/test-evidence/schedule-board-live.png`
- `.env` is **not tracked** (`git ls-files --error-unmatch .env` → `error: pathspec '.env' did not match any file(s) known to git`) and is ignored via `.gitignore`; `.env.example` contains only comment lines and empty `DATABASE_URL=` / `DATABASE_URL_TEST=` keys (no host/user/password/token values).
- No stray files: repo scan (excluding `deps/`, `_build/`, `.git/`, `.qoder/`, `_reference/`) for `*.log`, `*.tmp`, `*.bak`, `*.orig`, `*~`, `*scratch*` returned nothing. Temp helper dir `%TEMP%\ashdesk-r3` (eval scripts, test logs, server log) deleted after report write-up.
- Processes: dev server listener PID + children killed via `taskkill //F //T`; `netstat` shows **port 4000 free**; `erl.exe`, `beam.smp.exe`, `esbuild.exe`, `tailwind.exe` → none running; Chrome DevTools MCP automation profile processes 0.
- Dev DB clean: `3 facilities / 0 bookings / 0 negotiation_offers` (verified by `project_eval` count query after cleanup); test branch remains `0/0/0`.

## Observations, risks, and gaps

1. **Fingerprint-rotation residual risk (documented, deferred).** The probe budget is keyed on `(caller_fingerprint, facility_id)` with no edge IP/session rate limiting in this scope; a caller who fabricates new fingerprints gets a fresh budget. This is explicitly recorded as residual risk in the module doc and was not in scope for fix round 2.
2. **Conservative provisional counting (by design).** The atomic claim inserts each attempt with `counts_as_probe = true`; the flag is released (`false`) only after settlement for `:agreed` outcomes at or above the applicable public quote. Consequences: (a) if the process dies between claim and settlement the row stays counted as a probe (over-counts, never under-counts — fail-closed); (b) a concurrent at-quote claim is briefly visible as a probe to other claims in the tiny window before settlement, so a caller exactly at the budget edge can be refused slightly early. Live check confirmed the normal path releases the flag: at-quote row `counts_as_probe=false`, follow-up below-quote row `true`, `probe_count=1`.
3. **Deferred expire early-guard.** `:expire` and `:cancel` intentionally carry no `start_time` validation (moved to `:create`) so post-start lifecycle transitions work (verified live in §4.3). Expiry is driven by AshOban: a per-booking trigger scheduled at `expires_at` plus a `* * * * *` scheduler sweep, with dev Oban `poll_interval: 45_000` — a past-due pending booking can therefore remain `pending` for up to ~1–2 minutes before the worker expires it. In addition `:expire` has no "expires_at has passed" guard (it is admin-only), so a manual early `:expire` is technically possible; an early-guard remains deferred.
4. **Oban job residue.** Cleanup deleted the 9 Oban jobs belonging to this round's throwaway bookings; 6 `scheduled` no-op jobs remain on the dev branch from earlier rounds (their bookings were destroyed before `expires_at`). Their args contain only the booking primary key; they will complete as no-ops. Not deleted (no destructive SQL beyond the authorised throwaway rows).
5. **Dev-only HEEx `@caller` annotations.** The dev-rendered board HTML contains 39 `@caller` comments (source file:line annotations from Phoenix LiveView in dev); all `"caller"` substring matches are those comments. No visible text, DOM field, API response, or MCP output exposes `caller_fingerprint`, `min_acceptable_rate`, or any floor value.
6. **Remote Neon test latency.** The suite took 88.2 s and 118.0 s in the two runs (remote test branch + `ash.setup` step); both green, no sandbox checkout timeout. A remote-latency hiccup cannot be excluded in general, but no flake occurred in this round.
7. **Round-2 mutation evidence not re-run.** The scratch-copy non-vacuity experiments for the 15-test meta-suite were performed in round 2 (all 3 mutations detected). In round 3 the meta-suite still contains all 15 tests and all pass, and no meta-test code changed; the scratch mutation experiment was not repeated because it was outside the assigned gate list.
8. **Screenshot reflects transient state.** `docs/test-evidence/schedule-board-live.png` was captured from the live board while temporary pending/confirmed showcase bookings and the High-1 expired/cancelled rows existed; those rows were deleted right after (final DB `3/0/0`). The clean post-cleanup board was verified separately via `curl` (3 facilities, `No bookings today` ×3, 0 leaked terms).
9. **Seeded floor values were never printed.** Admin floor access was verified by success + `%Decimal{}` presence only; live budgets were computed in-process as the midpoint between the floor and the listed quote, and only booleans/agreed rates were printed. Dev data returned to `3 facilities / 0 bookings / 0 offers`; test branch remains `0/0/0`.
