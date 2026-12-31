import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import { pathToFileURL } from "node:url";
import {
  CHATGPT_CODEX_BASE_URL,
  getChatGptLoginStatus,
  startChatGptOAuthLogin,
  tryReadCodexCliAuth,
} from "./auth-chatgpt.mjs";
import { parseSapServiceKey, sapKeyHint } from "./auth-sap-aicore.mjs";
import {
  createMacKeychain,
  KNOWN_PROVIDER_PRESETS,
  maskSecret,
  normalizeProviderId,
} from "./keychain.mjs";
import { createActivityLogger } from "./logger.mjs";
import { fetchProviderModels, joinUpstreamUrl } from "./models.mjs";
import { closeNerWorker, detectAppleNerSpans } from "./ner-bridge.mjs";
import { downloadNeuralModel, getNeuralModelStatus } from "./neural-model.mjs";
import { getFullProviderCatalog } from "./provider-catalog.mjs";
import {
  createPrivacyVault,
  resolveEffectivePrivacy,
  sanitizeText,
  scanSensitiveSpans,
} from "./privacy.mjs";
import { createStore, isLocalhostUrl, OUTBOUND_PROXY_KEY, writeRuntimeInfo } from "./store.mjs";
import { createDirectFetch, createTunneledFetch, maskProxyUrl, parseOutboundProxyUrl } from "./tunnel.mjs";
import { handleProxyRequest, isProxyPath } from "./proxy.mjs";

function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(body),
  });
  res.end(body);
}

async function readJsonBody(req) {
  const chunks = [];
  let total = 0;
  for await (const chunk of req) {
    total += chunk.length;
    if (total > 1024 * 1024) {
      throw new Error("Request body too large");
    }
    chunks.push(chunk);
  }
  if (chunks.length === 0) return {};
  return JSON.parse(Buffer.concat(chunks).toString("utf8"));
}

function isAllowedLocalHost(hostHeader) {
  if (!hostHeader) return true;
  const host = hostHeader.split(":")[0].toLowerCase();
  return host === "127.0.0.1" || host === "localhost" || host === "[::1]";
}

