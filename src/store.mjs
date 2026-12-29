import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { normalizeProviderId } from "./keychain.mjs";
import { defaultPrivacyConfig, normalizePrivacyConfig, PRIVACY_PRESETS } from "./privacy.mjs";
import { parseYaml, stringifyYaml } from "./yaml-config.mjs";

export const DEFAULT_PROVIDERS = {
  gemini: {
    id: "gemini",
    label: "Gemini",
    baseUrl: "https://generativelanguage.googleapis.com",
    protocol: "gemini",
    builtIn: true,
  },
  anthropic: {
    id: "anthropic",
    label: "Claude",
    baseUrl: "https://api.anthropic.com",
    protocol: "anthropic",
    builtIn: true,
  },
  openai: {
    id: "openai",
    label: "OpenAI",
    baseUrl: "https://api.openai.com",
    protocol: "openai",
    builtIn: true,
  },
};

export const PROVIDER_IDS = Object.keys(DEFAULT_PROVIDERS);
export const BUILTIN_PROVIDER_IDS = PROVIDER_IDS;
export const OUTBOUND_PROXY_KEY = "outbound-proxy";

const PROJECT_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

export function resolveDataDir(dataDir) {
  return dataDir || process.env.PROXY_DATA_DIR || path.join(os.homedir(), ".local-llm-proxy");
}

export function hashToken(token) {
  return crypto.createHash("sha256").update(token).digest("hex");
}

export function isLocalhostUrl(rawUrl) {
  try {
    const parsed = new URL(rawUrl);
    const h = parsed.hostname.toLowerCase();
    return h === "127.0.0.1" || h === "localhost" || h === "[::1]";
  } catch {
    return false;
  }
}

function validateBaseUrl(rawUrl) {
  const trimmed = String(rawUrl || "").trim().replace(/\/+$/, "");
  if (!trimmed) throw new Error("Base URL is required");
  let parsed;
  try {
    parsed = new URL(trimmed);
  } catch {
    throw new Error("Invalid Base URL (expected https://... or http://...)");
  }
  if (parsed.protocol !== "https:" && parsed.protocol !== "http:") {
    throw new Error("Base URL must use http:// or https://");
  }
  return trimmed;
}

function sanitizeProtocol(proto) {
  if (!proto) return "openai";
  const p = String(proto).trim().toLowerCase();
  if (p === "openai" || p === "anthropic" || p === "chatgpt" || p === "sap-ai-core") return p;
  throw new Error("Provider protocol must be 'openai', 'anthropic', 'chatgpt', or 'sap-ai-core'");
}

function titleFromSlug(slug) {
  return slug
    .split(/[-_]+/)
    .filter(Boolean)
    .map((w) => w.charAt(0).toUpperCase() + w.slice(1))
    .join(" ");
}

function emptyUsage() {
  return {
    requests: 0,
    inputTokens: 0,
    outputTokens: 0,
    totalTokens: 0,
    costUsd: 0,
    lastUsedAt: null,
    byProvider: {},
  };
}

function emptyProviderUsage() {
  return {
    requests: 0,
    inputTokens: 0,
    outputTokens: 0,
    totalTokens: 0,
    costUsd: 0,
  };
}

function defaultOutboundProxy() {
  return {
    enabled: false,
    urlHint: null,
    updatedAt: null,
  };
}

function defaultPrivacyStats() {
  return {
    maskedTotal: 0,
    blockedTotal: 0,
    byCategory: {},
  };
}

function defaultState() {
  const providers = {};
  for (const [id, def] of Object.entries(DEFAULT_PROVIDERS)) {
    providers[id] = {
      id,
      label: def.label,
      baseUrl: def.baseUrl,
      protocol: def.protocol,
      builtIn: true,
      keyHint: null,
      updatedAt: null,
      usage: emptyProviderUsage(),
    };
  }
  return {
    version: 1,
    providers,
    outboundProxy: defaultOutboundProxy(),
    privacy: defaultPrivacyConfig(),
    privacyStats: defaultPrivacyStats(),
    virtualKeys: [],
  };
}

