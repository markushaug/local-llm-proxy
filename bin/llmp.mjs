#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { CHATGPT_CODEX_BASE_URL, startChatGptOAuthLogin, tryReadCodexCliAuth } from "../src/auth-chatgpt.mjs";
import { parseSapServiceKey, sapKeyHint } from "../src/auth-sap-aicore.mjs";
import { createMacKeychain, KNOWN_PROVIDER_PRESETS, maskSecret, normalizeProviderId } from "../src/keychain.mjs";
import { createActivityLogger } from "../src/logger.mjs";
import { fetchProviderModels } from "../src/models.mjs";
import { formatUsd } from "../src/pricing.mjs";
import { getFullProviderCatalog } from "../src/provider-catalog.mjs";
import { createPrivacyVault, resolveEffectivePrivacy, sanitizeText, scanSensitiveSpans } from "../src/privacy.mjs";
import { createStore, DEFAULT_PROVIDERS, isLocalhostUrl, OUTBOUND_PROXY_KEY, writeRuntimeInfo } from "../src/store.mjs";
import { createTunneledFetch, maskProxyUrl, parseOutboundProxyUrl } from "../src/tunnel.mjs";
import {
  c, fmtCompact, fmtNum, getDaemonStatus, launchMacCompanion, MACOS_APP_PATH, MACOS_BUILD_SCRIPT,
  padRight, parseFlags, printAbout, printActivityEntry, printHelp, printMintExamples, printStatus,
  readSecretInteractive, renderMeter, runLiveMonitor, shortProviderLabel, startDaemon, stopDaemon,
  testProviderUpstream, VERSION,
} from "../src/cli-ui.mjs";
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

    if (sub === "download" || sub === "neural" || sub === "ane") {
      const { downloadNeuralModel, getNeuralModelStatus } = await import("../src/neural-model.mjs");
      const { detectAppleNerSpans, closeNerWorker } = await import("../src/ner-bridge.mjs");
      const cur = getNeuralModelStatus(store.dataDir);
      if (!cur.installed) {
        process.stdout.write(`  Downloading Apple Neural Engine CoreML PII model (${cur.modelId})…`);
        await downloadNeuralModel({
          dataDir: store.dataDir,
          onProgress: ({ downloadedBytes, mbPerSec }) => {
            const mb = (downloadedBytes / (1024 * 1024)).toFixed(0);
            const rate = mbPerSec && mbPerSec >= 0.05 ? ` (${mbPerSec.toFixed(1)} MB/s)` : "";
            process.stdout.write(
              `\r  Downloading Apple Neural Engine CoreML PII model… ${mb} / 240 MB${rate}      `
            );
          },
        });
        process.stdout.write("\n");
      }
      process.stdout.write("  Compiling & warming CoreML model for Apple Neural Engine…");
      await detectAppleNerSpans("Warm up Jane Doe", { engine: "neural" });
      closeNerWorker();
      process.stdout.write("\r");
      const updated = store.updatePrivacy({ preset: "strict" });
      console.log(
        `${c.green("✓")} Apple Neural Engine CoreML model ready — Privacy Shield set to ${c.bold(updated.mode)} (~2.5ms on ANE).`
      );
      return;
    }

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

    const { getNeuralModelStatus } = await import("../src/neural-model.mjs");
    const neural = getNeuralModelStatus(store.dataDir);
    const priv = store.getPrivacy();
    const stats = store.getPrivacyStats();
    console.log("");
    console.log(
      `  ${priv.mode !== "off" ? c.green("●") : c.dim("○")} ${c.bold("Privacy Shield")}  mode: ${c.cyan(priv.mode)}  ${c.dim(`(${fmtNum(stats.maskedTotal)} masked · ${fmtNum(stats.blockedTotal)} blocked)`)}`
    );
    console.log(
      `    Rehydrate responses: ${priv.rehydrate ? c.green("on") : c.dim("off")}   Mask /Users paths: ${priv.maskLocalPaths ? c.green("on") : c.dim("off")}   NER: ${priv.ner ? c.green(neural.installed ? "Apple Neural Engine (CoreML)" : "Apple NaturalLanguage") : c.dim("off")}`
    );
    if (!neural.installed) {
      console.log(
        `    ${c.dim("Optional upgrade:")}    run ${c.bold("llmp privacy download")} to enable the CoreML Neural Engine model`
      );
    }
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
