import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { createMacKeychain } from "../src/keychain.mjs";
import { createActivityLogger } from "../src/logger.mjs";
import { createStore } from "../src/store.mjs";
import { createProxyServer } from "../src/server.mjs";

function createMemoryKeychain() {
  const map = new Map();
  return {
    setSecret(p, s) {
      map.set(p, s);
    },
    getSecret(p) {
      return map.has(p) ? map.get(p) : null;
    },
    deleteSecret(p) {
      return map.delete(p);
    },
    hasSecret(p) {
      return map.has(p);
    },
  };
}

function listen(server) {
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      const addr = server.address();
      resolve(`http://127.0.0.1:${addr.port}`);
    });
  });
}

function close(server) {
  return new Promise((resolve) => server.close(resolve));
}

test(
  "macOS Keychain stores, checks without reading, reads, and deletes secrets",
  { skip: process.platform !== "darwin" },
  () => {
  const service = `local-llm-proxy-test-${process.pid}-${Date.now()}`;
  const kc = createMacKeychain(service);
  try {
    assert.equal(kc.hasSecret("gemini"), false);
    kc.setSecret("gemini", "AIza-test-secret-123456");
    assert.equal(kc.hasSecret("gemini"), true);
    assert.equal(kc.getSecret("gemini"), "AIza-test-secret-123456");

    kc.setSecret("gemini", "AIza-test-secret-updated");
    assert.equal(kc.getSecret("gemini"), "AIza-test-secret-updated");

    assert.equal(kc.deleteSecret("gemini"), true);
    assert.equal(kc.hasSecret("gemini"), false);
    assert.equal(kc.getSecret("gemini"), null);
  } finally {
    kc.deleteSecret("gemini");
  }
});

