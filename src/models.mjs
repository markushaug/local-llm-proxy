import { fetchChatGptModels } from "./auth-chatgpt.mjs";
import { fetchSapAiCoreModels } from "./auth-sap-aicore.mjs";

// In-memory cache mapping discovered model ID -> custom provider ID
const discoveredModelOwners = new Map();

export function registerDiscoveredModels(providerId, modelIds) {
  for (const id of modelIds) {
    if (id && typeof id === "string") {
      discoveredModelOwners.set(id.toLowerCase(), providerId);
    }
  }
}

export function lookupDiscoveredProvider(modelId, candidateProviders) {
  if (!modelId || typeof modelId !== "string") return null;
  const owner = discoveredModelOwners.get(modelId.trim().toLowerCase());
  if (!owner) return null;
  if (Array.isArray(candidateProviders) && !candidateProviders.includes(owner)) {
    return null;
  }
  return owner;
}

export function joinUpstreamUrl(baseUrl, upstreamPath, searchParams) {
  const base = String(baseUrl).replace(/\/+$/, "");
  let suffix = upstreamPath.startsWith("/") ? upstreamPath : `/${upstreamPath}`;

  // Avoid duplicate `/v1/v1` or `/v4/v1` or `/gateway/v1` when baseUrl already carries a versioned/gateway path
  const baseHasApiPrefix = /(?:\/v\d+(?:beta|alpha)?|\/openai|\/gateway)$/i.test(base);
  if (baseHasApiPrefix && (suffix === "/v1" || suffix.startsWith("/v1/"))) {
    suffix = suffix.slice(3) || "/";
  }

  const target = new URL(base + suffix);
  if (searchParams) {
    for (const [k, v] of searchParams.entries()) {
      if (k.toLowerCase() === "key") continue;
      target.searchParams.append(k, v);
    }
  }
  return target;
}

export async function fetchProviderModels(providerId, { store, keychain, fetchImpl = fetch }) {
  const meta = store.getProvider(providerId);
  const key = keychain.getSecret(providerId);
  if (!meta || !key) {
    return {
      ok: false,
      provider: providerId,
      status: 503,
      durationMs: 0,
      count: 0,
      models: [],
      error: "Not configured in Keychain",
    };
  }

  const start = Date.now();
  const protocol = meta.protocol || (providerId === "gemini" ? "gemini" : providerId === "anthropic" ? "anthropic" : "openai");

  if (protocol === "chatgpt") {
    const res = await fetchChatGptModels({ keychain, store, fetchImpl });
    if (res.ok) registerDiscoveredModels(providerId, res.models.map((m) => m.id));
    return res;
  }

  if (protocol === "sap-ai-core") {
    const res = await fetchSapAiCoreModels({ keychain, fetchImpl, forceRefresh: true });
    if (res.ok) registerDiscoveredModels(providerId, res.models.map((m) => m.id));
    return res;
  }

  try {
    if (protocol === "gemini") {
      const models = [];
      let pageToken = null;
      let pages = 0;

      do {
        const url = joinUpstreamUrl(meta.baseUrl, "/v1beta/models");
        url.searchParams.set("pageSize", "1000");
        if (pageToken) url.searchParams.set("pageToken", pageToken);

        const res = await fetchImpl(url, {
          headers: { accept: "application/json", "x-goog-api-key": key },
        });
        const text = await res.text();
        if (!res.ok) {
          return {
            ok: false,
            provider: providerId,
            status: res.status,
            durationMs: Date.now() - start,
            count: 0,
            models: [],
            error: parseErr(res.status, text),
          };
        }
        const data = JSON.parse(text);
        for (const m of data.models || []) {
          const rawName = String(m.name || "");
          const id = rawName.replace(/^models\//, "");
          if (!id) continue;
          models.push({
            id,
            displayName: m.displayName || null,
            inputTokenLimit: m.inputTokenLimit ?? null,
            outputTokenLimit: m.outputTokenLimit ?? null,
          });
        }
        pageToken = data.nextPageToken || null;
        pages += 1;
      } while (pageToken && pages < 5);

      models.sort((a, b) => a.id.localeCompare(b.id));
      return {
        ok: true,
        provider: providerId,
        status: 200,
        durationMs: Date.now() - start,
        count: models.length,
        models,
      };
    }

    if (protocol === "anthropic") {
      const url = joinUpstreamUrl(meta.baseUrl, "/v1/models");
      url.searchParams.set("limit", "100");
      const res = await fetchImpl(url, {
        headers: {
          accept: "application/json",
          "x-api-key": key,
          "anthropic-version": "2023-06-01",
        },
      });
      const text = await res.text();
      if (!res.ok) {
        return {
          ok: false,
          provider: providerId,
          status: res.status,
          durationMs: Date.now() - start,
          count: 0,
          models: [],
          error: parseErr(res.status, text),
        };
      }
      const data = JSON.parse(text);
      const models = (data.data || [])
        .map((m) => ({
          id: String(m.id || ""),
          displayName: m.display_name || null,
          inputTokenLimit: null,
          outputTokenLimit: null,
        }))
        .filter((m) => m.id)
        .sort((a, b) => a.id.localeCompare(b.id));

      if (!meta.builtIn) {
        registerDiscoveredModels(providerId, models.map((m) => m.id));
      }

      return {
        ok: true,
        provider: providerId,
        status: 200,
        durationMs: Date.now() - start,
        count: models.length,
        models,
      };
    }

    // OpenAI & Custom OpenAI-compatible providers
    const url = joinUpstreamUrl(meta.baseUrl, "/v1/models");
    const headers = { accept: "application/json" };
    if (key !== "local") {
      headers["authorization"] = `Bearer ${key}`;
    }
    const res = await fetchImpl(url, { headers });
    const text = await res.text();
    if (!res.ok) {
      return {
        ok: false,
        provider: providerId,
        status: res.status,
        durationMs: Date.now() - start,
        count: 0,
        models: [],
        error: parseErr(res.status, text),
      };
    }
    const data = JSON.parse(text);
    const rawList = Array.isArray(data.data)
      ? data.data
      : Array.isArray(data.models)
        ? data.models
        : [];
    const models = rawList
      .map((m) => ({
        id: String(m.id || m.name || ""),
        displayName: m.name && m.name !== m.id ? String(m.name) : m.owned_by ? `owned by ${m.owned_by}` : null,
        inputTokenLimit: Number(m.context_length || m.context_window || 0) || null,
        outputTokenLimit: null,
      }))
      .filter((m) => m.id)
      .sort((a, b) => a.id.localeCompare(b.id));

    if (!meta.builtIn) {
      registerDiscoveredModels(providerId, models.map((m) => m.id));
    }

    return {
      ok: true,
      provider: providerId,
      status: 200,
      durationMs: Date.now() - start,
      count: models.length,
      models,
    };
  } catch (err) {
    return {
      ok: false,
      provider: providerId,
      status: 502,
      durationMs: Date.now() - start,
      count: 0,
      models: [],
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

function parseErr(status, text) {
  try {
    const j = JSON.parse(text);
    if (j?.error?.message) return String(j.error.message).slice(0, 140);
  } catch {}
  return `HTTP ${status}`;
}
