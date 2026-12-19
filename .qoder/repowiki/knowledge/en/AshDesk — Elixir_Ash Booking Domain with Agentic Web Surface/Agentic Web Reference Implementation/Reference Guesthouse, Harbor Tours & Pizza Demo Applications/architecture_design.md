Three independent demo themes, each shipped twice: a vanilla HTML/CSS/JS site (`guesthouse`, `harbor_tours`, `marrow_point_pizza`) and an agentified copy (`*_agentified`) augmented with the Cruse runtime engine under `runtime/`. Key structural patterns per agentified theme:

- `index.html` is the page entry; it loads `site.js` and `bridge/action-bridge.html`.
- `site.js` / `site-actions.js` wire up the existing JS (app, booking/trip pages) to the Cruse action layer via `Cruse.initialize` + `SiteActions.registerActions()`.
- `.well-known/nsdeploy.json` declares the agent host/path so other agents can link to it (e.g. `localhost:8081/tidewhistle_guesthouse`).
- `agent-manifest.json` / `agent-mcp.json` declare the published actions and MCP tools for the agent.
- `*.hocon` (e.g. `tidewhistle_guesthouse.hoCON`) and `*.network.json` describe the AI policy graph and model connections consumed by `runtime/hocon.js` and `runtime/openrouter-connect.js` / `otari-connect.js`.
- `bridge/` holds sandboxed dialog windows (`booking-window.js`, `cancel-window.js`, `order-window.js`, `saved-trips.js`) plus `bridge-actions.js` which registers DOM-event-driven actions exposed to the LLM.
- `chat-follow.js` drives the conversational UI on top of `runtime/ui.js`, `engine.js`, `kernel.js`, `runner.js`.
- `runtime/runtime/` is copied from the sibling package `ash_desk/static/runtime`; each demo reuses the same generated files under `runtime/generated/graph.gen.mjs`, `sly_data.gen.mjs`, `validation.gen.mjs` plus the shared worker/sandbox/providers pipeline (`sandbox.js`, `llm.js`, `mcp.js`, `byok.js`, etc.).
- `tests/` contain node-side harnesses (`scripted_model.mjs`, `stubs_*`) exercising `agentified.test.mjs` against each theme's bridge/site actions.

Dependency direction: page → site.js → SiteActions/Cruse → runtime/* → HOCON config + LLM providers; bridge windows communicate back through `action-transport.js` over the `<iframe>` boundary.