import { callChatGptCodex, fetchChatGptModels } from "./auth-chatgpt.mjs";
import { callSapAiCore, fetchSapAiCoreModels } from "./auth-sap-aicore.mjs";
import { normalizeProviderId } from "./keychain.mjs";
import {
  joinUpstreamUrl,
  lookupDiscoveredProvider,
  registerDiscoveredModels,
} from "./models.mjs";
import { estimateCostUsd } from "./pricing.mjs";
import {
  createPrivacyVault,
  createSseRehydrator,
  rehydrateJsonResponseText,
  resolveEffectivePrivacy,
  sanitizeRequestPayload,
  scrubOutboundHeaders,
} from "./privacy.mjs";
import { isLocalhostUrl } from "./store.mjs";
import { createSseUsageTracker, extractUsageFromJson } from "./usage.mjs";

const sessionVaults = new Map();

function getVaultForKey(keyId) {
  let v = sessionVaults.get(keyId);
  if (!v) {
    if (sessionVaults.size > 64) {
      const oldest = sessionVaults.keys().next().value;
      if (oldest) sessionVaults.delete(oldest);
    }
    v = createPrivacyVault();
    sessionVaults.set(keyId, v);
  }
  return v;
}

const HOP_BY_HOP_HEADERS = new Set([
  "connection",
  "keep-alive",
  "proxy-authenticate",
  "proxy-authorization",
  "te",
  "trailers",
  "transfer-encoding",
  "upgrade",
  "host",
  "content-length",
]);

const STRIP_CLIENT_AUTH_HEADERS = new Set([
  "authorization",
  "x-api-key",
  "x-goog-api-key",
  "x-llm-provider",
  "x-provider",
]);

const RESPONSE_STRIP_HEADERS = new Set([
  "connection",
  "keep-alive",
  "transfer-encoding",
  "content-encoding",
  "content-length",
]);

const GEMINI_COLON_METHODS = [
  ":generateContent",
  ":streamGenerateContent",
  ":countTokens",
  ":embedContent",
  ":batchEmbedContents",
  ":predict",
  ":predictLongRunning",
];

export function isProxyPath(pathname, store) {
  if (
    pathname === "/v1" ||
    pathname.startsWith("/v1/") ||
    pathname === "/v1beta" ||
    pathname.startsWith("/v1beta/") ||
    pathname === "/v1alpha" ||
    pathname.startsWith("/v1alpha/") ||
    pathname.startsWith("/upload/v1beta/") ||
    pathname === "/openai" ||
    pathname.startsWith("/openai/") ||
    pathname === "/anthropic" ||
    pathname.startsWith("/anthropic/") ||
    pathname === "/claude" ||
    pathname.startsWith("/claude/") ||
    pathname === "/gemini" ||
    pathname.startsWith("/gemini/")
  ) {
    return true;
  }

  if (store) {
    const firstSeg = pathname.split("/")[1];
    if (firstSeg && store.getProvider(firstSeg)) {
      return true;
    }
  }
  return false;
}

