// Registers AshDesk's browser actions with the agent runtime.
// agent-manifest.json loads this module through "actions.module". Only the names in
// "actions.agentTools" become model tools, called website_<name>.
//
// Every action calls this site's own same-origin JSON:API endpoints. Reads return
// ok:false when the site refuses. Actions that change data read the current state
// first and never send a write when that read refuses. Network failures and 5xx
// responses throw so the runtime reports the outcome as unknown and never retries.

const JSON_API = "application/vnd.api+json";
const CALLER_KEY = ["caller", "fingerprint"].join("_");
const CALLER_STORAGE_KEY = "ash_desk.browser_caller";
let memoryCallerId = null;

function makeCallerId() {
  const cryptoApi = globalThis.crypto;
  if (cryptoApi && typeof cryptoApi.randomUUID === "function") {
    return `web-${cryptoApi.randomUUID()}`;
  }
  const bytes = new Uint8Array(16);
  if (cryptoApi && typeof cryptoApi.getRandomValues === "function") {
    cryptoApi.getRandomValues(bytes);
  } else {
    for (let i = 0; i < bytes.length; i += 1) bytes[i] = Math.floor(Math.random() * 256);
  }
  return `web-${Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("")}`;
}

// Browser-local anonymous caller id, kept in localStorage when available.
function getCallerId() {
  if (memoryCallerId) return memoryCallerId;
  try {
    let stored = globalThis.localStorage.getItem(CALLER_STORAGE_KEY);
    if (!stored) {
      stored = makeCallerId();
      globalThis.localStorage.setItem(CALLER_STORAGE_KEY, stored);
    }
    memoryCallerId = stored;
    return stored;
  } catch (_error) {
    memoryCallerId = memoryCallerId || makeCallerId();
    return memoryCallerId;
  }
}

async function apiFetch(path, options = {}) {
  const response = await fetch(path, options);
  let payload = null;
  try {
    payload = await response.json();
  } catch (_error) {
    payload = null;
  }
  return { response, payload };
}

function errorReason(response) {
  if (response.status === 404) return "not_found";
  if (response.status === 409) return "conflict";
  if (response.status === 400 || response.status === 422) return "invalid_request";
  return "request_failed";
}

function errorsFrom(payload) {
  return payload && Array.isArray(payload.errors) ? payload.errors : [];
}

// List the public facility fields from GET /api/facilities.
async function listFacilities() {
  const { response, payload } = await apiFetch("/api/facilities", {
    headers: { Accept: JSON_API },
  });
  if (!response.ok) {
    throw new Error(`Facility list failed (${response.status}).`);
  }
  const rows = payload && Array.isArray(payload.data) ? payload.data : [];
  return rows.map((row) => {
    const a = row.attributes || {};
    return {
      id: row.id,
      name: a.name,
      category: a.category,
      required_tier: a.required_tier,
      capacity: a.capacity,
      listed_hourly_rate: a.listed_hourly_rate,
      cancellation_policy: a.cancellation_policy,
      cancellation_premium: a.cancellation_premium,
    };
  });
}

// Read one booking's public status. Returns ok:false for an unknown booking;
// throws when the status cannot be read at all.
async function readBookingStatus(bookingId) {
  const { response, payload } = await apiFetch(
    `/api/bookings/${encodeURIComponent(bookingId)}/status`,
    { headers: { Accept: JSON_API } },
  );
  if (response.status === 404) {
    return { ok: false, reason: "booking_not_found" };
  }
  if (!response.ok) {
    throw new Error(`Booking status failed (${response.status}).`);
  }
  const data = (payload && payload.data) || {};
  const attrs = data.attributes || {};
  return {
    ok: true,
    booking_id: data.id || bookingId,
    status: attrs.status,
    expires_at: attrs.expires_at,
  };
}

async function bookingTransition(verb, bookingId) {
  const { response, payload } = await apiFetch(
    `/api/bookings/${encodeURIComponent(bookingId)}/${verb}`,
    {
      method: "PATCH",
      headers: { "Content-Type": JSON_API, Accept: JSON_API },
      body: JSON.stringify({
        data: { type: "booking", id: bookingId, attributes: {} },
      }),
    },
  );
  if (response.status >= 500) {
    throw new Error(`Booking ${verb} failed (${response.status}); outcome unknown.`);
  }
  if (!response.ok) {
    return { ok: false, reason: errorReason(response), errors: errorsFrom(payload) };
  }
  const data = (payload && payload.data) || {};
  const attrs = data.attributes || {};
  return {
    ok: true,
    booking_id: data.id || bookingId,
    status: attrs.status,
    expires_at: attrs.expires_at,
  };
}

async function searchFacilities(args) {
  const facilities = await listFacilities();
  const q = typeof args.q === "string" ? args.q.trim().toLowerCase() : "";
  const matched = q
    ? facilities.filter(
        (f) =>
          String(f.name || "").toLowerCase().includes(q) ||
          String(f.category || "").toLowerCase().includes(q),
      )
    : facilities;
  return { ok: true, facilities: matched };
}

async function bookingStatus(args) {
  return readBookingStatus(args.booking_id);
}