function verifyAdminToken(req, expectedToken) {
  const header = req.headers["x-llmp-admin"];
  if (typeof header !== "string" || !header) return false;
  const a = Buffer.from(header, "utf8");
  const b = Buffer.from(expectedToken, "utf8");
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

async function runProviderConnectionTest(providerId, store, keychain, fetchImpl) {
  const meta = store.getProvider(providerId);
  const key = keychain.getSecret(providerId);
  if (!meta || !key) {
    return {
      ok: false,
      status: 503,
      durationMs: 0,
      modelCount: 0,
      message: "Not configured in Keychain",
    };
  }

  const start = Date.now();
  const protocol =
    meta.protocol ||
    (providerId === "gemini" ? "gemini" : providerId === "anthropic" ? "anthropic" : "openai");

  if (protocol === "chatgpt" || protocol === "sap-ai-core") {
    const res = await fetchProviderModels(providerId, { store, keychain, fetchImpl });
    return {
      ok: res.ok,
      status: res.status || (res.ok ? 200 : 502),
      durationMs: res.durationMs,
      modelCount: res.count || 0,
      message: res.ok
        ? `OK · ${res.count} models (${res.durationMs}ms)`
        : res.error || "Connection failed",
    };
  }

  let url;
  const headers = { accept: "application/json" };
  if (protocol === "gemini") {
    url = joinUpstreamUrl(meta.baseUrl, "/v1beta/models");
    url.searchParams.set("pageSize", "25");
    headers["x-goog-api-key"] = key;
  } else if (protocol === "anthropic") {
    url = joinUpstreamUrl(meta.baseUrl, "/v1/models");
    url.searchParams.set("limit", "25");
    headers["x-api-key"] = key;
    headers["anthropic-version"] = "2023-06-01";
  } else {
    url = joinUpstreamUrl(meta.baseUrl, "/v1/models");
    if (key !== "local") {
      headers["authorization"] = `Bearer ${key}`;
    }
  }

  try {
    const res = await fetchImpl(url, { headers });
    const durationMs = Date.now() - start;
    const text = await res.text();
    if (!res.ok) {
      let msg = `HTTP ${res.status}`;
      try {
        const j = JSON.parse(text);
        if (j?.error?.message) msg = j.error.message;
      } catch {}
      return {
        ok: false,
        status: res.status,
        durationMs,
        modelCount: 0,
        message: msg.slice(0, 140),
      };
    }
    const parsed = JSON.parse(text);
    const modelCount = (parsed.models || parsed.data || []).length;
    return {
      ok: true,
      status: 200,
      durationMs,
      modelCount,
      message: `OK · ${modelCount}+ models (${durationMs}ms)`,
    };
  } catch (err) {
    return {
      ok: false,
      status: 502,
      durationMs: Date.now() - start,
      modelCount: 0,
      message: err instanceof Error ? err.message : String(err),
    };
  }
}

export function createProxyServer({
  store = createStore(),
  keychain = createMacKeychain(),
  logger = createActivityLogger({ dataDir: store.dataDir }),
  fetchImpl = createDirectFetch(),
  port = Number(process.env.PORT) || 8787,
  requireAdminToken = true,
} = {}) {
  const adminToken = store.getAdminToken();

  function resolveUpstreamFetch() {
    const cfg = store.getOutboundProxy(keychain);
    if (!cfg.enabled) return fetchImpl;
    const proxyUrl = keychain.getSecret(OUTBOUND_PROXY_KEY);
    if (!proxyUrl) return fetchImpl;
    return createTunneledFetch(proxyUrl);
  }

  function handleSaveProvider(rawId, body) {
    const providerId = normalizeProviderId(rawId);
    if (!providerId) {
      throw new Error("Invalid provider ID (use lowercase letters, numbers, hyphens, or underscores)");
    }

    const existing = store.getProvider(providerId);
    const preset = KNOWN_PROVIDER_PRESETS[providerId];
    const effectiveProtocol = body.protocol ?? existing?.protocol ?? preset?.protocol;

    // SAP AI Core service key JSON handling
    if (providerId === "sap-ai-core" || effectiveProtocol === "sap-ai-core") {
      const rawJson = body.serviceKeyJson ?? body.apiKey;
      const resourceGroup =
        typeof body.resourceGroup === "string" && body.resourceGroup.trim()
          ? body.resourceGroup.trim()
          : undefined;

      if (rawJson !== undefined && String(rawJson).trim() !== "") {
        const parsed = parseSapServiceKey(String(rawJson));
        const storedObj = JSON.parse(String(rawJson));
        if (resourceGroup) storedObj.resourceGroup = resourceGroup;
        const normalizedParsed = parseSapServiceKey(JSON.stringify(storedObj));
        keychain.setSecret(providerId, JSON.stringify(storedObj));
        store.upsertProvider(providerId, {
          label: body.label || existing?.label || "SAP AI Core",
          baseUrl: normalizedParsed.aiApiUrl,
          protocol: "sap-ai-core",
          keyHint: sapKeyHint(normalizedParsed),
        });
        return providerId;
      }

      if (resourceGroup && keychain.hasSecret(providerId)) {
        const curRaw = keychain.getSecret(providerId);
        const storedObj = JSON.parse(curRaw);
        storedObj.resourceGroup = resourceGroup;
        const normalizedParsed = parseSapServiceKey(JSON.stringify(storedObj));
        keychain.setSecret(providerId, JSON.stringify(storedObj));
        store.upsertProvider(providerId, {
          label: body.label || existing?.label || "SAP AI Core",
          baseUrl: normalizedParsed.aiApiUrl,
          protocol: "sap-ai-core",
          keyHint: sapKeyHint(normalizedParsed),
        });
        return providerId;
      }

      throw new Error("Provide SAP AI Core service key JSON");
    }

    const effectiveUrl = body.baseUrl ?? existing?.baseUrl ?? preset?.baseUrl;
    const effectiveLabel = body.label ?? existing?.label ?? preset?.label;

    let secret = body.apiKey !== undefined ? String(body.apiKey).trim() : null;
    if (secret === "" && effectiveUrl && isLocalhostUrl(effectiveUrl)) {
      secret = "local";
    }

    let keyHint;
    if (secret !== null) {
      if (!secret) throw new Error("apiKey cannot be empty");
      keychain.setSecret(providerId, secret);
      keyHint = maskSecret(secret);
    }

    store.upsertProvider(providerId, {
      label: effectiveLabel,
      baseUrl: effectiveUrl,
      protocol: effectiveProtocol,
      ...(keyHint !== undefined ? { keyHint } : {}),
    });

    return providerId;
  }

  const server = http.createServer(async (req, res) => {
    try {
      if (!isAllowedLocalHost(req.headers.host)) {
        return sendJson(res, 403, { error: "Forbidden host" });
      }

      const url = new URL(req.url || "/", `http://127.0.0.1:${port}`);
      const pathname = url.pathname;
      const method = (req.method || "GET").toUpperCase();

      // 1. Fast health check (<1ms)
      if (method === "GET" && pathname === "/health") {
        const addr = server.address();
        const actualPort = typeof addr === "object" && addr ? addr.port : port;
        return sendJson(res, 200, {
          ok: true,
          pid: process.pid,
          port: actualPort,
        });
      }

      // 2. LLM Proxy routes (including dynamic custom provider prefixes)
      if (isProxyPath(pathname, store)) {
        const outboundCfg = store.getOutboundProxy(keychain);
        return await handleProxyRequest(req, res, url, {
          store,
          keychain,
          fetchImpl: resolveUpstreamFetch(),
          logger,
          outboundProxyEnabled: outboundCfg.enabled,
        });
      }

      // 3. Local IPC API (`/_llmp/*`) for CLI and macOS companion
      if (pathname.startsWith("/_llmp/")) {
        if (requireAdminToken && !verifyAdminToken(req, adminToken)) {
          return sendJson(res, 401, { error: "Unauthorized local IPC request" });
        }

        if (method === "GET" && pathname === "/_llmp/state") {
          return sendJson(res, 200, {
            pid: process.pid,
            configYamlPath: store.configYamlPath,
            providers: store.getProviders(keychain),
            outboundProxy: store.getOutboundProxy(keychain),
            privacy: store.getPrivacy(),
            privacyStats: store.getPrivacyStats(),
            neuralModel: getNeuralModelStatus(store.dataDir),
            deepInspect: logger.getDeepInspectStatus(),
            virtualKeys: store.listVirtualKeys(),
            recentActivity: logger.list(60),
          });
        }

        if (pathname === "/_llmp/debug-inspect") {
          if (method === "GET") {
            return sendJson(res, 200, logger.getDeepInspectStatus());
          }
          if (method === "POST") {
            const body = await readJsonBody(req);
            return sendJson(res, 200, logger.setDeepInspectMinutes(body.minutes ?? 0));
          }
        }

        const actItemMatch = pathname.match(/^\/_llmp\/activity\/(req_[a-f0-9]+)$/);
        if (actItemMatch && method === "DELETE") {
          const deleted = logger.deleteById(actItemMatch[1]);
          if (!deleted) return sendJson(res, 404, { error: "Log entry not found" });
          return sendJson(res, 200, { ok: true });
        }

        if (pathname === "/_llmp/privacy") {
          if (method === "GET") {
            return sendJson(res, 200, {
              privacy: store.getPrivacy(),
              privacyStats: store.getPrivacyStats(),
              configYamlPath: store.configYamlPath,
            });
          }
          if (method === "PUT" || method === "PATCH") {
            const body = await readJsonBody(req);
            const updated = store.updatePrivacy(body);
            return sendJson(res, 200, {
              privacy: updated,
              privacyStats: store.getPrivacyStats(),
            });
          }
        }

        if (pathname === "/_llmp/privacy/neural-model") {
          if (method === "GET") {
            return sendJson(res, 200, getNeuralModelStatus(store.dataDir));
          }
          if (method === "POST") {
            req.setTimeout(0);
            res.setTimeout(0);
            const status = await downloadNeuralModel({ dataDir: store.dataDir });
            await detectAppleNerSpans("Warm up Jane Doe", { engine: "neural" });
            return sendJson(res, 200, getNeuralModelStatus(store.dataDir) || status);
          }
        }

        if (method === "POST" && pathname === "/_llmp/privacy/preview") {
          const body = await readJsonBody(req);
          const sampleText = String(body.text || "");
          const providerId = body.provider ? normalizeProviderId(String(body.provider)) : null;
          const provMeta = providerId ? store.getProvider(providerId) : null;
          const t0 = performance.now();

          const basePrivacy = body.overridePrivacy || store.getPrivacy();
          const effective = resolveEffectivePrivacy(basePrivacy, {
            provider: providerId,
            isLocalProvider: provMeta ? !provMeta.builtIn && isLocalhostUrl(provMeta.baseUrl) : false,
            model: body.model || null,
          });
          // For previewing detections even when secrets="block", compute both spans and masked preview
          const previewPolicy = {
            ...effective,
            detectors: {
              ...effective.detectors,
              secrets: effective.detectors?.secrets === "block" ? "redact" : effective.detectors?.secrets,
            },
          };
          const scratchVault = createPrivacyVault();
          const [rawSpans, maskedPreview] = await Promise.all([
            scanSensitiveSpans(sampleText, effective),
            sanitizeText(sampleText, previewPolicy, scratchVault),
          ]);
          const blockedSpan = rawSpans.find((s) => s.action === "block") || null;
          const durationMs = Math.round((performance.now() - t0) * 100) / 100;

          return sendJson(res, 200, {
            sanitized: maskedPreview.text,
            counts: maskedPreview.counts,
            totalDetected: rawSpans.length,
            wouldBlock: Boolean(blockedSpan),
            blockedCategory: blockedSpan?.category || null,
            durationMs,
          });
        }

        if (pathname === "/_llmp/activity") {
          if (method === "GET") {
            const limit = Number(url.searchParams.get("limit")) || 50;
            return sendJson(res, 200, { items: logger.list(limit) });
          }
          if (method === "DELETE") {
            logger.clear();
            return sendJson(res, 200, { ok: true });
          }
        }

        if (method === "GET" && pathname === "/_llmp/events") {
          res.writeHead(200, {
            "content-type": "text/event-stream; charset=utf-8",
            "cache-control": "no-cache",
            connection: "keep-alive",
          });
          res.write(": connected\n\n");

          const unsubscribe = logger.subscribe((entry) => {
            res.write(`event: activity\ndata: ${JSON.stringify(entry)}\n\n`);
          });

          const heartbeat = setInterval(() => {
            try {
              res.write(": ping\n\n");
            } catch {}
          }, 15000);
          heartbeat.unref();

          req.on("close", () => {
            clearInterval(heartbeat);
            unsubscribe();
          });
          return;
        }

        if (pathname === "/_llmp/outbound-proxy") {
          if (method === "PUT") {
            const body = await readJsonBody(req);
            if (body.url !== undefined) {
              const parsed = parseOutboundProxyUrl(body.url);
              keychain.setSecret(OUTBOUND_PROXY_KEY, parsed.normalized);
              store.updateOutboundProxy({
                enabled: body.enabled !== undefined ? Boolean(body.enabled) : true,
                urlHint: maskProxyUrl(parsed.normalized),
              });
            } else if (body.enabled !== undefined) {
              if (body.enabled && !keychain.hasSecret(OUTBOUND_PROXY_KEY)) {
                return sendJson(res, 400, { error: "Set a proxy URL first" });
              }
              store.updateOutboundProxy({ enabled: Boolean(body.enabled) });
            } else {
              return sendJson(res, 400, { error: "Provide url or enabled" });
            }
            return sendJson(res, 200, { outboundProxy: store.getOutboundProxy(keychain) });
          }
          if (method === "DELETE") {
            keychain.deleteSecret(OUTBOUND_PROXY_KEY);
            store.updateOutboundProxy({ enabled: false, urlHint: null });
            return sendJson(res, 200, { ok: true });
          }
        }

        if (method === "POST" && pathname === "/_llmp/outbound-proxy/test") {
          const proxyUrl = keychain.getSecret(OUTBOUND_PROXY_KEY);
          if (!proxyUrl) {
            return sendJson(res, 200, { ok: false, error: "No outbound proxy configured" });
          }
          const start = Date.now();
          try {
            const tunneled = createTunneledFetch(proxyUrl);
            const r = await tunneled("https://api.ipify.org?format=json", {
              headers: { accept: "application/json" },
            });
            const data = await r.json();
            return sendJson(res, 200, {
              ok: r.ok && Boolean(data.ip),
              ip: data.ip || null,
              durationMs: Date.now() - start,
              error: r.ok ? null : `HTTP ${r.status}`,
            });
          } catch (err) {
            return sendJson(res, 200, {
              ok: false,
              ip: null,
              durationMs: Date.now() - start,
              error: err instanceof Error ? err.message : String(err),
            });
          }
        }

        if (method === "POST" && pathname === "/_llmp/oauth/chatgpt/start") {
          const started = await startChatGptOAuthLogin({
            keychain,
            store,
            fetchImpl: resolveUpstreamFetch(),
          });
          // Avoid unhandled rejection if caller polls status instead of awaiting
          started.waitForCompletion.catch(() => {});
          return sendJson(res, 200, { ok: true, authorizeUrl: started.authorizeUrl });
        }

        if (method === "GET" && pathname === "/_llmp/oauth/chatgpt/status") {
          return sendJson(res, 200, {
            ...getChatGptLoginStatus(),
            configured: keychain.hasSecret("chatgpt"),
          });
        }

        if (method === "POST" && pathname === "/_llmp/oauth/chatgpt/import-codex") {
          const found = tryReadCodexCliAuth();
          if (!found) {
            return sendJson(res, 404, { error: "No ~/.codex/auth.json session found" });
          }
          keychain.setSecret("chatgpt", JSON.stringify(found));
          const hint = found.email || (found.plan ? `ChatGPT ${found.plan}` : "ChatGPT OAuth");
          store.upsertProvider("chatgpt", {
            label: "ChatGPT",
            baseUrl: CHATGPT_CODEX_BASE_URL,
            protocol: "chatgpt",
            keyHint: hint,
          });
          return sendJson(res, 200, { ok: true, email: hint });
        }

        if (method === "GET" && pathname === "/_llmp/provider-catalog") {
          const refresh = url.searchParams.get("refresh") === "1";
          const items = await getFullProviderCatalog({
            dataDir: store.dataDir,
            forceRefresh: refresh,
            fetchImpl: resolveUpstreamFetch(),
          });
          return sendJson(res, 200, { count: items.length, items });
        }

        if (method === "POST" && pathname === "/_llmp/providers") {
          const body = await readJsonBody(req);
          const id = handleSaveProvider(body.id, body);
          return sendJson(res, 201, { ok: true, id });
        }

        const provModelsMatch = pathname.match(/^\/_llmp\/providers\/([a-z0-9_-]+)\/models$/);
        if (provModelsMatch && method === "GET") {
          const providerId = normalizeProviderId(provModelsMatch[1]);
          if (!providerId || !store.getProvider(providerId)) {
            return sendJson(res, 404, { error: `Unknown provider: ${provModelsMatch[1]}` });
          }
          const result = await fetchProviderModels(providerId, {
            store,
            keychain,
            fetchImpl: resolveUpstreamFetch(),
          });
          return sendJson(res, 200, result);
        }

        const provTestMatch = pathname.match(/^\/_llmp\/providers\/([a-z0-9_-]+)\/test$/);
        if (provTestMatch && method === "POST") {
          const providerId = normalizeProviderId(provTestMatch[1]);
          if (!providerId || !store.getProvider(providerId)) {
            return sendJson(res, 404, { error: `Unknown provider: ${provTestMatch[1]}` });
          }
          const result = await runProviderConnectionTest(
            providerId,
            store,
            keychain,
            resolveUpstreamFetch()
          );
          return sendJson(res, 200, result);
        }

        const provMatch = pathname.match(/^\/_llmp\/providers\/([a-z0-9_-]+)$/);
        if (provMatch) {
          const providerId = normalizeProviderId(provMatch[1]);
          if (!providerId) {
            return sendJson(res, 404, { error: `Invalid provider: ${provMatch[1]}` });
          }
          if (method === "PUT") {
            const body = await readJsonBody(req);
            handleSaveProvider(providerId, body);
            return sendJson(res, 200, { ok: true, id: providerId });
          }
          if (method === "DELETE") {
            const result = store.removeProvider(providerId, keychain);
            if (!result.removed) {
              return sendJson(res, 404, { error: `Unknown provider: ${providerId}` });
            }
            return sendJson(res, 200, { ok: true, ...result });
          }
        }

        if (method === "POST" && pathname === "/_llmp/keys") {
          const body = await readJsonBody(req);
          const minted = store.mintVirtualKey({
            name: body.name,
            allowedProviders: body.allowedProviders,
            maxRequests: body.maxRequests ?? null,
            maxTokens: body.maxTokens ?? null,
          });
          return sendJson(res, 201, minted);
        }

        const keyMatch = pathname.match(/^\/_llmp\/keys\/([^/]+)$/);
        if (keyMatch) {
          const keyRef = decodeURIComponent(keyMatch[1]);
          if (method === "PATCH") {
            const body = await readJsonBody(req);
            const updated = store.updateVirtualKey(keyRef, body);
            if (!updated) return sendJson(res, 404, { error: "Virtual key not found" });
            return sendJson(res, 200, { key: updated });
          }
          if (method === "DELETE") {
            const deleted = store.deleteVirtualKey(keyRef);
            if (!deleted) return sendJson(res, 404, { error: "Virtual key not found" });
            return sendJson(res, 200, { ok: true });
          }
        }

        return sendJson(res, 404, { error: "Unknown IPC endpoint" });
      }

      return sendJson(res, 404, {
        error: {
          message:
            "Local LLM Proxy running. Send LLM requests to /v1/*, /v1beta/*, /<provider>/*, /gemini/*, /anthropic/*, or /openai/*. Manage with `llmp`.",
          type: "not_found",
        },
      });
    } catch (err) {
      return sendJson(res, 400, {
        error: err instanceof Error ? err.message : String(err),
      });
    }
  });

  return server;
}

const isMain =
  process.argv[1] &&
  import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href;

if (isMain) {
  const port = Number(process.env.PORT) || 8787;
  const store = createStore();
  writeRuntimeInfo(store.dataDir);
  const server = createProxyServer({ store, port });

  function writePidFile(actualPort) {
    try {
      fs.writeFileSync(
        store.pidFilePath,
        JSON.stringify({ pid: process.pid, port: actualPort, startedAt: new Date().toISOString() }),
        { mode: 0o600 }
      );
    } catch {}
  }

  function removePidFile() {
    try {
      if (fs.existsSync(store.pidFilePath)) {
        const info = JSON.parse(fs.readFileSync(store.pidFilePath, "utf8"));
        if (info.pid === process.pid) {
          fs.unlinkSync(store.pidFilePath);
        }
      }
    } catch {}
  }

  server.listen(port, "127.0.0.1", () => {
    const addr = server.address();
    const actualPort = typeof addr === "object" && addr ? addr.port : port;
    writePidFile(actualPort);
    console.log(`llmp proxy listening on http://127.0.0.1:${actualPort}`);
    console.log(`  Unified OpenAI SDK URL: http://127.0.0.1:${actualPort}/v1`);
    console.log(`  Native Gemini URL:      http://127.0.0.1:${actualPort} (or /gemini)`);
    console.log(`  Native Claude URL:      http://127.0.0.1:${actualPort} (or /anthropic)`);
  });

  for (const sig of ["SIGINT", "SIGTERM"]) {
    process.on(sig, () => {
      closeNerWorker();
      removePidFile();
      server.close(() => process.exit(0));
      setTimeout(() => process.exit(0), 1000).unref();
    });
  }
  process.on("exit", () => {
    closeNerWorker();
    removePidFile();
  });
}
