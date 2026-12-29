#!/usr/bin/env node
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  CHATGPT_CODEX_BASE_URL,
  startChatGptOAuthLogin,
  tryReadCodexCliAuth,
} from "../src/auth-chatgpt.mjs";
import { parseSapServiceKey, sapKeyHint } from "../src/auth-sap-aicore.mjs";
import {
  createMacKeychain,
  KNOWN_PROVIDER_PRESETS,
  maskSecret,
  normalizeProviderId,
} from "../src/keychain.mjs";
import { createActivityLogger } from "../src/logger.mjs";
import { fetchProviderModels, joinUpstreamUrl } from "../src/models.mjs";
import { formatUsd } from "../src/pricing.mjs";
import { getFullProviderCatalog } from "../src/provider-catalog.mjs";
import {
  createPrivacyVault,
  resolveEffectivePrivacy,
  sanitizeText,
  scanSensitiveSpans,
} from "../src/privacy.mjs";
import {
  createStore,
  DEFAULT_PROVIDERS,
  isLocalhostUrl,
  OUTBOUND_PROXY_KEY,
  writeRuntimeInfo,
} from "../src/store.mjs";
import { createTunneledFetch, maskProxyUrl, parseOutboundProxyUrl } from "../src/tunnel.mjs";

const __filename = fs.realpathSync(fileURLToPath(import.meta.url));
const __dirname = path.dirname(__filename);
const PROJECT_ROOT = path.resolve(__dirname, "..");
const SERVER_PATH = path.join(PROJECT_ROOT, "src", "server.mjs");
const MACOS_BUILD_SCRIPT = path.join(PROJECT_ROOT, "macos", "build.sh");

function resolveMacAppPath() {
  // 1. Running from inside bundled `.app/Contents/Resources/runtime` (Homebrew Cask install)
  const enclosingApp = path.resolve(PROJECT_ROOT, "..", "..", "..");
  if (enclosingApp.endsWith(".app") && fs.existsSync(path.join(enclosingApp, "Contents", "MacOS", "LocalLLMProxy"))) {
    return enclosingApp;
  }
  // 2. Local source checkout (`macos/LocalLLMProxy.app`)
  const repoApp = path.join(PROJECT_ROOT, "macos", "LocalLLMProxy.app");
  if (fs.existsSync(repoApp) || fs.existsSync(MACOS_BUILD_SCRIPT)) {
    return repoApp;
  }
  // 3. Standard `/Applications` install
  return "/Applications/LocalLLMProxy.app";
}

const MACOS_APP_PATH = resolveMacAppPath();
const VERSION = (() => {
  try {
    return JSON.parse(fs.readFileSync(path.join(PROJECT_ROOT, "package.json"), "utf8")).version || "0.2.0";
  } catch {
    return "0.2.0";
  }
})();

const isTTY = Boolean(process.stdout.isTTY) && !process.env.NO_COLOR;
const c = {
  bold: (s) => (isTTY ? `\x1b[1m${s}\x1b[0m` : s),
  dim: (s) => (isTTY ? `\x1b[2m${s}\x1b[0m` : s),
  green: (s) => (isTTY ? `\x1b[32m${s}\x1b[0m` : s),
  yellow: (s) => (isTTY ? `\x1b[33m${s}\x1b[0m` : s),
  red: (s) => (isTTY ? `\x1b[31m${s}\x1b[0m` : s),
  cyan: (s) => (isTTY ? `\x1b[36m${s}\x1b[0m` : s),
  blue: (s) => (isTTY ? `\x1b[34m${s}\x1b[0m` : s),
};

function fmtNum(n) {
  return Number(n || 0).toLocaleString("en-US");
}

function fmtCompact(n) {
  const num = Number(n || 0);
  if (num >= 1_000_000) return `${(num / 1_000_000).toFixed(1).replace(/\.0$/, "")}M`;
  if (num >= 10_000) return `${(num / 1_000).toFixed(1).replace(/\.0$/, "")}k`;
  if (num >= 1_000) return `${(num / 1_000).toFixed(2).replace(/0+$/, "").replace(/\.$/, "")}k`;
  return String(num);
}

function padRight(str, len) {
  const s = String(str ?? "");
  return s.length >= len ? s.slice(0, len - 1) + "…" : s + " ".repeat(len - s.length);
}

function padLeft(str, len) {
  const s = String(str ?? "");
  return s.length >= len ? s : " ".repeat(len - s.length) + s;
}

function renderMeter(used, limit, width = 12) {
  if (limit === null || limit === undefined) return "";
  const ratio = limit <= 0 ? 1 : Math.min(1, used / limit);
  const filled = Math.round(ratio * width);
  const track = "━".repeat(filled) + c.dim("─".repeat(Math.max(0, width - filled)));
  const pct = `${Math.min(100, Math.round(ratio * 100))}%`;
  if (ratio >= 1) return `${c.red(track)} ${c.red(pct)}`;
  if (ratio >= 0.8) return `${c.yellow(track)} ${c.yellow(pct)}`;
  return `${c.green(track)} ${c.dim(pct)}`;
}

function parseFlags(args) {
  const positionals = [];
  const flags = {};
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg.startsWith("--")) {
      const eqIdx = arg.indexOf("=");
      if (eqIdx !== -1) {
        flags[arg.slice(2, eqIdx)] = arg.slice(eqIdx + 1);
      } else {
        const key = arg.slice(2);
        const next = args[i + 1];
        if (next !== undefined && !next.startsWith("-")) {
          flags[key] = next;
          i += 1;
        } else {
          flags[key] = true;
        }
      }
    } else if (arg === "-v") {
      flags.verbose = true;
    } else if (arg === "-f") {
      flags.follow = true;
    } else if (arg === "-d") {
      flags.bg = true;
    } else if (arg === "-p" && args[i + 1]) {
      flags.port = args[i + 1];
      i += 1;
    } else if (arg === "-h") {
      flags.help = true;
    } else {
      positionals.push(arg);
    }
  }
  return { positionals, flags };
}

async function probeDaemon(port = 8787) {
  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 1500);
    const res = await fetch(`http://127.0.0.1:${port}/health`, { signal: controller.signal });
    clearTimeout(timer);
    if (!res.ok) return null;
    const data = await res.json();
    if (data && data.ok) return { port: data.port || port, pid: data.pid || null };
    return null;
  } catch {
    return null;
  }
}

function readPidFile(store) {
  try {
    if (!fs.existsSync(store.pidFilePath)) return null;
    const info = JSON.parse(fs.readFileSync(store.pidFilePath, "utf8"));
    if (info && typeof info.pid === "number") {
      process.kill(info.pid, 0);
      return info;
    }
  } catch {
    return null;
  }
  return null;
}

async function getDaemonStatus(store, preferredPort = 8787) {
  const pidInfo = readPidFile(store);
  const port = pidInfo?.port || preferredPort;
  const probed = await probeDaemon(port);
  if (probed) {
    return { running: true, port: probed.port, pid: probed.pid || pidInfo?.pid || null };
  }
  return { running: false, port, pid: null };
}