export function inferProviderFromModel(model, activeProviders = [], store = null) {
  if (!model || typeof model !== "string") return null;
  const raw = model.trim();
  if (!raw) return null;

  // 1. Discovered custom provider model match (from GET /v1/models or Models sheet)
  const discovered = lookupDiscoveredProvider(raw, activeProviders);
  if (discovered) return discovered;

  const clean = raw.toLowerCase().replace(/^models\//, "");

  // 2. Active custom provider slug heuristics (e.g. deepseek-* -> deepseek, grok-* -> xai, anthropic--* -> sap-ai-core, codex -> chatgpt)
  if (clean.includes("--") && activeProviders.includes("sap-ai-core")) return "sap-ai-core";
  if (clean.includes("codex") && activeProviders.includes("chatgpt")) return "chatgpt";
  if (clean.startsWith("deepseek") && activeProviders.includes("deepseek")) return "deepseek";
  if (clean.startsWith("grok") && activeProviders.includes("xai")) return "xai";
  if (
    (clean.startsWith("mistral") || clean.startsWith("codestral") || clean.startsWith("pixtral")) &&
    activeProviders.includes("mistral")
  ) {
    return "mistral";
  }
  if (store) {
    for (const pid of activeProviders) {
      const meta = store.getProvider(pid);
      if (meta && !meta.builtIn && clean.startsWith(`${pid}-`)) {
        return pid;
      }
    }
  }

  // 3. Built-in model families (prefer built-in provider if active; otherwise leave null so a single active custom gateway like OpenRouter can handle it!)
  if (
    clean.startsWith("gemini") ||
    clean.startsWith("gemma") ||
    clean.startsWith("learnlm") ||
    clean.startsWith("imagen") ||
    clean.startsWith("veo") ||
    clean.startsWith("text-embedding-004") ||
    clean.startsWith("embedding-001")
  ) {
    if (activeProviders.length === 0 || activeProviders.includes("gemini")) return "gemini";
  }

  if (clean.startsWith("claude")) {
    if (activeProviders.length === 0 || activeProviders.includes("anthropic")) return "anthropic";
  }

  if (
    clean.startsWith("gpt-") ||
    clean.startsWith("chatgpt-") ||
    clean.startsWith("o1") ||
    clean.startsWith("o3") ||
    clean.startsWith("o4") ||
    clean.startsWith("ft:gpt-") ||
    clean.startsWith("text-embedding-3") ||
    clean.startsWith("text-embedding-ada") ||
    clean.startsWith("dall-e") ||
    clean.startsWith("gpt-image") ||
    clean.startsWith("tts-") ||
    clean.startsWith("whisper-") ||
    clean.startsWith("omni-moderation")
  ) {
    if (activeProviders.includes("openai")) return "openai";
    if (activeProviders.includes("chatgpt")) return "chatgpt";
    if (activeProviders.length === 0) return "openai";
  }

  return null;
}

function extractModelFromPath(pathname) {
  const colonMatch = pathname.match(/\/models\/([^/:]+):/);
  if (colonMatch) return decodeURIComponent(colonMatch[1]);
  const modelMatch = pathname.match(/\/models\/([^/?]+)$/);
  if (modelMatch && modelMatch[1] !== "models") return decodeURIComponent(modelMatch[1]);
  return null;
}

function extractVirtualToken(req, url) {
  const auth = req.headers["authorization"];
  if (typeof auth === "string") {
    const match = auth.match(/^Bearer\s+(.+)$/i);
    if (match) return match[1].trim();
  }
  const xApiKey = req.headers["x-api-key"];
  if (typeof xApiKey === "string" && xApiKey.trim()) {
    return xApiKey.trim();
  }
  const xGoogKey = req.headers["x-goog-api-key"];
  if (typeof xGoogKey === "string" && xGoogKey.trim()) {
    return xGoogKey.trim();
  }
  const queryKey = url.searchParams.get("key");
  if (queryKey && queryKey.trim()) {
    return queryKey.trim();
  }
  return null;
}

function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(body),
  });
  res.end(body);
}