export function writeRuntimeInfo(dir) {
  try {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const runtimePath = path.join(dir, "runtime.json");
    const info = {
      nodePath: process.execPath,
      projectDir: PROJECT_ROOT,
      serverPath: path.join(PROJECT_ROOT, "src", "server.mjs"),
      cliPath: path.join(PROJECT_ROOT, "bin", "llmp.mjs"),
      updatedAt: new Date().toISOString(),
    };
    fs.writeFileSync(runtimePath, JSON.stringify(info, null, 2), { mode: 0o600 });
  } catch {}
}

export function createStore({ dataDir } = {}) {
  const dir = resolveDataDir(dataDir);
  const filePath = path.join(dir, "state.json");
  const configYamlPath = path.join(dir, "config.yaml");
  const adminTokenPath = path.join(dir, "admin.token");
  const pidFilePath = path.join(dir, "proxy.pid");
  const logFilePath = path.join(dir, "proxy.log");

  let lastMtimeMs = 0;
  let lastYamlMtimeMs = 0;

  function statMtimeMs(p = filePath) {
    try {
      return fs.statSync(p).mtimeMs;
    } catch {
      return 0;
    }
  }

  function parseRawState(raw) {
    const base = defaultState();
    const mergedProviders = { ...base.providers };

    if (raw.providers && typeof raw.providers === "object") {
      for (const [rawId, rec] of Object.entries(raw.providers)) {
        if (!rec || typeof rec !== "object") continue;
        const id = normalizeProviderId(rawId);
        if (!id) continue;

        if (BUILTIN_PROVIDER_IDS.includes(id)) {
          mergedProviders[id] = {
            ...base.providers[id],
            ...rec,
            id,
            label: base.providers[id].label,
            protocol: base.providers[id].protocol,
            builtIn: true,
            usage: {
              ...emptyProviderUsage(),
              ...(rec.usage || {}),
            },
          };
        } else if (typeof rec.baseUrl === "string" && rec.baseUrl.trim()) {
          const validProtocols = new Set(["openai", "anthropic", "chatgpt", "sap-ai-core"]);
          mergedProviders[id] = {
            id,
            label: String(rec.label || titleFromSlug(id)).trim() || titleFromSlug(id),
            baseUrl: rec.baseUrl.trim().replace(/\/+$/, ""),
            protocol: validProtocols.has(rec.protocol) ? rec.protocol : "openai",
            builtIn: false,
            keyHint: rec.keyHint || null,
            updatedAt: rec.updatedAt || null,
            usage: {
              ...emptyProviderUsage(),
              ...(rec.usage || {}),
            },
          };
        }
      }
    }

    const virtualKeys = (Array.isArray(raw.virtualKeys) ? raw.virtualKeys : []).map((k) => ({
      ...k,
      usage: {
        ...emptyUsage(),
        ...(k.usage || {}),
        costUsd: Number(k.usage?.costUsd) || 0,
      },
    }));

    return {
      version: 1,
      providers: mergedProviders,
      outboundProxy: {
        ...defaultOutboundProxy(),
        ...(raw.outboundProxy || {}),
      },
      privacy: normalizePrivacyConfig(raw.privacy),
      privacyStats: {
        ...defaultPrivacyStats(),
        ...(raw.privacyStats || {}),
        byCategory: { ...(raw.privacyStats?.byCategory || {}) },
      },
      virtualKeys,
    };
  }

  function buildDeclarativeYamlObject(s) {
    const customProviders = {};
    for (const [id, p] of Object.entries(s.providers)) {
      if (!p.builtIn) {
        customProviders[id] = {
          label: p.label,
          baseUrl: p.baseUrl,
          protocol: p.protocol || "openai",
        };
      }
    }
    return {
      version: 1,
      outboundProxy: {
        enabled: Boolean(s.outboundProxy?.enabled),
      },
      privacy: normalizePrivacyConfig(s.privacy),
      ...(Object.keys(customProviders).length > 0 ? { customProviders } : {}),
    };
  }

  function applyDeclarativeYamlToState(targetState, yamlObj) {
    if (!yamlObj || typeof yamlObj !== "object") return false;
    let changed = false;

    if (yamlObj.outboundProxy && typeof yamlObj.outboundProxy.enabled === "boolean") {
      if (targetState.outboundProxy.enabled !== yamlObj.outboundProxy.enabled) {
        targetState.outboundProxy.enabled = yamlObj.outboundProxy.enabled;
        changed = true;
      }
    }

    if (yamlObj.privacy && typeof yamlObj.privacy === "object") {
      targetState.privacy = normalizePrivacyConfig(yamlObj.privacy);
      changed = true;
    }

    if (yamlObj.customProviders && typeof yamlObj.customProviders === "object") {
      for (const [rawId, rec] of Object.entries(yamlObj.customProviders)) {
        const id = normalizeProviderId(rawId);
        if (!id || BUILTIN_PROVIDER_IDS.includes(id) || !rec?.baseUrl) continue;
        const prev = targetState.providers[id];
        const validProtocols = new Set(["openai", "anthropic", "chatgpt", "sap-ai-core"]);
        targetState.providers[id] = {
          id,
          label: String(rec.label || prev?.label || titleFromSlug(id)).trim(),
          baseUrl: String(rec.baseUrl).trim().replace(/\/+$/, ""),
          protocol: validProtocols.has(rec.protocol) ? rec.protocol : "openai",
          builtIn: false,
          keyHint: prev?.keyHint || null,
          updatedAt: prev?.updatedAt || new Date().toISOString(),
          usage: prev?.usage || emptyProviderUsage(),
        };
        changed = true;
      }
    }

    return changed;
  }

  function writeConfigYaml(s = state) {
    try {
      fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
      const header = [
        "# Local LLM Proxy — Declarative Config (two-way synced with GUI & CLI)",
        "# Secrets & API keys stay strictly in macOS Keychain (service: local-llm-proxy).",
      ].join("\n");
      const yamlText = stringifyYaml(buildDeclarativeYamlObject(s), header);
      const tmp = `${configYamlPath}.${process.pid}.${Date.now()}.tmp`;
      fs.writeFileSync(tmp, yamlText, { mode: 0o600 });
      fs.renameSync(tmp, configYamlPath);
      lastYamlMtimeMs = statMtimeMs(configYamlPath);
    } catch {}
  }

  function load() {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    let loaded = defaultState();
    if (fs.existsSync(filePath)) {
      try {
        const raw = JSON.parse(fs.readFileSync(filePath, "utf8"));
        lastMtimeMs = statMtimeMs(filePath);
        loaded = parseRawState(raw);
      } catch {
        loaded = defaultState();
      }
    } else {
      lastMtimeMs = 0;
    }

    if (fs.existsSync(configYamlPath)) {
      const yamlMtime = statMtimeMs(configYamlPath);
      lastYamlMtimeMs = yamlMtime;
      if (yamlMtime > lastMtimeMs + 5) {
        // Offline edit to config.yaml -> apply & persist back into state.json
        try {
          const parsedYaml = parseYaml(fs.readFileSync(configYamlPath, "utf8"));
          if (applyDeclarativeYamlToState(loaded, parsedYaml)) {
            const tmp = `${filePath}.${process.pid}.${Date.now()}.tmp`;
            fs.writeFileSync(tmp, JSON.stringify(loaded, null, 2), { mode: 0o600 });
            fs.renameSync(tmp, filePath);
            lastMtimeMs = statMtimeMs(filePath);
          }
        } catch {}
      } else if (lastMtimeMs > yamlMtime + 5) {
        // Offline GUI edit to state.json -> sync declarative config out to config.yaml
        writeConfigYaml(loaded);
      }
    } else {
      writeConfigYaml(loaded);
    }

    return loaded;
  }

  let state = load();

  function syncIfChanged() {
    const currentMtime = statMtimeMs(filePath);
    const currentYamlMtime = statMtimeMs(configYamlPath);
    if (currentMtime !== lastMtimeMs || currentYamlMtime !== lastYamlMtimeMs) {
      if (currentYamlMtime !== lastYamlMtimeMs && currentYamlMtime > currentMtime) {
        try {
          const parsedYaml = parseYaml(fs.readFileSync(configYamlPath, "utf8"));
          lastYamlMtimeMs = currentYamlMtime;
          if (applyDeclarativeYamlToState(state, parsedYaml)) {
            save({ syncYaml: false });
          }
          return;
        } catch {}
      }
      state = load();
    }
  }

  function save({ syncYaml = false } = {}) {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const tmp = `${filePath}.${process.pid}.${Date.now()}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(state, null, 2), { mode: 0o600 });
    fs.renameSync(tmp, filePath);
    lastMtimeMs = statMtimeMs(filePath);
    if (syncYaml) {
      writeConfigYaml(state);
    }
  }

  function orderedProviderIds() {
    const customIds = Object.keys(state.providers)
      .filter((id) => !BUILTIN_PROVIDER_IDS.includes(id))
      .sort((a, b) => a.localeCompare(b));
    return [...BUILTIN_PROVIDER_IDS, ...customIds];
  }

  function sanitizeLimit(val) {
    if (val === null || val === undefined || val === "" || val === "none" || val === "unlimited") {
      return null;
    }
    const num = Number(val);
    if (!Number.isFinite(num) || num < 0) {
      throw new Error("Quota limit must be a non-negative number or 'none'");
    }
    return Math.floor(num);
  }

  function sanitizeAllowedProviders(list) {
    const known = orderedProviderIds();
    if (!Array.isArray(list) || list.length === 0) return known;
    const normalized = list
      .map((p) => normalizeProviderId(String(p)))
      .filter((p) => p && Boolean(state.providers[p]));
    const unique = [...new Set(normalized)];
    if (unique.length === 0) {
      throw new Error(`Unknown provider(s). Available: ${known.join(", ")}`);
    }
    return unique;
  }

  function getAdminToken() {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    if (fs.existsSync(adminTokenPath)) {
      const existing = fs.readFileSync(adminTokenPath, "utf8").trim();
      if (existing.length >= 32) return existing;
    }
    const token = crypto.randomBytes(32).toString("hex");
    fs.writeFileSync(adminTokenPath, `${token}\n`, { mode: 0o600 });
    return token;
  }

  return {
    dataDir: dir,
    filePath,
    configYamlPath,
    adminTokenPath,
    pidFilePath,
    logFilePath,
    getAdminToken,

    getPrivacy() {
      syncIfChanged();
      return normalizePrivacyConfig(state.privacy);
    },

    updatePrivacy(patch = {}) {
      syncIfChanged();
      const current = normalizePrivacyConfig(state.privacy);

      if (patch.preset && PRIVACY_PRESETS[patch.preset]) {
        const preset = structuredClone(PRIVACY_PRESETS[patch.preset]);
        state.privacy = normalizePrivacyConfig({
          ...preset,
          notifications:
            patch.notifications !== undefined
              ? { ...current.notifications, ...patch.notifications }
              : current.notifications,
          aliases: patch.aliases !== undefined ? patch.aliases : current.aliases,
          scopes: patch.scopes !== undefined ? patch.scopes : current.scopes,
        });
      } else {
        const merged = {
          ...current,
          ...patch,
          detectors: {
            ...current.detectors,
            ...(patch.detectors || {}),
          },
          notifications: {
            ...current.notifications,
            ...(patch.notifications || {}),
          },
          aliases: patch.aliases !== undefined ? patch.aliases : current.aliases,
          scopes:
            patch.scopes !== undefined
              ? {
                  providers: patch.scopes.providers ?? current.scopes.providers,
                  models: patch.scopes.models ?? current.scopes.models,
                }
              : current.scopes,
        };
        if (
          patch.mode === undefined &&
          (patch.detectors ||
            patch.ner !== undefined ||
            patch.stripClientHeaders !== undefined ||
            patch.forceZeroRetention !== undefined ||
            patch.maskLocalPaths !== undefined)
        ) {
          if (current.mode === "off") merged.mode = "custom";
        }
        state.privacy = normalizePrivacyConfig(merged);
      }

      save({ syncYaml: true });
      return state.privacy;
    },

    getPrivacyStats() {
      syncIfChanged();
      return state.privacyStats || defaultPrivacyStats();
    },

    recordPrivacyEvent({ maskedCount = 0, blockedCategory = null, counts = {} } = {}) {
      syncIfChanged();
      if (!state.privacyStats) state.privacyStats = defaultPrivacyStats();
      if (maskedCount > 0) {
        state.privacyStats.maskedTotal += maskedCount;
      }
      if (blockedCategory) {
        state.privacyStats.blockedTotal += 1;
        state.privacyStats.byCategory[blockedCategory] =
          (state.privacyStats.byCategory[blockedCategory] || 0) + 1;
      }
      for (const [cat, n] of Object.entries(counts)) {
        if (n > 0) {
          state.privacyStats.byCategory[cat] = (state.privacyStats.byCategory[cat] || 0) + n;
        }
      }
      save({ syncYaml: false });
    },

    getProviderIds() {
      syncIfChanged();
      return orderedProviderIds();
    },

    isBuiltInProvider(id) {
      return BUILTIN_PROVIDER_IDS.includes(id);
    },

    getProviders(keychain) {
      syncIfChanged();
      return orderedProviderIds().map((id) => {
        const p = state.providers[id];
        let configured = false;
        try {
          configured = keychain.hasSecret(id);
        } catch {
          configured = false;
        }
        return {
          id: p.id,
          label: p.label,
          baseUrl: p.baseUrl,
          protocol: p.protocol || (p.builtIn ? id : "openai"),
          builtIn: Boolean(p.builtIn),
          configured,
          keyHint: configured ? p.keyHint : null,
          updatedAt: p.updatedAt,
          usage: p.usage || emptyProviderUsage(),
        };
      });
    },

    getConfiguredProviderIds(keychain) {
      syncIfChanged();
      return orderedProviderIds().filter((id) => {
        try {
          return keychain.hasSecret(id);
        } catch {
          return false;
        }
      });
    },

    getProvider(id) {
      syncIfChanged();
      return state.providers[id] || null;
    },

    getOutboundProxy(keychain) {
      syncIfChanged();
      let configured = false;
      try {
        configured = keychain.hasSecret(OUTBOUND_PROXY_KEY);
      } catch {
        configured = false;
      }
      const p = state.outboundProxy || defaultOutboundProxy();
      return {
        enabled: configured && Boolean(p.enabled),
        configured,
        urlHint: configured ? p.urlHint : null,
        updatedAt: p.updatedAt,
      };
    },

    updateOutboundProxy({ enabled, urlHint }) {
      syncIfChanged();
      if (!state.outboundProxy) state.outboundProxy = defaultOutboundProxy();
      if (enabled !== undefined) state.outboundProxy.enabled = Boolean(enabled);
      if (urlHint !== undefined) state.outboundProxy.urlHint = urlHint;
      state.outboundProxy.updatedAt = new Date().toISOString();
      save({ syncYaml: true });
      return state.outboundProxy;
    },

    upsertProvider(rawId, { label, baseUrl, protocol, keyHint } = {}) {
      syncIfChanged();
      const id = normalizeProviderId(rawId);
      if (!id) {
        throw new Error(
          "Invalid provider ID. Use lowercase letters, numbers, hyphens, or underscores (e.g. openrouter, groq)."
        );
      }

      if (BUILTIN_PROVIDER_IDS.includes(id)) {
        return this.updateProviderMeta(id, { baseUrl, keyHint });
      }

      const existing = state.providers[id];
      const nextUrl =
        baseUrl !== undefined
          ? validateBaseUrl(baseUrl)
          : existing?.baseUrl
            ? existing.baseUrl
            : null;
      if (!nextUrl) {
        throw new Error(`Base URL is required for custom provider '${id}' (e.g. --base-url https://openrouter.ai/api/v1)`);
      }

      const nextLabel =
        label !== undefined && String(label).trim()
          ? String(label).trim()
          : existing?.label || titleFromSlug(id);

      const nextProtocol =
        protocol !== undefined
          ? sanitizeProtocol(protocol)
          : existing?.protocol || "openai";

      state.providers[id] = {
        id,
        label: nextLabel,
        baseUrl: nextUrl,
        protocol: nextProtocol,
        builtIn: false,
        keyHint: keyHint !== undefined ? keyHint : existing?.keyHint || null,
        updatedAt: new Date().toISOString(),
        usage: existing?.usage || emptyProviderUsage(),
      };
      save({ syncYaml: true });
      return state.providers[id];
    },

    updateProviderMeta(id, { label, baseUrl, protocol, keyHint } = {}) {
      syncIfChanged();
      if (!state.providers[id]) {
        throw new Error(`Unknown provider: ${id}`);
      }
      const rec = state.providers[id];
      if (!rec.builtIn && label !== undefined && String(label).trim()) {
        rec.label = String(label).trim();
      }
      if (!rec.builtIn && protocol !== undefined) {
        rec.protocol = sanitizeProtocol(protocol);
      }
      if (baseUrl !== undefined) {
        const trimmed = String(baseUrl).trim().replace(/\/+$/, "");
        if (!trimmed && rec.builtIn) {
          rec.baseUrl = DEFAULT_PROVIDERS[id].baseUrl;
        } else {
          rec.baseUrl = validateBaseUrl(trimmed);
        }
      }
      if (keyHint !== undefined) {
        rec.keyHint = keyHint;
      }
      rec.updatedAt = new Date().toISOString();
      save();
      return rec;
    },

    removeProvider(rawId, keychain) {
      syncIfChanged();
      const id = normalizeProviderId(rawId);
      if (!id || !state.providers[id]) {
        return { removed: false, deletedCustom: false };
      }
      keychain.deleteSecret(id);

      if (BUILTIN_PROVIDER_IDS.includes(id)) {
        state.providers[id].keyHint = null;
        state.providers[id].updatedAt = new Date().toISOString();
        save();
        return { removed: true, deletedCustom: false };
      }

      delete state.providers[id];
      // Clean deleted custom provider from multi-provider keys without widening single-provider keys
      for (const k of state.virtualKeys) {
        if (Array.isArray(k.allowedProviders) && k.allowedProviders.length > 1) {
          const filtered = k.allowedProviders.filter((p) => p !== id);
          if (filtered.length > 0) k.allowedProviders = filtered;
        }
      }
      save({ syncYaml: true });
      return { removed: true, deletedCustom: true };
    },

    listVirtualKeys() {
      syncIfChanged();
      return state.virtualKeys.map(({ tokenHash, ...rest }) => rest);
    },

    mintVirtualKey({ name, allowedProviders, maxRequests = null, maxTokens = null }) {
      syncIfChanged();
      const label = String(name || "").trim();
      if (!label) {
        throw new Error("Virtual key name is required");
      }
      const token = `llmp_${crypto.randomBytes(24).toString("hex")}`;
      const record = {
        id: `vk_${crypto.randomBytes(6).toString("hex")}`,
        name: label,
        tokenPrefix: `${token.slice(0, 12)}…`,
        tokenHash: hashToken(token),
        allowedProviders: sanitizeAllowedProviders(allowedProviders),
        revoked: false,
        quota: {
          maxRequests: sanitizeLimit(maxRequests),
          maxTokens: sanitizeLimit(maxTokens),
        },
        usage: emptyUsage(),
        createdAt: new Date().toISOString(),
      };
      state.virtualKeys.unshift(record);
      save();
      const { tokenHash, ...publicRecord } = record;
      return { token, key: publicRecord };
    },

    findVirtualKeyByToken(token) {
      syncIfChanged();
      if (!token || typeof token !== "string") return null;
      const hashed = hashToken(token);
      return state.virtualKeys.find((k) => k.tokenHash === hashed) || null;
    },

    findVirtualKeyById(id) {
      syncIfChanged();
      return state.virtualKeys.find((k) => k.id === id) || null;
    },

    findVirtualKey(idOrName) {
      syncIfChanged();
      if (!idOrName) return null;
      const needle = String(idOrName).trim();
      const byId = state.virtualKeys.find((k) => k.id === needle);
      if (byId) return byId;
      const byExactName = state.virtualKeys.filter((k) => k.name === needle);
      if (byExactName.length === 1) return byExactName[0];
      const lower = needle.toLowerCase();
      const byCaseName = state.virtualKeys.filter((k) => k.name.toLowerCase() === lower);
      if (byCaseName.length === 1) return byCaseName[0];
      const byIdPrefix = state.virtualKeys.filter(
        (k) => k.id.startsWith(needle) || (k.tokenPrefix && k.tokenPrefix.startsWith(needle))
      );
      if (byIdPrefix.length === 1) return byIdPrefix[0];
      if (byExactName.length > 1 || byCaseName.length > 1) {
        throw new Error(
          `Multiple keys match '${needle}'. Specify the exact ID (e.g. ${byCaseName[0].id}).`
        );
      }
      return null;
    },

    updateVirtualKey(idOrName, patch) {
      syncIfChanged();
      const key = this.findVirtualKey(idOrName);
      if (!key) return null;
      if (patch.name !== undefined) {
        const label = String(patch.name).trim();
        if (!label) throw new Error("Virtual key name cannot be empty");
        key.name = label;
      }
      if (patch.allowedProviders !== undefined) {
        key.allowedProviders = sanitizeAllowedProviders(patch.allowedProviders);
      }
      if (patch.revoked !== undefined) {
        key.revoked = Boolean(patch.revoked);
      }
      if (patch.maxRequests !== undefined) {
        key.quota.maxRequests = sanitizeLimit(patch.maxRequests);
      }
      if (patch.maxTokens !== undefined) {
        key.quota.maxTokens = sanitizeLimit(patch.maxTokens);
      }
      if (patch.resetUsage === true) {
        key.usage = emptyUsage();
      }
      save();
      const { tokenHash, ...publicRecord } = key;
      return publicRecord;
    },

    deleteVirtualKey(idOrName) {
      syncIfChanged();
      const key = this.findVirtualKey(idOrName);
      if (!key) return false;
      const idx = state.virtualKeys.findIndex((k) => k.id === key.id);
      if (idx === -1) return false;
      state.virtualKeys.splice(idx, 1);
      save();
      return true;
    },

    checkQuota(key) {
      if (key.quota.maxRequests !== null && key.usage.requests >= key.quota.maxRequests) {
        return {
          ok: false,
          reason: `Request quota exceeded for key '${key.name}' (${key.usage.requests}/${key.quota.maxRequests})`,
        };
      }
      if (key.quota.maxTokens !== null && key.usage.totalTokens >= key.quota.maxTokens) {
        return {
          ok: false,
          reason: `Token quota exceeded for key '${key.name}' (${key.usage.totalTokens}/${key.quota.maxTokens})`,
        };
      }
      return { ok: true };
    },

    recordUsage(keyId, provider, { inputTokens = 0, outputTokens = 0, totalTokens = 0, costUsd = 0 } = {}) {
      syncIfChanged();
      const key = state.virtualKeys.find((k) => k.id === keyId);
      if (!key) return;
      const inp = Math.max(0, Math.floor(Number(inputTokens) || 0));
      const out = Math.max(0, Math.floor(Number(outputTokens) || 0));
      const tot = Math.max(inp + out, Math.floor(Number(totalTokens) || 0));
      const cost = Math.max(0, Number(costUsd) || 0);
      const roundCost = (n) => Math.round(n * 1_000_000) / 1_000_000;

      key.usage.requests += 1;
      key.usage.inputTokens += inp;
      key.usage.outputTokens += out;
      key.usage.totalTokens += tot;
      key.usage.costUsd = roundCost((Number(key.usage.costUsd) || 0) + cost);
      key.usage.lastUsedAt = new Date().toISOString();

      if (provider) {
        if (!key.usage.byProvider[provider]) {
          key.usage.byProvider[provider] = emptyProviderUsage();
        }
        const p = key.usage.byProvider[provider];
        p.requests += 1;
        p.inputTokens += inp;
        p.outputTokens += out;
        p.totalTokens += tot;
        p.costUsd = roundCost((Number(p.costUsd) || 0) + cost);

        if (state.providers[provider]) {
          if (!state.providers[provider].usage) {
            state.providers[provider].usage = emptyProviderUsage();
          }
          const pu = state.providers[provider].usage;
          pu.requests += 1;
          pu.inputTokens += inp;
          pu.outputTokens += out;
          pu.totalTokens += tot;
          pu.costUsd = roundCost((Number(pu.costUsd) || 0) + cost);
        }
      }

      save();
    },
  };
}
