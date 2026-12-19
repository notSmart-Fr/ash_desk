# **Open Agentic Web Challenge — Architecture & Tech Stack Blueprint**

**Status:** Living Source of Truth (v1.3)  
**Target Competition:** Open Agentic Web Challenge (Submission Deadline: January 11, 2027, 16:00 UTC \| Winners Announced: Davos, January 2027\)  
Core Stack: Elixir \+ Ash Framework \+ Phoenix LiveView \+ Neon Postgres \+ Oban \+ Universal Agentic Web Surface

# **1\. Strategic Vision & Dual Deliverable**

We are building a real-world, database-backed Open Agentic Website paired with a reusable Elixir/Ash developer tool so we maximize both Technological Implementation and **Potential Impact** scores on a weekend-only schedule:

1. **The Live Web App (e.g., *AshDesk*):** A policy-driven studio/resource booking & negotiation hub where human visitors and external AI agents can discover resources, query live availability, negotiate pricing through a deterministic Arbiter, and book slots with real-time Phoenix LiveView updates.  
2. **The Open-Source Multiplier (`mix ash_agentic_web.gen` & `universal-bridge.js`):** Releasing both `mix ash_agentic_web.gen` (a Mix generator that introspects Ash Domains and Resources—`Ash.Domain.Info` / `Ash.Resource.Info`—to compile manifests, network topologies, and action bindings) AND `universal-bridge.js` (a standalone, framework-agnostic JS library that turns any web page into an agent that other agents can talk to), maximizing Devpost Potential Impact scores.

# **2\. Unified 5-Layer Architecture ("Universal Agentic Surface")**

| Layer | Technology Choice | Role & Responsibility | How It Connects to the Agentic Web |
| :---- | :---- | :---- | :---- |
| **1\. Domain, Truth & Deterministic Arbiter** | **Elixir \+ Ash Framework \+ `AshStateMachine` \+ `AshJsonApi`** | Single source of truth for resources (`Facility`, `Booking`, `Negotiation`), authorization policies, state lifecycles (`:pending` → `:confirmed` → `:cancelled`), and pricing rules. | Enforces private seller pricing floors (`min_acceptable_rate`) and anti-probing rules deterministically in Elixir so public LLM prompts never leak business secrets. |
| **2\. Background Jobs & State Expirations** | **Neon Postgres (Free Tier) \+ `AshOban`** | Persistent relational storage and scheduled background job execution. | Automatically expires unconfirmed `:pending` bookings after a timeout window and releases slots back to inventory; configured with `Oban.Notifiers.PG` and gentle polling intervals (`30_000`–`60_000` ms) to preserve Neon free-tier compute hours. |
| **3\. Hypermedia UI & Local Actuation** | **Phoenix LiveView \+ Native HTML Forms \+ `@ui-sdk/web` (Optional)** | Server-driven HTML over WebSockets with live PubSub updates whenever a human or agent mutates state. | Uses declarative HTML form annotations (`toolname="..."`) and/or `@ui-sdk/web` Agent Bridge (`snapshot()`, `act()`) so browser agents can inspect and populate forms visually without brittle DOM scraping. |
| **4\. Semantic Discovery & Read Layer** | **Phoenix Controller (`/.well-known/search`, `/.well-known/agent-facts.json` & `/llms.txt`)** | Lightweight HTTP GET endpoints returning clean, scored Markdown summaries of facilities, rules, open slots, and `cancellation_policy` / `cancellation_premium` trade-offs so visiting agents can compare options before negotiating. | Implements `/.well-known/search` (Cloudflare Search for Agents), `/.well-known/agent-facts.json` (NANDA Index Agent Facts Card for agent identity/capability resolution), and `llms.txt` directly from Ash `:read` actions so crawlers and agents retrieve structured data with zero HTML scraping. |
| **5\. Multi-Agent Runtime & Universal Bridge** | **Cognizant `runtime/` \+ Chrome WebMCP \+ `universal-bridge.js`** | Client-side execution in the visitor's browser with Bring-Your-Own-Key (BYOK) LLM settings and mandatory user confirmation dialogs. | One standalone `universal-bridge.js` adapter (decoupled from Phoenix) reads our Ash-generated `agent-manifest.json` and registers tools into **both** Cognizant's browser runtime (`front_man` \+ specialist agents) and Chrome's native `navigator.modelContext` (WebMCP). The `.network.json` configuration maintains native Neuro SAN multi-agent network compatibility. |

