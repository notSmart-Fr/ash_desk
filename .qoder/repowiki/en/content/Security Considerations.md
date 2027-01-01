# Security Considerations

<cite>
**Referenced Files in This Document**
- [lib/ash_desk/negotiation_rate_limit.ex](file://lib/ash_desk/negotiation_rate_limit.ex)
- [lib/ash_desk_web/plugs/negotiation_rate_limit.ex](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex)
- [lib/ash_desk/application.ex](file://lib/ash_desk/application.ex)
- [lib/ash_desk/booking_domain/facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [lib/ash_desk/booking_domain/booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [lib/ash_desk/booking_domain/negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [lib/ash_desk_web/plugs/agentic_cors.ex](file://lib/ash_desk_web/plugs/agentic_cors.ex)
- [lib/ash_desk_web/router.ex](file://lib/ash_desk_web/router.ex)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex](file://lib/ash_desk_web/controllers/api_facilities_controller.ex)
- [lib/ash_desk_web/controllers/discovery_controller.ex](file://lib/ash_desk_web/controllers/discovery_controller.ex)
- [lib/ash_desk_web/endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [config/config.exs](file://config/config.exs)
- [config/runtime.exs](file://config/runtime.exs)
- [config/test.exs](file://config/test.exs)
- [test/ash_desk_web/negotiation_rate_limit_test.exs](file://test/ash_desk_web/negotiation_rate_limit_test.exs)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs](file://priv/repo/migrations/20261219081427_add_booking_domain.exs)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs)
- [mix.exs](file://mix.exs)
- [docs/test-evidence/weekend3-secret-static-scan.txt](file://docs/test-evidence/weekend3-secret-static-scan.txt)
</cite>

## Table of Contents

1. [Introduction](#introduction)
2. [Project Structure and Trust Boundaries](#project-structure-and-trust-boundaries)
3. [Access Control at Every Layer](#access-control-at-every-layer)
4. [Negotiation Endpoint Rate Limiting](#negotiation-endpoint-rate-limiting)
5. [Credential and Secret Handling](#credential-and-secret-handling)
6. [Request Isolation and Caller Identity](#request-isolation-and-caller-identity)
7. [CORS and Public Asset Security](#cors-and-public-asset-security)
8. [Transport, Content Policy, and Script Trust](#transport-content-policy-and-script-trust)
9. [Threat Model](#threat-model)
10. [Operational Guidance](#operational-guidance)
11. [Conclusion](#conclusion)

## Introduction

AshDesk is a Phoenix-based booking platform whose security relies on several cooperating mechanisms:

- **Field policies** restrict access to sensitive attributes such as `min_acceptable_rate` and `caller_fingerprint`.
- **Domain authorizers** enforce default authorization behavior across every Ash domain resource.
- **Explicit public boundaries** expose only safe discovery, listing, and read-only negotiation status operations over unauthenticated routes.
- **A per-IP fixed-window rate limiter** bounds `POST /api/negotiations` before request bodies reach domain logic.
- **Operational secrets** enter the running system only through runtime environment variables and must never be committed to version control.

This document maps those mechanisms to concrete source files, identifies trust boundaries, evaluates residual risks, and provides operational guidance for audits, logging hygiene, credential rotation, and Transport Layer Security.

## Project Structure and Trust Boundaries

The application has three primary trust levels:

1. **Anonymous public layer** – discovery JSON, Markdown facility search, generic asset endpoints, and read-only facility listings.
2. **Lifecycle API layer** – negotiates offers, creates pending bookings, reads booking status, and transitions confirm/cancel.
3. **Admin/internal layer** – writes or reads sensitive fields such as facility floor pricing, caller fingerprints, internal negotiation outcomes, and administrative resources.

```mermaid
flowchart TD
  Client["Client or Agent"] --> Edge["Phoenix Endpoint"]
  Edge --> StaticAssets["Static Assets under /"]
  Edge --> CorsPlug["AgenticCors Plug"]
  StaticAssets --> DiscoveryEndpoints[".well-known/* and llms.txt"]
  StaticAssets --> ApiFacilities["GET /api/facilities"]
  CorsPlug --> PublicAssets["OPTIONS for fixed agent asset paths"]
  Client --> ApiRateLimit["Per-IP Rate Limiter"]
  ApiRateLimit --> JsonApi["JSON:API via /api and /api/json"]
  Client --> BookingStatus["GET /api/bookings/:id/status"]
  Client --> ConfirmCancel["PATCH /bookings/:id/(confirm|cancel)"]
  DiscoveryEndpoints --> PublicRead["Public Facility Read"]
  ApiFacilities --> PublicRead
  PublicRead --> Db["PostgreSQL"]
  JsonApi --> NegotiationRoute["POST /api/(json/)negotiations"]
  NegotiationRoute --> OfferResource["NegotiationOffer Resource"]
  ConfirmCancel --> BookingResource["Booking Resource"]
  JsonApi --> JsonApiRouter["AshJsonApi Router"]
  OfferResource --> Db
  BookingResource --> Db
```

**Diagram sources**
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L201)

| Boundary | Responsibility | Default Behavior | Failure Direction |
|---|---|---|---|
| Endpoint | Plugs, static serving, parsing | Rejects unknown request paths when no route matches | Safe error handling |
| CORS | Permit browser preflight only for known agent assets | Blocks permissive headers everywhere else | Request proceeds without permissive headers |
| Negotiation rate limiter | Match only `POST` to normalized `/api/negotiations` variants | Passes other methods and paths untouched | Non-matching requests continue through the pipeline |
| Discovery controller | Expose public facility metadata | Selects only the public field list | Returns empty listing without sensitive values |
| Facility JSON:API action | Public listing | Anonymous read with public field selection | No facility row, no pricing floor |
| Negotiation action | Evaluate budget against public quote and hidden floor | Records rejected attempts without revealing thresholds | Generic refusal message |
| Booking state machine | Enforce lifecycle and overlap rules | Refuse invalid transitions | Clean conflict messages |

**Section sources**
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L201)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

## Access Control at Every Layer

### Field Policies Protect Sensitive Attributes

`Facility.min_acceptable_rate` is declared non-public, excluded from default selection, marked sensitive, and protected by a field policy. The wildcard policy permits general read access, but only an actor carrying `admin: true` may read the floor rate. A dedicated `read_floor` action explicitly describes itself as admin-only and selects only that hidden field.

```mermaid
classDiagram
  class Facility {
    +string id
    +string name
    +string category
    +decimal listed_hourly_rate
    +integer capacity
    +atom required_tier
    +atom cancellation_policy
    +decimal cancellation_premium
    -decimal min_acceptable_rate
    +authorize(field) boolean
    +execute(action) Result
  }

  class FieldPolicy {
    +private_fields_include()
    +admin_only_min_acceptable_rate()
    +default_always_read()
  }

  Facility --> FieldPolicy : "authorizes field access"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)

`Booking.caller_fingerprint` receives the same pattern. It is included in field-policy coverage, exposed only to admin actors through its own field policy, while other booking fields allow default reading. The explicit `booking_status` read action limits projected columns to `id`, `status`, and `expires_at`.

Both resources register `Ash.Policy.Authorizer`. That authorizer is the component that evaluates actions and field policies during domain execution.

### Domain Authorization Defaults

Both `Facility` and `Booking` define policies that permit anonymous reads. This is a deliberate boundary rather than a missing guard: these domains are designed so public discovery reads intentionally accept an anonymous actor, while mutations and sensitive fields remain governed by stricter action and field policies.

The generator used for Agentic Web integration respects this policy surface. Generator exclusion avoids publishing private resource behavior publicly, keeping generated routes and bindings consistent with the domain’s own authorization declarations.

```mermaid
flowchart TD
  Reader["Reader Actor"] --> Action["Action Evaluation"]
  Action --> ActionPolicy{"Action Policy Passes?"}
  ActionPolicy -- "No" --> Deny["Deny Request"]
  ActionPolicy -- "Yes" --> FieldPolicy{"Sensitive Field Requested?"}
  FieldPolicy -- "No" --> Serialize["Serialize Allowed Fields"]
  FieldPolicy -- "Yes" --> AdminCheck{"Actor Has Admin Attribute?"}
  AdminCheck -- "No" --> Redact["Redact and Deny Field"]
  AdminCheck -- "Yes" --> SerializePrivate["Include Protected Field"]
  Serialize --> Response["Response"]
  SerializePrivate --> Response
  Deny --> Response
  Redact --> Response
```

**Diagram sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

| Resource | Operation | Access Control Mechanism | Result if Unauthorized |
|---|---|---|---|
| Facility | Public read | Domain policy permits anonymous read; fields filtered by selection | Empty result or permitted public fields |
| Facility | `read_floor` | `access_type: :strict` plus admin actor check | Domain policy denies operation |
| Facility | Create/update/destroy | Admin actor requirement | Action denied |
| Facility | Read `min_acceptable_rate` | Field policy requires `admin: true` | Field redacted or action denied |
| Booking | Public `booking_status` | Projection limited to safe fields; anonymous read allowed | Only `id`, `status`, and `expires_at` |
| Booking | Create | Future time validation, duration consistency, overlap constraint | Validation or database rejection |
| Booking | Confirm | Expiration still enforced before transition | Rejected expired booking |
| Booking | Cancel | Lifecycle accepts pending or confirmed | Transitions to cancelled or fails on invalid state |
| NegotiationOffer | Submit offer | Input validation, uniqueness constraint, probe counter, atomic insertion | Generic rejection without floor details |

**Section sources**
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)

## Negotiation Endpoint Rate Limiting

### Purpose and Scope

A per-IP fixed-window rate limiter guards `POST /api/negotiations`. Its role is not authentication: it prevents any single observed client IP from consuming more negotiation requests than configured within one time window. Requests that match the path filter are subject to the limit regardless of their `caller_fingerprint`, payload, cookie, session, query parameters, or accepted content type.

The limiter consists of two parts:

1. **`AshDesk.NegotiationRateLimit`** – an ETS-backed GenServer that owns a named table and updates per-window counters atomically.
2. **`AshDeskWeb.Plugs.NegotiationRateLimit`** – a `Plug` that inspects only the HTTP method, decoded path segments, server-observed client IP, and current monotonic time.

### Where the Plug Is Applied

The plug lives in the shared `:api` pipeline in the router, which both `/api` and `/api/json` scopes use. That placement means both JSON:API mounts share one rate-budget decision for matching negotiation requests.

| Route Group | Pipeline | Effect of the Plug |
|---|---|---|
| `/api` scope | `:api` → accepts JSON | Matches `POST /api/negotiations`, `POST /api/negotiations/`, `POST /api//negotiations`, percent-encoded forms, and `POST /api/json/negotiations` |
| `/api/json` scope | `:api` → accepts JSON | Shares the same negotiation budget as `/api/negotiations` |
| `GET /api/facilities` | `:api` → accepts JSON | Ignored by the limiter because the method is not `POST` |
| `GET /api/bookings/:id/status` | `:api` → accepts JSON | Ignored by the limiter because the method is not `POST` |
| Browser `/:live_path` | `:browser` | Not matched; browser sessions are unaffected by negotiation limits |
| `.well-known/*` and health routes | Plain `:browser`-style scope | Not matched |

Because the pipeline runs before body parsing and before downstream routing, the bucket key can be derived from the connection without inspecting request contents. This keeps the limiter inexpensive and independent of JSON:API payload complexity.

### Path Matching Logic

The matcher considers a request rate-limited only when all of the following hold:

- The method equals `POST`.
- The request is routed into an API scope using the `:api` pipeline.
- The decoded path segments equal either `["api", "negotiations"]` or `["api", "json", "negotiations"]`.

Path normalization splits the raw `request_path` when `path_info` is empty, decodes each segment defensively through `URI.decode`, and short-circuits to `false` if decoding raises. The final comparison uses the original route mount points rather than a normalized URI path, so `%6eegotiations` and `/api//negotiations` are treated deterministically by the same matcher. In practice, the test suite verifies that canonical forms pass through, variant paths share the counter, and percent-encoded variants either reach the limiter early or fall through to downstream routing—depending on how the connection is constructed for that variant.

```mermaid
flowchart TD
  Request["HTTP Request"] --> MethodCheck{"Method == POST?"}
  MethodCheck -- "No" --> Passthrough["Pass Through Unchanged"]
  MethodCheck -- "Yes" --> DecodeSegments{"Decode Each Segment Safely"}
  DecodeSegments -- "Fail" --> Passthrough
  DecodeSegments -- "Success" --> MatchSegments{"Segments Equal<br/>[\"api\",\"negotiations\"]<br/>or [\"api\",\"json\",\"negotiations\"]?"}
  MatchSegments -- "No" --> Passthrough
  MatchSegments -- "Yes" --> ApplyLimit["Apply Fixed-Window Counter"]
  ApplyLimit --> Decision{"Count Within Limit?"}
  Decision -- "Yes" --> Passthrough
  Decision -- "No" --> Deny["429 JSON With Retry-After and Telemetry"]
  Passthrough --> Response["Continue Downstream"]
  Deny --> Response
```

**Diagram sources**
- [lib/ash_desk_web/plugs/negotiation_rate_limit.ex:1-148](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L148)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)

### Client IP Derivation

Every bucket key is based solely on the server-observed client IP. The implementation does not inspect the request body or `caller_fingerprint` for the key.

Derivation order:

1. If `x-forwarded-for` is present exactly once as a binary no longer than 1024 bytes, take the first comma-separated hop.
2. Trim whitespace from that hop.
3. Require a non-empty value.
4. Parse it strictly with `:inet.parse_address` applied to a charlist.
5. Normalize the resolved tuple with `:inet.ntoa()` and lowercase the result.
6. Fall back to `conn.remote_ip` and apply the same IPv4/IPv6 formatting when any step fails or the header is malformed.

Rejecting oversized headers is important: an attacker could otherwise craft extremely long `x-forwarded-for` strings to waste memory or cause unnecessary parsing work. Truncating the split to two parts ensures malformed multi-hop lists do not silently bypass the check by creating extra fragments. Because malformed or repeated forwarded IPs fall back to `remote_ip`, proxy operators must guarantee that the terminating reverse proxy always sets `x-forwarded-for` consistently and does not allow clients to inject the leading hop in unprotected deployments.

### Fixed-Window Counter

`hit(ip_key, limit, window_ms, now_ms)` computes the bucket index as `floor(now_ms / window_ms)` and uses the composite key `{ip_key, bucket}`. Atomic increment happens through `:ets.update_counter(@table, key, {2, 1}, {key, 0})`, where the default `{key, 0}` acts as the initial value created lazily by the counter primitive. The call returns the resulting count after increment.

| Value | Meaning |
|---|---|
| `:ash_desk_negotiation_rate_limit` | Named ETS table owned by the supervised process |
| `{ip_key, bucket}` | Distinct bucket for every client IP and fixed window |
| Column 2 | Per-bucket request counter |
| Initial value `{key, 0}` | Creates a bucket on first use inside the counter primitive |
| Increment amount `1` | Adds exactly one request per call |
| Window boundary | New integer bucket starts at zero automatically |

When the returned count exceeds `limit`, the plug computes `retry_after` in whole seconds by rounding the remaining milliseconds of the bucket upward, clamped to at least one second. The endpoint response includes:

- Status `429 Too Many Requests`.
- `Content-Type: application/json`.
- `Retry-After: <seconds>` as a decimal string.
- Body `{"errors":[{"detail":"Too many requests. Please try again later."}]}`.

No `caller_fingerprint`, facility data, budget, calculated effective floor, or negotiation detail appears in the denial response. After emitting telemetry, the plug halts further processing, so the underlying domain action is never reached once the limit is exceeded.

If the ETS owner restarts, `update_counter` can raise `ArgumentError`. The module catches that specific exception and returns `{:allow, 0}`, allowing recovery to proceed without blocking normal negotiation traffic while the table is rebuilt. This is intentionally fail-open for transient startup failures; production deployments should monitor for ETS restart frequency because frequent process restarts reduce the limiter's effectiveness.

### Startup Order and Configuration Resolution

`AshDesk.NegotiationRateLimit` starts as a child before `AshDeskWeb.Endpoint` in the application supervisor. Starting the table early guarantees that a race between the first HTTP listener and table creation is bounded rather than leaving the table absent entirely.

Configuration resolves in this priority order:

1. **Production runtime environment variables** (`NEGOTIATION_RATE_LIMIT`, `NEGOTIATION_RATE_LIMIT_WINDOW_MS`).
2. **Compile-time defaults** in `config/config.exs`: `limit: 10` and `window_ms: 60_000`.
3. **Runtime defaults** returned when the `:negotiation_rate_limit` application env is missing, non-keyword, or contains non-positive integers: `limit: 10` and `window_ms: 60_000`.
4. **Test configuration** in `config/test.exs` overrides the limit to `1_000` and retains a 60-second window.

`config/runtime.exs` parses positive integers using a reusable helper that rejects negative numbers, zero, floating-point text, `nil`, and trailing content. A value that does not parse becomes the corresponding numeric default rather than crashing the application. This makes `NEGOTIATION_RATE_LIMIT=` and other malformed inputs recoverable.

| Environment Variable | Application Key | Default | Notes |
|---|---|---|---|
| `NEGOTIATION_RATE_LIMIT` | `:ash_desk` → `:negotiation_rate_limit` → `:limit` | `10` | Must be a positive integer |
| `NEGOTIATION_RATE_LIMIT_WINDOW_MS` | `:ash_desk` → `:negotiation_rate_limit` → `:window_ms` | `60_000` | Must be a positive millisecond interval |
| `POOL_SIZE` | `:ash_desk` → `AshDesk.Repo` → `pool_size` | `10` | Separate from negotiation limits |
| `DATABASE_URL` | `:ash_desk` → `AshDesk.Repo` → `url` | None (required) | Contains the password directly |
| `SECRET_KEY_BASE` | Phoenix config and Ash keyset signing secret | None (required) | Drives signing, encryption context, and HMAC-derived keyset material |

### Pruning and Memory Management

An internal `:prune` task scheduled every 60 seconds deletes buckets older than the current window index. Old entries therefore decay without an explicit reset unless a newer request already references them. `reset/0` deletes the entire table and exists primarily for test isolation; it is safe between tests because the table is recreated on each process start and test harnesses clear and restore prior configuration around the global rate limit settings.

Telemetry is emitted only on denials under the event shape `[:ash_desk, :negotiation_rate_limit, :denied]`. Measurement carries `count: 1`; metadata carries `method: "POST"` and `path: "/api/negotiations"`. Callers should avoid indexing high-cardinality metadata by attaching listeners selectively instead of recording every measurement in a permanent metrics store.

```mermaid
sequenceDiagram
  participant Client as "Agent Client"
  participant Pipe as ":api Pipeline"
  participant Plug as "NegotiationRateLimit Plug"
  participant Server as "ETS Owner GenServer"
  participant Table as "Named ETS Table"
  participant Controller as "JSON:API Negotiation Action"

  Client->>Pipe: "POST /api/negotiations"
  Pipe->>Plug: "call(conn, opts)"
  Plug->>Plug: "rate_limited? matches method and segments"
  alt "Not negotiated or wrong method"
    Plug-->>Pipe: "return conn unchanged"
    Pipe-->>Controller: "continue routing"
  else "Matched"
    Plug->>Server: "hit(ip_key, limit, window_ms, now_ms)"
    Server->>Table: ":ets.update_counter({ip, bucket}, 1, 0)"
    Table-->>Server: "count after increment"
    Server-->>Plug: "{:allow, count} or {:deny, retry_after}"
    alt "Within limit"
      Plug-->>Pipe: "return conn unchanged"
      Pipe-->>Controller: "continue routing"
    else "Exceeded"
      Plug->>Pipe: "emit [:ash_desk, :negotiation_rate_limit, :denied]"
      Pipe-->>Client: "429 JSON With Retry-After"
    end
  end
```

**Diagram sources**
- [lib/ash_desk/negotiation_rate_limit.ex:1-115](file://lib/ash_desk/negotiation_rate_limit.ex#L1-L115)
- [lib/ash_desk_web/plugs/negotiation_rate_limit.ex:1-148](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L148)
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)

### Limits Imposed by a Single Host Process

All negotiated budgets in this implementation are local to one Erlang node. Load balancers distributing requests across multiple nodes observe separate counters, which allows a coordinated client to exceed the intended global rate even while each node enforces the configured threshold. Operators should add cluster-level throttling at the gateway or sidecar when cross-node protection is required.

Similarly, `x-forwarded-for` spoofing remains possible unless the terminating proxy sanitizes incoming headers. The 1024-byte bound prevents excessive allocation, but it does not make every forwarded-first-hop value authoritative.

**Section sources**
- [lib/ash_desk/negotiation_rate_limit.ex:1-115](file://lib/ash_desk/negotiation_rate_limit.ex#L1-L115)
- [lib/ash_desk_web/plugs/negotiation_rate_limit.ex:1-148](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L148)
- [lib/ash_desk/application.ex:1-40](file://lib/ash_desk/application.ex#L1-L40)
- [lib/ash_desk_web/router.ex:1-69](file://lib/ash_desk_web/router.ex#L1-L69)
- [config/config.exs:87-93](file://config/config.exs#L87-L93)
- [config/runtime.exs:78-93](file://config/runtime.exs#L78-L93)
- [config/test.exs:1-11](file://config/test.exs#L1-L11)
- [test/ash_desk_web/negotiation_rate_limit_test.exs:1-120](file://test/ash_desk_web/negotiation_rate_limit_test.exs#L1-L120)

## Credential and Secret Handling

Secrets are intended to enter the application at process start, not through code, query strings, form bodies, log output, or static assets. The runtime configuration file is the appropriate secret boundary.

### Runtime Secrets

`config/runtime.exs` reads production secrets after compilation and before the application finishes starting. The relevant inputs are:

| Secret | Source | Usage | Required In Production? |
|---|---|---|---|
| `DATABASE_URL` | Environment variable | Ecto connection URL containing user, password, host, and database | Yes, startup failure if missing |
| `POOL_SIZE` | Environment variable | PostgreSQL connection pool size | Optional, defaults to ten |
| `SECRET_KEY_BASE` | Environment variable | Phoenix signing, encryption context, and derived keyset signing secret | Yes, startup failure if missing |
| `PHX_SERVER` | Environment variable | Enables the embedded server | Optional |
| `PHX_HOST` | Environment variable | Defaults to example hostname | Optional |
| `PORT` | Environment variable | Defaults to port `4000` | Optional |
| `ECTO_IPV6` | Environment variable | Controls IPv6 socket options | Optional |
| `NEGOTIATION_RATE_LIMIT` | Environment variable | Maximum negotiation requests per fixed window | Optional, default 10 |
| `NEGOTIATION_RATE_LIMIT_WINDOW_MS` | Environment variable | Fixed window length in milliseconds | Optional, default 60000 |

The generated keyset signing secret is derived from `SECRET_KEY_BASE` using HMAC-SHA256. This means the base secret should be treated as high-value material, even though the derived value is not itself sufficient to replace all usage of the base secret.

The database connection URL contains the database password directly in its query credentials path. Treat `DATABASE_URL` as equivalent to committing the database password: it belongs in a deployment vault, shell environment, or container runtime secret store. Do not place it into `runtime.exs` literal form, do not embed it in configuration snapshots, and do not export it into logs.

### Why No Secret Should Be Committed

Version control includes generated assets and documentation evidence. The static scan test reports zero forbidden identifier matches in `priv/static/**`, but also records two private-value-like patterns. While this does not prove that secrets are present, it signals that any value resembling a private constant warrants manual review.

A repository should treat these artifacts as proof-positive of what exists:

- Run identifier scans across the compiled release and all `priv/static` paths.
- Fail the build on new secret-like literals.
- Scan generated JavaScript bundles, asset manifests, and HOCON configurations.
- Avoid checking temporary migration diffs, seeds, or screenshots produced during development.
- Rotate any value once a scan indicates leakage, regardless of apparent severity.

**Section sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [config/config.exs:87-93](file://config/config.exs#L87-L93)
- [config/test.exs:1-11](file://config/test.exs#L1-L11)
- [docs/test-evidence/weekend3-secret-static-scan.txt:1-75](file://docs/test-evidence/weekend3-secret-static-scan.txt#L1-L75)

## Request Isolation and Caller Identity

### Fingerprint Normalization

`submit_offer` normalizes `caller_fingerprint` by trimming whitespace and lowercasing. Canonicalization reduces accidental duplicates while still allowing distinct callers with genuinely different lowercase identities. The argument has strict constraints:

| Constraint | Purpose |
|---|---|
| Trimmed whitespace | Prevent padding attacks |
| Non-blank | Require a real caller identity |
| Minimum one character | Reject empty identifiers |
| Maximum 255 characters | Keep storage bounded and avoid large input vectors |

Identity normalization alone does not make an arbitrary string a trusted credential. The fingerprint is primarily a deterministic grouping token for anti-probing and duplicate-offer checks, while the negotiated request rate limiter enforces a separate per-IP budget.

### Why Fingerprints Are Hashed Rather Than Logged

The project objective specifies hashing fingerprints before logging because raw fingerprints can function as personal or organizational identifiers. Logging raw fingerprints would create audit trails where:

- A caller ID could reveal agent software names, vendor accounts, or operator email fragments.
- Logs retained by infrastructure systems could become sensitive customer data.
- Log aggregation could link separate requests to a single organization or operator.

Hashing preserves equality semantics for deduplication decisions while removing readable identifiers from logs. The current implementation retains the original fingerprint inside transactions and write paths for correctness, which is appropriate, but any persistent or forwarded diagnostic output must hash or omit it.

### Advisory Lock Guarding the Probe Counter

Concurrency protection has two layers:

1. A conditional `INSERT ... SELECT` counts previous probe-consuming rows within the rolling window and refuses insertion if the count reaches the limit.
2. A transaction-scoped advisory lock keyed on the pair `caller_fingerprint:facility_id` serializes competing submissions.

Without the advisory lock, two concurrent submissions could both observe the same preceding count and both insert, exceeding the budget of three probe-consumed outcomes within twenty-four hours. Without the `INSERT ... WHERE count < 3` condition, retries and races could bypass the window limit. Together they enforce atomicity while retaining index-backed scanning performance.

```mermaid
sequenceDiagram
  participant Client as "Agent Client"
  participant Controller as "JSON:API Entry Point"
  participant Action as "NegotiationOffer.submit_offer"
  participant Repo as "Advisory Lock and Transaction"
  participant Database as "PostgreSQL"

  Client->>Controller: "Submit offer"
  Controller->>Action: "Map parameters"
  Action->>Action: "Normalize fingerprint"
  Action->>Repo: "Claim entry under caller:facility lock"
  Repo->>Database: "SELECT probe count within window"
  Database-->>Repo: "Current count"
  alt "Count below limit"
    Repo->>Database: "Insert provisional rejected row"
    Database-->>Repo: "Inserted id"
    Action->>Action: "Evaluate price, budget, and floor"
    alt "Agreed at or above public quote"
      Action->>Repo: "Release probe flag"
    else "Below public quote or rejected"
      Action->>Repo: "Retain probe flag"
    end
  else "Limit reached"
    Action-->>Controller: "Generic rejection"
  end
  Action-->>Client: "Generic outcome without floor details"
```

**Diagram sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [priv/repo/migrations/20261219081427_add_booking_domain.exs:1-159](file://priv/repo/migrations/20261219081427_add_booking_domain.exs#L1-L159)
- [priv/repo/migrations/20261219093135_add_counts_as_probe.exs:1-21](file://priv/repo/migrations/20261219093135_add_counts_as_probe.exs#L1-L21)

### Public Endpoints and Their Safe Boundaries

Public endpoints deliberately expose minimal information:

- `/.well-known/search` renders only `@public_fields`.
- `/api/facilities` uses the same `:read` domain action and builds the response from selected public attributes.
- `/api/bookings/:id/status` returns only `id`, `status`, and `expires_at`.
- Negotiation responses use fixed rejection messages and never print `min_acceptable_rate`, calculated effective floors, or detailed database errors.

These endpoints accept external agents but intentionally lack authentication. They therefore should be placed behind a front-facing proxy that can perform IP-level throttling, TLS termination, origin checks, bot controls, and WAF filtering when needed.

**Section sources**
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [lib/ash_desk_web/controllers/api_facilities_controller.ex:1-57](file://lib/ash_desk_web/controllers/api_facilities_controller.ex#L1-L57)
- [lib/ash_desk_web/controllers/discovery_controller.ex:1-201](file://lib/ash_desk_web/controllers/discovery_controller.ex#L1-L201)

## CORS and Public Asset Security

`AgenticCors` is registered near the top of the endpoint pipeline so it executes early. Its purpose is to add browser-friendly headers to a narrow set of agent-discovery assets and to respond quickly to `OPTIONS` preflights.

Only these exact or matching paths receive permissive headers:

| Path Pattern | Treatment |
|---|---|
| `/agent-manifest.json` | Exact match |
| `/links.json` | Exact match |
| `/actions.js` | Exact match |
| `/agent-mcp.json` | Exact match |
| `/universal-bridge.js` | Exact match |
| Any path matching `<name>.network.json` | Regex pattern |
| Any path beginning with `/.well-known/` | Prefix match |
| Other paths including `/api/*` and root | Unmodified by the plug |

Preflight responses set `Access-Control-Allow-Origin: *`, allow `GET`, `HEAD`, and `OPTIONS`, permit only the `Content-Type` header, and cache preflight for one day. Other HTTP methods continue through the router unchanged.

### Why the Allowlist Is Fixed

A broad `*` allowlist combined with POST or PATCH methods would risk enabling browser scripts from arbitrary origins to call mutation endpoints. Restricting the plugin to static discovery assets ensures that:

- The browser can load deterministic agent manifest files.
- Network descriptors are discoverable by multiple origins.
- Preflight traffic stays cheap and self-contained.
- Mutation routes remain governed by the router, parser, domain policies, field policies, and business validations instead of relying on CORS.

Because `AgenticCors` does not apply authentication or CSRF logic, operators deploying behind a reverse proxy should additionally validate `Origin` or implement per-origin policy enforcement there.

```mermaid
flowchart TD
  Request["HTTP Request"] --> CheckPath{"Is Path a Known Agent Asset?"}
  CheckPath -- "No" --> Passthrough["Pass Through Endpoint Pipeline"]
  CheckPath -- "Yes" --> AddHeaders["Add Permissive Origin Header"]
  AddHeaders --> Method{"Is Method OPTIONS?"}
  Method -- "Yes" --> Preflight["Reply 204 With Allowed Methods, Headers, and Max-Age"]
  Method -- "No" --> NextHandler["Continue Through Router"]
  Preflight --> Response["Response Without Further Processing"]
  NextHandler --> Response
```

**Diagram sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

**Section sources**
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)
- [lib/ash_desk_web/endpoint.ex:1-67](file://lib/ash_desk_web/endpoint.ex#L1-L67)

## Transport, Content Policy, and Script Trust

### Transport Layer Security

Production configuration sets HTTPS scheme and force-SSL behavior. `config/runtime.exs` configures the endpoint URL with port `443` and scheme `https`, and `config/prod.exs` enables HSTS and redirects insecure requests except for documented exceptions. The generated SSL certificate configuration block remains commented because deployment expects certificate management outside the repository—typically via DNS validation, a load balancer, or a managed certificate provider.

Recommended requirements:

- Always terminate TLS at a trusted ingress or application binding.
- Keep HSTS enabled in production.
- Use strong cipher suites and modern TLS protocol versions.
- Validate upstream connections from load balancers and CDNs.
- Pin certificate authority expectations if browsers will load backend-derived or third-party agent scripts.
- Ensure every internal agent-to-service call uses mTLS when shared hosts are involved.

### Content Security Policy Needs for the Bridge

Asset-driven execution increases script trust assumptions. The universal bridge and generated runtime scripts introduce higher content injection risk than ordinary page HTML. Appropriate CSP guidance:

- Explicitly whitelist only necessary agent asset origins and digested runtime paths.
- Disable inline evaluation unless absolutely necessary.
- If injected tool outputs must render markup, use a controlled serializer and sanitize values.
- Bind dynamic scripts to strict hashes or nonces generated server-side.
- Separate browsing contexts for untrusted agent assets where feasible.
- Monitor violation reports during rollout rather than adopting an immediately permissive policy.

### Trusted Types for Injected Scripts

When the runtime executes generated functions or constructs DOM nodes from JSON results, consider enabling Trusted Types with a narrow policy that permits only verified templates or framework-rendered output. This prevents attacker-controlled strings from becoming executable scripts and reduces the risk of XSS originating in negotiated offer details, facility descriptions, or bridge transport payloads.

**Section Sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [config/prod.exs:1-32](file://config/prod.exs#L1-L32)

## Threat Model

The following table summarizes representative threats, their likely impact, mitigation, and residual risk.

| Threat | Impact | Mitigation | Residual Risk |
|---|---|---|---|
| Spoofed caller fingerprint | Bypasses per-call deduplication; allows repeated probing with rotated identities | Canonicalize fingerprint, enforce length, require non-blank input, and keep duplicate-offer constraints | Callers can create many distinct fingerprints; edge IP or session throttling is implemented separately |
| Per-IP budget exhaustion | Denies legitimate agents sharing an address | ETS-backed fixed-window counter with atomic increments, configurable limit and window, safe retry-after, and fail-open fallback during owner restart | Multiple clients behind one NAT or CDN can exhaust one IP; clustered deployments maintain independent counts per node |
| Forwarded-header injection | Allows a client to claim another client's rate budget | Parse a single `x-forwarded-for` binary of at most 1024 bytes, use only its first parsed hop, and fall back to `remote_ip` on any error | A proxy that forwards client-supplied headers literally permits full spoofing; sanitize at the terminating boundary |
| Probe-bypass attempt | Higher-than-intended probing against pricing rules | Advisory lock, conditional insert with windowed probe count, provisioning as rejected first, releasing probe flag only when outcome meets the public quote | A carefully timed distributed client may exploit slow failures or retries before final outcome is written |
| Timing side channel in offer evaluation | Budget comparison differences reveal floor hints | Normalize request processing, avoid branching on `min_acceptable_rate`, and return uniform rejection responses | Constant-time comparison at the arithmetic layer does not guarantee equal latency |
| Replay of expired booking confirmation | Revives a booking past expiry | Transition guard rejects expired timestamps; Oban expiration worker moves pending bookings to expired | Clock skew, clock reversion, or worker delays leave a narrow window |
| Secret leakage into logs or assets | Exposure of credentials, signing material, or customer identifiers | Runtime-only environment secret loading; static scan checks for forbidden identifiers | Manual review is still required for generated bundles and secondary telemetry services |
| Browser misuse of public endpoints | Arbitrary cross-origin loads of static assets | Narrow allowlist for `AgenticCors` | Mutation safety depends on router and domain policies, not CORS |
| Overlapping bookings despite concurrency controls | Double-booking of a facility slot | PostgreSQL exclusion constraint over facility ID and time range | Invalid concurrent states created before constraint enforcement should trigger rollback monitoring |
| Negative or zero rate-limit configuration | Crash or unintended unlimited requests | `parse_positive_int` helper rejects bad inputs and returns configured defaults | Misconfiguration propagates silently as a larger default; verify deployment variables at startup |
| Stale ETS buckets growing memory | Gradual increase under continuous traffic | Periodic pruning removes buckets older than the current window | A sudden window change or unusual configuration can delay cleanup until the next scheduled prune |
| Distributed rate-limit evasion | Cross-node clients coordinate to exceed the effective limit | Per-node ETS counting keeps each process honest | Global protection requires coordination at the gateway or a shared backend |
| Denial-of-service through unmatched requests | CPU wasted decoding path segments | Decoding short-circuits on errors and compares only a small constant-sized segment list | Very long request paths still incur decoding cost before the fast-fail branch; bound request line length upstream |

**Section Sources**
- [lib/ash_desk/negotiation_rate_limit.ex:1-115](file://lib/ash_desk/negotiation_rate_limit.ex#L1-L115)
- [lib/ash_desk_web/plugs/negotiation_rate_limit.ex:1-148](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L148)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)
- [lib/ash_desk/booking_domain/booking.ex:1-288](file://lib/ash_desk/booking_domain/booking.ex#L1-L288)
- [lib/ash_desk/booking_domain/facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [lib/ash_desk_web/plugs/agentic_cors.ex:1-61](file://lib/ash_desk_web/plugs/agentic_cors.ex#L1-L61)

## Operational Guidance

### Auditing Focus Areas

- Review recent `negotiation_offers` rows for spikes in `counts_as_probe = true`.
- Investigate clusters of `rejected` outcomes sharing the same normalized fingerprint and facility.
- Monitor failed unique-offer-attempt conflicts as potential duplicate-submission abuse.
- Inspect `Booking.status` transitions around expiry times for delayed Oban execution.
- Track response times by action and detect outlier latency spikes that might indicate timing-sensitive probing.
- Verify that `min_acceptable_rate` never appears in JSON:API serializers, error bodies, or generated OpenAPI models.
- Attach a telemetry subscriber to `[:ash_desk, :negotiation_rate_limit, :denied]` and chart denied-request volume by hour, route group, and gateway node.
- Alert on `DENIED` rate increases that coincide with `POSSIBLY_DENY` offer outcomes rather than genuine demand growth.
- Compare denied totals across nodes when horizontal scaling is enabled; divergent trends suggest uneven client distribution or `x-forwarded-for` misrouting.

### Logging Hygiene

Do not log:

- Raw `caller_fingerprint` values.
- Full `x-forwarded-for` chains.
- Full `DATABASE_URL`.
- `SECRET_KEY_BASE` or derived secrets.
- Request bodies submitted to `/api/negotiations`.
- Internal negotiation outcomes tied to a customer fingerprint.
- Certificate private keys, PEM contents, or token payloads.
- High-cardinality `Retry-After` measurements beyond aggregated counters.

Prefer logging:

- Anonymized metrics per facility, success ratio, and rejected count.
- Timeouts and transient errors without payload inspection.
- Fingerprint hashes only when strictly needed for debugging collisions.
- Structural logs with correlation IDs unrelated to caller identity.
- Telemetry-denied summaries rather than individual denial records.
- Deployment warnings when `NEGOTIATION_RATE_LIMIT` or `NEGOTIATION_RATE_LIMIT_WINDOW_MS` fail to parse so operators can correct configuration before scaling.

### Rotating Credentials

Follow a predictable rotation sequence:

1. Generate new `SECRET_KEY_BASE` and new database credentials.
2. Distribute new secrets through secure runtime channels.
3. Start a second application instance configured with the new values.
4. Switch traffic to the new instance.
5. Verify that all endpoints respond normally and errors remain generic.
6. Stop the old instance and archive credentials securely.
7. Delete or expire the old database user after confirming no surviving signed sessions or keyset usage depend on them.
8. Update deployment scripts and secret managers.
9. Change the negotiated rate-limit constants independently when testing a new threshold, then redeploy the production value only after validating denials.

Rotation must include both the Phoenix secret and the Ecto connection credential, since `config/runtime.exs` consumes them separately. Rate-limit changes should be rolled out by increasing the window gradually and observing `negotiation_rate_limit.denied` before lowering the window again.

**Section Sources**
- [config/runtime.exs:1-168](file://config/runtime.exs#L1-L168)
- [lib/ash_desk/negotiation_rate_limit.ex:1-115](file://lib/ash_desk/negotiation_rate_limit.ex#L1-L115)
- [lib/ash_desk_web/plugs/negotiation_rate_limit.ex:1-148](file://lib/ash_desk_web/plugs/negotiation_rate_limit.ex#L1-L148)
- [lib/ash_desk/booking_domain/negotiation_offer.ex:1-618](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L1-L618)

## Conclusion

AshDesk separates public discovery from sensitive domain logic using layered safeguards. Field policies protect pricing floors and caller fingerprints. Domain authorizers define per-action and wildcard behavior. Public routes expose only safe projections. Atomic locks and database constraints prevent most concurrency abuses. Dynamic secrets stay out of version control, and the CORS plug is intentionally limited to static agent assets.

A dedicated per-IP fixed-window rate limiter adds a predictable request ceiling for `POST /api/negotiations`. It applies before request parsing, derives its bucket key from server-observed client IP, counts requests atomically in an in-memory ETS table, returns safe 429 JSON with `Retry-After`, and emits telemetry only on denial. Configuration falls back safely to ten requests per sixty-second window unless production overrides it through `NEGOTIATION_RATE_LIMIT` or `NEGOTIATION_RATE_LIMIT_WINDOW_MS`.

The largest remaining exposure comes from treating the caller fingerprint as a purely cosmetic identifier, from assuming the per-IP budget is globally authoritative across nodes, and from trusting `x-forwarded-for` at proxies that do not sanitize it. Operators should deploy TLS with HSTS, restrict CORS at the gateway, monitor negotiation-rate-limit denials alongside offer outcomes, filter sensitive values from logs, and rotate credentials whenever a leak is suspected.