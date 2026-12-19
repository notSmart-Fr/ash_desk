// Node harness that exercises priv/static/universal-bridge.js against the real
// priv/static/actions.js module with stubbed fetch, localStorage, Cognizant
// registry shapes and navigator.modelContext (WebMCP) shapes.

import assert from "node:assert/strict";
import fs from "node:fs";

let checks = 0;

function ok(condition, message) {
  checks += 1;
  assert.ok(condition, message);
}

function eq(actual, expected, message) {
  checks += 1;
  assert.deepEqual(actual, expected, message);
}

function jsonResponse(status, payload) {
  return {
    status,
    ok: status >= 200 && status < 300,
    async json() {
      return payload;
    },
  };
}

const manifestUrl = new URL(
  "../../priv/static/agent-manifest.json",
  import.meta.url,
).href;
const manifest = JSON.parse(
  fs.readFileSync(
    new URL("../../priv/static/agent-manifest.json", import.meta.url),
    "utf8",
  ),
);

const facility = {
  id: "11111111-1111-4111-8111-111111111111",
  type: "facility",
  attributes: {
    name: "Amber Studio",
    category: "Studio",
    required_tier: "standard",
    capacity: 8,
    listed_hourly_rate: "120.00",
    cancellation_policy: "flexible_24h",
    cancellation_premium: "0.25",
  },
};

function manifestFetch(expectedUrl) {
  let calls = 0;
  const fetchImpl = async (url) => {
    calls += 1;
    eq(url, expectedUrl, "manifest fetch URL");
    return {
      ok: true,
      status: 200,
      async json() {
        return manifest;
      },
    };
  };
  fetchImpl.count = () => calls;
  return fetchImpl;
}

