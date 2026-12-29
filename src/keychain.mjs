import { execFileSync } from "node:child_process";

export const SERVICE_NAME = "local-llm-proxy";
const SECURITY_TIMEOUT_MS = 5000;

const BUILTIN_ALIASES = {
  openai: "openai",
  anthropic: "anthropic",
  claude: "anthropic",
  gemini: "gemini",
  google: "gemini",
};

const RESERVED_PROVIDER_IDS = new Set([
  "outbound-proxy",
  "admin",
  "health",
  "v1",
  "v1beta",
  "v1alpha",
  "upload",
  "_llmp",
]);

const CUSTOM_PROVIDER_ID_RE = /^[a-z0-9][a-z0-9_-]{0,31}$/;

export const KNOWN_PROVIDER_PRESETS = {
  openrouter: {
    label: "OpenRouter",
    baseUrl: "https://openrouter.ai/api/v1",
    protocol: "openai",
  },
  groq: {
    label: "Groq",
    baseUrl: "https://api.groq.com/openai/v1",
    protocol: "openai",
  },
  deepseek: {
    label: "DeepSeek",
    baseUrl: "https://api.deepseek.com/v1",
    protocol: "openai",
  },
  xai: {
    label: "xAI (Grok)",
    baseUrl: "https://api.x.ai/v1",
    protocol: "openai",
  },
  mistral: {
    label: "Mistral",
    baseUrl: "https://api.mistral.ai/v1",
    protocol: "openai",
  },
  together: {
    label: "Together AI",
    baseUrl: "https://api.together.xyz/v1",
    protocol: "openai",
  },
  fireworks: {
    label: "Fireworks",
    baseUrl: "https://api.fireworks.ai/inference/v1",
    protocol: "openai",
  },
  perplexity: {
    label: "Perplexity",
    baseUrl: "https://api.perplexity.ai",
    protocol: "openai",
  },
  cerebras: {
    label: "Cerebras",
    baseUrl: "https://api.cerebras.ai/v1",
    protocol: "openai",
  },
  ollama: {
    label: "Ollama",
    baseUrl: "http://127.0.0.1:11434/v1",
    protocol: "openai",
  },
};

export function normalizeProviderId(input) {
  if (!input || typeof input !== "string") return null;
  const cleaned = input.trim().toLowerCase();
  if (!cleaned) return null;
  if (BUILTIN_ALIASES[cleaned]) return BUILTIN_ALIASES[cleaned];
  if (RESERVED_PROVIDER_IDS.has(cleaned)) return null;
  if (!CUSTOM_PROVIDER_ID_RE.test(cleaned)) return null;
  return cleaned;
}

function escapeSecurityArg(value) {
  return `"${String(value).replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
}

export function createMacKeychain(serviceName = SERVICE_NAME) {
  function accountFor(provider) {
    return `provider:${provider}`;
  }

  return {
    setSecret(provider, secret) {
      if (!secret || typeof secret !== "string") {
        throw new Error("Secret must be a non-empty string");
      }
      if (/[\r\n]/.test(secret)) {
        throw new Error("Secret must not contain newlines");
      }
      const account = accountFor(provider);
      // Use `security -i` via stdin so the secret never appears in process argv (`ps`)
      const cmd = `add-generic-password -U -s ${escapeSecurityArg(serviceName)} -a ${escapeSecurityArg(account)} -w ${escapeSecurityArg(secret)}\n`;
      execFileSync("/usr/bin/security", ["-i"], {
        input: cmd,
        stdio: ["pipe", "pipe", "pipe"],
        timeout: SECURITY_TIMEOUT_MS,
      });
    },

    getSecret(provider) {
      const account = accountFor(provider);
      try {
        const out = execFileSync(
          "/usr/bin/security",
          ["find-generic-password", "-s", serviceName, "-a", account, "-w"],
          { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: SECURITY_TIMEOUT_MS }
        );
        return out.replace(/\r?\n$/, "");
      } catch (err) {
        if (err && typeof err.status === "number" && err.status === 44) {
          return null; // errSecItemNotFound
        }
        throw err;
      }
    },

    deleteSecret(provider) {
      const account = accountFor(provider);
      try {
        execFileSync(
          "/usr/bin/security",
          ["delete-generic-password", "-s", serviceName, "-a", account],
          { stdio: ["ignore", "pipe", "pipe"], timeout: SECURITY_TIMEOUT_MS }
        );
        return true;
      } catch (err) {
        if (err && typeof err.status === "number" && err.status === 44) {
          return false;
        }
        throw err;
      }
    },

    hasSecret(provider) {
      const account = accountFor(provider);
      try {
        // Omit `-w` so checking status never decrypts or reads the secret value
        execFileSync(
          "/usr/bin/security",
          ["find-generic-password", "-s", serviceName, "-a", account],
          { stdio: ["ignore", "pipe", "pipe"], timeout: SECURITY_TIMEOUT_MS }
        );
        return true;
      } catch (err) {
        if (err && typeof err.status === "number" && err.status === 44) {
          return false;
        }
        throw err;
      }
    },
  };
}

export function maskSecret(secret) {
  if (!secret || secret === "local") return secret === "local" ? "local" : "";
  if (secret.length <= 8) return "••••";
  return `${secret.slice(0, 4)}…${secret.slice(-4)}`;
}
