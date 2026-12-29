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