async function readSecretInteractive(promptText) {
  if (!process.stdin.isTTY) {
    const chunks = [];
    for await (const chunk of process.stdin) chunks.push(chunk);
    return Buffer.concat(chunks).toString("utf8").trim();
  }

  return new Promise((resolve, reject) => {
    process.stdout.write(promptText);
    const stdin = process.stdin;
    stdin.setRawMode(true);
    stdin.resume();
    stdin.setEncoding("utf8");

    let value = "";
    function cleanup() {
      stdin.setRawMode(false);
      stdin.pause();
      stdin.removeListener("data", onData);
    }

    function onData(chunk) {
      for (const ch of chunk) {
        if (ch === "\r" || ch === "\n") {
          cleanup();
          process.stdout.write("\n");
          return resolve(value.trim());
        }
        if (ch === "\u0003") {
          cleanup();
          process.stdout.write("\n");
          return reject(new Error("Cancelled"));
        }
        if (ch === "\u007f" || ch === "\b") {
          value = value.slice(0, -1);
        } else if (ch >= " ") {
          value += ch;
        }
      }
    }

    stdin.on("data", onData);
  });
}

function shortProviderLabel(id, store = null) {
  if (id === "anthropic") return "Claude";
  if (id === "gemini") return "Gemini";
  if (id === "openai") return "OpenAI";
  const meta = typeof store?.getProvider === "function" ? store.getProvider(id) : null;
  if (meta?.label) return meta.label;
  if (KNOWN_PROVIDER_PRESETS[id]?.label) return KNOWN_PROVIDER_PRESETS[id].label;
  return id;
}

function printStatus(daemon, providers, keys, privacy = null, privacyStats = null) {
  const totalReq = keys.reduce((acc, k) => acc + (k.usage?.requests || 0), 0);
  const totalTok = keys.reduce((acc, k) => acc + (k.usage?.totalTokens || 0), 0);
  const totalCost = keys.reduce((acc, k) => acc + (Number(k.usage?.costUsd) || 0), 0);
  const activeCount = keys.filter((k) => !k.revoked).length;
  const protectedCount = (privacyStats?.maskedTotal || 0) + (privacyStats?.blockedTotal || 0);

  console.log("");
  if (daemon.running) {
    console.log(
      `  ${c.green("●")} ${c.bold("Local LLM Proxy")}  ${c.cyan(`http://127.0.0.1:${daemon.port}/v1`)}  ${c.dim(`pid ${daemon.pid}`)}`
    );
  } else {
    console.log(
      `  ${c.dim("○")} ${c.bold("Local LLM Proxy")}  ${c.dim("stopped · run")} ${c.bold("llmp start")}`
    );
  }

  const shieldStr =
    privacy && privacy.mode !== "off"
      ? `   ${c.green("●")} ${c.bold(`Shield (${privacy.mode})`)} ${c.dim(`${fmtNum(protectedCount)} protected`)}`
      : `   ${c.dim("○ Shield off")}`;

  console.log(
    `    ${c.bold(fmtNum(totalReq))} ${c.dim("requests")}   ${c.bold(fmtCompact(totalTok))} ${c.dim("tokens")}   ${c.bold(formatUsd(totalCost))}   ${c.bold(String(activeCount))} ${c.dim(activeCount === 1 ? "key" : "keys")}${shieldStr}`
  );
  console.log("");

  // Providers strip (built-in + custom)
  const provParts = providers.map((p) => {
    const label = shortProviderLabel(p.id);
    const pCost = Number(p?.usage?.costUsd) || 0;
    const costTag = pCost > 0 ? ` ${c.cyan(formatUsd(pCost))}` : "";
    if (p?.configured) {
      return `${c.green("●")} ${c.bold(label)} ${c.dim(p.keyHint || "")}${costTag}`.trim();
    }
    return `${c.dim("○")} ${c.dim(label)}${costTag}`;
  });
  console.log(`  ${provParts.join("    ")}`);
  console.log("");

  // Virtual keys
  if (keys.length === 0) {
    console.log(`  ${c.dim("No virtual keys yet — mint one with:")} llmp key mint local`);
    console.log("");
    return;
  }

  for (const k of keys) {
    const dot = k.revoked ? c.red("○") : c.green("●");
    const nameCol = c.bold(padRight(k.name, 16));
    const provList = (k.allowedProviders || []).map(shortProviderLabel).join(", ");
    const statusTag = k.revoked ? ` ${c.red("revoked")}` : "";

    const reqText =
      k.quota.maxRequests === null
        ? `${c.bold(fmtNum(k.usage.requests))} ${c.dim("req")}`
        : `${c.bold(fmtNum(k.usage.requests))}${c.dim(`/${fmtNum(k.quota.maxRequests)} req`)}  ${renderMeter(k.usage.requests, k.quota.maxRequests, 10)}`;

    const tokText =
      k.quota.maxTokens === null
        ? `${c.bold(fmtCompact(k.usage.totalTokens))} ${c.dim("tok")}`
        : `${c.bold(fmtCompact(k.usage.totalTokens))}${c.dim(`/${fmtCompact(k.quota.maxTokens)} tok`)}  ${renderMeter(k.usage.totalTokens, k.quota.maxTokens, 10)}`;

    const costText = c.bold(formatUsd(k.usage.costUsd || 0));

    console.log(`    ${dot} ${nameCol} ${reqText}   ${tokText}   ${costText}   ${c.dim(provList)}${statusTag}`);
  }
  console.log("");
}

function formatClock(iso) {
  try {
    const d = new Date(iso);
    return d.toTimeString().slice(0, 8);
  } catch {
    return "00:00:00";
  }
}

function colorStatus(code) {
  const s = String(code || 0);
  if (code >= 200 && code < 300) return c.green(s);
  if (code === 429) return c.yellow(s);
  return c.red(s);
}

function printActivityEntry(entry, { verbose = false } = {}) {
  const clock = formatClock(entry.ts);
  const statusStr = colorStatus(entry.status);
  const prov = shortProviderLabel(entry.provider || "—");
  const target = entry.model || `${entry.method} ${entry.path}`;
  const keyLabel = entry.keyName || "—";
  const latency = `${entry.durationMs}ms`;

  if (!verbose) {
    let detail;
    if (entry.error) {
      detail = c.red(entry.error.slice(0, 48));
    } else if (entry.totalTokens > 0) {
      const costPart = entry.costUsd > 0 ? `  ${c.cyan(formatUsd(entry.costUsd))}` : "";
      detail = `${c.bold(fmtCompact(entry.totalTokens))} ${c.dim(`tok (${fmtCompact(entry.inputTokens)}→${fmtCompact(entry.outputTokens)})`)}${costPart}${entry.stream ? c.cyan(" ⚡") : ""}`;
    } else {
      detail = c.dim(entry.stream ? "stream" : "—");
    }

    console.log(
      `  ${c.dim(clock)}  ${statusStr}  ${padRight(prov, 9)} ${padRight(target, 26)} ${padRight(keyLabel, 13)} ${c.dim(padLeft(latency, 7))}  ${detail}`
    );
    return;
  }

  // Verbose multi-line view
  const streamTag = entry.stream ? c.cyan(" [stream]") : "";
  console.log(
    `  ${c.dim("┌─")} ${c.dim(clock)} · ${c.bold(`${entry.method} ${entry.path}`)} → ${statusStr} ${c.dim(`(${latency})`)}${streamTag}`
  );
  if (entry.keyName || entry.keyId) {
    const quotaPart =
      entry.quotaRequests || entry.quotaTokens
        ? c.dim(` · quota: ${entry.quotaRequests || "—"} req, ${entry.quotaTokens || "—"} tok`)
        : "";
    console.log(
      `  ${c.dim("│")}  Key:      ${c.bold(entry.keyName || "—")} ${c.dim(entry.keyId ? `(${entry.keyId})` : "")}${quotaPart}`
    );
  }
  if (entry.provider || entry.upstreamUrl) {
    console.log(
      `  ${c.dim("│")}  Route:    ${c.cyan(prov)}${entry.mode ? c.dim(` (${entry.mode})`) : ""}${entry.upstreamUrl ? c.dim(` → ${entry.upstreamUrl}`) : ""}`
    );
  }
  if (entry.model) {
    console.log(`  ${c.dim("│")}  Model:    ${entry.model}`);
  }
  if (entry.error) {
    console.log(`  ${c.dim("└─")} Error:    ${c.red(entry.error)}`);
  } else {
    const costPart = entry.costUsd > 0 ? `  ·  ${c.cyan(formatUsd(entry.costUsd))}` : "";
    console.log(
      `  ${c.dim("└─")} Tokens:   ${fmtNum(entry.inputTokens)} in + ${fmtNum(entry.outputTokens)} out = ${c.bold(fmtNum(entry.totalTokens))} total${costPart}`
    );
  }
}

