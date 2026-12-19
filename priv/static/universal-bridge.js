// Universal Bridge - zero-dependency browser library for agentified websites.
//
// Reads agent-manifest.json, imports the manifest's actions.module, collects the
// definitions passed to registerActions(registry), and registers them with:
//   1. The Cognizant browser runtime (an existing registry supplied by the page,
//      or the runtime globals exposed by runtime/index.js boot()).
//   2. The browser's navigator.modelContext (Chrome WebMCP) when available.
//
// Every action keeps the site's own execute function. Irreversible actions ask
// for confirmation before running (options.confirm or window.confirm); if no
// confirmation mechanism exists they refuse without running the action.

const DEFAULT_MANIFEST_URL = "./agent-manifest.json";
const DEFAULT_REQUEST_PREFIX = "universal-bridge";

function resolveManifestUrl(manifestUrl, baseUrl) {
  const fallbackBase =
    typeof document !== "undefined" && document.baseURI ? document.baseURI : import.meta.url;
  return new URL(manifestUrl || DEFAULT_MANIFEST_URL, baseUrl || fallbackBase).href;
}

async function loadManifest(options, manifestUrl) {
  if (options.manifest && typeof options.manifest === "object") return options.manifest;

  const fetchImpl = options.fetch || (typeof fetch === "function" ? fetch : null);
  if (typeof fetchImpl !== "function") {
    throw new Error("Universal bridge needs fetch to load the agent manifest.");
  }

  const response = await fetchImpl(manifestUrl, {
    headers: { Accept: "application/json" },
  });
  if (!response || !response.ok) {
    throw new Error(
      `Could not load the agent manifest (${response ? response.status : "no response"}).`,
    );
  }
  return response.json();
}

async function collectDefinitions(manifest, manifestUrl, options) {
  const actions = manifest && manifest.actions;
  if (!actions || actions.version !== 1) {
    throw new Error("agent-manifest.json actions.version must be 1.");
  }

  const modulePath = options.actionsUrl || actions.module;
  if (!modulePath) {
    throw new Error("agent-manifest.json actions.module is required.");
  }

  const moduleUrl = new URL(modulePath, manifestUrl).href;
  const loadModule = options.loadModule || ((url) => import(url));
  const actionModule = await loadModule(moduleUrl);

  if (!actionModule || typeof actionModule.registerActions !== "function") {
    throw new Error("Action module must export registerActions(registry).");
  }

  const definitions = [];
  const registry = {
    register(definition) {
      if (!definition || typeof definition !== "object") {
        throw new Error("An action registration must be an object.");
      }
      definitions.push(definition);
    },
  };

  await actionModule.registerActions(registry);
  return { moduleUrl, definitions };
}

function metadataFor(manifest, name) {
  const metadata = manifest && manifest.actions && manifest.actions.toolMetadata;
  return metadata && metadata[name] ? metadata[name] : {};
}

function buildTool(definition, manifest, options, state) {
  if (typeof definition.name !== "string" || !definition.name) {
    throw new Error("An action needs a non-empty name.");
  }
  if (typeof definition.description !== "string" || !definition.description) {
    throw new Error(`Action ${definition.name} needs a description.`);
  }
  if (typeof definition.execute !== "function") {
    throw new Error(`Action ${definition.name} needs an execute function.`);
  }
  if (!definition.inputSchema || typeof definition.inputSchema !== "object") {
    throw new Error(`Action ${definition.name} needs an object inputSchema.`);
  }

  const metadata = metadataFor(manifest, definition.name);
  const effect = definition.effect || metadata.effect || "read";
  const irreversible =
    typeof definition.irreversible === "boolean"
      ? definition.irreversible
      : typeof metadata.irreversible === "boolean"
        ? metadata.irreversible
        : effect === "irreversible";

  const tool = {
    name: definition.name,
    description: definition.description,
    inputSchema: definition.inputSchema,
    effect,
    irreversible,
  };

  tool.execute = async function execute(args = {}, hostContext) {
    if (irreversible) {
      const confirmFn = confirmationFunction(options);
      if (!confirmFn) {
        return { ok: false, reason: "confirmation_unavailable" };
      }

      const allowed = await confirmFn({
        name: tool.name,
        description: tool.description,
        effect: tool.effect,
        irreversible: true,
        arguments: args,
        message: `Run irreversible action "${tool.name}"? ${tool.description}`,
      });

      if (!allowed) {
        return { ok: false, reason: "not_confirmed" };
      }
    }

    state.calls += 1;
    const context = {
      requestId:
        (hostContext && hostContext.requestId) || `${state.requestIdPrefix}-${state.calls}`,
      slyData: (hostContext && hostContext.slyData) || {},
    };
    if (hostContext && hostContext.signal) context.signal = hostContext.signal;

    return definition.execute(args, context);
  };

  return tool;
}

function confirmationFunction(options) {
  if (typeof options.confirm === "function") return options.confirm;
  if (typeof globalThis.confirm === "function") {
    return (request) => globalThis.confirm(request.message);
  }
  return null;
}

function toRuntimeDefinition(tool) {
  return {
    name: tool.name,
    description: tool.description,
    inputSchema: tool.inputSchema,
    effect: tool.effect,
    execute: tool.execute,
  };
}

function inferredScope(manifest, options, manifestUrl) {
  return {
    base: options.baseUrl || new URL(".", manifestUrl).href,
    network:
      (manifest && manifest.networks && manifest.networks[0] && manifest.networks[0].name) ||
      "default",
  };
}