async function readRequestBody(req) {
  const chunks = [];
  for await (const chunk of req) {
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function isNativeGeminiHeader(req, url) {
  const hasGoogHeader = Boolean(req.headers["x-goog-api-key"]);
  const hasAuthHeader = Boolean(req.headers["authorization"]);
  const hasXApiKey = Boolean(req.headers["x-api-key"]);
  const hasQueryKey = Boolean(url.searchParams.get("key"));
  if (hasGoogHeader && !hasAuthHeader) return true;
  if (hasQueryKey && !hasAuthHeader && !hasXApiKey) return true;
  return false;
}

function isNativeAnthropicHeader(req) {
  return Boolean(req.headers["anthropic-version"] || req.headers["anthropic-beta"]);
}

function maskHeaderMap(rawHeaders) {
  const out = {};
  const entries =
    rawHeaders instanceof Headers
      ? [...rawHeaders.entries()]
      : Object.entries(rawHeaders || {});
  for (const [k, v] of entries) {
    if (v === undefined) continue;
    const lower = k.toLowerCase();
    const strVal = Array.isArray(v) ? v.join(", ") : String(v);
    if (
      lower === "authorization" ||
      lower === "proxy-authorization" ||
      lower === "x-api-key" ||
      lower === "x-goog-api-key" ||
      lower === "cookie"
    ) {
      out[lower] = lower === "authorization" && strVal.toLowerCase().startsWith("bearer ")
        ? "Bearer ••••••••"
        : "••••••••";
    } else {
      out[lower] = strVal;
    }
  }
  return out;
}

const MAX_RAM_PAYLOAD_CHARS = 2_000_000;

function buildPayloadPreview(bodyJson, rawBody) {
  let str = "";
  if (bodyJson && typeof bodyJson === "object") {
    try {
      str = JSON.stringify(bodyJson, null, 2);
    } catch {}
  } else if (rawBody && rawBody.length > 0) {
    str = rawBody.toString("utf8");
  }
  if (!str) return null;
  if (str.length > MAX_RAM_PAYLOAD_CHARS) {
    return `${str.slice(0, MAX_RAM_PAYLOAD_CHARS)}\n… (${str.length.toLocaleString()} chars total)`;
  }
  return str;
}

function formatQuotaSnap(key) {
  if (!key) return { quotaRequests: null, quotaTokens: null };
  const rMax = key.quota.maxRequests === null ? "∞" : String(key.quota.maxRequests);
  const tMax = key.quota.maxTokens === null ? "∞" : String(key.quota.maxTokens);
  return {
    quotaRequests: `${key.usage.requests}/${rMax}`,
    quotaTokens: `${key.usage.totalTokens}/${tMax}`,
  };
}

function extractErrorSummary(status, text) {
  if (status < 400) return null;
  if (!text) return `HTTP ${status}`;
  try {
    const parsed = JSON.parse(text);
    const msg = parsed?.error?.message || parsed?.message || parsed?.detail;
    if (typeof msg === "string" && msg.trim()) return msg.trim().slice(0, 180);
  } catch {}
  return text.trim().replace(/\s+/g, " ").slice(0, 180) || `HTTP ${status}`;
}

function modeForProvider(providerId, store, { openAiCompat = false } = {}) {
  if (providerId === "gemini") {
    return openAiCompat ? "gemini-openai" : "gemini-native";
  }
  if (providerId === "anthropic") {
    return openAiCompat ? "anthropic-openai" : "anthropic-native";
  }
  if (providerId === "openai") {
    return "openai";
  }
  const meta = store.getProvider(providerId);
  if (meta?.protocol === "chatgpt") return "chatgpt";
  if (meta?.protocol === "sap-ai-core") return "sap-ai-core";
  if (meta?.protocol === "anthropic") {
    return openAiCompat ? "anthropic-openai" : "anthropic-native";
  }
  return "openai";
}

function resolveRoute(req, url, bodyJson, vKey, configuredProviders, store) {
  const pathname = url.pathname;
  const activeProviders = vKey.allowedProviders.filter((p) => configuredProviders.includes(p));

  // 1. Explicit built-in & custom provider URL prefixes (/<providerId>/...)
  if (pathname === "/claude" || pathname.startsWith("/claude/")) {
    return {
      provider: "anthropic",
      mode: "anthropic-native",
      upstreamPath: pathname.slice("/claude".length) || "/",
    };
  }

  const firstSeg = pathname.split("/")[1];
  if (firstSeg && store.getProvider(firstSeg)) {
    const sub = pathname.slice(firstSeg.length + 1) || "/";
    if (firstSeg === "gemini") {
      return {
        provider: "gemini",
        mode:
          sub === "/v1beta/openai" || sub.startsWith("/v1beta/openai/")
            ? "gemini-openai"
            : "gemini-native",
        upstreamPath: sub,
      };
    }
    return {
      provider: firstSeg,
      mode: modeForProvider(firstSeg, store, { openAiCompat: false }),
      upstreamPath: sub,
    };
  }

  // 2. Native Gemini paths
  if (pathname === "/v1beta/openai" || pathname.startsWith("/v1beta/openai/")) {
    return { provider: "gemini", mode: "gemini-openai", upstreamPath: pathname };
  }
  if (
    pathname === "/v1beta" ||
    pathname.startsWith("/v1beta/") ||
    pathname === "/v1alpha" ||
    pathname.startsWith("/v1alpha/") ||
    pathname.startsWith("/upload/v1beta/") ||
    GEMINI_COLON_METHODS.some((m) => pathname.includes(m))
  ) {
    return { provider: "gemini", mode: "gemini-native", upstreamPath: pathname };
  }

  // 3. Native Anthropic paths (`/v1/messages`)
  if (
    pathname === "/v1/messages" ||
    pathname.startsWith("/v1/messages/") ||
    pathname === "/v1/complete"
  ) {
    const anthropicCustom = activeProviders.find((p) => store.getProvider(p)?.protocol === "anthropic" && p !== "anthropic");
    const target = activeProviders.includes("anthropic")
      ? "anthropic"
      : anthropicCustom || "anthropic";
    return { provider: target, mode: "anthropic-native", upstreamPath: pathname };
  }

  if (isNativeAnthropicHeader(req)) {
    return { provider: "anthropic", mode: "anthropic-native", upstreamPath: pathname };
  }
  if (isNativeGeminiHeader(req, url)) {
    return { provider: "gemini", mode: "gemini-native", upstreamPath: pathname };
  }

  // 4. Explicit provider override header (`x-llm-provider: groq`)
  const rawHeaderOverride = String(req.headers["x-llm-provider"] || req.headers["x-provider"] || "").trim();
  const normalizedOverride = rawHeaderOverride ? normalizeProviderId(rawHeaderOverride) : null;
  const headerOverride = normalizedOverride && store.getProvider(normalizedOverride) ? normalizedOverride : null;

  // 5. Unified OpenAI-compatible `/v1/*`
  const method = (req.method || "GET").toUpperCase();
  if (method === "GET" && (pathname === "/v1/models" || pathname === "/v1/models/")) {
    if (headerOverride) {
      return mapOpenAiCompatRoute(headerOverride, "/v1/models", store);
    }
    return { mode: "aggregate-models", activeProviders };
  }

  let modelName = typeof bodyJson?.model === "string" ? bodyJson.model : null;
  if (!modelName && pathname.startsWith("/v1/models/")) {
    modelName = decodeURIComponent(pathname.slice("/v1/models/".length));
  }

  // 6. Explicit `<providerId>/<model>` prefix in model field (e.g. `groq/llama-3.3-70b-versatile`)
  let rewriteModel = null;
  if (!headerOverride && modelName && modelName.includes("/") && !modelName.startsWith("models/")) {
    const slashIdx = modelName.indexOf("/");
    const candidateId = normalizeProviderId(modelName.slice(0, slashIdx));
    const restModel = modelName.slice(slashIdx + 1);
    if (candidateId && restModel && store.getProvider(candidateId) && !store.isBuiltInProvider(candidateId)) {
      rewriteModel = restModel;
      return { ...mapOpenAiCompatRoute(candidateId, pathname, store), rewriteModel };
    }
  }

  let provider = headerOverride || inferProviderFromModel(modelName, activeProviders, store);
  if (!provider) {
    if (activeProviders.length === 1) {
      provider = activeProviders[0];
    } else if (vKey.allowedProviders.length === 1) {
      provider = vKey.allowedProviders[0];
    } else if (configuredProviders.length === 1) {
      provider = configuredProviders[0];
    } else {
      // Fallback to built-in family even if unconfigured so error message names the right provider
      provider = inferProviderFromModel(modelName, [], store) || "openai";
    }
  }

  return mapOpenAiCompatRoute(provider, pathname, store);
}

function mapOpenAiCompatRoute(provider, pathname, store) {
  const rest = pathname.startsWith("/v1") ? pathname.slice("/v1".length) || "/" : pathname;
  if (provider === "gemini") {
    const normalizedRest = rest.replace(/^\/models\/models\//, "/models/");
    return {
      provider: "gemini",
      mode: "gemini-openai",
      upstreamPath: `/v1beta/openai${normalizedRest}`,
    };
  }
  const meta = store.getProvider(provider);
  if (meta?.protocol === "chatgpt") {
    return { provider, mode: "chatgpt", upstreamPath: `/v1${rest}` };
  }
  if (meta?.protocol === "sap-ai-core") {
    return { provider, mode: "sap-ai-core", upstreamPath: `/v1${rest}` };
  }
  if (provider === "anthropic" || meta?.protocol === "anthropic") {
    return {
      provider,
      mode: "anthropic-openai",
      upstreamPath: `/v1${rest}`,
    };
  }
  return {
    provider,
    mode: "openai",
    upstreamPath: `/v1${rest}`,
  };
}

async function handleAggregatedModels(
  req,
  res,
  url,
  startedAt,
  vKey,
  activeProviders,
  configuredProviders,
  { store, keychain, fetchImpl, logger }
) {
  const logBase = {
    method: (req.method || "GET").toUpperCase(),
    path: url.pathname,
    keyId: vKey.id,
    keyName: vKey.name,
  };

  if (activeProviders.length === 0) {
    const status = configuredProviders.length === 0 ? 503 : 403;
    const message =
      configuredProviders.length === 0
        ? "No provider API keys configured in macOS Keychain. Run: llmp provider add gemini"
        : `Virtual key '${vKey.name}' allows [${vKey.allowedProviders.join(", ")}], which are not configured in Keychain (configured: [${configuredProviders.join(", ")}]).`;
    logger?.record({
      ...logBase,
      status,
      durationMs: Date.now() - startedAt,
      error: message,
      ...formatQuotaSnap(vKey),
    });
    return sendJson(res, status, {
      error: {
        message,
        type: status === 503 ? "provider_not_configured" : "permission_error",
      },
    });
  }

  const results = await Promise.all(
    activeProviders.map(async (provider) => {
      const meta = store.getProvider(provider);
      const realKey = keychain.getSecret(provider);
      if (!meta || !realKey) return { provider, ok: false, status: 503, models: [] };

      if (meta.protocol === "chatgpt") {
        const res = await fetchChatGptModels({ keychain, store, fetchImpl });
        const normalized = (res.models || []).map((m) => ({
          id: m.id,
          object: "model",
          created: 0,
          owned_by: "chatgpt",
        }));
        if (res.ok) registerDiscoveredModels(provider, normalized.map((m) => m.id));
        return {
          provider,
          targetUrl: "https://chatgpt.com/backend-api/codex/models",
          ok: res.ok,
          status: res.status || 200,
          models: normalized,
        };
      }

      if (meta.protocol === "sap-ai-core") {
        const res = await fetchSapAiCoreModels({ keychain, fetchImpl });
        const normalized = (res.models || []).map((m) => ({
          id: m.id,
          object: "model",
          created: 0,
          owned_by: "sap-ai-core",
        }));
        if (res.ok) registerDiscoveredModels(provider, normalized.map((m) => m.id));
        return {
          provider,
          targetUrl: `${meta.baseUrl}/v2/lm/deployments`,
          ok: res.ok,
          status: res.status || 200,
          models: normalized,
        };
      }

      let targetUrl;
      const headers = { accept: "application/json" };
      if (provider === "gemini") {
        targetUrl = joinUpstreamUrl(meta.baseUrl, "/v1beta/openai/models");
        headers["authorization"] = `Bearer ${realKey}`;
      } else if (provider === "anthropic" || meta.protocol === "anthropic") {
        targetUrl = joinUpstreamUrl(meta.baseUrl, "/v1/models");
        headers["x-api-key"] = realKey;
        headers["anthropic-version"] = "2023-06-01";
      } else {
        targetUrl = joinUpstreamUrl(meta.baseUrl, "/v1/models");
        if (realKey !== "local") {
          headers["authorization"] = `Bearer ${realKey}`;
        }
      }

      try {
        const upRes = await fetchImpl(targetUrl, { method: "GET", headers });
        const rawText = await upRes.text();
        if (!upRes.ok) {
          return {
            provider,
            targetUrl: targetUrl.toString(),
            ok: false,
            status: upRes.status,
            rawText,
            models: [],
          };
        }
        const parsed = JSON.parse(rawText);
        const list = Array.isArray(parsed.data)
          ? parsed.data
          : Array.isArray(parsed.models)
            ? parsed.models
            : [];
        const normalized = list.map((item) => {
          const rawId = String(item.id || item.name || "");
          const cleanId = provider === "gemini" ? rawId.replace(/^models\//, "") : rawId;
          return {
            id: cleanId,
            object: "model",
            created:
              item.created ??
              (item.created_at ? Math.floor(Date.parse(item.created_at) / 1000) : 0),
            owned_by: item.owned_by || (provider === "gemini" ? "google" : provider),
            ...(item.display_name ? { display_name: item.display_name } : {}),
          };
        });
        if (!meta.builtIn) {
          registerDiscoveredModels(
            provider,
            normalized.map((m) => m.id)
          );
        }
        return {
          provider,
          targetUrl: targetUrl.toString(),
          ok: true,
          status: 200,
          models: normalized,
        };
      } catch (err) {
        return {
          provider,
          targetUrl: targetUrl?.toString() || null,
          ok: false,
          status: 502,
          rawText: JSON.stringify({
            error: {
              message: err instanceof Error ? err.message : String(err),
              type: "upstream_error",
            },
          }),
          models: [],
        };
      }
    })
  );

  const attributedProvider =
    activeProviders.length === 1 ? activeProviders[0] : activeProviders.join("+");

  if (results.length === 1 && !results[0].ok && results[0].rawText) {
    const single = results[0];
    const buf = Buffer.from(single.rawText, "utf8");
    res.writeHead(single.status, {
      "content-type": "application/json; charset=utf-8",
      "content-length": String(buf.length),
    });
    res.end(buf);
    store.recordUsage(vKey.id, single.provider, {
      inputTokens: 0,
      outputTokens: 0,
      totalTokens: 0,
    });
    const refreshed = store.findVirtualKeyById(vKey.id);
    logger?.record({
      ...logBase,
      provider: single.provider,
      mode: "aggregate-models",
      upstreamUrl: single.targetUrl,
      status: single.status,
      durationMs: Date.now() - startedAt,
      error: extractErrorSummary(single.status, single.rawText),
      ...formatQuotaSnap(refreshed),
    });
    return;
  }

  const merged = results.flatMap((r) => r.models);
  store.recordUsage(vKey.id, attributedProvider, {
    inputTokens: 0,
    outputTokens: 0,
    totalTokens: 0,
  });
  const refreshed = store.findVirtualKeyById(vKey.id);
  logger?.record({
    ...logBase,
    provider: attributedProvider,
    mode: "aggregate-models",
    upstreamUrl: results.length === 1 ? results[0].targetUrl : null,
    status: 200,
    durationMs: Date.now() - startedAt,
    ...formatQuotaSnap(refreshed),
  });
  return sendJson(res, 200, { object: "list", data: merged });
}

export async function handleProxyRequest(
  req,
  res,
  url,
  { store, keychain, fetchImpl = fetch, logger = null, outboundProxyEnabled = false }
) {
  const startedAt = Date.now();
  const method = (req.method || "GET").toUpperCase();

  const virtualToken = extractVirtualToken(req, url);
  if (!virtualToken) {
    const msg = "Missing virtual API token";
    logger?.record({
      method,
      path: url.pathname,
      status: 401,
      durationMs: Date.now() - startedAt,
      error: msg,
    });
    return sendJson(res, 401, {
      error: {
        message: `${msg} (pass via Authorization: Bearer, x-api-key, x-goog-api-key, or ?key=)`,
        type: "authentication_error",
      },
    });
  }

  const vKey = store.findVirtualKeyByToken(virtualToken);
  if (!vKey) {
    const msg = "Invalid virtual API token";
    logger?.record({
      method,
      path: url.pathname,
      status: 401,
      durationMs: Date.now() - startedAt,
      error: msg,
    });
    return sendJson(res, 401, {
      error: { message: msg, type: "authentication_error" },
    });
  }

  if (vKey.revoked) {
    const msg = `Virtual API token '${vKey.name}' is revoked`;
    logger?.record({
      method,
      path: url.pathname,
      keyId: vKey.id,
      keyName: vKey.name,
      status: 403,
      durationMs: Date.now() - startedAt,
      error: msg,
      ...formatQuotaSnap(vKey),
    });
    return sendJson(res, 403, {
      error: { message: msg, type: "permission_error" },
    });
  }

  const quotaCheck = store.checkQuota(vKey);
  if (!quotaCheck.ok) {
    logger?.record({
      method,
      path: url.pathname,
      keyId: vKey.id,
      keyName: vKey.name,
      status: 429,
      durationMs: Date.now() - startedAt,
      error: quotaCheck.reason,
      ...formatQuotaSnap(vKey),
    });
    return sendJson(res, 429, {
      error: { message: quotaCheck.reason, type: "quota_exceeded" },
    });
  }

  const hasBody = method !== "GET" && method !== "HEAD";
  let body = hasBody ? await readRequestBody(req) : undefined;
  let bodyJson = null;
  if (body && body.length > 0) {
    const ct = String(req.headers["content-type"] || "").toLowerCase();
    if (ct.includes("application/json") || body[0] === 0x7b) {
      try {
        bodyJson = JSON.parse(body.toString("utf8"));
      } catch {
        bodyJson = null;
      }
    }
  }

  const configuredProviders = store.getConfiguredProviderIds(keychain);
  const route = resolveRoute(req, url, bodyJson, vKey, configuredProviders, store);

  if (route.mode === "aggregate-models") {
    return handleAggregatedModels(
      req,
      res,
      url,
      startedAt,
      vKey,
      route.activeProviders,
      configuredProviders,
      { store, keychain, fetchImpl, logger }
    );
  }

  const { provider, mode, upstreamPath, rewriteModel } = route;
  let modelName =
    rewriteModel ||
    (typeof bodyJson?.model === "string" ? bodyJson.model : null) ||
    extractModelFromPath(upstreamPath);

  if (!vKey.allowedProviders.includes(provider)) {
    const msg = `Key '${vKey.name}' not allowed for '${provider}'`;
    logger?.record({
      method,
      path: url.pathname,
      provider,
      mode,
      model: modelName,
      keyId: vKey.id,
      keyName: vKey.name,
      status: 403,
      durationMs: Date.now() - startedAt,
      error: msg,
      ...formatQuotaSnap(vKey),
    });
    return sendJson(res, 403, {
      error: {
        message: `Virtual token '${vKey.name}' is not allowed to access provider '${provider}' (allowed: ${vKey.allowedProviders.join(", ")})`,
        type: "permission_error",
      },
    });
  }

  const providerMeta = store.getProvider(provider);
  const realKey = keychain.getSecret(provider);
  if (!providerMeta || !realKey) {
    const msg = `Provider '${provider}' not configured in Keychain`;
    logger?.record({
      method,
      path: url.pathname,
      provider,
      mode,
      model: modelName,
      keyId: vKey.id,
      keyName: vKey.name,
      status: 503,
      durationMs: Date.now() - startedAt,
      error: msg,
      ...formatQuotaSnap(vKey),
    });
    return sendJson(res, 503, {
      error: {
        message: `Provider '${provider}' is not configured in macOS Keychain. Run: llmp provider add ${provider}`,
        type: "provider_not_configured",
      },
    });
  }

  if (bodyJson && typeof bodyJson.model === "string") {
    if (rewriteModel) {
      bodyJson.model = rewriteModel;
      body = Buffer.from(JSON.stringify(bodyJson), "utf8");
    } else if (mode === "gemini-openai" && bodyJson.model.startsWith("models/")) {
      bodyJson.model = bodyJson.model.slice("models/".length);
      modelName = bodyJson.model;
      body = Buffer.from(JSON.stringify(bodyJson), "utf8");
    }
  }

  // Local Privacy & Secret Shield (only custom localhost providers like Ollama default to local bypass)
  const isLocalProv = !providerMeta.builtIn && isLocalhostUrl(providerMeta.baseUrl);
  const effectivePrivacy = resolveEffectivePrivacy(store.getPrivacy?.(), {
    provider,
    isLocalProvider: isLocalProv,
    model: modelName,
  });

  if (effectivePrivacy.requireOutboundProxy && !outboundProxyEnabled && !isLocalProv) {
    const msg = `Privacy Shield blocked '${provider}': Outbound IP Proxy is required by policy but currently off.`;
    store.recordPrivacyEvent?.({ blockedCategory: "ip_leak" });
    logger?.record({
      method,
      path: url.pathname,
      provider,
      mode,
      model: modelName,
      keyId: vKey.id,
      keyName: vKey.name,
      status: 503,
      durationMs: Date.now() - startedAt,
      privacyBlocked: "ip_leak",
      error: msg,
      ...formatQuotaSnap(vKey),
    });
    return sendJson(res, 503, {
      error: { message: msg, type: "privacy_proxy_required" },
    });
  }

  const vault = getVaultForKey(vKey.id);
  const captureDetails = Boolean(logger?.isDeepInspectActive?.());
  let privacyMaskedCount = 0;
  let privacyCategories = null;
  let privacyInspection = null;

  if (bodyJson && effectivePrivacy.active) {
    const sanitized = await sanitizeRequestPayload(bodyJson, effectivePrivacy, vault, {
      provider,
      captureDetails,
    });
    if (sanitized.blocked) {
      store.recordPrivacyEvent?.({ blockedCategory: sanitized.blocked.category });
      logger?.record({
        method,
        path: url.pathname,
        provider,
        mode,
        model: modelName,
        keyId: vKey.id,
        keyName: vKey.name,
        status: 400,
        durationMs: Date.now() - startedAt,
        privacyBlocked: sanitized.blocked.category,
        privacyCategories: [sanitized.blocked.category],
        inspection: sanitized.details,
        error: sanitized.blocked.message,
        ...formatQuotaSnap(vKey),
      });
      return sendJson(res, 400, {
        error: {
          message: sanitized.blocked.message,
          type: "privacy_shield_blocked",
          category: sanitized.blocked.category,
        },
      });
    }
    if (sanitized.mutated) {
      bodyJson = sanitized.bodyJson;
      body = Buffer.from(JSON.stringify(bodyJson), "utf8");
      privacyMaskedCount = sanitized.totalMasked;
      if (privacyMaskedCount > 0) {
        privacyCategories = Object.keys(sanitized.counts || {});
        if (captureDetails && sanitized.details?.length) {
          privacyInspection = sanitized.details;
        }
        store.recordPrivacyEvent?.({
          maskedCount: privacyMaskedCount,
          counts: sanitized.counts,
        });
      }
    }
  }

  let upstreamUrl = joinUpstreamUrl(providerMeta.baseUrl, upstreamPath, url.searchParams);
  let upstreamRes;
  let httpTrace = null;

  if (mode === "chatgpt" || mode === "sap-ai-core") {
    if (captureDetails) {
      const incoming = maskHeaderMap(req.headers);
      const outbound = { authorization: "Bearer ••••••••", "content-type": "application/json" };
      const stripped = Object.keys(incoming).filter(
        (k) => !HOP_BY_HOP_HEADERS.has(k) && !STRIP_CLIENT_AUTH_HEADERS.has(k) && !(k in outbound)
      );
      httpTrace = {
        incomingHeaders: incoming,
        strippedHeaders: stripped,
        outboundHeaders: outbound,
        outboundPayload: buildPayloadPreview(bodyJson, body),
      };
    }
    try {
      const special =
        mode === "chatgpt"
          ? await callChatGptCodex({ bodyJson, upstreamPath, keychain, store, fetchImpl })
          : await callSapAiCore({ bodyJson, upstreamPath, keychain, fetchImpl });
      upstreamRes = special.response;
      upstreamUrl = new URL(special.upstreamUrl);
    } catch (err) {
      const msg = `Upstream ${provider} failed: ${err instanceof Error ? err.message : String(err)}`;
      logger?.record({
        method,
        path: url.pathname,
        provider,
        mode,
        upstreamUrl: upstreamUrl.toString(),
        model: modelName,
        keyId: vKey.id,
        keyName: vKey.name,
        status: 502,
        durationMs: Date.now() - startedAt,
        httpTrace,
        error: msg,
        ...formatQuotaSnap(vKey),
      });
      return sendJson(res, 502, {
        error: { message: msg, type: "upstream_error" },
      });
    }
  } else {
    const headers = new Headers();
    for (const [k, v] of Object.entries(req.headers)) {
      if (v === undefined) continue;
      const lower = k.toLowerCase();
      if (HOP_BY_HOP_HEADERS.has(lower)) continue;
      if (STRIP_CLIENT_AUTH_HEADERS.has(lower)) continue;
      if (Array.isArray(v)) {
        for (const item of v) headers.append(k, item);
      } else {
        headers.set(k, v);
      }
    }

    let strippedHeaders = [];
    if (effectivePrivacy.stripClientHeaders && !isLocalProv) {
      strippedHeaders = scrubOutboundHeaders(headers, { mode }) || [];
    }

    if (mode === "openai" || mode === "gemini-openai" || mode === "anthropic-openai") {
      if (realKey !== "local") {
        headers.set("authorization", `Bearer ${realKey}`);
      }
    } else if (mode === "anthropic-native") {
      if (realKey !== "local") {
        headers.set("x-api-key", realKey);
      }
      if (!headers.has("anthropic-version")) {
        headers.set("anthropic-version", "2023-06-01");
      }
    } else if (mode === "gemini-native") {
      headers.set("x-goog-api-key", realKey);
    }

    if (captureDetails) {
      httpTrace = {
        incomingHeaders: maskHeaderMap(req.headers),
        strippedHeaders,
        outboundHeaders: maskHeaderMap(headers),
        outboundPayload: buildPayloadPreview(bodyJson, body),
      };
    }

    try {
      upstreamRes = await fetchImpl(upstreamUrl, {
        method,
        headers,
        body: hasBody && body && body.length > 0 ? body : undefined,
        redirect: "manual",
      });
    } catch (err) {
      const msg = `Upstream ${provider} failed: ${err instanceof Error ? err.message : String(err)}`;
      logger?.record({
        method,
        path: url.pathname,
        provider,
        mode,
        upstreamUrl: upstreamUrl.toString(),
        model: modelName,
        keyId: vKey.id,
        keyName: vKey.name,
        status: 502,
        durationMs: Date.now() - startedAt,
        httpTrace,
        error: msg,
        ...formatQuotaSnap(vKey),
      });
      return sendJson(res, 502, {
        error: { message: msg, type: "upstream_error" },
      });
    }
  }

  const resHeaders = {};
  for (const [k, v] of upstreamRes.headers.entries()) {
    if (RESPONSE_STRIP_HEADERS.has(k.toLowerCase())) continue;
    resHeaders[k] = v;
  }
  resHeaders["x-llmp-provider"] = provider;
  if (privacyMaskedCount > 0) {
    resHeaders["x-llmp-privacy-masked"] = String(privacyMaskedCount);
  }

  const shouldRehydrate =
    Boolean(effectivePrivacy.rehydrate) &&
    upstreamRes.status < 400 &&
    vault.reverseMap.size > 0;

  const contentType = (upstreamRes.headers.get("content-type") || "").toLowerCase();
  const isSse = contentType.includes("text/event-stream");

  if (isSse && upstreamRes.body) {
    res.writeHead(upstreamRes.status, resHeaders);
    const tracker = createSseUsageTracker(provider);
    const sseRehydrator = shouldRehydrate ? createSseRehydrator(vault.reverseMap) : null;
    const decoder = new TextDecoder();
    const reader = upstreamRes.body.getReader();

    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        const chunkText = decoder.decode(value, { stream: true });
        tracker.push(chunkText);
        if (sseRehydrator) {
          const rehydrated = sseRehydrator.push(chunkText);
          if (rehydrated) res.write(rehydrated);
        } else {
          res.write(value);
        }
      }
      const tailText = decoder.decode();
      tracker.push(tailText);
      if (sseRehydrator) {
        if (tailText) {
          const r = sseRehydrator.push(tailText);
          if (r) res.write(r);
        }
        const flushed = sseRehydrator.flush();
        if (flushed) res.write(flushed);
      }
    } finally {
      res.end();
      const usage = tracker.finish();
      const costUsd = estimateCostUsd(provider, modelName, usage);
      store.recordUsage(vKey.id, provider, { ...usage, costUsd });
      const refreshed = store.findVirtualKeyById(vKey.id);
      logger?.record({
        method,
        path: url.pathname,
        provider,
        mode,
        upstreamUrl: upstreamUrl.toString(),
        model: modelName,
        keyId: vKey.id,
        keyName: vKey.name,
        status: upstreamRes.status,
        durationMs: Date.now() - startedAt,
        stream: true,
        ...usage,
        costUsd,
        privacyMasked: privacyMaskedCount,
        privacyCategories,
        inspection: privacyInspection,
        httpTrace,
        ...formatQuotaSnap(refreshed),
      });
    }
    return;
  }

  let buf = Buffer.from(await upstreamRes.arrayBuffer());
  const text = contentType.includes("json") || upstreamRes.status >= 400 ? buf.toString("utf8") : "";
  const usage = contentType.includes("json")
    ? extractUsageFromJson(provider, text)
    : { inputTokens: 0, outputTokens: 0, totalTokens: 0 };

  if (shouldRehydrate && contentType.includes("json") && text) {
    const rehydratedJson = rehydrateJsonResponseText(text, vault.reverseMap);
    buf = Buffer.from(rehydratedJson, "utf8");
  }

  resHeaders["content-length"] = String(buf.length);
  res.writeHead(upstreamRes.status, resHeaders);
  res.end(buf);

  const costUsd = estimateCostUsd(provider, modelName, usage);
  store.recordUsage(vKey.id, provider, { ...usage, costUsd });
  const refreshed = store.findVirtualKeyById(vKey.id);
  logger?.record({
    method,
    path: url.pathname,
    provider,
    mode,
    upstreamUrl: upstreamUrl.toString(),
    model: modelName,
    keyId: vKey.id,
    keyName: vKey.name,
    status: upstreamRes.status,
    durationMs: Date.now() - startedAt,
    stream: false,
    ...usage,
    costUsd,
    privacyMasked: privacyMaskedCount,
    privacyCategories,
    inspection: privacyInspection,
    httpTrace,
    error: extractErrorSummary(upstreamRes.status, text),
    ...formatQuotaSnap(refreshed),
  });
}