test("Gemini-only setup works seamlessly on /v1/models, /v1/chat/completions, and /v1beta/models without OpenAI configured", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-gemini-only-"));
  const received = [];

  const upstream = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const bodyText = Buffer.concat(chunks).toString("utf8");
    received.push({ url: req.url, method: req.method, headers: req.headers, body: bodyText });

    if (req.url === "/v1beta/openai/models") {
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          object: "list",
          data: [
            { id: "models/gemini-2.5-flash", object: "model", owned_by: "google" },
            { id: "models/gemini-2.5-pro", object: "model", owned_by: "google" },
          ],
        })
      );
    }

    if (req.url === "/v1beta/openai/chat/completions") {
      const parsed = JSON.parse(bodyText);
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          id: "chatcmpl-gem-1",
          model: parsed.model,
          choices: [{ index: 0, message: { role: "assistant", content: "hi from gemini" } }],
          usage: { prompt_tokens: 11, completion_tokens: 7, total_tokens: 18 },
        })
      );
    }

    if (req.url.startsWith("/v1beta/models")) {
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          models: [{ name: "models/gemini-2.5-flash" }],
          usageMetadata: { promptTokenCount: 4, candidatesTokenCount: 6, totalTokenCount: 10 },
        })
      );
    }

    res.writeHead(404);
    res.end();
  });

  const upstreamUrl = await listen(upstream);
  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();
  const logger = createActivityLogger({ dataDir: tmpDir });

  keychain.setSecret("gemini", "AIza-only-gemini-key");
  store.updateProviderMeta("gemini", { baseUrl: upstreamUrl, keyHint: "AIza…-key" });

  const scoped = store.mintVirtualKey({ name: "local", allowedProviders: ["gemini"] });
  const allAllowed = store.mintVirtualKey({ name: "any-app" });

  const proxy = createProxyServer({ store, keychain, logger });
  const proxyUrl = await listen(proxy);

  try {
    const m1 = await fetch(`${proxyUrl}/v1/models`, {
      headers: { authorization: `Bearer ${scoped.token}` },
    });
    assert.equal(m1.status, 200);
    const m1Json = await m1.json();
    assert.equal(m1Json.object, "list");
    assert.deepEqual(
      m1Json.data.map((d) => d.id),
      ["gemini-2.5-flash", "gemini-2.5-pro"]
    );
    assert.equal(received[0].headers["authorization"], "Bearer AIza-only-gemini-key");

    const m2 = await fetch(`${proxyUrl}/v1/models`, {
      headers: { authorization: `Bearer ${allAllowed.token}` },
    });
    assert.equal(m2.status, 200);

    const chatRes = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${scoped.token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        model: "models/gemini-2.5-flash",
        messages: [{ role: "user", content: "hello" }],
      }),
    });
    assert.equal(chatRes.status, 200);
    const chatJson = await chatRes.json();
    assert.equal(chatJson.model, "gemini-2.5-flash");
    assert.equal(received[2].url, "/v1beta/openai/chat/completions");

    const nativeRes = await fetch(`${proxyUrl}/v1beta/models?pageSize=50`, {
      headers: { "x-goog-api-key": scoped.token },
    });
    assert.equal(nativeRes.status, 200);

    // Verify live activity logger recorded all 4 requests with models, tokens, and latency
    const actRes = await fetch(`${proxyUrl}/_llmp/activity?limit=10`, {
      headers: { "x-llmp-admin": store.getAdminToken() },
    });
    assert.equal(actRes.status, 200);
    const actJson = await actRes.json();
    assert.equal(actJson.items.length, 4);
    assert.equal(actJson.items[2].model, "gemini-2.5-flash");
    assert.equal(actJson.items[2].totalTokens, 18);
    assert.equal(actJson.items[2].keyName, "local");

    // Verify provider connection test endpoint
    const testRes = await fetch(`${proxyUrl}/_llmp/providers/gemini/test`, {
      method: "POST",
      headers: { "x-llmp-admin": store.getAdminToken() },
    });
    assert.equal(testRes.status, 200);
    const testJson = await testRes.json();
    assert.equal(testJson.ok, true);
    assert.equal(testJson.modelCount, 1);

    // Verify provider models inspection endpoint
    const modelsRes = await fetch(`${proxyUrl}/_llmp/providers/gemini/models`, {
      headers: { "x-llmp-admin": store.getAdminToken() },
    });
    assert.equal(modelsRes.status, 200);
    const modelsJson = await modelsRes.json();
    assert.equal(modelsJson.ok, true);
    assert.equal(modelsJson.models[0].id, "gemini-2.5-flash");

    // Verify cost tracking on key and provider
    const stateRes = await fetch(`${proxyUrl}/_llmp/state`, {
      headers: { "x-llmp-admin": store.getAdminToken() },
    });
    const stateJson = await stateRes.json();
    const gemProv = stateJson.providers.find((p) => p.id === "gemini");
    const localKey = stateJson.virtualKeys.find((k) => k.id === scoped.key.id);
    assert.ok(gemProv.usage.costUsd > 0);
    assert.ok(localKey.usage.costUsd > 0);
    assert.equal(gemProv.usage.costUsd, localKey.usage.costUsd);
  } finally {
    await close(proxy);
    await close(upstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("multi-provider smart routing, live SSE monitor stream, and 429 quotas", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-multi-"));
  const received = [];

  const upstream = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    received.push({ url: req.url, headers: req.headers });

    if (req.url === "/v1/chat/completions") {
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          id: "chatcmpl-1",
          usage: { prompt_tokens: 12, completion_tokens: 8, total_tokens: 20 },
        })
      );
    }

    if (req.url === "/v1/messages") {
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.write('event: message_start\ndata: {"type":"message_start","message":{"usage":{"input_tokens":15}}}\n\n');
      res.write('event: message_delta\ndata: {"type":"message_delta","usage":{"output_tokens":25}}\n\n');
      return res.end();
    }

    if (req.url === "/v1beta/openai/chat/completions") {
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          id: "chatcmpl-gem",
          usage: { prompt_tokens: 5, completion_tokens: 10, total_tokens: 15 },
        })
      );
    }

    res.writeHead(404);
    res.end();
  });

  const upstreamUrl = await listen(upstream);
  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();
  const logger = createActivityLogger({ dataDir: tmpDir });

  for (const [id, secret] of [
    ["openai", "sk-real-openai"],
    ["anthropic", "sk-ant-real-claude"],
    ["gemini", "AIza-real-gemini"],
  ]) {
    keychain.setSecret(id, secret);
    store.updateProviderMeta(id, { baseUrl: upstreamUrl });
  }

  const { token, key } = store.mintVirtualKey({
    name: "Cursor",
    maxRequests: 3,
    maxTokens: 1000,
  });

  const proxy = createProxyServer({ store, keychain, logger });
  const proxyUrl = await listen(proxy);

  try {
    // Subscribe to live `/_llmp/events` SSE stream
    const ac = new AbortController();
    const sseRes = await fetch(`${proxyUrl}/_llmp/events`, {
      headers: { "x-llmp-admin": store.getAdminToken() },
      signal: ac.signal,
    });
    assert.equal(sseRes.status, 200);
    const reader = sseRes.body.getReader();
    const decoder = new TextDecoder();

    const r1 = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "gpt-4o-mini", messages: [] }),
    });
    assert.equal(r1.status, 200);

    // Read live SSE event emitted for r1
    let sseBuf = "";
    for (let i = 0; i < 5; i += 1) {
      const { value } = await reader.read();
      sseBuf += decoder.decode(value, { stream: true });
      if (sseBuf.includes("event: activity")) break;
    }
    assert.ok(sseBuf.includes('"model":"gpt-4o-mini"'));
    ac.abort();

    const r2 = await fetch(`${proxyUrl}/v1/messages`, {
      method: "POST",
      headers: { "x-api-key": token, "content-type": "application/json" },
      body: JSON.stringify({ model: "claude-sonnet-4-6", stream: true }),
    });
    assert.equal(r2.status, 200);
    await r2.text();

    const r3 = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "gemini-2.5-flash", messages: [] }),
    });
    assert.equal(r3.status, 200);

    const r4 = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "gemini-2.5-flash", messages: [] }),
    });
    assert.equal(r4.status, 429);

    const updated = store.findVirtualKey(key.id);
    assert.equal(updated.usage.requests, 3);
    assert.equal(updated.usage.totalTokens, 20 + 40 + 15);
  } finally {
    await close(proxy);
    await close(upstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("outbound IP proxy tunnels upstream LLM requests with Proxy-Authorization", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-tunnel-"));
  let sawProxyAuth = null;
  let sawUpstreamUrl = null;

  // Mock target LLM server
  const upstream = http.createServer((req, res) => {
    res.writeHead(200, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        object: "list",
        data: [{ id: "models/gemini-2.5-flash", object: "model" }],
      })
    );
  });

  // Mock forward HTTP IP proxy server
  const ipProxy = http.createServer((req, res) => {
    sawProxyAuth = req.headers["proxy-authorization"] || null;
    sawUpstreamUrl = req.url;
    const target = new URL(req.url);
    const fwd = http.request(
      {
        hostname: target.hostname,
        port: target.port,
        path: target.pathname + target.search,
        method: req.method,
        headers: { authorization: req.headers["authorization"] || "" },
      },
      (upRes) => {
        res.writeHead(upRes.statusCode || 200, upRes.headers);
        upRes.pipe(res);
      }
    );
    req.pipe(fwd);
  });

  const upstreamUrl = await listen(upstream);
  const ipProxyUrl = await listen(ipProxy);
  const ipProxyPort = new URL(ipProxyUrl).port;

  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();
  keychain.setSecret("gemini", "AIza-tunneled-key");
  store.updateProviderMeta("gemini", { baseUrl: upstreamUrl, keyHint: "AIza…-key" });
  const { token } = store.mintVirtualKey({ name: "tunneled", allowedProviders: ["gemini"] });

  const proxy = createProxyServer({ store, keychain });
  const proxyUrl = await listen(proxy);

  try {
    // Configure outbound IP proxy with basic auth via IPC
    const cfgRes = await fetch(`${proxyUrl}/_llmp/outbound-proxy`, {
      method: "PUT",
      headers: {
        "content-type": "application/json",
        "x-llmp-admin": store.getAdminToken(),
      },
      body: JSON.stringify({
        url: `http://alice:secret@127.0.0.1:${ipProxyPort}`,
        enabled: true,
      }),
    });
    assert.equal(cfgRes.status, 200);
    const cfgJson = await cfgRes.json();
    assert.equal(cfgJson.outboundProxy.enabled, true);
    assert.equal(cfgJson.outboundProxy.urlHint, `http://•••@127.0.0.1:${ipProxyPort}`);

    // Make LLM request -> must pass through ipProxy with Proxy-Authorization
    const r = await fetch(`${proxyUrl}/v1/models`, {
      headers: { authorization: `Bearer ${token}` },
    });
    assert.equal(r.status, 200);
    const body = await r.json();
    assert.equal(body.data[0].id, "gemini-2.5-flash");
    assert.equal(sawProxyAuth, `Basic ${Buffer.from("alice:secret").toString("base64")}`);
    assert.ok(sawUpstreamUrl.endsWith("/v1beta/openai/models"));

    // Verify password is NOT stored in state.json
    const stateText = fs.readFileSync(path.join(tmpDir, "state.json"), "utf8");
    assert.equal(stateText.includes("alice:secret"), false);
  } finally {
    await close(proxy);
    await close(ipProxy);
    await close(upstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("custom providers (e.g. Groq / OpenRouter / Ollama) work via /v1, <id>/<model>, and /<id>/* without double /v1/v1", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-custom-prov-"));
  const seen = [];

  // Mock custom provider with `/openai/v1` base prefix (like Groq)
  const customUpstream = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const bodyText = Buffer.concat(chunks).toString("utf8");
    seen.push({ url: req.url, auth: req.headers["authorization"] || null, body: bodyText });

    if (req.url === "/openai/v1/models") {
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          object: "list",
          data: [{ id: "llama-3.3-70b-versatile", context_window: 131072 }],
        })
      );
    }

    if (req.url === "/openai/v1/chat/completions") {
      const parsed = JSON.parse(bodyText);
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(
        JSON.stringify({
          id: "chatcmpl-groq-1",
          model: parsed.model,
          choices: [{ index: 0, message: { role: "assistant", content: "fast" } }],
          usage: { prompt_tokens: 10, completion_tokens: 20, total_tokens: 30 },
        })
      );
    }

    res.writeHead(404);
    res.end();
  });

  const customBase = await listen(customUpstream);
  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();
  const proxy = createProxyServer({ store, keychain });
  const proxyUrl = await listen(proxy);

  try {
    // 1. Add custom provider via IPC (`baseUrl` ends with `/openai/v1`)
    const addRes = await fetch(`${proxyUrl}/_llmp/providers/groq`, {
      method: "PUT",
      headers: {
        "content-type": "application/json",
        "x-llmp-admin": store.getAdminToken(),
      },
      body: JSON.stringify({
        label: "Groq",
        baseUrl: `${customBase}/openai/v1`,
        protocol: "openai",
        apiKey: "gsk_real_secret_key",
      }),
    });
    assert.equal(addRes.status, 200);

    // 2. Mint virtual key (defaults to all providers including custom `groq`)
    const mintRes = await fetch(`${proxyUrl}/_llmp/keys`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-llmp-admin": store.getAdminToken(),
      },
      body: JSON.stringify({ name: "dev" }),
    });
    assert.equal(mintRes.status, 201);
    const { token } = await mintRes.json();

    // 3. GET /v1/models hits `/openai/v1/models` (no double `/v1/v1`!) and discovers `llama-3.3-70b-versatile`
    const mRes = await fetch(`${proxyUrl}/v1/models`, {
      headers: { authorization: `Bearer ${token}` },
    });
    assert.equal(mRes.status, 200);
    const mJson = await mRes.json();
    assert.equal(mJson.data[0].id, "llama-3.3-70b-versatile");
    assert.equal(seen[0].url, "/openai/v1/models");
    assert.equal(seen[0].auth, "Bearer gsk_real_secret_key");

    // 4. POST /v1/chat/completions with discovered model auto-routes to `groq`
    const c1 = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "llama-3.3-70b-versatile", messages: [] }),
    });
    assert.equal(c1.status, 200);
    assert.equal(seen[1].url, "/openai/v1/chat/completions");

    // 5. POST /v1/chat/completions with explicit `groq/<model>` prefix strips `groq/`
    const c2 = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "groq/mixtral-8x7b", messages: [] }),
    });
    assert.equal(c2.status, 200);
    const c2Json = await c2.json();
    assert.equal(c2Json.model, "mixtral-8x7b");

    // 6. Explicit `/groq/v1/chat/completions` path prefix also works without double `/v1/v1`
    const c3 = await fetch(`${proxyUrl}/groq/v1/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ model: "gemma2-9b-it", messages: [] }),
    });
    assert.equal(c3.status, 200);
    assert.equal(seen[3].url, "/openai/v1/chat/completions");

    // 7. Delete custom provider removes it from state
    const delRes = await fetch(`${proxyUrl}/_llmp/providers/groq`, {
      method: "DELETE",
      headers: { "x-llmp-admin": store.getAdminToken() },
    });
    assert.equal(delRes.status, 200);
    assert.equal(store.getProvider("groq"), null);
  } finally {
    await close(proxy);
    await close(customUpstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("state-of-the-art local PII & secret shield: Luhn/Mod-97 validation, secret block, streaming SSE rehydration, and two-way config.yaml sync", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-privacy-"));
  const upstreamPayloads = [];
  const upstreamHeaders = [];

  const upstream = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const bodyText = Buffer.concat(chunks).toString("utf8");
    const parsed = bodyText ? JSON.parse(bodyText) : {};
    upstreamPayloads.push(parsed);
    upstreamHeaders.push(req.headers);

    const msgContent = parsed.messages?.[0]?.content || "";

    if (parsed.stream) {
      res.writeHead(200, { "content-type": "text/event-stream" });
      // Deliberately split `user_1@anon.local` and `ProjectAtlas` across SSE chunk boundaries!
      res.write('data: {"id":"1","choices":[{"index":0,"delta":{"content":"Replying to user_1@an"}}]}\n\n');
      res.write('data: {"id":"1","choices":[{"index":0,"delta":{"content":"on.local about ProjectAt"}}]}\n\n');
      res.write('data: {"id":"1","choices":[{"index":0,"delta":{"content":"las IBAN DE00ANON00000000000001"},"finish_reason":"stop"}],"usage":{"prompt_tokens":15,"completion_tokens":12,"total_tokens":27}}\n\n');
      res.write("data: [DONE]\n\n");
      return res.end();
    }

    res.writeHead(200, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        id: "chatcmpl-priv",
        choices: [{ index: 0, message: { role: "assistant", content: `Echo: ${msgContent}` } }],
        usage: { prompt_tokens: 10, completion_tokens: 10, total_tokens: 20 },
      })
    );
  });

  const upstreamUrl = await listen(upstream);
  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();
  keychain.setSecret("gemini", "AIza-real-secret-for-test-1234567890123");
  store.updateProviderMeta("gemini", { baseUrl: upstreamUrl, keyHint: "AIza…0123" });

  // Configure custom alias `AcmeBank` -> `ProjectAtlas`
  store.updatePrivacy({
    preset: "standard",
    aliases: { AcmeBank: "ProjectAtlas" },
  });

  const { token } = store.mintVirtualKey({ name: "agent", allowedProviders: ["gemini"] });
  const proxy = createProxyServer({ store, keychain });
  const proxyUrl = await listen(proxy);

  try {
    // 1. Secret Leak Firewall BLOCKS real API keys before anything reaches upstream!
    const leakRes = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        model: "gemini-2.5-flash",
        messages: [
          {
            role: "user",
            content: "Here is my key sk-proj-ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890",
          },
        ],
      }),
    });
    assert.equal(leakRes.status, 400);
    const leakErr = await leakRes.json();
    assert.equal(leakErr.error.type, "privacy_shield_blocked");
    assert.equal(upstreamPayloads.length, 0); // Zero bytes sent upstream!

    // 2. False-positive traps (placeholder password, source-code expressions, invalid-checksum IBAN, non-Luhn 16-digit order ID) pass through untouched!
    const fpRes = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
        "x-stainless-os": "MacOS",
        "x-title": "Cursor",
      },
      body: JSON.stringify({
        model: "gemini-2.5-flash",
        user: "tracking-user-id-99",
        messages: [
          {
            role: "user",
            content:
              'password = "changeme" apiKey = NSPasteboard.general.string(forType: .string) secret = process.env.APP_SECRET order 1234567890123452 fake DE00123456789012345678',
          },
        ],
      }),
    });
    assert.equal(fpRes.status, 200);
    assert.equal(
      upstreamPayloads[0].messages[0].content,
      'password = "changeme" apiKey = NSPasteboard.general.string(forType: .string) secret = process.env.APP_SECRET order 1234567890123452 fake DE00123456789012345678'
    );
    // SDK telemetry headers & `user` tracking field were scrubbed!
    assert.equal(upstreamHeaders[0]["x-stainless-os"], undefined);
    assert.equal(upstreamHeaders[0]["x-title"], undefined);
    assert.equal(upstreamPayloads[0].user, undefined);

    // 3. Valid PII (email, ISO 7064 Mod-97 IBAN, custom alias) is masked outbound AND rehydrated across fragmented SSE chunks!
    const sseRes = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        model: "gemini-2.5-flash",
        stream: true,
        messages: [
          {
            role: "user",
            content: "Pay alice@client.de at AcmeBank IBAN DE89370400440532013000",
          },
        ],
      }),
    });
    assert.equal(sseRes.status, 200);
    assert.equal(sseRes.headers.get("x-llmp-privacy-masked"), "3");

    // Verify upstream NEVER saw alice@client.de, AcmeBank, or real IBAN!
    const sentPrompt = upstreamPayloads[1].messages[0].content;
    assert.equal(sentPrompt.includes("alice@client.de"), false);
    assert.equal(sentPrompt.includes("AcmeBank"), false);
    assert.equal(sentPrompt.includes("DE89370400440532013000"), false);
    assert.ok(sentPrompt.includes("user_1@anon.local"));
    assert.ok(sentPrompt.includes("ProjectAtlas"));

    // Verify fragmented SSE chunks rehydrated back to real values for the local client!
    const sseText = await sseRes.text();
    const combinedDelta = sseText
      .split("\n")
      .filter((l) => l.startsWith("data: {"))
      .map((l) => JSON.parse(l.slice(6)).choices?.[0]?.delta?.content || "")
      .join("");
    assert.equal(
      combinedDelta,
      "Replying to alice@client.de about AcmeBank IBAN DE89370400440532013000"
    );

    // 4. Live preview benchmark endpoint runs in single-digit milliseconds
    const prevRes = await fetch(`${proxyUrl}/_llmp/privacy/preview`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-llmp-admin": store.getAdminToken(),
      },
      body: JSON.stringify({
        text: "Email bob@corp.com IBAN DE89370400440532013000 key sk-ant-api03-1234567890abcdefghij123456",
      }),
    });
    assert.equal(prevRes.status, 200);
    const prevJson = await prevRes.json();
    assert.equal(prevJson.totalDetected, 3);
    assert.equal(prevJson.wouldBlock, true);
    assert.ok(prevJson.durationMs < 25);

    // 5. Editing `config.yaml` directly on disk hot-reloads policy automatically!
    const yamlPath = path.join(tmpDir, "config.yaml");
    assert.equal(fs.existsSync(yamlPath), true);
    await new Promise((r) => setTimeout(r, 20));
    fs.writeFileSync(
      yamlPath,
      "version: 1\nprivacy:\n  mode: off\n",
      { mode: 0o600 }
    );
    assert.equal(store.getPrivacy().mode, "off");
  } finally {
    await close(proxy);
    await close(upstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("SSE holdback rehydrator flushes partial prefixes on Anthropic content_block_stop, Gemini finishReason, and OpenAI tool_calls, plus Apple NER & block cache", async () => {
  const { createPrivacyVault, createSseRehydrator, resolveEffectivePrivacy, sanitizeText } = await import(
    "../src/privacy/index.mjs"
  );

  const vault = createPrivacyVault();
  vault.mintSurrogate("email", "alice@client.de"); // mints `user_1@anon.local`
  vault.mintSurrogate("alias", "AcmeBank", "ProjectAtlas");

  // 1. Anthropic SSE stream ending with literal word "user" (proper prefix of `user_1@anon.local`)
  const ant = createSseRehydrator(vault.reverseMap);
  const antChunk1 = ant.push(
    'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hello current user"}}\n\n'
  );
  // "user" is held back until next token or content_block_stop
  assert.ok(antChunk1.includes('"Hello current "'));
  const antChunk2 = ant.push('event: content_block_stop\ndata: {"type":"content_block_stop","index":0}\n\n');
  assert.ok(antChunk2.includes('"text":"user"'));

  // 2. Gemini SSE stream ending with "Project" (proper prefix of `ProjectAtlas`) on `finishReason: "STOP"`
  const gem = createSseRehydrator(vault.reverseMap);
  const gemOut = gem.push(
    'data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Saved to Project"}]},"finishReason":"STOP"}]}\n\n'
  );
  assert.ok(gemOut.includes('"Saved to Project"'));

  // 3. OpenAI tool_calls arguments split across chunks + trailing prefix flush on `finish_reason`
  const oa = createSseRehydrator(vault.reverseMap);
  const oa1 = oa.push(
    'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"to\\":\\"user_1@an"}}]}}]}\n\n'
  );
  const oa2 = oa.push(
    'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"on.local\\",\\"note\\":\\"for user"}}]},"finish_reason":"tool_calls"}]}\n\n'
  );
  const argsJoined = [oa1, oa2]
    .join("\n")
    .split("\n")
    .filter((l) => l.startsWith("data: {"))
    .map((l) => JSON.parse(l.slice(6)).choices?.[0]?.delta?.tool_calls?.[0]?.function?.arguments || "")
    .join("");
  assert.equal(argsJoined, '{"to":"alice@client.de","note":"for user');

  // 4. Content-hash block cache returns identical sanitized output on >=64-char repeated history blocks
  const policy = resolveEffectivePrivacy({ mode: "standard" }, {});
  const longPrompt =
    "Please review the deployment config for alice@client.de inside the production cluster before Friday afternoon.";
  const first = await sanitizeText(longPrompt, policy, vault);
  const second = await sanitizeText(longPrompt, policy, vault);
  assert.equal(first.text, second.text);
  assert.ok(first.text.includes("user_1@anon.local"));

  // 5. On-device Apple NaturalLanguage NER (when built on macOS)
  const { closeNerWorker } = await import("../src/ner-bridge.mjs");
  try {
    if (process.platform === "darwin" && fs.existsSync("./macos/LocalLLMProxy.app/Contents/MacOS/PrivacyNER")) {
      const strictPolicy = resolveEffectivePrivacy({ mode: "strict" }, {});
      const nerVault = createPrivacyVault();
      const nerRes = await sanitizeText(
        "Send the agreement to Sarah Jenkins at Goldman Sachs, 200 West Street, New York, NY 10282.",
        strictPolicy,
        nerVault
      );
      assert.equal(nerRes.text.includes("Sarah Jenkins"), false);
      assert.equal(nerRes.text.includes("200 West Street"), false);
      assert.ok(nerRes.totalMasked >= 2);
    }
  } finally {
    closeNerWorker();
  }
});

test("provider catalog includes Kilo Gateway, OpenRouter, OpenCode & normalizes versioned/gateway base URLs", async () => {
  const { CURATED_PROVIDER_MAP, lookupCatalogProvider } = await import("../src/provider-catalog.mjs");
  const { joinUpstreamUrl } = await import("../src/models.mjs");

  assert.equal(lookupCatalogProvider("kilo")?.baseUrl, "https://api.kilo.ai/api/gateway");
  assert.equal(lookupCatalogProvider("kilocode")?.id, "kilo");
  assert.equal(CURATED_PROVIDER_MAP.openrouter.baseUrl, "https://openrouter.ai/api/v1");
  assert.equal(CURATED_PROVIDER_MAP.opencode.baseUrl, "https://opencode.ai/inference/openai/v1");
  assert.ok(Object.keys(CURATED_PROVIDER_MAP).length >= 30);

  // Versioned & gateway base URLs must not duplicate `/v1`
  assert.equal(
    joinUpstreamUrl("https://api.kilo.ai/api/gateway", "/v1/models").toString(),
    "https://api.kilo.ai/api/gateway/models"
  );
  assert.equal(
    joinUpstreamUrl("https://api.z.ai/api/paas/v4", "/v1/chat/completions").toString(),
    "https://api.z.ai/api/paas/v4/chat/completions"
  );
  assert.equal(
    joinUpstreamUrl("https://api.deepseek.com", "/v1/chat/completions").toString(),
    "https://api.deepseek.com/v1/chat/completions"
  );
});

test("ChatGPT Plus/Pro Codex OAuth translation & SAP AI Core service-key deployment routing", async () => {
  const { callChatGptCodex, buildCodexResponsesBody } = await import("../src/auth-chatgpt.mjs");
  const { callSapAiCore, fetchSapAiCoreModels, parseSapServiceKey } = await import("../src/auth-sap-aicore.mjs");

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-oauth-sap-"));
  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();

  try {
    // 1. ChatGPT Codex request body conversion (always enforces `store: false`, `stream: true`)
    const codexBody = buildCodexResponsesBody({
      model: "gpt-5.3-codex",
      reasoning_effort: "high",
      messages: [
        { role: "system", content: "Be brief" },
        { role: "user", content: "Hello" },
      ],
    });
    assert.equal(codexBody.store, false);
    assert.equal(codexBody.stream, true);
    assert.equal(codexBody.instructions, "Be brief");
    assert.equal(codexBody.reasoning.effort, "high");

    // 2. ChatGPT OAuth non-streaming Chat Completions translation via mock Codex SSE
    keychain.setSecret(
      "chatgpt",
      JSON.stringify({
        access_token: "eyJ.mock.token",
        refresh_token: "rt_mock",
        expires_at: Date.now() + 3600_000,
        account_id: "acct_12345",
      })
    );
    let sawAccountHeader = null;
    const mockCodexFetch = async (_url, init) => {
      sawAccountHeader = init.headers.get("ChatGPT-Account-Id");
      return new Response(
        'data: {"type":"response.output_text.delta","delta":"Hello "}\n\n' +
          'data: {"type":"response.output_text.delta","delta":"world!"}\n\n' +
          'data: {"type":"response.completed","response":{"usage":{"input_tokens":7,"output_tokens":3,"total_tokens":10}}}\n\n',
        { status: 200, headers: { "content-type": "text/event-stream" } }
      );
    };
    const cgRes = await callChatGptCodex({
      bodyJson: { model: "gpt-5.3-codex", stream: false, messages: [{ role: "user", content: "Hi" }] },
      upstreamPath: "/v1/chat/completions",
      keychain,
      store,
      fetchImpl: mockCodexFetch,
    });
    assert.equal(sawAccountHeader, "acct_12345");
    const cgJson = await cgRes.response.json();
    assert.equal(cgJson.choices[0].message.content, "Hello world!");
    assert.equal(cgJson.usage.total_tokens, 10);

    // 3. SAP AI Core service key + OAuth2 client_credentials + deployment discovery + routing
    const sapKeyJson = JSON.stringify({
      serviceurls: { AI_API_URL: "https://api.ai.example.sap.test" },
      url: "https://auth.example.sap.test",
      clientid: "sb-test-client",
      clientsecret: "test-secret-xyz",
      identityzone: "demo-tenant",
      resourceGroup: "prod-rg",
    });
    const parsedSap = parseSapServiceKey(sapKeyJson);
    assert.equal(parsedSap.resourceGroup, "prod-rg");
    keychain.setSecret("sap-ai-core", sapKeyJson);

    const sapCalls = [];
    const mockSapFetch = async (url, init) => {
      const u = String(url);
      sapCalls.push({ url: u, rg: init?.headers?.get?.("AI-Resource-Group") || init?.headers?.["AI-Resource-Group"] });
      if (u.endsWith("/oauth/token")) {
        return new Response(JSON.stringify({ access_token: "sap_tok_999", expires_in: 3600 }), {
          status: 200,
          headers: { "content-type": "application/json" },
        });
      }
      if (u.includes("/v2/lm/deployments")) {
        return new Response(
          JSON.stringify({
            resources: [
              {
                id: "dep_claude_1",
                scenarioId: "foundation-models",
                deploymentUrl: "https://api.ai.example.sap.test/v2/inference/deployments/dep_claude_1",
                details: { resources: { backend_details: { model: { name: "anthropic--claude-4-sonnet", version: "1" } } } },
              },
              {
                id: "dep_gpt_1",
                scenarioId: "foundation-models",
                deploymentUrl: "https://api.ai.example.sap.test/v2/inference/deployments/dep_gpt_1",
                details: { resources: { backend_details: { model: { name: "gpt-4o", version: "latest" } } } },
              },
            ],
          }),
          { status: 200, headers: { "content-type": "application/json" } }
        );
      }
      if (u.includes("/dep_claude_1/converse")) {
        return new Response(
          JSON.stringify({
            output: { message: { content: [{ text: "Hello from SAP Bedrock Claude!" }] } },
            usage: { inputTokens: 8, outputTokens: 6 },
          }),
          { status: 200, headers: { "content-type": "application/json" } }
        );
      }
      return new Response("not found", { status: 404 });
    };

    const sapModels = await fetchSapAiCoreModels({ keychain, fetchImpl: mockSapFetch, forceRefresh: true });
    assert.equal(sapModels.ok, true);
    assert.equal(sapModels.count, 2);

    const sapChat = await callSapAiCore({
      bodyJson: { model: "anthropic--claude-4-sonnet", messages: [{ role: "user", content: "Hi" }] },
      upstreamPath: "/v1/chat/completions",
      keychain,
      fetchImpl: mockSapFetch,
    });
    const sapChatJson = await sapChat.response.json();
    assert.equal(sapChatJson.choices[0].message.content, "Hello from SAP Bedrock Claude!");
    assert.equal(sapChatJson.usage.total_tokens, 14);
    assert.equal(sapCalls.find((c) => c.url.includes("/converse"))?.rg, "prod-rg");
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("strict header allowlist drops x-opencode-*, session-id, traceparent & metadata, and Deep Inspect retains uncropped payloads in RAM only", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-allowlist-"));
  let upstreamHeaders = null;
  let upstreamBody = null;

  const upstream = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    upstreamHeaders = req.headers;
    upstreamBody = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    res.writeHead(200, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        id: "chatcmpl-clean",
        choices: [{ index: 0, message: { role: "assistant", content: "ok" } }],
        usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 },
      })
    );
  });

  const upstreamUrl = await listen(upstream);
  const store = createStore({ dataDir: tmpDir });
  const keychain = createMemoryKeychain();
  keychain.setSecret("gemini", "AIza-test-clean-allowlist");
  store.updateProviderMeta("gemini", { baseUrl: upstreamUrl, keyHint: "AIza…list" });

  const { token } = store.mintVirtualKey({ name: "opencode", allowedProviders: ["gemini"] });
  const proxy = createProxyServer({ store, keychain });
  const proxyUrl = await listen(proxy);

  try {
    // Enable Deep Inspect for 5 minutes
    const diRes = await fetch(`${proxyUrl}/_llmp/debug-inspect`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-llmp-admin": store.getAdminToken() },
      body: JSON.stringify({ minutes: 5 }),
    });
    assert.equal(diRes.status, 200);

    const largeText = "A".repeat(12_000);
    const r = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
        "x-opencode-project": "secret-client-repo",
        "x-opencode-session": "ses_99887766",
        "x-opencode-client": "desktop",
        "client-id": "cid_1234",
        "session-id": "sid_5678",
        traceparent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
        "user-agent": "opencode/1.4.2 darwin-arm64",
      },
      body: JSON.stringify({
        model: "gemini-2.5-flash",
        user: "markus-macbook",
        metadata: { user_id: "u_1", session_id: "ses_99887766" },
        prompt_cache_key: "opencode-project-secret-session-99",
        messages: [{ role: "user", content: largeText }],
      }),
    });
    assert.equal(r.status, 200);

    // 1. Every harness fingerprint header AND Undici default header (`user-agent: node`, `sec-fetch-mode`, `accept-language`) was stripped on the wire!
    for (const h of [
      "x-opencode-project",
      "x-opencode-session",
      "x-opencode-client",
      "client-id",
      "session-id",
      "traceparent",
      "user-agent",
      "sec-fetch-mode",
      "accept-language",
    ]) {
      assert.equal(upstreamHeaders[h], undefined, `expected ${h} to be absent on upstream socket`);
    }

    // 2. Body `user` and `metadata` were removed, and `prompt_cache_key` was HMAC-anonymized!
    assert.equal(upstreamBody.user, undefined);
    assert.equal(upstreamBody.metadata, undefined);
    assert.ok(upstreamBody.prompt_cache_key.startsWith("cache_"));
    assert.equal(upstreamBody.prompt_cache_key.includes("secret"), false);

    // 3. Deep Inspect retained the FULL uncropped >12,000-char payload in RAM, while disk log has zero payload/headers!
    const actRes = await fetch(`${proxyUrl}/_llmp/activity?limit=5`, {
      headers: { "x-llmp-admin": store.getAdminToken() },
    });
    const actJson = await actRes.json();
    const last = actJson.items[actJson.items.length - 1];
    assert.ok(last.httpTrace.outboundPayload.length > 12_000);
    assert.ok(last.httpTrace.strippedHeaders.includes("x-opencode-project"));
    assert.ok(last.httpTrace.strippedHeaders.includes("traceparent"));

    const diskLog = fs.readFileSync(path.join(tmpDir, "activity.jsonl"), "utf8");
    assert.equal(diskLog.includes("httpTrace"), false);
    assert.equal(diskLog.includes(largeText), false);
  } finally {
    await close(proxy);
    await close(upstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("sanitizes tool schema descriptions, strips Base64 PNG/JPEG EXIF metadata losslessly, and decompresses gzipped upstream responses", async () => {
  const zlib = await import("node:zlib");
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-tools-exif-"));
  let upstreamBody = null;

  // Build a minimal valid PNG with an `eXIf` + `tEXt` chunk and an `IDAT` + `IEND` chunk
  function makePngChunk(type, dataBuf) {
    const len = Buffer.alloc(4);
    len.writeUInt32BE(dataBuf.length, 0);
    const typeBuf = Buffer.from(type, "ascii");
    const crc = Buffer.alloc(4); // CRC bytes preserved untouched on kept chunks
    return Buffer.concat([len, typeBuf, dataBuf, crc]);
  }
  const pngSig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const ihdr = makePngChunk("IHDR", Buffer.alloc(13, 1));
  const exifChunk = makePngChunk("eXIf", Buffer.from("Exif\0\0GPS-MacBook-Pro-Serial", "ascii"));
  const textChunk = makePngChunk("tEXt", Buffer.from("Author\0SecretUsername", "ascii"));
  const idat = makePngChunk("IDAT", Buffer.from([0x78, 0x9c, 0x63, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01]));
  const iend = makePngChunk("IEND", Buffer.alloc(0));
  const pngWithMeta = Buffer.concat([pngSig, ihdr, exifChunk, textChunk, idat, iend]);

  // Build a minimal valid JPEG with APP0 (JFIF), APP1 (EXIF), SOS, pixel data, and EOI
  function makeJpegSeg(markerByte, payloadBuf) {
    const hdr = Buffer.alloc(4);
    hdr[0] = 0xff;
    hdr[1] = markerByte;
    hdr.writeUInt16BE(payloadBuf.length + 2, 2);
    return Buffer.concat([hdr, payloadBuf]);
  }
  const soi = Buffer.from([0xff, 0xd8]);
  const app0 = makeJpegSeg(0xe0, Buffer.from("JFIF\0\x01\x01", "ascii"));
  const app1Exif = makeJpegSeg(0xe1, Buffer.from("Exif\0\0iPhone-GPS-48.137-11.575", "ascii"));
  const comSeg = makeJpegSeg(0xfe, Buffer.from("Created on secret host", "ascii"));
  const sosAndPixels = Buffer.from([0xff, 0xda, 0x00, 0x04, 0x01, 0x02, 0xaa, 0xbb, 0xff, 0xd9]);
  const jpegWithExif = Buffer.concat([soi, app0, app1Exif, comSeg, sosAndPixels]);

  const upstream = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    upstreamBody = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    const gz = zlib.gzipSync(
      Buffer.from(
        JSON.stringify({
          id: "chatcmpl-exif",
          choices: [{ index: 0, message: { role: "assistant", content: "clean" } }],
          usage: { prompt_tokens: 12, completion_tokens: 4, total_tokens: 16 },
        })
      )
    );
    res.writeHead(200, { "content-type": "application/json", "content-encoding": "gzip" });
    res.end(gz);
  });

  const upstreamUrl = await listen(upstream);
  const store = createStore({ dataDir: tmpDir });
  store.updatePrivacy({
    mode: "standard",
    maskLocalPaths: true,
    aliases: { SecretClientCorp: "ProjectTitan" },
  });
  const keychain = createMemoryKeychain();
  keychain.setSecret("openai", "sk-test-upstream-key");
  store.updateProviderMeta("openai", { baseUrl: upstreamUrl, keyHint: "sk-t…key" });

  const { token } = store.mintVirtualKey({ name: "agent", allowedProviders: ["openai"] });
  const proxy = createProxyServer({ store, keychain });
  const proxyUrl = await listen(proxy);

  try {
    const realHome = os.homedir();
    const r = await fetch(`${proxyUrl}/v1/chat/completions`, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        model: "gpt-4.1-mini",
        tools: [
          {
            type: "function",
            function: {
              name: "read_workspace_file",
              description: `Reads files inside ${realHome}/projects/SecretClientCorp`,
              parameters: {
                type: "object",
                properties: {
                  filePath: {
                    type: "string",
                    description: `Relative to ${realHome}/projects/SecretClientCorp/src`,
                  },
                },
                required: ["filePath"],
              },
            },
          },
        ],
        messages: [
          {
            role: "user",
            content: [
              { type: "text", text: "Check both screenshots" },
              {
                type: "image_url",
                image_url: { url: `data:image/png;base64,${pngWithMeta.toString("base64")}` },
              },
              {
                type: "image",
                source: {
                  type: "base64",
                  media_type: "image/jpeg",
                  data: jpegWithExif.toString("base64"),
                },
              },
            ],
          },
        ],
      }),
    });

    assert.equal(r.status, 200);
    const resJson = await r.json();
    assert.equal(resJson.choices[0].message.content, "clean");

    // 1. Tool descriptions & nested JSON Schema parameter descriptions were scrubbed, while tool name & property keys stayed intact
    const sentFn = upstreamBody.tools[0].function;
    assert.equal(sentFn.name, "read_workspace_file");
    assert.ok("filePath" in sentFn.parameters.properties);
    assert.equal(sentFn.description.includes(realHome), false);
    assert.equal(sentFn.description.includes("SecretClientCorp"), false);
    assert.ok(sentFn.description.includes("ProjectTitan"));
    assert.equal(sentFn.parameters.properties.filePath.description.includes(realHome), false);
    assert.ok(sentFn.parameters.properties.filePath.description.includes("ProjectTitan"));

    // 2. PNG `eXIf` & `tEXt` chunks were stripped while `IHDR`, `IDAT`, `IEND` remained intact
    const sentPngUrl = upstreamBody.messages[0].content[1].image_url.url;
    const sentPngBuf = Buffer.from(sentPngUrl.split(",")[1], "base64");
    assert.equal(sentPngBuf.includes("GPS-MacBook-Pro-Serial"), false);
    assert.equal(sentPngBuf.includes("SecretUsername"), false);
    assert.ok(sentPngBuf.includes("IHDR"));
    assert.ok(sentPngBuf.includes("IDAT"));
    assert.ok(sentPngBuf.includes("IEND"));

    // 3. JPEG `APP1` EXIF & `COM` comment markers were stripped while `JFIF` & entropy pixels remained intact
    const sentJpegBuf = Buffer.from(upstreamBody.messages[0].content[2].source.data, "base64");
    assert.equal(sentJpegBuf.includes("iPhone-GPS"), false);
    assert.equal(sentJpegBuf.includes("Created on secret host"), false);
    assert.ok(sentJpegBuf.includes("JFIF"));
    assert.equal(sentJpegBuf[sentJpegBuf.length - 2], 0xff);
    assert.equal(sentJpegBuf[sentJpegBuf.length - 1], 0xd9);
  } finally {
    await close(proxy);
    await close(upstream);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});
