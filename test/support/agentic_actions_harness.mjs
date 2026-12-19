// Node harness that exercises priv/static/actions.js against the copied
// browser runtime with stubbed fetch and localStorage. Invoked by
// test/ash_desk_web/agentic_actions_test.exs via `node`.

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

const facilityOne = {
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

const facilityTwo = {
  id: "22222222-2222-4222-8222-222222222222",
  type: "facility",
  attributes: {
    name: "Birch Loft",
    category: "Loft",
    required_tier: "pro",
    capacity: 4,
    listed_hourly_rate: "80.00",
    cancellation_policy: "non_refundable",
    cancellation_premium: "0",
  },
};

function facilitiesResponse() {
  return jsonResponse(200, { data: [facilityOne, facilityTwo] });
}

function routeHandler(routes) {
  return async (call) => {
    const key = `${call.method} ${call.url}`;
    const handler = routes[key];
    assert.ok(handler, `Unexpected fetch call in harness: ${key}`);
    return handler(call);
  };
}

async function main() {
  const runtime = await import(
    new URL("../../priv/static/runtime/actions.js", import.meta.url).href
  );
  const site = await import(
    new URL("../../priv/static/actions.js", import.meta.url).href
  );
  const manifest = JSON.parse(
    fs.readFileSync(
      new URL("../../priv/static/agent-manifest.json", import.meta.url),
      "utf8",
    ),
  );

  // Stub the browser APIs the actions use.
  const calls = [];
  let fetchImpl = async () => {
    throw new Error("Unexpected fetch call");
  };

  globalThis.fetch = async (url, options = {}) => {
    const call = {
      url: String(url),
      method: (options.method || "GET").toUpperCase(),
      headers: options.headers || {},
      body: options.body,
    };
    calls.push(call);
    return fetchImpl(call);
  };

  const storage = new Map();
  globalThis.localStorage = {
    getItem: (key) => (storage.has(key) ? storage.get(key) : null),
    setItem: (key, value) => {
      storage.set(key, String(value));
    },
    removeItem: (key) => {
      storage.delete(key);
    },
    clear: () => {
      storage.clear();
    },
  };

  function resetCalls() {
    calls.length = 0;
  }

  // Registration and schema validation through the real runtime registry.
  ok(typeof site.registerActions === "function", "actions.js must export registerActions");

  const registry = new runtime.ActionRegistry();
  const scope = { base: "http://127.0.0.1:4000", network: "ash_desk" };
  await site.registerActions({
    register: (definition) => registry.register(scope, definition),
  });

  const catalog = registry.catalog(scope);
  const entries = new Map(
    [...registry.entries.values()].map((entry) => [entry.name, entry]),
  );

  eq(
    catalog.map((entry) => entry.name),
    manifest.actions.agentTools,
    "registered actions must equal manifest.actions.agentTools",
  );

  const expectedEffects = {
    search_facilities: "read",
    booking_status: "read",
    submit_offer: "irreversible",
    confirm_booking: "irreversible",
    cancel_booking: "irreversible",
  };

  for (const entry of catalog) {
    const toolMetadata = manifest.actions.toolMetadata[entry.name];
    ok(
      entry.effect === expectedEffects[entry.name],
      `effect mismatch for ${entry.name}: ${entry.effect}`,
    );
    ok(
      toolMetadata && toolMetadata.effect === entry.effect,
      `manifest effect mismatch for ${entry.name}`,
    );
    ok(
      toolMetadata && toolMetadata.irreversible === (entry.effect === "irreversible"),
      `manifest irreversible mismatch for ${entry.name}`,
    );

    runtime.checkSchema(entry.inputSchema);
    const schemaText = JSON.stringify(entry.inputSchema);
    ok(
      !schemaText.includes("caller_fingerprint"),
      `${entry.name} inputSchema must not contain caller_fingerprint`,
    );
    ok(
      !schemaText.includes("caller_finger_print"),
      `${entry.name} inputSchema must not contain caller_finger_print`,
    );
    ok(
      !schemaText.includes("min_acceptable_rate"),
      `${entry.name} inputSchema must not contain min_acceptable_rate`,
    );
  }

  async function run(name, args) {
    const entry = entries.get(name);
    ok(Boolean(entry), `action ${name} not registered`);
    runtime.validateData(entry.inputSchema, args, "arguments");
    return entry.execute(args, {
      requestId: "harness",
      signal: new AbortController().signal,
      slyData: {},
    });
  }

  async function expectReject(fn, message) {
    let threw = false;
    try {
      await fn();
    } catch (_error) {
      threw = true;
    }
    ok(threw, message);
  }

  // --- search_facilities -------------------------------------------------
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/facilities": () => facilitiesResponse(),
  });
  const filtered = await run("search_facilities", { q: "studio" });
  ok(filtered.ok === true, "search_facilities returns ok true");
  eq(filtered.facilities.length, 1, "search_facilities filters by name/category");
  eq(filtered.facilities[0].id, facilityOne.id, "search returns matching facility id");
  eq(
    filtered.facilities[0].listed_hourly_rate,
    "120.00",
    "search returns the public listed hourly rate",
  );
  ok(
    !JSON.stringify(filtered).includes("min_acceptable_rate"),
    "search result has no hidden field",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/facilities"],
    "search_facilities calls GET /api/facilities only",
  );

  resetCalls();
  const allFacilities = await run("search_facilities", {});
  eq(allFacilities.facilities.length, 2, "search_facilities without q returns all");

  // --- booking_status ----------------------------------------------------
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-status/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-status",
          type: "booking",
          attributes: { status: "pending", expires_at: "2099-01-01T00:00:00Z" },
        },
      }),
  });
  const statusResult = await run("booking_status", { booking_id: "book-status" });
  eq(
    statusResult,
    {
      ok: true,
      booking_id: "book-status",
      status: "pending",
      expires_at: "2099-01-01T00:00:00Z",
    },
    "booking_status returns the status fields",
  );

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/missing/status": () => jsonResponse(404, { errors: [] }),
  });
  const statusMissing = await run("booking_status", { booking_id: "missing" });
  eq(
    statusMissing,
    { ok: false, reason: "booking_not_found" },
    "booking_status returns booking_not_found on 404",
  );

  // --- submit_offer: agreed ----------------------------------------------
  const submitArgs = {
    facility_id: facilityOne.id,
    start_time: "2099-06-01T10:00:00Z",
    hours: 2,
    max_budget: 200,
    include_flexible_cancellation: false,
  };

  const agreedBody = {
    status: "agreed",
    agreed_rate: "100.00",
    agreed_rate_unit: "hourly",
    hours: 2,
    total_price: "200.00",
    cancellation_policy: "non_refundable",
    expires_at: "2099-06-01T10:10:00Z",
    booking_id: "book-agreed",
    status_url: "/api/bookings/book-agreed/status",
  };

  resetCalls();
  storage.clear();
  fetchImpl = routeHandler({
    "GET /api/facilities": () => facilitiesResponse(),
    "POST /api/negotiations": () => jsonResponse(201, agreedBody),
  });

  const agreed = await run("submit_offer", submitArgs);
  eq(agreed, { ok: true, ...agreedBody }, "submit_offer returns the agreed fields");

  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/facilities", "POST /api/negotiations"],
    "submit_offer reads facilities before posting",
  );

  const postCall = calls.find((call) => call.method === "POST");
  ok(
    postCall.headers["Content-Type"] === "application/vnd.api+json",
    "submit_offer POST uses the JSON:API content type",
  );
  ok(
    postCall.headers.Accept === "application/vnd.api+json",
    "submit_offer POST accepts JSON:API",
  );

  const offerData = JSON.parse(postCall.body).data;
  ok(
    Object.hasOwn(offerData, "caller_fingerprint"),
    "offer data must include the caller_fingerprint key",
  );
  ok(
    !Object.hasOwn(offerData, "caller_finger_print"),
    "offer data must not include the misspelled caller_finger_print key",
  );
  ok(
    typeof offerData.caller_fingerprint === "string" &&
      offerData.caller_fingerprint.length > 0,
    "offer caller id is a non-empty string",
  );
  eq(offerData.facility_id, facilityOne.id, "offer facility_id");
  eq(offerData.start_time, submitArgs.start_time, "offer start_time");
  eq(offerData.hours, 2, "offer hours");
  eq(offerData.max_budget, "200", "offer max_budget is sent as a decimal string");
  eq(
    offerData.include_flexible_cancellation,
    false,
    "offer include_flexible_cancellation",
  );
  eq(
    Object.keys(offerData).sort(),
    [
      "caller_fingerprint",
      "facility_id",
      "hours",
      "include_flexible_cancellation",
      "max_budget",
      "start_time",
    ],
    "offer data has exactly the server's required argument keys",
  );
  ok(
    [...storage.values()].includes(offerData.caller_fingerprint),
    "offer caller id is persisted in localStorage",
  );

  // The browser caller id is reused on the next offer.
  resetCalls();
  await run("submit_offer", { ...submitArgs, hours: 1, max_budget: 150 });
  const secondOfferData = JSON.parse(
    calls.find((call) => call.method === "POST").body,
  ).data;
  eq(
    secondOfferData.caller_fingerprint,
    offerData.caller_fingerprint,
    "caller id is reused across offer submissions",
  );

  // --- submit_offer: rejected --------------------------------------------
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/facilities": () => facilitiesResponse(),
    "POST /api/negotiations": () =>
      jsonResponse(201, {
        status: "rejected",
        reason: "budget_not_accepted",
        message: "The proposed budget was not accepted for this request.",
      }),
  });
  const rejected = await run("submit_offer", { ...submitArgs, max_budget: 50 });
  eq(
    rejected,
    {
      ok: false,
      status: "rejected",
      reason: "budget_not_accepted",
      message: "The proposed budget was not accepted for this request.",
    },
    "submit_offer returns ok false for a rejected offer",
  );

  // --- submit_offer: unknown facility never posts -------------------------
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/facilities": () => facilitiesResponse(),
  });
  const unknownFacility = await run("submit_offer", {
    ...submitArgs,
    facility_id: "missing-facility",
  });
  eq(
    unknownFacility,
    { ok: false, reason: "facility_not_found" },
    "submit_offer refuses an unknown facility",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/facilities"],
    "submit_offer does not POST when the facility does not exist",
  );

  // --- confirm_booking ---------------------------------------------------
  const futureIso = "2099-01-01T00:00:00Z";
  const pendingPayload = {
    data: {
      id: "book-confirm",
      type: "booking",
      attributes: { status: "pending", expires_at: futureIso },
    },
  };

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-confirm/status": () => jsonResponse(200, pendingPayload),
    "PATCH /api/bookings/book-confirm/confirm": () =>
      jsonResponse(200, {
        data: {
          id: "book-confirm",
          type: "booking",
          attributes: { status: "confirmed", expires_at: futureIso },
        },
      }),
  });
  const confirmed = await run("confirm_booking", { booking_id: "book-confirm" });
  eq(
    confirmed,
    {
      ok: true,
      booking_id: "book-confirm",
      status: "confirmed",
      expires_at: futureIso,
    },
    "confirm_booking returns the confirmed status",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    [
      "GET /api/bookings/book-confirm/status",
      "PATCH /api/bookings/book-confirm/confirm",
    ],
    "confirm_booking reads status before PATCH",
  );
  const confirmPatch = calls[1];
  ok(
    confirmPatch.headers["Content-Type"] === "application/vnd.api+json",
    "confirm PATCH uses the JSON:API content type",
  );
  const confirmBody = JSON.parse(confirmPatch.body);
  eq(confirmBody.data.type, "booking", "confirm PATCH data.type");
  eq(confirmBody.data.id, "book-confirm", "confirm PATCH data.id");
  eq(confirmBody.data.attributes, {}, "confirm PATCH attributes is empty");

  resetCalls();
  const pastIso = new Date(Date.now() - 60_000).toISOString();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-expired/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-expired",
          type: "booking",
          attributes: { status: "pending", expires_at: pastIso },
        },
      }),
  });
  const expired = await run("confirm_booking", { booking_id: "book-expired" });
  eq(
    expired,
    {
      ok: false,
      reason: "offer_expired",
      booking_id: "book-expired",
      expires_at: pastIso,
    },
    "confirm_booking refuses an expired pending booking",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/bookings/book-expired/status"],
    "confirm_booking does not PATCH an expired booking",
  );

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-done/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-done",
          type: "booking",
          attributes: { status: "confirmed", expires_at: futureIso },
        },
      }),
  });
  const notPending = await run("confirm_booking", { booking_id: "book-done" });
  eq(
    notPending,
    {
      ok: false,
      reason: "not_pending",
      booking_id: "book-done",
      status: "confirmed",
    },
    "confirm_booking refuses a non-pending booking",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/bookings/book-done/status"],
    "confirm_booking does not PATCH a non-pending booking",
  );

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-gone/status": () => jsonResponse(404, { errors: [] }),
  });
  const confirmMissing = await run("confirm_booking", { booking_id: "book-gone" });
  eq(
    confirmMissing,
    { ok: false, reason: "booking_not_found" },
    "confirm_booking refuses an unknown booking",
  );
  eq(calls.length, 1, "confirm_booking does not PATCH an unknown booking");

  // --- cancel_booking ----------------------------------------------------
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-cancelled/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-cancelled",
          type: "booking",
          attributes: { status: "cancelled", expires_at: futureIso },
        },
      }),
  });
  const notCancellable = await run("cancel_booking", { booking_id: "book-cancelled" });
  eq(
    notCancellable,
    {
      ok: false,
      reason: "not_cancellable",
      booking_id: "book-cancelled",
      status: "cancelled",
    },
    "cancel_booking refuses an already cancelled booking",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/bookings/book-cancelled/status"],
    "cancel_booking does not PATCH a cancelled booking",
  );

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-cancel/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-cancel",
          type: "booking",
          attributes: { status: "pending", expires_at: futureIso },
        },
      }),
    "PATCH /api/bookings/book-cancel/cancel": () =>
      jsonResponse(200, {
        data: {
          id: "book-cancel",
          type: "booking",
          attributes: { status: "cancelled", expires_at: futureIso },
        },
      }),
  });
  const cancelled = await run("cancel_booking", { booking_id: "book-cancel" });
  eq(
    cancelled,
    {
      ok: true,
      booking_id: "book-cancel",
      status: "cancelled",
      expires_at: futureIso,
    },
    "cancel_booking returns the cancelled status",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    [
      "GET /api/bookings/book-cancel/status",
      "PATCH /api/bookings/book-cancel/cancel",
    ],
    "cancel_booking reads status before PATCH",
  );

  // --- network failures and 5xx responses throw --------------------------
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/facilities": () => facilitiesResponse(),
    "POST /api/negotiations": () => jsonResponse(500, { errors: [] }),
  });
  await expectReject(
    () => run("submit_offer", submitArgs),
    "submit_offer must throw on a 5xx response",
  );

  resetCalls();
  fetchImpl = async () => {
    throw new TypeError("network down");
  };
  await expectReject(
    () => run("submit_offer", submitArgs),
    "submit_offer must throw on a network failure",
  );

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-confirm/status": () => jsonResponse(200, pendingPayload),
    "PATCH /api/bookings/book-confirm/confirm": () => jsonResponse(500, { errors: [] }),
  });
  await expectReject(
    () => run("confirm_booking", { booking_id: "book-confirm" }),
    "confirm_booking must throw on a 5xx response",
  );

  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/bookings/book-cancel/status": () =>
      jsonResponse(200, {
        data: {
          id: "book-cancel",
          type: "booking",
          attributes: { status: "pending", expires_at: futureIso },
        },
      }),
    "PATCH /api/bookings/book-cancel/cancel": () => jsonResponse(503, { errors: [] }),
  });
  await expectReject(
    () => run("cancel_booking", { booking_id: "book-cancel" }),
    "cancel_booking must throw on a 5xx response",
  );

  // The runtime itself records a thrown write as an unknown receipt and does
  // not retry it.
  resetCalls();
  fetchImpl = routeHandler({
    "GET /api/facilities": () => facilitiesResponse(),
    "POST /api/negotiations": () => jsonResponse(500, { errors: [] }),
  });
  const receipts = await registry.execute(
    [{ entry: entries.get("submit_offer"), args: submitArgs }],
    async () => true,
    "harness-invocation",
  );
  eq(receipts.length, 1, "runtime records exactly one receipt for the failed write");
  eq(receipts[0].status, "unknown", "runtime marks a 5xx write receipt as unknown");
  ok(
    receipts[0].action.endsWith("#submit_offer"),
    "runtime receipt names the submit_offer action",
  );
  eq(
    calls.map((call) => `${call.method} ${call.url}`),
    ["GET /api/facilities", "POST /api/negotiations"],
    "runtime does not retry the failed write",
  );

  console.log(`HARNESS_OK ${checks} checks`);
}

try {
  await main();
} catch (error) {
  console.error(`HARNESS_FAIL: ${error && error.stack ? error.stack : error}`);
  process.exit(1);
}