# **3\. Core Ash Domain & Deterministic Arbiter Design**

## **Core Resources**

* **`Facility` (or `BookableResource`):**  
  * Public attributes: `name`, `category`, `listed_hourly_rate`, `capacity`, `required_tier`, `cancellation_policy` (`:non_refundable` vs. `:flexible_24h`), and `cancellation_premium` so agents can compare multi-attribute trade-offs beyond pure price.  
  * Private attribute (protected by Ash Policy): `min_acceptable_rate` (never serialized in public JSON APIs or manifests).  
* **`Booking` (`AshStateMachine`):**  
  * States & Attributes: `:pending` → `:confirmed` → `:cancelled` / `:expired`; includes `expires_at` timestamp and exposes a public read action (`GET /api/bookings/:id/status`) returning `status` (`:pending` \| `:confirmed` \| `:cancelled` \| `:expired`) and `expires_at` so external receiving agents can verify offer expiration and human approval state.  
  * Validations: Prevents overlapping time slots atomically at the persistence layer via PostgreSQL Exclusion Constraints (`EXCLUDE USING gist`) alongside Ash validations, eliminating concurrent booking race windows without heavy model-checking overhead, and enforces `required_tier` policies.  
  * `AshOban` Trigger: Enqueues an expiration check 10 minutes after creation if still `:pending`.  
* **`NegotiationOffer` (Deterministic Arbiter):**  
  * Action: `submit_offer(facility_id, start_time, hours, max_budget, caller_fingerprint, include_flexible_cancellation \\ false)`.  
  * Anti-Probing Validation: Blocks repeated offers from the same `caller_fingerprint` for identical slot parameters so visiting agents cannot binary-search the hidden price floor.  
  * Settlement Logic: Deterministically computes multi-attribute trade-off quotes (standard non-refundable vs. flexible cancellation rate) and evaluates `max_budget >= effective_min_rate` without LLM involvement, creating a `:pending` booking at the agreed rate and returning `{status: :agreed, agreed_rate: ..., cancellation_policy: ..., expires_at: ..., status_url: ...}` for final human approval in the browser runtime.

# **4\. Ash-to-Agentic-Web Schema Compiler (`mix ash_agentic_web.gen`)**

Instead of hand-maintaining JSON configurations, our Mix task introspects compiled Ash modules and writes static assets into priv/static/ (served with Access-Control-Allow-Origin: \* CORS headers):

1. **`priv/static/agent-manifest.json`:**  
   * Maps `Ash.Domain.Info.resources/1` and `Ash.Resource.Info.public_actions/1` into `actions.agentTools` with JSON Schema parameter definitions derived from Ash arguments and attributes, exposing `booking_status` (`GET /api/bookings/:id/status`) as a safe `:read` tool for external status polling.  
   * Automatically flags `:create`, `:update`, and `:destroy` actions with `"irreversible": true` so the browser runtime enforces human confirmation before execution.  
2. **`priv/static/ash_desk.network.json`:**  
   * Compiles a multi-agent topology: a `front_man` coordinator agent routed to specialist sub-agents (one per Ash Resource, e.g., `facility_specialist`, `booking_specialist`, `arbiter_specialist`), pulling tool descriptions directly from Ash action `description` strings.  
3. **`priv/static/links.json`:**  
   * Declares peer Open Agentic Websites so our site can participate in cross-site agent-to-agent workflows.  
4. **`priv/static/actions.js` & `universal-bridge.js`:**  
   * Maps generated tool calls to our Phoenix `AshJsonApi` endpoints (including safe `GET /api/bookings/:id/status` polling, `GET /api/...`, `POST /api/...`) with read-before-write safety checks and registers tools onto `window.navigator.modelContext` when WebMCP is available. `universal-bridge.js` is packaged as a zero-dependency, standalone JS library usable on any static or dynamic website.  
5. **`priv/static/.well-known/agent-facts.json`:**  
   * Generates a NANDA Index Agent Facts Card from Ash Domain metadata, endpoint URLs, and public capability summaries for MIT NANDA Index discovery and identity resolution.

