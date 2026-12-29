import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";

export const CHATGPT_CLIENT_ID = "app_EMoamEEZ73f0CkXaXp7hrann";
export const CHATGPT_AUTHORIZE_URL = "https://auth.openai.com/oauth/authorize";
export const CHATGPT_TOKEN_URL = "https://auth.openai.com/oauth/token";
export const CHATGPT_REDIRECT_URI = "http://localhost:1455/auth/callback";
export const CHATGPT_CALLBACK_PORT = 1455;
export const CHATGPT_CODEX_BASE_URL = "https://chatgpt.com/backend-api/codex";

export const CHATGPT_FALLBACK_MODELS = [
  { id: "gpt-5.4", displayName: "GPT-5.4 (ChatGPT Subscription)" },
  { id: "gpt-5.3-codex", displayName: "GPT-5.3 Codex" },
  { id: "gpt-5.2-codex", displayName: "GPT-5.2 Codex" },
  { id: "gpt-5.1-codex", displayName: "GPT-5.1 Codex" },
  { id: "gpt-5.1-codex-mini", displayName: "GPT-5.1 Codex Mini" },
  { id: "o4-mini", displayName: "o4-mini" },
  { id: "o3", displayName: "o3" },
];

function base64Url(buf) {
  return buf.toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function decodeJwtClaims(token) {
  try {
    const parts = String(token || "").split(".");
    if (parts.length < 2) return {};
    const padded = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    const json = Buffer.from(padded, "base64").toString("utf8");
    return JSON.parse(json);
  } catch {
    return {};
  }
}

export function extractAccountInfo(accessToken, idToken = null) {
  const accessClaims = decodeJwtClaims(accessToken);
  const idClaims = idToken ? decodeJwtClaims(idToken) : {};
  const authBlock =
    accessClaims["https://api.openai.com/auth"] ||
    idClaims["https://api.openai.com/auth"] ||
    {};
  const profileBlock =
    accessClaims["https://api.openai.com/profile"] ||
    idClaims["https://api.openai.com/profile"] ||
    {};

  const accountId =
    authBlock.chatgpt_account_id ||
    accessClaims.chatgpt_account_id ||
    idClaims.chatgpt_account_id ||
    null;
  const email = profileBlock.email || idClaims.email || accessClaims.email || null;
  const plan = authBlock.chatgpt_plan_type || null;

  return { accountId, email, plan };
}

export function parseStoredChatGptCreds(raw) {
  if (!raw || typeof raw !== "string") return null;
  try {
    const obj = JSON.parse(raw);
    if (obj && typeof obj.access_token === "string" && obj.access_token) {
      return obj;
    }
  } catch {}
  return null;
}

export function tryReadCodexCliAuth() {
  const candidates = [
    path.join(os.homedir(), ".codex", "auth.json"),
    path.join(os.homedir(), ".config", "codex", "auth.json"),
  ];
  for (const p of candidates) {
    if (!fs.existsSync(p)) continue;
    try {
      const raw = JSON.parse(fs.readFileSync(p, "utf8"));
      const tokens = raw.tokens || raw;
      if (tokens?.access_token) {
        const info = extractAccountInfo(tokens.access_token, tokens.id_token);
        return {
          access_token: tokens.access_token,
          refresh_token: tokens.refresh_token || null,
          expires_at: tokens.expires_at || Date.now() + 50 * 60 * 1000,
          account_id: tokens.account_id || info.accountId,
          email: info.email,
          plan: info.plan,
          source: p,
        };
      }
    } catch {}
  }
  return null;
}

export async function getValidChatGptSession({ keychain, store, fetchImpl = fetch }) {
  const raw = keychain.getSecret("chatgpt");
  const creds = parseStoredChatGptCreds(raw);
  if (!creds) {
    throw new Error("ChatGPT is not signed in. Sign in via Settings -> Providers or `llmp provider login chatgpt`.");
  }

  const now = Date.now();
  const needsRefresh =
    creds.refresh_token &&
    typeof creds.expires_at === "number" &&
    creds.expires_at - now < 120_000;

  if (!needsRefresh) {
    return creds;
  }

  const form = new URLSearchParams({
    grant_type: "refresh_token",
    refresh_token: creds.refresh_token,
    client_id: CHATGPT_CLIENT_ID,
  });

  const res = await fetchImpl(CHATGPT_TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
    body: form.toString(),
  });

  if (!res.ok) {
    // If token hasn't actually expired yet, fall back to existing access_token
    if (typeof creds.expires_at === "number" && creds.expires_at > now) {
      return creds;
    }
    throw new Error(`ChatGPT OAuth token refresh failed (HTTP ${res.status}). Sign in again.`);
  }

  const data = await res.json();
  const info = extractAccountInfo(data.access_token, data.id_token);
  const updated = {
    access_token: data.access_token,
    refresh_token: data.refresh_token || creds.refresh_token,
    expires_at: now + (Number(data.expires_in) || 3600) * 1000,
    account_id: info.accountId || creds.account_id || null,
    email: info.email || creds.email || null,
    plan: info.plan || creds.plan || null,
  };

  keychain.setSecret("chatgpt", JSON.stringify(updated));
  const hint = updated.email || (updated.plan ? `ChatGPT ${updated.plan}` : "ChatGPT OAuth");
  store.upsertProvider("chatgpt", {
    label: "ChatGPT",
    baseUrl: CHATGPT_CODEX_BASE_URL,
    protocol: "chatgpt",
    keyHint: hint,
  });

  return updated;
}

