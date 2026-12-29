import crypto from "node:crypto";

// SAP AI Core OAuth2 client-credentials auth, live deployment discovery, and inference routing.
// Service Key JSON is stored strictly inside macOS Keychain (`provider:sap-ai-core`).

const tokenCache = new Map(); // cacheKey -> { accessToken, expiresAt }
const deploymentCache = new Map(); // cacheKey -> { fetchedAt, items, orchestrationUrl }
const DEPLOYMENT_TTL_MS = 5 * 60 * 1000;
const OPENAI_API_VERSION = "2024-10-21";

export function parseSapServiceKey(raw) {
  if (!raw || typeof raw !== "string") {
    throw new Error("SAP AI Core service key JSON is required");
  }
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new Error("Invalid JSON — paste your SAP AI Core service key JSON (aicore-service-key.json)");
  }

  const aiApiUrl = String(
    parsed?.serviceurls?.AI_API_URL || parsed?.AI_API_URL || parsed?.aiApiUrl || ""
  )
    .trim()
    .replace(/\/+$/, "");
  const authUrl = String(parsed?.url || parsed?.authUrl || "")
    .trim()
    .replace(/\/+$/, "");
  const clientId = String(parsed?.clientid || parsed?.clientId || "").trim();
  const clientSecret = String(parsed?.clientsecret || parsed?.clientSecret || "").trim();
  const resourceGroup = String(parsed?.resourceGroup || parsed?.resource_group || "default").trim() || "default";

  if (!aiApiUrl || !authUrl || !clientId || !clientSecret) {
    throw new Error(
      "SAP AI Core service key JSON must contain serviceurls.AI_API_URL, url, clientid, and clientsecret"
    );
  }

  return {
    aiApiUrl,
    authUrl,
    clientId,
    clientSecret,
    resourceGroup,
    identityZone: parsed?.identityzone || null,
  };
}

export function sapKeyHint(parsed) {
  if (parsed.identityZone) return `${parsed.identityZone} (${parsed.resourceGroup})`;
  try {
    return `${new URL(parsed.aiApiUrl).hostname} (${parsed.resourceGroup})`;
  } catch {
    return `SAP AI Core (${parsed.resourceGroup})`;
  }
}

export async function getSapAccessToken(serviceKey, fetchImpl = fetch) {
  const cacheKey = `${serviceKey.authUrl}:${serviceKey.clientId}`;
  const cached = tokenCache.get(cacheKey);
  if (cached && cached.expiresAt - Date.now() > 60_000) {
    return cached.accessToken;
  }

  const tokenEndpoint = serviceKey.authUrl.endsWith("/oauth/token")
    ? serviceKey.authUrl
    : `${serviceKey.authUrl}/oauth/token`;

  const body = new URLSearchParams({
    grant_type: "client_credentials",
    client_id: serviceKey.clientId,
    client_secret: serviceKey.clientSecret,
  });

  const res = await fetchImpl(tokenEndpoint, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      accept: "application/json",
    },
    body: body.toString(),
  });

  const text = await res.text();
  if (!res.ok) {
    throw new Error(`SAP AI Core OAuth token request failed (HTTP ${res.status}): ${text.slice(0, 140)}`);
  }

  const data = JSON.parse(text);
  if (!data.access_token) {
    throw new Error("SAP AI Core OAuth response missing access_token");
  }

  const expiresIn = Number(data.expires_in) || 3600;
  tokenCache.set(cacheKey, {
    accessToken: data.access_token,
    expiresAt: Date.now() + expiresIn * 1000,
  });
  return data.access_token;
}

export async function listSapDeployments(serviceKey, { forceRefresh = false, fetchImpl = fetch } = {}) {
  const cacheKey = `${serviceKey.aiApiUrl}:${serviceKey.resourceGroup}`;
  const cached = deploymentCache.get(cacheKey);
  if (!forceRefresh && cached && Date.now() - cached.fetchedAt < DEPLOYMENT_TTL_MS) {
    return cached;
  }

  const token = await getSapAccessToken(serviceKey, fetchImpl);
  const url = `${serviceKey.aiApiUrl}/v2/lm/deployments?status=RUNNING`;
  const res = await fetchImpl(url, {
    headers: {
      accept: "application/json",
      authorization: `Bearer ${token}`,
      "AI-Resource-Group": serviceKey.resourceGroup,
    },
  });

  const text = await res.text();
  if (!res.ok) {
    throw new Error(`SAP AI Core deployments list failed (HTTP ${res.status}): ${text.slice(0, 140)}`);
  }

  const data = JSON.parse(text);
  const resources = Array.isArray(data.resources) ? data.resources : [];
  const items = [];
  let orchestrationUrl = null;

  for (const dep of resources) {
    const depUrl = String(dep.deploymentUrl || "").trim().replace(/\/+$/, "");
    if (!depUrl) continue;

    if (dep.scenarioId === "orchestration") {
      orchestrationUrl = depUrl;
      continue;
    }

    const modelObj = dep?.details?.resources?.backend_details?.model || {};
    const modelName = String(modelObj.name || dep.configurationName || dep.id || "").trim();
    if (!modelName) continue;

    items.push({
      id: dep.id,
      modelName,
      modelVersion: modelObj.version || null,
      scenarioId: dep.scenarioId || "foundation-models",
      deploymentUrl: depUrl,
      createdAt: dep.createdAt || null,
    });
  }

  // Prefer newest deployment when multiple deployments serve the same model
  items.sort((a, b) => String(b.createdAt || "").localeCompare(String(a.createdAt || "")));

  const snapshot = { fetchedAt: Date.now(), items, orchestrationUrl };
  deploymentCache.set(cacheKey, snapshot);
  return snapshot;
}