async function runLiveMonitor(store, port, { verbose = false, follow = true } = {}) {
  const logger = createActivityLogger({ dataDir: store.dataDir });
  const daemon = await getDaemonStatus(store, port);

  let initial = [];
  if (daemon.running) {
    try {
      const res = await fetch(`http://127.0.0.1:${daemon.port}/_llmp/activity?limit=15`, {
        headers: { "x-llmp-admin": store.getAdminToken() },
      });
      if (res.ok) {
        const data = await res.json();
        initial = data.items || [];
      }
    } catch {
      initial = logger.list(15);
    }
  } else {
    initial = logger.list(15);
  }

  console.log("");
  const modeBadge = verbose ? c.cyan("verbose") : c.green("simple");
  if (follow && daemon.running) {
    console.log(
      `  ${c.green("●")} ${c.bold("Live Monitor")} (${modeBadge}) · ${c.cyan(`http://127.0.0.1:${daemon.port}`)} ${c.dim(`· Ctrl+C to exit${verbose ? "" : " · add -v for verbose"}`)}`
    );
  } else {
    console.log(`  ${c.bold("Recent Activity")} (${modeBadge})`);
  }
  console.log("");

  if (!verbose) {
    console.log(
      c.dim(
        `  ${padRight("TIME", 8)}  STS  ${padRight("PROVIDER", 9)} ${padRight("MODEL / ROUTE", 26)} ${padRight("KEY", 13)} ${padLeft("TIME", 7)}  TOKENS`
      )
    );
  }

  if (initial.length === 0 && !follow) {
    console.log(c.dim("  No requests recorded yet."));
    console.log("");
    return;
  }

  for (const item of initial) {
    printActivityEntry(item, { verbose });
  }

  if (!follow) {
    console.log("");
    return;
  }

  if (!daemon.running) {
    console.log("");
    console.log(`  ${c.yellow("!")} Proxy is stopped. Start it first with ${c.bold("llmp start")}.`);
    return;
  }

  // Stream live SSE events from daemon
  const res = await fetch(`http://127.0.0.1:${daemon.port}/_llmp/events`, {
    headers: { "x-llmp-admin": store.getAdminToken() },
  });
  if (!res.ok || !res.body) {
    throw new Error(`Could not connect to live event stream (HTTP ${res.status})`);
  }

  const decoder = new TextDecoder();
  let buf = "";
  for await (const chunk of res.body) {
    buf += decoder.decode(chunk, { stream: true });
    const lines = buf.split(/\r?\n/);
    buf = lines.pop() || "";
    for (const line of lines) {
      if (!line.startsWith("data:")) continue;
      const raw = line.slice(5).trim();
      if (!raw) continue;
      try {
        const entry = JSON.parse(raw);
        printActivityEntry(entry, { verbose });
      } catch {}
    }
  }
}

async function startDaemon(store, { port = 8787, foreground = false } = {}) {
  const current = await getDaemonStatus(store, port);
  if (current.running) {
    console.log(
      `${c.green("●")} Proxy already running on ${c.cyan(`http://127.0.0.1:${current.port}`)}${current.pid ? ` (PID ${current.pid})` : ""}`
    );
    return;
  }

  if (foreground) {
    const child = spawn(process.execPath, [SERVER_PATH], {
      stdio: "inherit",
      env: { ...process.env, PORT: String(port) },
    });
    await new Promise((resolve) => child.on("exit", resolve));
    return;
  }

  fs.mkdirSync(store.dataDir, { recursive: true, mode: 0o700 });
  const logFd = fs.openSync(store.logFilePath, "a", 0o600);
  const child = spawn(process.execPath, [SERVER_PATH], {
    detached: true,
    stdio: ["ignore", logFd, logFd],
    env: { ...process.env, PORT: String(port) },
  });
  child.unref();
  fs.closeSync(logFd);

  for (let i = 0; i < 25; i += 1) {
    await new Promise((r) => setTimeout(r, 100));
    const status = await probeDaemon(port);
    if (status) {
      console.log(
        `${c.green("●")} Started Local LLM Proxy on ${c.cyan(`http://127.0.0.1:${status.port}`)} (PID ${status.pid || child.pid})`
      );
      return;
    }
  }
  throw new Error(`Proxy failed to start on port ${port}. Check logs: llmp logs --daemon`);
}

async function stopDaemon(store, port = 8787) {
  const pidInfo = readPidFile(store);
  let targetPid = pidInfo?.pid || null;

  if (!targetPid) {
    const probed = await probeDaemon(port);
    if (probed?.pid) {
      targetPid = probed.pid;
    } else {
      try {
        const out = execFileSync("/usr/sbin/lsof", ["-ti", `tcp:${port}`, "-sTCP:LISTEN"], {
          encoding: "utf8",
          stdio: ["ignore", "pipe", "ignore"],
        }).trim();
        const firstPid = Number(out.split(/\s+/)[0]);
        if (firstPid > 0) {
          const cmd = execFileSync("/bin/ps", ["-p", String(firstPid), "-o", "command="], {
            encoding: "utf8",
          });
          if (cmd.includes("server.mjs")) targetPid = firstPid;
        }
      } catch {}
    }
  }

  if (!targetPid) {
    console.log(c.dim("Proxy is not running."));
    return;
  }

  try {
    process.kill(targetPid, "SIGTERM");
  } catch {}

  for (let i = 0; i < 20; i += 1) {
    await new Promise((r) => setTimeout(r, 100));
    try {
      process.kill(targetPid, 0);
    } catch {
      try {
        if (fs.existsSync(store.pidFilePath)) fs.unlinkSync(store.pidFilePath);
      } catch {}
      console.log(`${c.green("✓")} Stopped proxy (PID ${targetPid})`);
      return;
    }
  }
  console.log(`${c.yellow("!")} Sent SIGTERM to PID ${targetPid}`);
}