// Active single-flight OAuth login manager
let activeLogin = null;

export function getChatGptLoginStatus() {
  if (!activeLogin) return { status: "idle" };
  return {
    status: activeLogin.status,
    authorizeUrl: activeLogin.authorizeUrl || null,
    email: activeLogin.email || null,
    error: activeLogin.error || null,
  };
}

export function startChatGptOAuthLogin({ keychain, store, fetchImpl = fetch }) {
  if (activeLogin && activeLogin.status === "pending" && activeLogin.server) {
    return Promise.resolve({
      authorizeUrl: activeLogin.authorizeUrl,
      waitForCompletion: activeLogin.promise,
    });
  }

  const verifier = base64Url(crypto.randomBytes(32));
  const challenge = base64Url(crypto.createHash("sha256").update(verifier).digest());
  const state = base64Url(crypto.randomBytes(16));

  const authUrl = new URL(CHATGPT_AUTHORIZE_URL);
  authUrl.searchParams.set("response_type", "code");
  authUrl.searchParams.set("client_id", CHATGPT_CLIENT_ID);
  authUrl.searchParams.set("redirect_uri", CHATGPT_REDIRECT_URI);
  authUrl.searchParams.set("scope", "openid profile email offline_access");
  authUrl.searchParams.set("code_challenge", challenge);
  authUrl.searchParams.set("code_challenge_method", "S256");
  authUrl.searchParams.set("id_token_add_organizations", "true");
  authUrl.searchParams.set("codex_cli_simplified_flow", "true");
  authUrl.searchParams.set("originator", "codex_cli_rs");
  authUrl.searchParams.set("state", state);

  let resolveWait;
  let rejectWait;
  const promise = new Promise((res, rej) => {
    resolveWait = res;
    rejectWait = rej;
  });

  const session = {
    status: "pending",
    authorizeUrl: authUrl.toString(),
    email: null,
    error: null,
    server: null,
    timer: null,
    promise,
  };

  function cleanupServer() {
    if (session.timer) clearTimeout(session.timer);
    if (session.server) {
      try {
        session.server.close();
      } catch {}
      session.server = null;
    }
  }

  const server = http.createServer(async (req, res) => {
    try {
      const reqUrl = new URL(req.url || "/", `http://localhost:${CHATGPT_CALLBACK_PORT}`);
      if (reqUrl.pathname !== "/auth/callback") {
        res.writeHead(404);
        return res.end("Not found");
      }

      const errParam = reqUrl.searchParams.get("error");
      if (errParam) {
        const msg = reqUrl.searchParams.get("error_description") || errParam;
        session.status = "error";
        session.error = msg;
        res.writeHead(400, { "content-type": "text/html; charset=utf-8" });
        res.end(renderCallbackPage(false, msg));
        cleanupServer();
        rejectWait(new Error(msg));
        return;
      }

      const code = reqUrl.searchParams.get("code");
      const returnedState = reqUrl.searchParams.get("state");
      if (!code || returnedState !== state) {
        const msg = "Invalid OAuth callback state or missing authorization code.";
        session.status = "error";
        session.error = msg;
        res.writeHead(400, { "content-type": "text/html; charset=utf-8" });
        res.end(renderCallbackPage(false, msg));
        cleanupServer();
        rejectWait(new Error(msg));
        return;
      }

      const form = new URLSearchParams({
        grant_type: "authorization_code",
        code,
        redirect_uri: CHATGPT_REDIRECT_URI,
        client_id: CHATGPT_CLIENT_ID,
        code_verifier: verifier,
      });

      const tokRes = await fetchImpl(CHATGPT_TOKEN_URL, {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
        body: form.toString(),
      });
      const tokText = await tokRes.text();
      if (!tokRes.ok) {
        throw new Error(`Token exchange failed (HTTP ${tokRes.status}): ${tokText.slice(0, 140)}`);
      }
      const tokData = JSON.parse(tokText);
      const info = extractAccountInfo(tokData.access_token, tokData.id_token);

      const creds = {
        access_token: tokData.access_token,
        refresh_token: tokData.refresh_token || null,
        expires_at: Date.now() + (Number(tokData.expires_in) || 3600) * 1000,
        account_id: info.accountId,
        email: info.email,
        plan: info.plan,
      };

      keychain.setSecret("chatgpt", JSON.stringify(creds));
      const hint = creds.email || (creds.plan ? `ChatGPT ${creds.plan}` : "ChatGPT OAuth");
      store.upsertProvider("chatgpt", {
        label: "ChatGPT",
        baseUrl: CHATGPT_CODEX_BASE_URL,
        protocol: "chatgpt",
        keyHint: hint,
      });

      session.status = "completed";
      session.email = hint;
      res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
      res.end(renderCallbackPage(true, hint));
      cleanupServer();
      resolveWait(creds);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      session.status = "error";
      session.error = msg;
      res.writeHead(500, { "content-type": "text/html; charset=utf-8" });
      res.end(renderCallbackPage(false, msg));
      cleanupServer();
      rejectWait(err);
    }
  });

  session.server = server;
  activeLogin = session;

  return new Promise((resolve, reject) => {
    server.once("error", (err) => {
      session.status = "error";
      session.error = `Could not bind OAuth callback port ${CHATGPT_CALLBACK_PORT}: ${err.message}`;
      cleanupServer();
      reject(new Error(session.error));
    });
    server.listen(CHATGPT_CALLBACK_PORT, "127.0.0.1", () => {
      session.timer = setTimeout(() => {
        if (session.status === "pending") {
          session.status = "error";
          session.error = "OAuth login timed out after 3 minutes.";
          cleanupServer();
          rejectWait(new Error(session.error));
        }
      }, 180_000);
      session.timer.unref();
      resolve({ authorizeUrl: session.authorizeUrl, waitForCompletion: promise });
    });
  });
}