async function registerIntoCognizant(manifest, tools, options, manifestUrl) {
  const runtimeRegistry = options.runtimeRegistry;

  if (runtimeRegistry && typeof runtimeRegistry.register === "function") {
    const explicitScope = options.runtimeScope || options.scope;
    const scope = explicitScope || inferredScope(manifest, options, manifestUrl);
    let via = "registry";

    for (const tool of tools) {
      const definition = toRuntimeDefinition(tool);
      if (explicitScope || runtimeRegistry.register.length >= 2) {
        await runtimeRegistry.register(scope, definition);
        via = explicitScope ? "registry-scope" : "registry-inferred-scope";
      } else {
        await runtimeRegistry.register(definition);
      }
    }

    return { status: "registered", via, count: tools.length };
  }

  const nsweb = globalThis.__nsweb;
  if (
    nsweb &&
    nsweb.engine &&
    nsweb.engine.actions &&
    typeof nsweb.engine.actions.register === "function"
  ) {
    const engine = nsweb.engine;
    const scope = {
      base:
        options.baseUrl ||
        (engine.top && engine.top.base) ||
        new URL(".", manifestUrl).href,
      network:
        (engine.top && engine.top.network && engine.top.network.name) ||
        (manifest && manifest.networks && manifest.networks[0] && manifest.networks[0].name) ||
        "default",
    };

    for (const tool of tools) {
      engine.actions.register(scope, toRuntimeDefinition(tool));
    }

    return { status: "registered", via: "__nsweb.engine", count: tools.length };
  }

  if (nsweb && nsweb.actions && typeof nsweb.actions.register === "function") {
    for (const tool of tools) {
      await nsweb.actions.register(toRuntimeDefinition(tool));
    }
    return { status: "registered", via: "__nsweb.actions", count: tools.length };
  }

  return { status: "skipped", via: null, count: 0 };
}

function webMcpTool(tool) {
  return {
    name: tool.name,
    description: tool.description,
    inputSchema: tool.inputSchema,
    effect: tool.effect,
    irreversible: tool.irreversible,
    annotations: {
      readOnlyHint: tool.effect === "read",
      destructiveHint: tool.irreversible === true,
    },
    execute: tool.execute,
  };
}

async function registerIntoWebMcp(tools, options) {
  const modelContext =
    options.modelContext !== undefined
      ? options.modelContext
      : typeof navigator !== "undefined"
        ? navigator.modelContext
        : undefined;

  if (!modelContext) return { status: "skipped", via: null, count: 0 };

  const toolsForWebMcp = tools.map(webMcpTool);

  if (typeof modelContext.registerTool === "function") {
    for (const tool of toolsForWebMcp) {
      await modelContext.registerTool(tool);
    }
    return { status: "registered", via: "registerTool", count: toolsForWebMcp.length };
  }

  if (typeof modelContext.provideContext === "function") {
    await modelContext.provideContext({ tools: toolsForWebMcp });
    return { status: "registered", via: "provideContext", count: toolsForWebMcp.length };
  }

  return { status: "skipped", via: null, count: 0 };
}

/**
 * Load a site's manifest and action module, then register the site's public
 * tools with the Cognizant runtime and Chrome WebMCP when available.
 *
 * Options:
 *   manifestUrl      URL of agent-manifest.json (default "./agent-manifest.json")
 *   baseUrl          base used to resolve a relative manifestUrl
 *   manifest         preloaded manifest object (skips fetch)
 *   fetch            custom fetch implementation for loading the manifest
 *   loadModule       custom dynamic import function (defaults to import())
 *   runtimeRegistry  existing Cognizant registry or boot() actions wrapper
 *   runtimeScope     { base, network } for an ActionRegistry instance
 *   modelContext     override navigator.modelContext (useful for hosts/tests)
 *   confirm          async/sync confirmation function for irreversible actions
 *   requestIdPrefix  prefix for action context request ids
 */
export async function registerUniversalBridge(options = {}) {
  const manifestUrl = resolveManifestUrl(options.manifestUrl, options.baseUrl);
  const manifest = await loadManifest(options, manifestUrl);
  const { moduleUrl, definitions } = await collectDefinitions(manifest, manifestUrl, options);

  const state = {
    calls: 0,
    requestIdPrefix: options.requestIdPrefix || DEFAULT_REQUEST_PREFIX,
  };
  const tools = definitions.map((definition) =>
    buildTool(definition, manifest, options, state),
  );

  const runtime = await registerIntoCognizant(manifest, tools, options, manifestUrl);
  const modelContext = await registerIntoWebMcp(tools, options);

  return { manifestUrl, moduleUrl, manifest, tools, runtime, modelContext };
}

export async function initUniversalBridge(options = {}) {
  return registerUniversalBridge(options);
}

// Safe browser auto-init for a plain <script type="module" src="/universal-bridge.js">.
// Import the module dynamically or set globalThis.__UNIVERSAL_BRIDGE_AUTO_INIT__ = false
// before import when using explicit configuration instead.
let autoInitStarted = false;

function autoInit() {
  if (autoInitStarted) return;
  if (typeof window === "undefined" || typeof document === "undefined") return;
  if (globalThis.__UNIVERSAL_BRIDGE_AUTO_INIT__ === false) return;

  autoInitStarted = true;
  queueMicrotask(() => {
    registerUniversalBridge().catch((error) => {
      if (typeof console !== "undefined" && typeof console.warn === "function") {
        console.warn(
          "universal-bridge auto-init skipped:",
          error && error.message ? error.message : error,
        );
      }
    });
  });
}

autoInit();