async function testProviderUpstream(providerId, store, keychain) {
  const meta = store.getProvider(providerId);
  const key = keychain.getSecret(providerId);
  const label = shortProviderLabel(providerId, store);
  if (!meta || !key) {
    console.log(`  ${c.dim("○")} ${label.padEnd(14)} ${c.dim("not configured")}`);
    return;
  }

  const start = Date.now();
  const protocol =
    meta.protocol ||
    (providerId === "gemini" ? "gemini" : providerId === "anthropic" ? "anthropic" : "openai");

  if (protocol === "chatgpt" || protocol === "sap-ai-core") {
    const res = await fetchProviderModels(providerId, { store, keychain });
    if (!res.ok) {
      console.log(`  ${c.red("✗")} ${c.bold(label.padEnd(14))} ${c.red(res.error || "Failed")} ${c.dim(`(${res.durationMs}ms)`)}`);
    } else {
      console.log(`  ${c.green("✓")} ${c.bold(label.padEnd(14))} ${c.green("OK")} · ${res.count} models reachable ${c.dim(`(${res.durationMs}ms)`)}`);
    }
    return;
  }

  let url;
  const headers = { accept: "application/json" };
  if (protocol === "gemini") {
    url = joinUpstreamUrl(meta.baseUrl, "/v1beta/models");
    url.searchParams.set("pageSize", "20");
    headers["x-goog-api-key"] = key;
  } else if (protocol === "anthropic") {
    url = joinUpstreamUrl(meta.baseUrl, "/v1/models");
    url.searchParams.set("limit", "20");
    headers["x-api-key"] = key;
    headers["anthropic-version"] = "2023-06-01";
  } else {
    url = joinUpstreamUrl(meta.baseUrl, "/v1/models");
    if (key !== "local") {
      headers["authorization"] = `Bearer ${key}`;
    }
  }

  try {
    const res = await fetch(url, { headers });
    const ms = Date.now() - start;
    const text = await res.text();
    if (!res.ok) {
      let msg = `HTTP ${res.status}`;
      try {
        const j = JSON.parse(text);
        msg += `: ${j.error?.message || text.slice(0, 120)}`;
      } catch {
        msg += `: ${text.slice(0, 120)}`;
      }
      console.log(`  ${c.red("✗")} ${c.bold(label.padEnd(14))} ${c.red(msg)} ${c.dim(`(${ms}ms)`)}`);
      return;
    }
    const data = JSON.parse(text);
    const count = (data.models || data.data || []).length;
    console.log(
      `  ${c.green("✓")} ${c.bold(label.padEnd(14))} ${c.green("OK")} · ${count}+ models reachable ${c.dim(`(${ms}ms)`)}`
    );
  } catch (err) {
    console.log(
      `  ${c.red("✗")} ${c.bold(label.padEnd(14))} ${c.red(err instanceof Error ? err.message : String(err))}`
    );
  }
}

function launchMacCompanion({ openPanel = false } = {}) {
  if (!fs.existsSync(MACOS_APP_PATH)) {
    if (!fs.existsSync(MACOS_BUILD_SCRIPT)) {
      throw new Error("LocalLLMProxy.app not found in /Applications. Install via: brew install --cask local-llm-proxy");
    }
    console.log("Building macOS companion…");
    execFileSync("/bin/bash", [MACOS_BUILD_SCRIPT], { stdio: "inherit" });
  }
  if (openPanel) {
    // `open` triggers `applicationShouldHandleReopen` if already running, or passes `--panel` on launch
    execFileSync("/usr/bin/open", [MACOS_APP_PATH, "--args", "--panel"]);
  } else {
    execFileSync("/usr/bin/open", [MACOS_APP_PATH]);
  }
}

function printMintExamples(token, key, configuredProviders, port) {
  const base = `http://127.0.0.1:${port}`;
  const active = key.allowedProviders.filter((p) => configuredProviders.includes(p));
  const sampleProvider = active[0] || key.allowedProviders[0] || "gemini";
  const sampleModel =
    sampleProvider === "gemini"
      ? "gemini-2.5-flash"
      : sampleProvider === "anthropic"
        ? "claude-sonnet-4-6"
        : "gpt-4o-mini";

  console.log("");
  console.log(`${c.green("✓")} Virtual key ${c.bold(key.name)} minted ${c.dim("(shown once — save it now)")}:`);
  console.log(`  ${c.cyan(c.bold(token))}`);
  console.log("");
  console.log(c.bold("Quick usage:"));
  console.log(`  curl ${base}/v1/models -H "Authorization: Bearer ${token}"`);
  console.log(
    `  curl ${base}/v1/chat/completions -H "Authorization: Bearer ${token}" -H "Content-Type: application/json" \\`
  );
  console.log(`    -d '{"model":"${sampleModel}","messages":[{"role":"user","content":"Hello!"}]}'`);
}

function printAbout() {
  console.log(`
  ${c.bold(`Local LLM Proxy (llmp) v${VERSION}`)}
  ${c.dim("Local-only LLM gateway for macOS · Keychain secrets · Virtual tokens & quotas")}

  ${c.bold("Author")}      Markus Haug
  ${c.bold("Website")}     ${c.cyan("https://haugmarkus.com")}
  ${c.bold("X / Social")}  ${c.cyan("@markushaug_")} ${c.dim("(https://x.com/markushaug_)")}
  ${c.bold("License")}     MIT Open Source
`);
}

function printHelp() {
  console.log(`
${c.bold(`llmp v${VERSION}`)} — Local LLM Proxy (macOS Keychain + Virtual Keys + Quotas)

${c.bold("Overview & Live Monitor")}
  llmp                              Clean overview of proxy, Keychain & quotas
  llmp monitor [-v]                 Live request stream (simple, or -v verbose)
  llmp logs [-f] [-v] [--clear]     Recent request history (-f to follow live)

${c.bold("Daemon & macOS App")}
  llmp start [--fg] [--port 8787]   Start proxy daemon (--fg for foreground)
  llmp stop | restart               Stop or restart proxy daemon
  llmp panel                        Open native macOS Config Panel window
  llmp app                          Launch macOS Menu Bar + companion app

${c.bold("Providers (macOS Keychain — Built-in, OAuth & 300+ Catalog)")}
  llmp provider list
  llmp provider catalog [search]
  llmp provider login chatgpt       Sign in with ChatGPT Plus/Pro OAuth (Keychain)
  llmp provider add <id> [key] [--base-url <url>] [--file <json>] [--name <label>] [--paste] [--no-key]
  llmp provider models [id] [--filter <text>]
  llmp provider test [id]
  llmp provider remove <id>
  llmp models [id] [--filter <text>]

${c.bold("Privacy Shield & YAML Config")}
  llmp privacy                      Show PII/secret shield rules & counters
  llmp privacy <off|standard|strict> Switch privacy shield preset
  llmp privacy test "<text>"        Benchmark PII/secret detection locally
  llmp privacy alias <real> <safe>  Add reversible custom replacement term
  llmp yaml [edit]                  Show or open ~/.local-llm-proxy/config.yaml

${c.bold("Outbound IP Proxy (HTTP / HTTPS / SOCKS5)")}
  llmp proxy                        Show outbound IP proxy status
  llmp proxy set <url> [--paste]    Save proxy URL to Keychain & enable
  llmp proxy on | off               Toggle tunneling on or off
  llmp proxy test                   Verify exit IP through the tunnel
  llmp proxy remove                 Remove proxy from Keychain

${c.bold("Virtual Keys & Quotas")}
  llmp key list
  llmp key mint <name> [--providers gemini,claude,openai] [--max-requests N] [--max-tokens N] [--copy]
  llmp key quota <id|name> [--max-requests N|none] [--max-tokens N|none] [--reset]
  llmp key reset <id|name>
  llmp key revoke <id|name> | restore <id|name> | delete <id|name>

${c.dim("Open Source (MIT) · Markus Haug · haugmarkus.com · @markushaug_")}
`);
}