function renderCallbackPage(ok, detail) {
  const title = ok ? "Signed in to ChatGPT" : "Sign-in Failed";
  const body = ok
    ? `Credentials saved securely to macOS Keychain (${detail}). You can close this tab.`
    : detail;
  return `<!doctype html><html><head><meta charset="utf-8"><title>${title}</title>
<style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;display:grid;place-items:center;height:100vh;margin:0;background:#0d1117;color:#f0f6fc}
.card{max-width:420px;padding:28px 32px;border-radius:14px;background:#161b22;border:1px solid #30363d;text-align:center}
h1{font-size:18px;margin:0 0 8px}p{font-size:13px;color:#8b949e;margin:0;line-height:1.5}</style></head>
<body><div class="card"><h1>${title}</h1><p>${body}</p></div></body></html>`;
}

// MARK: - Model Listing

export async function fetchChatGptModels({ keychain, store, fetchImpl = fetch }) {
  const start = Date.now();
  try {
    const session = await getValidChatGptSession({ keychain, store, fetchImpl });
    const headers = {
      accept: "application/json",
      authorization: `Bearer ${session.access_token}`,
      originator: "codex_cli_rs",
    };
    if (session.account_id) {
      headers["ChatGPT-Account-Id"] = session.account_id;
    }

    const res = await fetchImpl(`${CHATGPT_CODEX_BASE_URL}/models?client_version=1.0.0`, { headers });
    if (res.ok) {
      const data = await res.json();
      const rawList = Array.isArray(data.models)
        ? data.models
        : Array.isArray(data.data)
          ? data.data
          : [];
      const models = rawList
        .map((m) => ({
          id: String(m.slug || m.id || m.name || ""),
          displayName: m.display_name || m.title || m.description || null,
          inputTokenLimit: Number(m.context_window || m.max_context_tokens || 0) || null,
          outputTokenLimit: null,
        }))
        .filter((m) => m.id);
      if (models.length > 0) {
        return {
          ok: true,
          provider: "chatgpt",
          status: 200,
          durationMs: Date.now() - start,
          count: models.length,
          models,
        };
      }
    }

    return {
      ok: true,
      provider: "chatgpt",
      status: 200,
      durationMs: Date.now() - start,
      count: CHATGPT_FALLBACK_MODELS.length,
      models: CHATGPT_FALLBACK_MODELS.map((m) => ({
        ...m,
        inputTokenLimit: 200000,
        outputTokenLimit: null,
      })),
    };
  } catch (err) {
    return {
      ok: false,
      provider: "chatgpt",
      status: 401,
      durationMs: Date.now() - start,
      count: 0,
      models: [],
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

// MARK: - Chat Completions <-> ChatGPT Codex Responses API Translator

export function buildCodexResponsesBody(bodyJson, isNativeResponses = false) {
  if (isNativeResponses) {
    const out = { ...bodyJson, store: false, stream: true };
    if (typeof out.input === "string") {
      out.input = [{ type: "message", role: "user", content: [{ type: "input_text", text: out.input }] }];
    }
    if (!out.instructions) {
      out.instructions = "You are a helpful assistant.";
    }
    return out;
  }

  const instructionsParts = [];
  const input = [];

  for (const msg of bodyJson.messages || []) {
    if (!msg || typeof msg !== "object") continue;
    const role = msg.role || "user";
    const textContent = extractText(msg.content);

    if (role === "system" || role === "developer") {
      if (textContent) instructionsParts.push(textContent);
      continue;
    }

    if (role === "tool") {
      input.push({
        type: "function_call_output",
        call_id: msg.tool_call_id || "call_0",
        output: textContent,
      });
      continue;
    }

    const contentPartType = role === "assistant" ? "output_text" : "input_text";
    input.push({
      type: "message",
      role: role === "assistant" ? "assistant" : "user",
      content: [{ type: contentPartType, text: textContent }],
    });
  }

  const codexBody = {
    model: bodyJson.model || "gpt-5.3-codex",
    instructions: instructionsParts.join("\n\n") || "You are a helpful assistant.",
    input,
    store: false,
    stream: true,
  };

  if (bodyJson.reasoning_effort) {
    codexBody.reasoning = { effort: bodyJson.reasoning_effort };
  }
  if (Array.isArray(bodyJson.tools) && bodyJson.tools.length > 0) {
    codexBody.tools = bodyJson.tools.map((t) =>
      t?.type === "function" && t.function
        ? {
            type: "function",
            name: t.function.name,
            description: t.function.description || "",
            parameters: t.function.parameters || { type: "object", properties: {} },
          }
        : t
    );
  }

  return codexBody;
}

function extractText(content) {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .map((part) => (typeof part === "string" ? part : part?.text || ""))
      .filter(Boolean)
      .join("\n");
  }
  return "";
}

export async function callChatGptCodex({
  bodyJson,
  upstreamPath,
  keychain,
  store,
  fetchImpl = fetch,
}) {
  const session = await getValidChatGptSession({ keychain, store, fetchImpl });
  const isNativeResponses = upstreamPath.includes("/responses");
  const clientWantsStream = Boolean(bodyJson?.stream);
  const model = bodyJson?.model || "gpt-5.3-codex";

  const codexPayload = buildCodexResponsesBody(bodyJson || {}, isNativeResponses);
  const headers = new Headers({
    "content-type": "application/json",
    accept: "text/event-stream",
    authorization: `Bearer ${session.access_token}`,
    originator: "codex_cli_rs",
  });
  if (session.account_id) {
    headers.set("ChatGPT-Account-Id", session.account_id);
  }

  const upstreamUrl = `${CHATGPT_CODEX_BASE_URL}/responses`;
  const upstreamRes = await fetchImpl(upstreamUrl, {
    method: "POST",
    headers,
    body: JSON.stringify(codexPayload),
  });

  if (!upstreamRes.ok || isNativeResponses) {
    return { response: upstreamRes, upstreamUrl };
  }

  // Translate Codex Responses SSE stream -> OpenAI Chat Completions (SSE or aggregated JSON)
  const completionId = `chatcmpl_${crypto.randomBytes(10).toString("hex")}`;
  const created = Math.floor(Date.now() / 1000);

  if (clientWantsStream && upstreamRes.body) {
    const reader = upstreamRes.body.getReader();
    const decoder = new TextDecoder();
    const encoder = new TextEncoder();
    let buf = "";

    const translatedStream = new ReadableStream({
      async pull(controller) {
        while (true) {
          const { done, value } = await reader.read();
          if (done) {
            controller.enqueue(encoder.encode("data: [DONE]\n\n"));
            controller.close();
            return;
          }
          buf += decoder.decode(value, { stream: true });
          const lines = buf.split(/\r?\n/);
          buf = lines.pop() || "";

          let emitted = false;
          for (const line of lines) {
            if (!line.startsWith("data:")) continue;
            const raw = line.slice(5).trim();
            if (!raw || raw === "[DONE]") continue;
            let evt;
            try {
              evt = JSON.parse(raw);
            } catch {
              continue;
            }
            if (evt.type === "response.output_text.delta" && typeof evt.delta === "string") {
              const chunk = {
                id: completionId,
                object: "chat.completion.chunk",
                created,
                model,
                choices: [{ index: 0, delta: { content: evt.delta }, finish_reason: null }],
              };
              controller.enqueue(encoder.encode(`data: ${JSON.stringify(chunk)}\n\n`));
              emitted = true;
            } else if (evt.type === "response.completed") {
              const u = evt.response?.usage || {};
              const inp = Number(u.input_tokens || 0);
              const out = Number(u.output_tokens || 0);
              const endChunk = {
                id: completionId,
                object: "chat.completion.chunk",
                created,
                model,
                choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
                usage: {
                  prompt_tokens: inp,
                  completion_tokens: out,
                  total_tokens: Number(u.total_tokens || inp + out),
                },
              };
              controller.enqueue(encoder.encode(`data: ${JSON.stringify(endChunk)}\n\n`));
              emitted = true;
            }
          }
          if (emitted) return;
        }
      },
      cancel() {
        reader.cancel().catch(() => {});
      },
    });

    return {
      upstreamUrl,
      response: new Response(translatedStream, {
        status: 200,
        headers: { "content-type": "text/event-stream; charset=utf-8" },
      }),
    };
  }

  // Non-streaming OpenAI Chat Completions client: collect SSE into single JSON response
  const fullSse = await upstreamRes.text();
  let textOut = "";
  let inputTokens = 0;
  let outputTokens = 0;
  let totalTokens = 0;

  for (const line of fullSse.split(/\r?\n/)) {
    if (!line.startsWith("data:")) continue;
    const raw = line.slice(5).trim();
    if (!raw || raw === "[DONE]") continue;
    try {
      const evt = JSON.parse(raw);
      if (evt.type === "response.output_text.delta" && typeof evt.delta === "string") {
        textOut += evt.delta;
      } else if (evt.type === "response.completed") {
        const u = evt.response?.usage || {};
        inputTokens = Number(u.input_tokens || 0);
        outputTokens = Number(u.output_tokens || 0);
        totalTokens = Number(u.total_tokens || inputTokens + outputTokens);
      }
    } catch {}
  }

  const jsonBody = JSON.stringify({
    id: completionId,
    object: "chat.completion",
    created,
    model,
    choices: [
      {
        index: 0,
        message: { role: "assistant", content: textOut },
        finish_reason: "stop",
      },
    ],
    usage: {
      prompt_tokens: inputTokens,
      completion_tokens: outputTokens,
      total_tokens: totalTokens,
    },
  });

  return {
    upstreamUrl,
    response: new Response(jsonBody, {
      status: 200,
      headers: { "content-type": "application/json; charset=utf-8" },
    }),
  };
}
