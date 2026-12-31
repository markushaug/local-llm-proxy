import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { createStore } from "../src/store.mjs";
import { createProxyServer } from "../src/server.mjs";
import { downloadSegmentedFile } from "../src/neural-model.mjs";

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
        user: "anon-macbook",
        metadata: { user_id: "u_1", session_id: "ses_99887766" },
        prompt_cache_key: "opencode-project-secret-session-99",
        messages: [{ role: "user", content: largeText }],
      }),
    });
    assert.equal(r.status, 200);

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

    assert.equal(upstreamBody.user, undefined);
    assert.equal(upstreamBody.metadata, undefined);
    assert.ok(upstreamBody.prompt_cache_key.startsWith("cache_"));
    assert.equal(upstreamBody.prompt_cache_key.includes("secret"), false);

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

  function makePngChunk(type, dataBuf) {
    const len = Buffer.alloc(4);
    len.writeUInt32BE(dataBuf.length, 0);
    const typeBuf = Buffer.from(type, "ascii");
    const crc = Buffer.alloc(4);
    return Buffer.concat([len, typeBuf, dataBuf, crc]);
  }
  const pngSig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const ihdr = makePngChunk("IHDR", Buffer.alloc(13, 1));
  const exifChunk = makePngChunk("eXIf", Buffer.from("Exif\0\0GPS-MacBook-Pro-Serial", "ascii"));
  const textChunk = makePngChunk("tEXt", Buffer.from("Author\0SecretUsername", "ascii"));
  const idat = makePngChunk("IDAT", Buffer.from([0x78, 0x9c, 0x63, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01]));
  const iend = makePngChunk("IEND", Buffer.alloc(0));
  const pngWithMeta = Buffer.concat([pngSig, ihdr, exifChunk, textChunk, idat, iend]);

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

    const sentFn = upstreamBody.tools[0].function;
    assert.equal(sentFn.name, "read_workspace_file");
    assert.ok("filePath" in sentFn.parameters.properties);
    assert.equal(sentFn.description.includes(realHome), false);
    assert.equal(sentFn.description.includes("SecretClientCorp"), false);
    assert.ok(sentFn.description.includes("ProjectTitan"));
    assert.equal(sentFn.parameters.properties.filePath.description.includes(realHome), false);
    assert.ok(sentFn.parameters.properties.filePath.description.includes("ProjectTitan"));

    const sentPngUrl = upstreamBody.messages[0].content[1].image_url.url;
    const sentPngBuf = Buffer.from(sentPngUrl.split(",")[1], "base64");
    assert.equal(sentPngBuf.includes("GPS-MacBook-Pro-Serial"), false);
    assert.equal(sentPngBuf.includes("SecretUsername"), false);
    assert.ok(sentPngBuf.includes("IHDR"));
    assert.ok(sentPngBuf.includes("IDAT"));
    assert.ok(sentPngBuf.includes("IEND"));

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