async function main() {
  const store = createStore();
  const keychain = createMacKeychain();
  writeRuntimeInfo(store.dataDir);

  const { positionals, flags } = parseFlags(process.argv.slice(2));
  if (flags.version || positionals[0] === "version") {
    console.log(`llmp v${VERSION}`);
    return;
  }
  if (flags.help || positionals[0] === "help") {
    printHelp();
    return;
  }

  const port = Number(flags.port || process.env.PORT) || 8787;
  const cmd = positionals[0] || "status";

  if (cmd === "status" || cmd === "stats") {
    const daemon = await getDaemonStatus(store, port);
    printStatus(
      daemon,
      store.getProviders(keychain),
      store.listVirtualKeys(),
      store.getPrivacy(),
      store.getPrivacyStats()
    );
    return;
  }

  if (cmd === "yaml") {
    if (positionals[1] === "edit" || positionals[1] === "open") {
      execFileSync("/usr/bin/open", ["-t", store.configYamlPath]);
      console.log(`${c.green("✓")} Opened ${store.configYamlPath}`);
      return;
    }
    if (positionals[1] === "path") {
      console.log(store.configYamlPath);
      return;
    }
    console.log(c.dim(`# ${store.configYamlPath}`));
    console.log(fs.readFileSync(store.configYamlPath, "utf8"));
    return;
  }

  if (cmd === "privacy" || cmd === "shield") {
    const sub = (positionals[1] || "status").toLowerCase();

    if (sub === "off" || sub === "standard" || sub === "strict") {
      const updated = store.updatePrivacy({ preset: sub });
      console.log(
        `${c.green("✓")} Privacy Shield set to ${c.bold(updated.mode)} ${c.dim(`(synced to ${store.configYamlPath})`)}`
      );
      return;
    }

    if (sub === "alias") {
      const a1 = positionals[2];
      const a2 = positionals[3];
      const cur = store.getPrivacy();
      if (a1 === "remove" || a1 === "rm" || a1 === "delete") {
        if (!a2) throw new Error("Usage: llmp privacy alias remove <realTerm>");
        const next = { ...cur.aliases };
        delete next[a2];
        store.updatePrivacy({ aliases: next });
        console.log(`${c.green("✓")} Removed alias '${a2}'.`);
        return;
      }
      if (!a1 || !a2) {
        throw new Error('Usage: llmp privacy alias "<realTerm>" "<safeReplacement>"');
      }
      store.updatePrivacy({ aliases: { ...cur.aliases, [a1]: a2 } });
      console.log(`${c.green("✓")} Added reversible alias: ${c.bold(a1)} → ${c.cyan(a2)}`);
      return;
    }

    if (sub === "test" || sub === "preview") {
      const sample = positionals.slice(2).join(" ").trim();
      if (!sample) {
        throw new Error('Usage: llmp privacy test "<sample prompt>"');
      }
      const t0 = performance.now();
      const eff = resolveEffectivePrivacy(store.getPrivacy(), {});
      const previewPolicy = {
        ...eff,
        detectors: {
          ...eff.detectors,
          secrets: eff.detectors.secrets === "block" ? "redact" : eff.detectors.secrets,
        },
      };
      const [spans, masked] = await Promise.all([
        scanSensitiveSpans(sample, eff),
        sanitizeText(sample, previewPolicy, createPrivacyVault()),
      ]);
      const ms = (performance.now() - t0).toFixed(2);
      const blocked = spans.find((s) => s.action === "block");
      console.log("");
      console.log(
        `  ${c.bold("Detected:")} ${spans.length} item(s) in ${c.cyan(`${ms}ms`)}${blocked ? `  ${c.yellow(`[would BLOCK: ${blocked.category}]`)}` : ""}`
      );
      console.log(`  ${c.bold("Outbound:")} ${masked.text}`);
      console.log("");
      const { closeNerWorker } = await import("../src/ner-bridge.mjs");
      closeNerWorker();
      return;
    }

    const priv = store.getPrivacy();
    const stats = store.getPrivacyStats();
    console.log("");
    console.log(
      `  ${priv.mode !== "off" ? c.green("●") : c.dim("○")} ${c.bold("Privacy Shield")}  mode: ${c.cyan(priv.mode)}  ${c.dim(`(${fmtNum(stats.maskedTotal)} masked · ${fmtNum(stats.blockedTotal)} blocked)`)}`
    );
    console.log(
      `    Rehydrate responses: ${priv.rehydrate ? c.green("on") : c.dim("off")}   Mask /Users paths: ${priv.maskLocalPaths ? c.green("on") : c.dim("off")}   Apple NER: ${priv.ner ? c.green("on") : c.dim("off")}`
    );
    console.log(
      `    Scrub SDK headers:   ${priv.stripClientHeaders ? c.green("on") : c.dim("off")}   Zero-retention:    ${priv.forceZeroRetention ? c.green("on") : c.dim("off")}`
    );
    const detLine = Object.entries(priv.detectors)
      .map(([k, v]) => `${k}=${v === "block" ? c.yellow(v) : v === "redact" ? c.green(v) : c.dim(v)}`)
      .join("  ");
    console.log(`    Detectors:           ${detLine}`);
    const aliasCount = Object.keys(priv.aliases || {}).length;
    if (aliasCount > 0) {
      const pairs = Object.entries(priv.aliases)
        .map(([k, v]) => `${k}→${v}`)
        .join(", ");
      console.log(`    Aliases (${aliasCount}):         ${c.cyan(pairs)}`);
    }
    console.log(`    Declarative YAML:    ${c.dim(store.configYamlPath)}`);
    console.log("");
    return;
  }

  if (cmd === "about" || cmd === "version") {
    printAbout();
    return;
  }

  if (cmd === "monitor" || cmd === "watch" || cmd === "tail") {
    await runLiveMonitor(store, port, { verbose: Boolean(flags.verbose), follow: true });
    return;
  }

  if (cmd === "logs" || cmd === "log") {
    if (flags.clear) {
      const daemon = await getDaemonStatus(store, port);
      if (daemon.running) {
        await fetch(`http://127.0.0.1:${daemon.port}/_llmp/activity`, {
          method: "DELETE",
          headers: { "x-llmp-admin": store.getAdminToken() },
        });
      }
      createActivityLogger({ dataDir: store.dataDir }).clear();
      console.log(`${c.green("✓")} Cleared activity log.`);
      return;
    }
    if (flags.daemon) {
      if (!fs.existsSync(store.logFilePath)) {
        console.log(c.dim("No daemon log file yet."));
        return;
      }
      const lines = fs.readFileSync(store.logFilePath, "utf8").trim().split("\n").slice(-40);
      console.log(lines.join("\n"));
      return;
    }
    await runLiveMonitor(store, port, {
      verbose: Boolean(flags.verbose),
      follow: Boolean(flags.follow || flags.live),
    });
    return;
  }

  if (cmd === "start") {
    await startDaemon(store, { port, foreground: Boolean(flags.fg) });
    return;
  }

  if (cmd === "stop") {
    await stopDaemon(store, port);
    return;
  }

  if (cmd === "restart") {
    await stopDaemon(store, port);
    await startDaemon(store, { port, foreground: false });
    return;
  }

  if (cmd === "proxy" || cmd === "tunnel") {
    const sub = (positionals[1] || "status").toLowerCase();

    if (sub === "status" || sub === "show") {
      const cfg = store.getOutboundProxy(keychain);
      if (!cfg.configured) {
        console.log(`Outbound Proxy: ${c.dim("Not set")}`);
      } else {
        console.log(
          `Outbound Proxy: ${cfg.enabled ? c.green("● Active") : c.dim("○ Paused")}  ${c.cyan(cfg.urlHint || "configured")}`
        );
      }
      return;
    }

    if (sub === "set" || sub === "add") {
      let rawUrl = positionals[2] ? String(positionals[2]).trim() : "";
      if (!rawUrl && (flags.paste || flags["from-clipboard"])) {
        rawUrl = execFileSync("/usr/bin/pbpaste", [], { encoding: "utf8" }).trim();
      }
      if (!rawUrl) {
        rawUrl = await readSecretInteractive("Proxy URL (http://, https://, or socks5://): ");
      }
      const parsed = parseOutboundProxyUrl(rawUrl);
      keychain.setSecret(OUTBOUND_PROXY_KEY, parsed.normalized);
      const hint = maskProxyUrl(parsed.normalized);
      store.updateOutboundProxy({ enabled: true, urlHint: hint });
      console.log(`${c.green("✓")} Outbound proxy saved to Keychain and enabled (${c.cyan(hint)}).`);
      return;
    }

    if (sub === "on" || sub === "enable") {
      if (!keychain.hasSecret(OUTBOUND_PROXY_KEY)) {
        throw new Error("No outbound proxy configured. Run: llmp proxy set http://host:port");
      }
      store.updateOutboundProxy({ enabled: true });
      console.log(`${c.green("✓")} Outbound proxy enabled.`);
      return;
    }

    if (sub === "off" || sub === "disable") {
      store.updateOutboundProxy({ enabled: false });
      console.log(`${c.green("✓")} Outbound proxy paused (direct connection).`);
      return;
    }

    if (sub === "remove" || sub === "rm" || sub === "delete") {
      keychain.deleteSecret(OUTBOUND_PROXY_KEY);
      store.updateOutboundProxy({ enabled: false, urlHint: null });
      console.log(`${c.green("✓")} Removed outbound proxy from Keychain.`);
      return;
    }

    if (sub === "test" || sub === "ip") {
      const proxyUrl = keychain.getSecret(OUTBOUND_PROXY_KEY);
      if (!proxyUrl) {
        throw new Error("No outbound proxy configured. Run: llmp proxy set http://host:port");
      }
      const start = Date.now();
      const tunneled = createTunneledFetch(proxyUrl);
      const res = await tunneled("https://api.ipify.org?format=json", {
        headers: { accept: "application/json" },
      });
      const data = await res.json();
      const ms = Date.now() - start;
      console.log(`${c.green("✓")} Exit IP: ${c.bold(data.ip || "unknown")} ${c.dim(`(${ms}ms via ${maskProxyUrl(proxyUrl)})`)}`);
      return;
    }

    throw new Error("Usage: llmp proxy [status|set <url>|on|off|test|remove]");
  }

  if (cmd === "login") {
    const launchAgentsDir = path.join(os.homedir(), "Library", "LaunchAgents");
    const launchAgentPath = path.join(launchAgentsDir, "com.haugmarkus.local-llm-proxy.plist");
    const legacyAgentPath = path.join(launchAgentsDir, "local.llmp.companion.plist");
    const arg = (positionals[1] || "").toLowerCase();
    if (!arg || arg === "status") {
      const enabled = fs.existsSync(launchAgentPath) || fs.existsSync(legacyAgentPath);
      console.log(`Start at Login: ${enabled ? c.green("On") : c.dim("Off")}`);
      return;
    }
    if (arg === "on" || arg === "enable" || arg === "true") {
      if (!fs.existsSync(MACOS_APP_PATH)) {
        execFileSync("/bin/bash", [MACOS_BUILD_SCRIPT], { stdio: "inherit" });
      }
      if (fs.existsSync(legacyAgentPath)) {
        try {
          fs.unlinkSync(legacyAgentPath);
        } catch {}
      }
      const binPath = path.join(MACOS_APP_PATH, "Contents", "MacOS", "LocalLLMProxy");
      const plist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.haugmarkus.local-llm-proxy</string>
  <key>ProgramArguments</key>
  <array>
    <string>${binPath}</string>
    <string>--login</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
`;
      fs.mkdirSync(path.dirname(launchAgentPath), { recursive: true });
      fs.writeFileSync(launchAgentPath, plist, { mode: 0o644 });
      console.log(`${c.green("✓")} Start at Login enabled.`);
      return;
    }
    if (arg === "off" || arg === "disable" || arg === "false") {
      if (fs.existsSync(launchAgentPath)) fs.unlinkSync(launchAgentPath);
      if (fs.existsSync(legacyAgentPath)) fs.unlinkSync(legacyAgentPath);
      console.log(`${c.green("✓")} Start at Login disabled.`);
      return;
    }
    throw new Error("Usage: llmp login [on|off]");
  }

  if (cmd === "panel" || cmd === "config" || cmd === "open" || cmd === "ui") {
    launchMacCompanion({ openPanel: true });
    console.log(`${c.green("✓")} Opened Local LLM Proxy config panel.`);
    return;
  }

  if (cmd === "app") {
    launchMacCompanion({ openPanel: Boolean(flags.panel) });
    console.log(`${c.green("✓")} Launched LocalLLMProxy.`);
    return;
  }

  if (cmd === "models") {
    const rawTarget = positionals[1];
    const targetIds = rawTarget
      ? [normalizeProviderId(rawTarget)]
      : store.getConfiguredProviderIds(keychain);
    if (targetIds.includes(null) || (rawTarget && !store.getProvider(targetIds[0]))) {
      throw new Error(`Unknown provider '${rawTarget}'. Available: ${store.getProviderIds().join(", ")}`);
    }
    if (targetIds.length === 0) {
      console.log(c.dim("No providers configured in Keychain. Run: llmp provider add gemini"));
      return;
    }
    const filter = typeof flags.filter === "string" ? flags.filter.trim().toLowerCase() : "";
    for (const id of targetIds) {
      const res = await fetchProviderModels(id, { store, keychain });
      console.log("");
      if (!res.ok) {
        console.log(`  ${c.red("✗")} ${c.bold(shortProviderLabel(id, store))}  ${c.red(res.error || "Failed")}`);
        continue;
      }
      const list = filter
        ? res.models.filter(
            (m) =>
              m.id.toLowerCase().includes(filter) ||
              (m.displayName && m.displayName.toLowerCase().includes(filter))
          )
        : res.models;
      console.log(
        `  ${c.green("●")} ${c.bold(shortProviderLabel(id, store))}  ${c.dim(`${list.length} models (${res.durationMs}ms)`)}`
      );
      for (const m of list) {
        const ctx = m.inputTokenLimit ? c.dim(`  ctx ${fmtCompact(m.inputTokenLimit)}`) : "";
        const namePart = m.displayName ? c.dim(`  ${m.displayName}`) : "";
        console.log(`    ${m.id}${ctx}${namePart}`);
      }
    }
    console.log("");
    return;
  }

  if (cmd === "provider" || cmd === "providers") {
    const sub = positionals[1] || "list";

    if (sub === "list" || sub === "ls") {
      for (const p of store.getProviders(keychain)) {
        const dot = p.configured ? c.green("●") : c.dim("○");
        const pu = p.usage || { requests: 0, totalTokens: 0, costUsd: 0 };
        const urlTag = p.builtIn ? "" : ` ${c.dim(p.baseUrl)}`;
        console.log(
          `  ${dot} ${c.bold(shortProviderLabel(p.id, store).padEnd(14))} ${
            p.configured ? `${c.green("In Keychain")} ${c.dim(`(${p.keyHint || "saved"})`)}` : c.dim("Not set")
          }${urlTag}  ${c.dim(`${fmtNum(pu.requests)} req · ${fmtCompact(pu.totalTokens)} tok ·`)} ${c.bold(formatUsd(pu.costUsd))}`
        );
      }
      return;
    }

    if (sub === "catalog" || sub === "search") {
      const q = (positionals[2] || "").trim().toLowerCase();
      const catalog = await getFullProviderCatalog({
        dataDir: store.dataDir,
        forceRefresh: Boolean(flags.refresh),
      });
      const matches = q
        ? catalog.filter(
            (p) =>
              p.id.includes(q) ||
              p.label.toLowerCase().includes(q) ||
              (p.description || "").toLowerCase().includes(q)
          )
        : catalog.slice(0, 40);
      console.log("");
      console.log(
        `  ${c.bold("Provider Catalog")} ${c.dim(`(${matches.length} shown of ${catalog.length} · curated + models.dev)`)}`
      );
      for (const p of matches) {
        console.log(
          `    ${c.bold(padRight(p.id, 18))} ${padRight(p.label, 22)} ${c.dim(p.baseUrl)}`
        );
      }
      console.log("");
      console.log(c.dim("  Add any provider: llmp provider add <id> --paste"));
      console.log("");
      return;
    }

    if (sub === "login") {
      const providerId = normalizeProviderId(positionals[2] || "chatgpt");
      if (providerId !== "chatgpt") {
        throw new Error("OAuth login currently supports: chatgpt (ChatGPT Plus / Pro)");
      }
      if (flags["import-codex"]) {
        const found = tryReadCodexCliAuth();
        if (!found) throw new Error("No ~/.codex/auth.json session found.");
        keychain.setSecret("chatgpt", JSON.stringify(found));
        const hint = found.email || "ChatGPT OAuth";
        store.upsertProvider("chatgpt", {
          label: "ChatGPT",
          baseUrl: CHATGPT_CODEX_BASE_URL,
          protocol: "chatgpt",
          keyHint: hint,
        });
        console.log(`${c.green("✓")} Imported ChatGPT session (${hint}) into macOS Keychain.`);
        return;
      }

      console.log(`${c.bold("Opening ChatGPT sign-in in your browser…")}`);
      const { authorizeUrl, waitForCompletion } = await startChatGptOAuthLogin({ keychain, store });
      try {
        execFileSync("/usr/bin/open", [authorizeUrl]);
      } catch {
        console.log(`Open this URL in your browser:\n  ${c.cyan(authorizeUrl)}`);
      }
      console.log(c.dim("Waiting for OAuth callback on http://localhost:1455/auth/callback…"));
      const creds = await waitForCompletion;
      const hint = creds.email || (creds.plan ? `ChatGPT ${creds.plan}` : "ChatGPT OAuth");
      console.log(`${c.green("✓")} Signed in to ${c.bold("ChatGPT")} (${c.cyan(hint)}) — tokens saved to macOS Keychain.`);
      return;
    }

    if (sub === "add" || sub === "set") {
      const rawProv = positionals[2];
      const providerId = normalizeProviderId(rawProv);
      if (!providerId) {
        throw new Error(
          "Specify a provider ID (e.g. gemini, claude, openai, chatgpt, sap-ai-core, kilo, openrouter, groq, ollama, or run `llmp provider catalog`)"
        );
      }

      if (providerId === "chatgpt") {
        throw new Error("Use OAuth sign-in for ChatGPT: llmp provider login chatgpt");
      }

      if (providerId === "sap-ai-core") {
        let rawJson = "";
        if (typeof flags.file === "string" && flags.file.trim()) {
          const resolvedPath = flags.file.replace(/^~(?=\/)/, os.homedir());
          rawJson = fs.readFileSync(resolvedPath, "utf8");
        } else if (flags.paste || flags["from-clipboard"]) {
          rawJson = execFileSync("/usr/bin/pbpaste", [], { encoding: "utf8" });
        } else if (positionals[3]) {
          const maybeFile = positionals[3].replace(/^~(?=\/)/, os.homedir());
          rawJson = fs.existsSync(maybeFile) ? fs.readFileSync(maybeFile, "utf8") : positionals[3];
        } else {
          throw new Error(
            "Pass your SAP AI Core service key JSON via --file <path/to/aicore-service-key.json> or --paste"
          );
        }
        const parsed = parseSapServiceKey(rawJson);
        const obj = JSON.parse(rawJson);
        if (typeof flags["resource-group"] === "string" && flags["resource-group"].trim()) {
          obj.resourceGroup = flags["resource-group"].trim();
        }
        const finalParsed = parseSapServiceKey(JSON.stringify(obj));
        keychain.setSecret("sap-ai-core", JSON.stringify(obj));
        const hint = sapKeyHint(finalParsed);
        store.upsertProvider("sap-ai-core", {
          label: "SAP AI Core",
          baseUrl: finalParsed.aiApiUrl,
          protocol: "sap-ai-core",
          keyHint: hint,
        });
        console.log(`${c.green("✓")} Saved ${c.bold("SAP AI Core")} service key (${c.cyan(hint)}) to macOS Keychain.`);
        return;
      }

      const existing = store.getProvider(providerId);
      let preset = KNOWN_PROVIDER_PRESETS[providerId];
      if (!preset && !existing && !flags["base-url"]) {
        const fullCatalog = await getFullProviderCatalog({ dataDir: store.dataDir });
        preset = fullCatalog.find((p) => p.id === providerId) || null;
      }
      const isBuiltIn = store.isBuiltInProvider(providerId);

      let baseUrl = typeof flags["base-url"] === "string" ? flags["base-url"].trim() : undefined;
      if (!isBuiltIn && !baseUrl && !existing?.baseUrl) {
        if (preset?.baseUrl) {
          baseUrl = preset.baseUrl;
        } else if (process.stdin.isTTY) {
          baseUrl = await readSecretInteractive(`Base URL for '${providerId}' (e.g. https://api.example.com/v1): `);
        } else {
          throw new Error(`Pass --base-url <url> when adding custom provider '${providerId}'`);
        }
      }

      const effectiveUrl = baseUrl || existing?.baseUrl || DEFAULT_PROVIDERS[providerId]?.baseUrl;
      const displayLabel =
        (typeof flags.name === "string" && flags.name.trim()) ||
        (typeof flags.label === "string" && flags.label.trim()) ||
        existing?.label ||
        DEFAULT_PROVIDERS[providerId]?.label ||
        preset?.label ||
        providerId;
      const protocol =
        typeof flags.protocol === "string" ? flags.protocol.trim().toLowerCase() : preset?.protocol;

      let secret = positionals[3] ? String(positionals[3]).trim() : "";
      if (!secret && (flags.paste || flags["from-clipboard"])) {
        secret = execFileSync("/usr/bin/pbpaste", [], { encoding: "utf8" }).trim();
      }
      if (!secret && flags["no-key"]) {
        secret = "local";
      }
      if (!secret && existing && keychain.hasSecret(providerId) && (baseUrl || flags.name || flags.protocol)) {
        // Updating metadata only on an already-configured provider
      } else if (!secret) {
        const allowBlankLocal = effectiveUrl && isLocalhostUrl(effectiveUrl);
        const promptHint = allowBlankLocal ? " (hidden, Enter for none)" : " (hidden)";
        secret = await readSecretInteractive(`Paste ${displayLabel} API key${promptHint}: `);
        if (!secret && allowBlankLocal) {
          secret = "local";
        }
      }

      let keyHint;
      if (secret) {
        keychain.setSecret(providerId, secret);
        keyHint = maskSecret(secret);
      } else if (!existing || !keychain.hasSecret(providerId)) {
        throw new Error("API key cannot be empty");
      }

      const saved = store.upsertProvider(providerId, {
        label: displayLabel,
        baseUrl,
        protocol,
        ...(keyHint !== undefined ? { keyHint } : {}),
      });

      console.log(
        `${c.green("✓")} Saved ${c.bold(saved.label)} (${c.cyan(saved.id)} · ${saved.baseUrl})${keyHint ? ` [${keyHint}]` : ""} in macOS Keychain.`
      );
      return;
    }

    if (sub === "remove" || sub === "rm" || sub === "delete") {
      const providerId = normalizeProviderId(positionals[2]);
      if (!providerId) {
        throw new Error("Specify a provider ID to remove");
      }
      const label = shortProviderLabel(providerId, store);
      const res = store.removeProvider(providerId, keychain);
      if (!res.removed) {
        throw new Error(`Provider '${providerId}' not found`);
      }
      console.log(
        `${c.green("✓")} ${res.deletedCustom ? `Deleted custom provider ${c.bold(label)}` : `Removed ${c.bold(label)} key`} from macOS Keychain.`
      );
      return;
    }

    if (sub === "models") {
      const rawTarget = positionals[2];
      const targetIds = rawTarget
        ? [normalizeProviderId(rawTarget)]
        : store.getConfiguredProviderIds(keychain);
      if (targetIds.includes(null) || (rawTarget && !store.getProvider(targetIds[0]))) {
        throw new Error(`Unknown provider '${rawTarget}'. Available: ${store.getProviderIds().join(", ")}`);
      }
      if (targetIds.length === 0) {
        console.log(c.dim("No providers configured in Keychain."));
        return;
      }
      const filter = typeof flags.filter === "string" ? flags.filter.trim().toLowerCase() : "";
      for (const id of targetIds) {
        const res = await fetchProviderModels(id, { store, keychain });
        console.log("");
        if (!res.ok) {
          console.log(`  ${c.red("✗")} ${c.bold(shortProviderLabel(id, store))}  ${c.red(res.error || "Failed")}`);
          continue;
        }
        const list = filter
          ? res.models.filter(
              (m) =>
                m.id.toLowerCase().includes(filter) ||
                (m.displayName && m.displayName.toLowerCase().includes(filter))
            )
          : res.models;
        console.log(
          `  ${c.green("●")} ${c.bold(shortProviderLabel(id, store))}  ${c.dim(`${list.length} models (${res.durationMs}ms)`)}`
        );
        for (const m of list) {
          const ctx = m.inputTokenLimit ? c.dim(`  ctx ${fmtCompact(m.inputTokenLimit)}`) : "";
          const namePart = m.displayName ? c.dim(`  ${m.displayName}`) : "";
          console.log(`    ${m.id}${ctx}${namePart}`);
        }
      }
      console.log("");
      return;
    }

    if (sub === "test") {
      const target = positionals[2]
        ? [normalizeProviderId(positionals[2])]
        : store.getProviderIds();
      if (target.includes(null) || (positionals[2] && !store.getProvider(target[0]))) {
        throw new Error(`Unknown provider '${positionals[2]}'. Available: ${store.getProviderIds().join(", ")}`);
      }
      console.log(c.bold("Testing provider keys from macOS Keychain…"));
      for (const id of target) {
        await testProviderUpstream(id, store, keychain);
      }
      return;
    }

    throw new Error(`Unknown provider command '${sub}'. Run: llmp --help`);
  }

  if (cmd === "key" || cmd === "keys" || cmd === "mint") {
    const sub = cmd === "mint" ? "mint" : positionals[1] || "list";
    const argOffset = cmd === "mint" ? 1 : 2;

    if (sub === "list" || sub === "ls") {
      const daemon = await getDaemonStatus(store, port);
      printStatus(daemon, store.getProviders(keychain), store.listVirtualKeys());
      return;
    }

    if (sub === "mint" || sub === "create" || sub === "add") {
      const name = positionals[argOffset];
      if (!name) {
        throw new Error(
          "Usage: llmp key mint <name> [--providers gemini,claude,openai] [--max-requests N] [--max-tokens N]"
        );
      }
      const provFlag = flags.providers || flags.provider;
      const allowedProviders =
        typeof provFlag === "string"
          ? provFlag.split(",").map((s) => s.trim()).filter(Boolean)
          : undefined;

      const minted = store.mintVirtualKey({
        name,
        allowedProviders,
        maxRequests: flags["max-requests"] ?? null,
        maxTokens: flags["max-tokens"] ?? null,
      });

      if (flags.copy) {
        execFileSync("/usr/bin/pbcopy", [], { input: minted.token });
      }

      const daemon = await getDaemonStatus(store, port);
      printMintExamples(
        minted.token,
        minted.key,
        store.getConfiguredProviderIds(keychain),
        daemon.port
      );
      if (flags.copy) {
        console.log(`\n${c.green("✓")} Copied token to clipboard.`);
      }
      if (!daemon.running) {
        console.log(`\n${c.yellow("Tip:")} Proxy is stopped. Start it with: ${c.bold("llmp start")}`);
      }
      return;
    }

    if (sub === "quota") {
      const ref = positionals[argOffset];
      if (!ref) {
        throw new Error(
          "Usage: llmp key quota <id|name> [--max-requests N|none] [--max-tokens N|none] [--reset]"
        );
      }
      const patch = {};
      if (flags["max-requests"] !== undefined) patch.maxRequests = flags["max-requests"];
      if (flags["max-tokens"] !== undefined) patch.maxTokens = flags["max-tokens"];
      const provFlag = flags.providers || flags.provider;
      if (typeof provFlag === "string") {
        patch.allowedProviders = provFlag.split(",").map((s) => s.trim()).filter(Boolean);
      }
      if (flags.reset) patch.resetUsage = true;
      if (Object.keys(patch).length === 0) {
        throw new Error(
          "Pass --max-requests <N|none>, --max-tokens <N|none>, --providers <list>, and/or --reset"
        );
      }
      const updated = store.updateVirtualKey(ref, patch);
      if (!updated) throw new Error(`Virtual key '${ref}' not found`);
      console.log(
        `${c.green("✓")} Updated quota for ${c.bold(updated.name)}: maxRequests=${updated.quota.maxRequests ?? "∞"}, maxTokens=${updated.quota.maxTokens ?? "∞"}`
      );
      return;
    }

    if (sub === "reset") {
      const ref = positionals[argOffset];
      if (!ref) throw new Error("Usage: llmp key reset <id|name>");
      const updated = store.updateVirtualKey(ref, { resetUsage: true });
      if (!updated) throw new Error(`Virtual key '${ref}' not found`);
      console.log(`${c.green("✓")} Reset usage counters for ${c.bold(updated.name)}.`);
      return;
    }

    if (sub === "revoke") {
      const ref = positionals[argOffset];
      if (!ref) throw new Error("Usage: llmp key revoke <id|name>");
      const updated = store.updateVirtualKey(ref, { revoked: true });
      if (!updated) throw new Error(`Virtual key '${ref}' not found`);
      console.log(`${c.yellow("✓")} Revoked virtual key ${c.bold(updated.name)}.`);
      return;
    }

    if (sub === "restore" || sub === "enable") {
      const ref = positionals[argOffset];
      if (!ref) throw new Error("Usage: llmp key restore <id|name>");
      const updated = store.updateVirtualKey(ref, { revoked: false });
      if (!updated) throw new Error(`Virtual key '${ref}' not found`);
      console.log(`${c.green("✓")} Restored virtual key ${c.bold(updated.name)}.`);
      return;
    }

    if (sub === "delete" || sub === "rm") {
      const ref = positionals[argOffset];
      if (!ref) throw new Error("Usage: llmp key delete <id|name>");
      const deleted = store.deleteVirtualKey(ref);
      if (!deleted) throw new Error(`Virtual key '${ref}' not found`);
      console.log(`${c.green("✓")} Deleted virtual key '${ref}'.`);
      return;
    }

    throw new Error(`Unknown key command '${sub}'. Run: llmp --help`);
  }

  throw new Error(`Unknown command '${cmd}'. Run: llmp --help`);
}

main().catch((err) => {
  console.error(`${c.red("Error:")} ${err instanceof Error ? err.message : String(err)}`);
  process.exit(1);
});