export async function fetchSapAiCoreModels({ keychain, fetchImpl = fetch, forceRefresh = false }) {
  const start = Date.now();
  try {
    const raw = keychain.getSecret("sap-ai-core");
    if (!raw) {
      return {
        ok: false,
        provider: "sap-ai-core",
        status: 503,
        durationMs: 0,
        count: 0,
        models: [],
        error: "SAP AI Core service key not configured in Keychain",
      };
    }
    const sk = parseSapServiceKey(raw);
    const { items, orchestrationUrl } = await listSapDeployments(sk, { forceRefresh, fetchImpl });

    const seen = new Set();
    const models = [];
    for (const dep of items) {
      if (seen.has(dep.modelName)) continue;
      seen.add(dep.modelName);
      models.push({
        id: dep.modelName,
        displayName: `SAP deployment ${dep.id}${dep.modelVersion ? ` (${dep.modelVersion})` : ""}`,
        inputTokenLimit: null,
        outputTokenLimit: null,
      });
    }

    if (models.length === 0 && orchestrationUrl) {
      models.push({
        id: "orchestration",
        displayName: "SAP AI Core Orchestration Deployment",
        inputTokenLimit: null,
        outputTokenLimit: null,
      });
    }

    models.sort((a, b) => a.id.localeCompare(b.id));
    return {
      ok: true,
      provider: "sap-ai-core",
      status: 200,
      durationMs: Date.now() - start,
      count: models.length,
      models,
    };
  } catch (err) {
    return {
      ok: false,
      provider: "sap-ai-core",
      status: 502,
      durationMs: Date.now() - start,
      count: 0,
      models: [],
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

function matchDeployment(deployments, requestedModel) {
  if (!deployments.length) return null;
  if (!requestedModel) return deployments[0];
  const clean = requestedModel.trim().toLowerCase().replace(/^sap-ai-core[:/]/, "");

  return (
    deployments.find((d) => d.modelName.toLowerCase() === clean) ||
    deployments.find((d) => d.id.toLowerCase() === clean) ||
    deployments.find((d) => d.modelName.toLowerCase().endsWith(`--${clean}`)) ||
    deployments.find((d) => clean.includes(d.modelName.toLowerCase())) ||
    null
  );
}

export async function callSapAiCore({
  bodyJson,
  upstreamPath,
  keychain,
  fetchImpl = fetch,
}) {
  const raw = keychain.getSecret("sap-ai-core");
  if (!raw) {
    throw new Error("SAP AI Core service key not configured in Keychain");
  }
  const sk = parseSapServiceKey(raw);
  const token = await getSapAccessToken(sk, fetchImpl);
  const { items, orchestrationUrl } = await listSapDeployments(sk, { fetchImpl });

  const requestedModel = typeof bodyJson?.model === "string" ? bodyJson.model : null;
  const deployment = matchDeployment(items, requestedModel);

  const commonHeaders = new Headers({
    "content-type": "application/json",
    authorization: `Bearer ${token}`,
    "AI-Resource-Group": sk.resourceGroup,
  });

  if (!deployment) {
    if (orchestrationUrl && Array.isArray(bodyJson?.messages)) {
      const targetUrl = `${orchestrationUrl}/v2/completion`;
      const orchPayload = {
        config: {
          modules: {
            prompt_templating: {
              prompt: {
                template: bodyJson.messages.map((m) => ({
                  role: m.role || "user",
                  content: typeof m.content === "string" ? m.content : JSON.stringify(m.content || ""),
                })),
              },
              model: {
                name: requestedModel || "gpt-4o",
                params: bodyJson.max_tokens ? { max_tokens: bodyJson.max_tokens } : {},
              },
            },
          },
        },
      };
      const upRes = await fetchImpl(targetUrl, {
        method: "POST",
        headers: commonHeaders,
        body: JSON.stringify(orchPayload),
      });
      if (!upRes.ok) return { response: upRes, upstreamUrl: targetUrl };
      const orchJson = await upRes.json();
      const finalRes = orchJson?.final_result || orchJson?.orchestration_result || orchJson;
      return {
        upstreamUrl: targetUrl,
        response: new Response(JSON.stringify(finalRes), {
          status: 200,
          headers: { "content-type": "application/json; charset=utf-8" },
        }),
      };
    }

    const available = items.map((d) => d.modelName).join(", ") || "none";
    return {
      upstreamUrl: `${sk.aiApiUrl}/v2/lm/deployments`,
      response: new Response(
        JSON.stringify({
          error: {
            message: `No running SAP AI Core deployment matched model '${requestedModel || ""}'. Running models: ${available}`,
            type: "model_not_found",
          },
        }),
        { status: 404, headers: { "content-type": "application/json; charset=utf-8" } }
      ),
    };
  }

  const lowerModel = deployment.modelName.toLowerCase();

  // 1. Embeddings deployment
  if (upstreamPath.includes("/embeddings")) {
    const targetUrl = `${deployment.deploymentUrl}/embeddings?api-version=${OPENAI_API_VERSION}`;
    const res = await fetchImpl(targetUrl, {
      method: "POST",
      headers: commonHeaders,
      body: JSON.stringify(bodyJson || {}),
    });
    return { response: res, upstreamUrl: targetUrl };
  }

  // 2. Anthropic / Bedrock Claude deployment on SAP AI Core
  if (lowerModel.startsWith("anthropic--") || lowerModel.includes("claude")) {
    if (upstreamPath.includes("/messages")) {
      const invokeBody = {
        anthropic_version: "bedrock-2023-05-31",
        max_tokens: bodyJson?.max_tokens || 4096,
        messages: bodyJson?.messages || [],
        ...(bodyJson?.system ? { system: bodyJson.system } : {}),
        ...(bodyJson?.temperature !== undefined ? { temperature: bodyJson.temperature } : {}),
      };
      const targetUrl = `${deployment.deploymentUrl}/invoke`;
      const res = await fetchImpl(targetUrl, {
        method: "POST",
        headers: commonHeaders,
        body: JSON.stringify(invokeBody),
      });
      return { response: res, upstreamUrl: targetUrl };
    }

    // OpenAI /v1/chat/completions -> SAP Bedrock `/converse`
    const systemBlocks = [];
    const converseMessages = [];
    for (const m of bodyJson?.messages || []) {
      const txt = typeof m.content === "string" ? m.content : JSON.stringify(m.content || "");
      if (m.role === "system" || m.role === "developer") {
        if (txt) systemBlocks.push({ text: txt });
      } else {
        converseMessages.push({
          role: m.role === "assistant" ? "assistant" : "user",
          content: [{ text: txt }],
        });
      }
    }
    const targetUrl = `${deployment.deploymentUrl}/converse`;
    const upRes = await fetchImpl(targetUrl, {
      method: "POST",
      headers: commonHeaders,
      body: JSON.stringify({
        messages: converseMessages,
        ...(systemBlocks.length ? { system: systemBlocks } : {}),
        inferenceConfig: {
          maxTokens: bodyJson?.max_tokens || bodyJson?.max_completion_tokens || 4096,
        },
      }),
    });
    if (!upRes.ok) return { response: upRes, upstreamUrl: targetUrl };
    const data = await upRes.json();
    const outText = (data?.output?.message?.content || [])
      .map((c) => c.text || "")
      .join("");
    const inp = Number(data?.usage?.inputTokens || 0);
    const out = Number(data?.usage?.outputTokens || 0);
    return {
      upstreamUrl: targetUrl,
      response: new Response(
        JSON.stringify({
          id: `chatcmpl_${crypto.randomBytes(10).toString("hex")}`,
          object: "chat.completion",
          created: Math.floor(Date.now() / 1000),
          model: deployment.modelName,
          choices: [{ index: 0, message: { role: "assistant", content: outText }, finish_reason: "stop" }],
          usage: { prompt_tokens: inp, completion_tokens: out, total_tokens: inp + out },
        }),
        { status: 200, headers: { "content-type": "application/json; charset=utf-8" } }
      ),
    };
  }

  // 3. Standard Azure OpenAI / Foundation-Models Chat Completions deployment on SAP AI Core
  const targetUrl = `${deployment.deploymentUrl}/chat/completions?api-version=${OPENAI_API_VERSION}`;
  const fwdBody = { ...(bodyJson || {}) };
  fwdBody.model = deployment.modelName;
  const res = await fetchImpl(targetUrl, {
    method: "POST",
    headers: commonHeaders,
    body: JSON.stringify(fwdBody),
  });
  return { response: res, upstreamUrl: targetUrl };
}
