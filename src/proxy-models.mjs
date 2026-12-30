import { fetchChatGptModels } from "./auth-chatgpt.mjs";
import { fetchSapAiCoreModels } from "./auth-sap-aicore.mjs";
import { joinUpstreamUrl, registerDiscoveredModels } from "./models.mjs";
import { isLocalhostUrl } from "./store.mjs";
import { formatQuotaSnap, sendJson } from "./proxy-util.mjs";

export async function handleAggregatedModels(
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