# **5\. Zero-Cost (\$0/mo) Production Deployment Stack**

| Component | Provider & Tier | Configuration Notes |
| :---- | :---- | :---- |
| **Application Server** | **Render Free Web Service (\$0/mo)** | Native Elixir/Phoenix build from GitHub; 750 free hours/month; document the \~45s cold start on Devpost. |
| **Database** | **Neon Free Postgres (\$0/mo)** | 1 GB storage, 100 compute-hours/month, no expiration (unlike Render's 30-day Postgres). Use `Oban.Notifiers.PG` and `poll_interval: 45_000` so Oban lets Neon scale to zero when idle. |
| **LLM Inference** | **BYOK (Visitor Browser) \+ Free Gemini/OpenRouter Key (Dev)** | Visitors enter their own API key in the browser runtime widget; server inference cost is \$0. **6\. Software Factory Verification & Dev MCP Layer (Qoder Forge)** To deliver a resilient, vulnerability-free production system on an accelerated schedule, Qoder Forge operates in goal-driven "Software Factory Mode" governed by a strict 4-stage "Proof Before Done" gate (Discover → Constrain → Prove Programmatically → Prove Live): **Dev-Only MCP Introspection (`AshAi.Mcp.Dev` & `Tidewave.Mcp`):** Mounted exclusively in `Mix.env() == :dev` at `/ash_ai/mcp` and `/tidewave/mcp`. Qoder Forge uses these endpoints to introspect compiled Ash resource schemas (via `list_resources` and `get_resource_schema`) before generating code and verifies live execution (via `project_eval` and `execute_sql_query`) to prevent hallucinations of Ash 3.x DSLs. **Structural Domain Policy Meta-Tests (`DomainPolicyMetaTest`):** Maintains an exhaustive ExUnit meta-test suite iterating over `Ash.Domain.Info.resources(AshDesk.BookingDomain)` and `Ash.Policy.Info` to mathematically prove every resource enforces explicit policies, every write action is guarded, every state machine defines bounded transitions, and private attributes like `min_acceptable_rate` are never publicly exposed. **Mandatory CI Gates Before Accepting Forge Tasks:** Every Forge milestone must pass a triple-gate verification prior to sign-off: strict compilation (`mix compile --warnings-as-errors`), comprehensive automated testing (`mix test` executing `DomainPolicyMetaTest` and `Oban.Testing`), and live Tidewave evaluation asserting security policy boundaries (e.g., verifying `%Ash.Error.Forbidden{}` on unauthorized floor reads). |

# **7\. Weekend Execution Roadmap**

* **Weekend 1 — Core Ash Domain, Arbiter & LiveView:** Scaffold Phoenix \+ Ash \+ Neon Postgres \+ Oban; mount `AshAi.Mcp.Dev` and `Tidewave.Mcp` in `:dev`; configure PostgreSQL exclusion constraints (`EXCLUDE USING gist`) and establish `DomainPolicyMetaTest` from day one; implement `Facility`, `Booking` (`AshStateMachine`), and `NegotiationOffer` (Arbiter) with PubSub live schedule updates.  
* **Weekend 2 — Official Runtime & CORS Integration:** Drop `cognizant-ai-labs/agentic-web` `runtime/` into `priv/static/runtime/`; enable CORS headers on static JSON files; wire initial `agent-manifest.json`, `.network.json`, and `actions.js` by hand to verify end-to-end flow.  
* **Weekend 3 — Build `mix ash_agentic_web.gen` & Universal Bridge:** Replace hand-written JSON/JS with the Ash introspection generator; generate `/.well-known/agent-facts.json` (NANDA Agent Facts Card); add `GET /.well-known/search`; package `universal-bridge.js` as a standalone reusable JS library in the repo; run official conformance checks (`build_network.mjs --check`).  
* **Weekend 4 — Deploy, Peer-Link, Otari Feedback & Demo:** Deploy to Render \+ Neon; connect a peer site in `links.json`; log Otari test run (account email \+ 1–2 sentences UX/bug feedback for Devpost eligibility); record a \<2-minute human-narrated YouTube demo (0:00–0:25 schema compiler & NANDA card, 0:25–1:15 browser agent \+ WebMCP \+ deterministic Ash Arbiter negotiation, 1:15–1:45 cross-site discovery & open-source community tools).