async function main() {
  const { registerUniversalBridge, initUniversalBridge } = await import(
    new URL("../../priv/static/universal-bridge.js", import.meta.url).href
  );

  ok(
    typeof registerUniversalBridge === "function",
    "registerUniversalBridge is exported",
  );
  ok(typeof initUniversalBridge === "function", "initUniversalBridge is exported");

  const actionCalls = [];
  let actionRoutes = {};
  globalThis.fetch = async (url, options = {}) => {
    const call = {
      url: String(url),
      method: (options.method || "GET").toUpperCase(),
      headers: options.headers || {},
      body: options.body,
    };
    actionCalls.push(call);
    const key = `${call.method} ${call.url}`;
    const handler = actionRoutes[key];
    assert.ok(handler, `Unexpected action fetch call: ${key}`);
    return handler(call);
  };

  const storage = new Map();
  globalThis.localStorage = {
    getItem: (key) => (storage.has(key) ? storage.get(key) : null),
    setItem: (key, value) => storage.set(key, String(value)),
    removeItem: (key) => storage.delete(key),
    clear: () => storage.clear(),
  };

  // --- Cognizant boot-style wrapper + WebMCP registerTool shape -------------
  const registered = [];
  const runtimeRegistry = {
    register(definition) {
      registered.push(definition);
    },
  };
  const webMcpTools = [];
  let modelContextCalls = 0;
  const modelContext = {
    async registerTool(tool) {
      modelContextCalls += 1;
      webMcpTools.push(tool);
    },
  };

  const confirmRequests = [];
  const manifestFetchImpl = manifestFetch(manifestUrl);

  const result = await registerUniversalBridge({
    manifestUrl,
    fetch: manifestFetchImpl,
    runtimeRegistry,
    modelContext,
    confirm: async (request) => {
      confirmRequests.push(request);
      return true;
    },
    requestIdPrefix: "harness-bridge",
  });

  eq(manifestFetchImpl.count(), 1, "manifest is fetched once");
  ok(result.manifestUrl === manifestUrl, "result exposes the manifest URL");
  ok(
    result.moduleUrl === new URL("./actions.js", manifestUrl).href,
    "actions module URL resolves relative to the manifest",
  );
  eq(result.runtime, { status: "registered", via: "registry", count: 5 }, "runtime result");
  eq(
    result.modelContext,
    { status: "registered", via: "registerTool", count: 5 },
    "WebMCP result",
  );
  eq(modelContextCalls, 5, "registerTool is called once per action");

  const expectedNames = manifest.actions.agentTools;
  eq(
    registered.map((definition) => definition.name),
    expectedNames,
    "Cognizant registry receives tools in manifest order",
  );
  eq(
    webMcpTools.map((tool) => tool.name),
    expectedNames,
    "WebMCP receives tools in manifest order",
  );
  ok(
    result.tools.map((tool) => tool.name).join(",") === expectedNames.join(","),
    "result tools follow manifest order",
  );

  for (const definition of registered) {
    eq(
      Object.keys(definition).sort(),
      ["description", "effect", "execute", "inputSchema", "name"],
      `${definition.name} runtime definition keys`,
    );
    ok(typeof definition.execute === "function", `${definition.name} has execute`);
  }

  for (const tool of webMcpTools) {
    ok(tool.effect === "read" || tool.effect === "irreversible", `${tool.name} effect`);
    ok(typeof tool.irreversible === "boolean", `${tool.name} irreversible flag`);
    eq(
      tool.annotations.readOnlyHint,
      tool.effect === "read",
      `${tool.name} readOnlyHint mirrors effect`,
    );
    eq(
      tool.annotations.destructiveHint,
      tool.irreversible === true,
      `${tool.name} destructiveHint mirrors irreversible`,
    );
  }

  const byName = new Map(registered.map((definition) => [definition.name, definition]));
  const webByName = new Map(webMcpTools.map((tool) => [tool.name, tool]));

  // --- Reads execute directly and do not ask for confirmation --------------
  actionRoutes = {
    "GET /api/facilities": () => jsonResponse(200, { data: [facility] }),
  };
  actionCalls.length = 0;
  const search = await byName.get("search_facilities").execute({ q: "studio" });
  eq(search.ok, true, "search_facilities runs through the bridge");
  eq(search.facilities.length, 1, "search_facilities filters results");
  eq(search.facilities[0].id, facility.id, "search_facilities returns the facility");
  eq(confirmRequests.length, 0, "read action does not request confirmation");

  actionRoutes = {
    "GET /api/bookings/book-1/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-1",
          type: "booking",
          attributes: { status: "pending", expires_at: "2099-01-01T00:00:00Z" },
        },
      }),
  };
  actionCalls.length = 0;
  const status = await webByName.get("booking_status").execute({ booking_id: "book-1" });
  eq(
    status,
    {
      ok: true,
      booking_id: "book-1",
      status: "pending",
      expires_at: "2099-01-01T00:00:00Z",
    },
    "booking_status runs through the WebMCP execute",
  );

  // --- Irreversible actions require confirmation ---------------------------
  const submitArgs = {
    facility_id: facility.id,
    start_time: "2099-06-01T10:00:00Z",
    hours: 2,
    max_budget: 200,
    include_flexible_cancellation: false,
  };

  actionRoutes = {
    "GET /api/facilities": () => jsonResponse(200, { data: [facility] }),
    "POST /api/negotiations": () =>
      jsonResponse(201, {
        status: "agreed",
        agreed_rate: "100.00",
        agreed_rate_unit: "hourly",
        hours: 2,
        total_price: "200.00",
        cancellation_policy: "non_refundable",
        expires_at: "2099-06-01T10:10:00Z",
        booking_id: "book-agreed",
        status_url: "/api/bookings/book-agreed/status",
      }),
  };

  actionCalls.length = 0;
  confirmRequests.length = 0;
  const declined = await registerUniversalBridge({
    manifestUrl,
    fetch: manifestFetch(manifestUrl),
    modelContext: { async registerTool() {} },
    confirm: async (request) => {
      confirmRequests.push(request);
      return false;
    },
  });
  const declinedTool = declined.tools.find((tool) => tool.name === "submit_offer");
  actionCalls.length = 0;
  const declinedResult = await declinedTool.execute(submitArgs);
  eq(
    declinedResult,
    { ok: false, reason: "not_confirmed" },
    "irreversible action refuses when confirmation is declined",
  );
  eq(actionCalls.length, 0, "declined confirmation does not call the site APIs");
  eq(confirmRequests.length, 1, "confirmation receives one request");
  eq(confirmRequests[0].name, "submit_offer", "confirmation request names the action");
  eq(confirmRequests[0].irreversible, true, "confirmation request marks irreversible");
  eq(confirmRequests[0].effect, "irreversible", "confirmation request carries effect");
  ok(
    confirmRequests[0].message.includes("submit_offer"),
    "confirmation message names the action",
  );

  actionCalls.length = 0;
  confirmRequests.length = 0;
  const accepted = await webByName.get("submit_offer").execute(submitArgs);
  eq(accepted.ok, true, "irreversible action runs after confirmation");
  eq(accepted.status, "agreed", "irreversible action returns the agreed result");
  eq(confirmRequests.length, 1, "confirmation requested once for the accepted offer");
  eq(confirmRequests[0].arguments, submitArgs, "confirmation receives the arguments");
  eq(
    actionCalls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/facilities", "POST /api/negotiations"],
    "confirmed submit_offer keeps read-before-write behavior",
  );

  // --- No confirmation mechanism means irreversible actions refuse ---------
  actionCalls.length = 0;
  const noConfirm = await registerUniversalBridge({
    manifestUrl,
    fetch: manifestFetch(manifestUrl),
    modelContext: { async registerTool() {} },
  });
  const cancelTool = noConfirm.tools.find((tool) => tool.name === "cancel_booking");
  const unavailable = await cancelTool.execute({ booking_id: "book-1" });
  eq(
    unavailable,
    { ok: false, reason: "confirmation_unavailable" },
    "irreversible action refuses when no confirmation mechanism exists",
  );
  eq(actionCalls.length, 0, "confirmation-unavailable refusal calls no APIs");

  // --- ActionRegistry-style registry + WebMCP provideContext shape ---------
  const scoped = [];
  const scopedRegistry = {
    register(scope, definition) {
      scoped.push({ scope, definition });
    },
  };
  let providedContext = null;
  const provideContextModel = {
    async provideContext(context) {
      providedContext = context;
    },
  };

  const provided = await registerUniversalBridge({
    manifestUrl,
    fetch: manifestFetch(manifestUrl),
    runtimeRegistry: scopedRegistry,
    modelContext: provideContextModel,
  });

  eq(scoped.length, 5, "scoped registry receives every action");
  eq(
    provided.runtime,
    { status: "registered", via: "registry-inferred-scope", count: 5 },
    "scoped registry result",
  );
  eq(
    scoped[0].scope,
    { base: new URL(".", manifestUrl).href, network: "ash_desk" },
    "inferred action scope matches manifest location and network",
  );
  ok(
    scoped.every(({ definition }) => typeof definition.execute === "function"),
    "scoped registry definitions are executable",
  );
  eq(
    provided.modelContext,
    { status: "registered", via: "provideContext", count: 5 },
    "provideContext result",
  );
  ok(providedContext && Array.isArray(providedContext.tools), "provideContext gets tools");
  eq(
    providedContext.tools.map((tool) => tool.name),
    expectedNames,
    "provideContext tools match manifest order",
  );

  // Explicit runtimeScope is honored.
  const explicitScoped = [];
  const explicitRegistry = {
    register(scope, definition) {
      explicitScoped.push({ scope, definition });
    },
  };
  const explicitResult = await registerUniversalBridge({
    manifestUrl,
    fetch: manifestFetch(manifestUrl),
    runtimeRegistry: explicitRegistry,
    runtimeScope: { base: "http://127.0.0.1:4000", network: "ash_desk" },
    modelContext: null,
  });
  eq(
    explicitResult.runtime,
    { status: "registered", via: "registry-scope", count: 5 },
    "explicit scope result",
  );
  eq(
    explicitScoped[0].scope,
    { base: "http://127.0.0.1:4000", network: "ash_desk" },
    "explicit scope is passed through",
  );
  eq(
    explicitResult.modelContext,
    { status: "skipped", via: null, count: 0 },
    "missing modelContext is skipped",
  );

  // --- Missing hosts are skipped defensively -------------------------------
  const skipped = await registerUniversalBridge({
    manifestUrl,
    fetch: manifestFetch(manifestUrl),
    modelContext: null,
  });
  eq(
    skipped.runtime,
    { status: "skipped", via: null, count: 0 },
    "missing Cognizant runtime is skipped",
  );
  eq(
    skipped.modelContext,
    { status: "skipped", via: null, count: 0 },
    "missing WebMCP is skipped",
  );
  eq(skipped.tools.length, 5, "tools are still collected when hosts are missing");

  // --- Preloaded manifest skips fetch --------------------------------------
  let preloadedFetchCalls = 0;
  const preloaded = await registerUniversalBridge({
    manifestUrl,
    manifest,
    fetch: async () => {
      preloadedFetchCalls += 1;
      throw new Error("manifest fetch should not run when manifest is supplied");
    },
    runtimeRegistry: { register() {} },
    modelContext: null,
  });
  eq(preloadedFetchCalls, 0, "preloaded manifest avoids fetch");
  eq(preloaded.tools.length, 5, "preloaded manifest still loads actions");

  // --- initUniversalBridge alias works -------------------------------------
  const initialized = await initUniversalBridge({
    manifestUrl,
    fetch: manifestFetch(manifestUrl),
    modelContext: { async registerTool() {} },
  });
  eq(initialized.tools.length, 5, "initUniversalBridge returns the same result shape");

  console.log(`UNIVERSAL_BRIDGE_OK ${checks} checks`);
}

try {
  await main();
} catch (error) {
  console.error(
    `UNIVERSAL_BRIDGE_FAIL: ${error && error.stack ? error.stack : error}`,
  );
  process.exit(1);
}
