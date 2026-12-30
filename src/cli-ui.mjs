import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { KNOWN_PROVIDER_PRESETS } from "./keychain.mjs";
import { createActivityLogger } from "./logger.mjs";
import { fetchProviderModels, joinUpstreamUrl } from "./models.mjs";
import { formatUsd } from "./pricing.mjs";
import { isLocalhostUrl } from "./store.mjs";
const __dirname = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
export const PROJECT_ROOT = path.resolve(__dirname, "..");
export const SERVER_PATH = path.join(PROJECT_ROOT, "src", "server.mjs");
export const MACOS_BUILD_SCRIPT = path.join(PROJECT_ROOT, "macos", "build.sh");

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

export const MACOS_APP_PATH = resolveMacAppPath();
export const VERSION = (() => {
  try {
    return JSON.parse(fs.readFileSync(path.join(PROJECT_ROOT, "package.json"), "utf8")).version || "0.2.0";
  } catch {
    return "0.2.0";
  }
})();

const isTTY = Boolean(process.stdout.isTTY) && !process.env.NO_COLOR;
export const c = {
  bold: (s) => (isTTY ? `\x1b[1m${s}\x1b[0m` : s),
  dim: (s) => (isTTY ? `\x1b[2m${s}\x1b[0m` : s),
  green: (s) => (isTTY ? `\x1b[32m${s}\x1b[0m` : s),
  yellow: (s) => (isTTY ? `\x1b[33m${s}\x1b[0m` : s),
  red: (s) => (isTTY ? `\x1b[31m${s}\x1b[0m` : s),
  cyan: (s) => (isTTY ? `\x1b[36m${s}\x1b[0m` : s),
  blue: (s) => (isTTY ? `\x1b[34m${s}\x1b[0m` : s),
};

export function fmtNum(n) {
  return Number(n || 0).toLocaleString("en-US");
}

export function fmtCompact(n) {
  const num = Number(n || 0);
  if (num >= 1_000_000) return `${(num / 1_000_000).toFixed(1).replace(/\.0$/, "")}M`;
  if (num >= 10_000) return `${(num / 1_000).toFixed(1).replace(/\.0$/, "")}k`;
  if (num >= 1_000) return `${(num / 1_000).toFixed(2).replace(/0+$/, "").replace(/\.$/, "")}k`;
  return String(num);
}

export function padRight(str, len) {
  const s = String(str ?? "");
  return s.length >= len ? s.slice(0, len - 1) + "…" : s + " ".repeat(len - s.length);
}

export function padLeft(str, len) {
  const s = String(str ?? "");
  return s.length >= len ? s : " ".repeat(len - s.length) + s;
}

export function renderMeter(used, limit, width = 12) {
  if (limit === null || limit === undefined) return "";
  const ratio = limit <= 0 ? 1 : Math.min(1, used / limit);
  const filled = Math.round(ratio * width);
  const track = "━".repeat(filled) + c.dim("─".repeat(Math.max(0, width - filled)));
  const pct = `${Math.min(100, Math.round(ratio * 100))}%`;
  if (ratio >= 1) return `${c.red(track)} ${c.red(pct)}`;
  if (ratio >= 0.8) return `${c.yellow(track)} ${c.yellow(pct)}`;
  return `${c.green(track)} ${c.dim(pct)}`;
}

export function parseFlags(args) {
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

export async function probeDaemon(port = 8787) {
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

export function readPidFile(store) {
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

export async function getDaemonStatus(store, preferredPort = 8787) {
  const pidInfo = readPidFile(store);
  const port = pidInfo?.port || preferredPort;
  const probed = await probeDaemon(port);
  if (probed) {
    return { running: true, port: probed.port, pid: probed.pid || pidInfo?.pid || null };
  }
  return { running: false, port, pid: null };
}

export async function readSecretInteractive(promptText) {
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

export function shortProviderLabel(id, store = null) {
  if (id === "anthropic") return "Claude";
  if (id === "gemini") return "Gemini";
  if (id === "openai") return "OpenAI";
  const meta = typeof store?.getProvider === "function" ? store.getProvider(id) : null;
  if (meta?.label) return meta.label;
  if (KNOWN_PROVIDER_PRESETS[id]?.label) return KNOWN_PROVIDER_PRESETS[id].label;
  return id;
}

export function printStatus(daemon, providers, keys, privacy = null, privacyStats = null) {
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

export function formatClock(iso) {
  try {
    const d = new Date(iso);
    return d.toTimeString().slice(0, 8);
  } catch {
    return "00:00:00";
  }
}

export function colorStatus(code) {
  const s = String(code || 0);
  if (code >= 200 && code < 300) return c.green(s);
  if (code === 429) return c.yellow(s);
  return c.red(s);
}

export function printActivityEntry(entry, { verbose = false } = {}) {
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

export async function runLiveMonitor(store, port, { verbose = false, follow = true } = {}) {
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

export async function startDaemon(store, { port = 8787, foreground = false } = {}) {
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

export async function stopDaemon(store, port = 8787) {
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

export async function testProviderUpstream(providerId, store, keychain) {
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

export function launchMacCompanion({ openPanel = false } = {}) {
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

export function printMintExamples(token, key, configuredProviders, port) {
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

export function printAbout() {
  console.log(`
  ${c.bold(`Local LLM Proxy (llmp) v${VERSION}`)}
  ${c.dim("Local-only LLM gateway for macOS · Keychain secrets · Virtual tokens & quotas")}

  ${c.bold("Author")}      Markus Haug
  ${c.bold("Website")}     ${c.cyan("https://haugmarkus.com")}
  ${c.bold("X / Social")}  ${c.cyan("@markushaug_")} ${c.dim("(https://x.com/markushaug_)")}
  ${c.bold("License")}     MIT Open Source
`);
}

export function printHelp() {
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