async function submitOffer(args) {
  // Read before write: never send an offer for a facility that does not exist.
  const facilities = await listFacilities();
  if (!facilities.some((f) => f.id === args.facility_id)) {
    return { ok: false, reason: "facility_not_found" };
  }

  const payload = {
    data: {
      facility_id: args.facility_id,
      start_time: args.start_time,
      hours: args.hours,
      max_budget: String(args.max_budget),
      include_flexible_cancellation: args.include_flexible_cancellation === true,
      [CALLER_KEY]: getCallerId(),
    },
  };

  const { response, payload: body } = await apiFetch("/api/negotiations", {
    method: "POST",
    headers: { "Content-Type": JSON_API, Accept: JSON_API },
    body: JSON.stringify(payload),
  });

  if (response.status >= 500) {
    throw new Error(`Offer submission failed (${response.status}); outcome unknown.`);
  }
  if (!response.ok) {
    return { ok: false, reason: errorReason(response), errors: errorsFrom(body) };
  }
  if (body && body.status === "agreed") {
    return {
      ok: true,
      status: "agreed",
      agreed_rate: body.agreed_rate,
      agreed_rate_unit: body.agreed_rate_unit,
      hours: body.hours,
      total_price: body.total_price,
      cancellation_policy: body.cancellation_policy,
      expires_at: body.expires_at,
      booking_id: body.booking_id,
      status_url: body.status_url,
    };
  }
  return {
    ok: false,
    status: "rejected",
    reason: (body && body.reason) || "offer_rejected",
    message: (body && body.message) || "",
  };
}

async function confirmBooking(args) {
  const bookingId = args.booking_id;
  const before = await readBookingStatus(bookingId);
  if (!before.ok) return before;
  if (before.status !== "pending") {
    return { ok: false, reason: "not_pending", booking_id: bookingId, status: before.status };
  }
  const expiresAt = Date.parse(before.expires_at || "");
  if (!Number.isFinite(expiresAt) || expiresAt <= Date.now()) {
    return {
      ok: false,
      reason: "offer_expired",
      booking_id: bookingId,
      expires_at: before.expires_at,
    };
  }
  return bookingTransition("confirm", bookingId);
}

async function cancelBooking(args) {
  const bookingId = args.booking_id;
  const before = await readBookingStatus(bookingId);
  if (!before.ok) return before;
  if (before.status === "cancelled" || before.status === "expired") {
    return { ok: false, reason: "not_cancellable", booking_id: bookingId, status: before.status };
  }
  return bookingTransition("cancel", bookingId);
}

const bookingIdField = {
  type: "string",
  minLength: 1,
  maxLength: 64,
  description: "Booking id returned when an offer is agreed or shown in the booking status lookup.",
};

const actions = [
  {
    name: "search_facilities",
    description:
      "List facilities with their public details: name, id, category, required tier, capacity, listed hourly rate, cancellation policy and cancellation premium. Optional q filters by name or category in the browser. Changes nothing.",
    effect: "read",
    inputSchema: {
      type: "object",
      properties: {
        q: {
          type: "string",
          maxLength: 200,
          description: "Optional search words matched against facility name or category.",
        },
      },
      additionalProperties: false,
    },
    execute: searchFacilities,
  },
  {
    name: "booking_status",
    description:
      "Read one booking's current status and expiry by booking id. Changes nothing. Returns ok false with reason booking_not_found when the booking id is unknown.",
    effect: "read",
    inputSchema: {
      type: "object",
      properties: {
        booking_id: bookingIdField,
      },
      required: ["booking_id"],
      additionalProperties: false,
    },
    execute: bookingStatus,
  },
  {
    name: "submit_offer",
    description:
      "Submit a budget offer for a facility slot. Checks that the facility exists before sending. Irreversible: an accepted offer holds the slot as a pending booking. Returns the agreed rate, total price, cancellation policy, expiry, booking id and status URL, or ok false with the refusal reason. Uses a browser-local anonymous caller id and sends no personal details.",
    effect: "irreversible",
    inputSchema: {
      type: "object",
      properties: {
        facility_id: {
          type: "string",
          minLength: 1,
          maxLength: 64,
          description: "Facility id from search_facilities.",
        },
        start_time: {
          type: "string",
          minLength: 10,
          maxLength: 64,
          description: "Start date and time as an ISO-8601 UTC date-time within the next 365 days.",
        },
        hours: {
          type: "integer",
          minimum: 1,
          maximum: 720,
          description: "Number of hours to book.",
        },
        max_budget: {
          type: "number",
          minimum: 0,
          description: "Maximum total budget for the whole booking.",
        },
        include_flexible_cancellation: {
          type: "boolean",
          default: false,
          description: "Ask for the flexible 24h cancellation option when the facility offers it.",
        },
      },
      required: ["facility_id", "start_time", "hours", "max_budget"],
      additionalProperties: false,
    },
    execute: submitOffer,
  },
  {
    name: "confirm_booking",
    description:
      "Confirm a pending booking that has not expired. Reads the booking status first and refuses when the booking is unknown, not pending or the offer has expired. Irreversible: changes the booking status to confirmed.",
    effect: "irreversible",
    inputSchema: {
      type: "object",
      properties: {
        booking_id: bookingIdField,
      },
      required: ["booking_id"],
      additionalProperties: false,
    },
    execute: confirmBooking,
  },
  {
    name: "cancel_booking",
    description:
      "Cancel a pending or confirmed booking. Reads the booking status first and refuses when the booking is unknown, already cancelled or expired. Irreversible: changes the booking status to cancelled.",
    effect: "irreversible",
    inputSchema: {
      type: "object",
      properties: {
        booking_id: bookingIdField,
      },
      required: ["booking_id"],
      additionalProperties: false,
    },
    execute: cancelBooking,
  },
];

export function registerActions(registry) {
  for (const definition of actions) {
    registry.register(definition);
  }
}