test("SSE rehydrator holds back prefix-ambiguous multi-digit tokens across 1-byte chunk splits and Strict mode ignores tech/org names by default", async () => {
  const { createSseRehydrator, createPrivacyVault, resolveEffectivePrivacy, sanitizeText } =
    await import("../src/privacy.mjs");

  const pTok = "/" + "Users/" + "user_";
  const oTok = "Org" + "_";
  const reverseMap = new Map([
    [pTok + "1", "/Users/alice"],
    [pTok + "13", "/Users/bob"],
    [pTok + "139", "/Users/charlie"],
    [oTok + "13", "WrongShortOrg"],
    [oTok + "139", "Local LLM Proxy"],
    ["[PERSON_1]", "Alice Smith"],
    ["[PERSON_19]", "Clara Oswald"],
  ]);

  const sse = createSseRehydrator(reverseMap);
  const chunks = [
    `data: {"choices":[{"delta":{"content":"Path ${pTok}13"}}]}\n\n`,
    `data: {"choices":[{"delta":{"content":"9 and ${oTok}13"}}]}\n\n`,
    'data: {"choices":[{"delta":{"content":"9 with [PERSON_1"}}]}\n\n',
    'data: {"choices":[{"delta":{"content":"9]!"}}]}\n\n',
    "data: [DONE]\n\n",
  ];

  let combinedOut = "";
  for (const ch of chunks) {
    combinedOut += sse.push(ch);
  }
  combinedOut += sse.flush();

  const contentPieces = [...combinedOut.matchAll(/"content":"([^"]*)"/g)].map((m) => m[1]).join("");
  assert.equal(contentPieces, "Path /Users/charlie and Local LLM Proxy with Clara Oswald!");

  const { closeNerWorker } = await import("../src/ner-bridge.mjs");
  try {
    const strictPolicy = resolveEffectivePrivacy(
      { mode: "strict" },
      { provider: "openai", isLocalProvider: false }
    );
    assert.equal(strictPolicy.maskQuasiIdentifiers, false);
    const vault = createPrivacyVault();
    const codePrompt =
      "Local LLM Proxy renders GitHub-flavored Markdown with Array<string> and Headers() for Sarah Jenkins.";
    const cleaned = await sanitizeText(codePrompt, strictPolicy, vault);
    assert.ok(cleaned.text.includes("Local LLM Proxy"));
    assert.ok(cleaned.text.includes("Markdown"));
    assert.ok(cleaned.text.includes("Array<string>"));
    if (process.platform === "darwin" && fs.existsSync("./macos/LocalLLMProxy.app/Contents/MacOS/PrivacyNER")) {
      assert.equal(cleaned.text.includes("Sarah Jenkins"), false);
    }
  } finally {
    closeNerWorker();
  }
});

test("downloadSegmentedFile salvages legacy .part progress, runs parallel Range segments, and auto-resumes mid-stream socket drops via 206 Partial Content", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "llmp-seg-dl-"));
  const payload = crypto.randomBytes(520 * 1024); // 520 KB across 9 x 64 KB segments
  const segmentBytes = 64 * 1024;
  let injectedDropOnce = false;
  let rangeRequests = 0;

  const cdn = http.createServer((req, res) => {
    if (req.url === "/redirect") {
      res.writeHead(302, { location: "/weights.bin" });
      res.end();
      return;
    }
    const rangeHdr = req.headers.range;
    assert.ok(rangeHdr && rangeHdr.startsWith("bytes="), "expected Range header");
    rangeRequests += 1;
    const [sStr, eStr] = rangeHdr.replace("bytes=", "").split("-");
    const start = Number(sStr);
    const end = eStr ? Math.min(payload.length - 1, Number(eStr)) : payload.length - 1;
    const slice = payload.subarray(start, end + 1);

    res.writeHead(206, {
      "content-type": "application/octet-stream",
      "accept-ranges": "bytes",
      "content-range": `bytes ${start}-${end}/${payload.length}`,
      "content-length": String(slice.length),
    });

    // Simulate a flaky connection dropping halfway through segment #3 on its first attempt
    if (!injectedDropOnce && start >= 3 * segmentBytes && slice.length > 16_384) {
      injectedDropOnce = true;
      res.write(slice.subarray(0, 18_000));
      setTimeout(() => req.socket.destroy(), 10);
      return;
    }
    res.end(slice);
  });

  const cdnUrl = await listen(cdn);
  try {
    const destPath = path.join(tmpDir, "weight.bin");
    // Pre-seed a legacy `weight.bin.part` covering 90 KB (1 full segment + 26 KB of segment 1)
    fs.writeFileSync(`${destPath}.part`, payload.subarray(0, 90 * 1024));

    let lastReported = 0;
    const total = await downloadSegmentedFile(`${cdnUrl}/redirect`, destPath, {
      segmentBytes,
      parallelWorkers: 4,
      onProgressBytes: (done) => {
        lastReported = done;
      },
    });

    assert.equal(total, payload.length);
    assert.equal(lastReported, payload.length);
    assert.equal(injectedDropOnce, true, "expected simulated mid-stream drop to trigger");
    assert.ok(rangeRequests >= 9);
    const finalBuf = fs.readFileSync(destPath);
    assert.equal(Buffer.compare(finalBuf, payload), 0, "stitched binary must match byte-for-byte");
    assert.equal(fs.existsSync(`${destPath}.part`), false);
    assert.equal(fs.existsSync(`${destPath}.part.00`), false);
  } finally {
    await close(cdn);
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});
