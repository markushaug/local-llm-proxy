import fs from "node:fs";
import path from "node:path";

// Curated offline catalog of top LLM providers & gateways (compatible with OpenCode / models.dev).
// All API keys are stored strictly in macOS Keychain (`service: local-llm-proxy`).
export const CURATED_PROVIDERS = [
  // Core Labs
  {
    id: "gemini",
    label: "Gemini",
    baseUrl: "https://generativelanguage.googleapis.com",
    protocol: "gemini",
    category: "core",
    builtIn: true,
    description: "Google Gemini models",
  },
  {
    id: "anthropic",
    label: "Claude",
    baseUrl: "https://api.anthropic.com",
    protocol: "anthropic",
    category: "core",
    builtIn: true,
    description: "Anthropic Claude models",
  },
  {
    id: "openai",
    label: "OpenAI",
    baseUrl: "https://api.openai.com",
    protocol: "openai",
    category: "core",
    builtIn: true,
    description: "GPT & o-series API keys",
  },
  {
    id: "chatgpt",
    label: "ChatGPT (Plus / Pro)",
    baseUrl: "https://chatgpt.com/backend-api/codex",
    protocol: "chatgpt",
    category: "core",
    authType: "oauth",
    description: "Sign in with your ChatGPT Plus or Pro subscription",
  },

  // Multi-Model Gateways & Routers
  {
    id: "kilo",
    label: "Kilo Gateway",
    baseUrl: "https://api.kilo.ai/api/gateway",
    protocol: "openai",
    category: "gateway",
    description: "470+ models via Kilo Code Gateway",
  },
  {
    id: "openrouter",
    label: "OpenRouter",
    baseUrl: "https://openrouter.ai/api/v1",
    protocol: "openai",
    category: "gateway",
    description: "380+ models behind one OpenAI API",
  },
  {
    id: "opencode",
    label: "OpenCode",
    baseUrl: "https://opencode.ai/inference/openai/v1",
    protocol: "openai",
    category: "gateway",
    description: "OpenCode Zen inference gateway",
  },
  {
    id: "nano-gpt",
    label: "NanoGPT",
    baseUrl: "https://nano-gpt.com/api/v1",
    protocol: "openai",
    category: "gateway",
    description: "Pay-per-prompt multi-model gateway",
  },
  {
    id: "requesty",
    label: "Requesty",
    baseUrl: "https://router.requesty.ai/v1",
    protocol: "openai",
    category: "gateway",
    description: "Unified LLM routing gateway",
  },
  {
    id: "helicone",
    label: "Helicone",
    baseUrl: "https://ai-gateway.helicone.ai/v1",
    protocol: "openai",
    category: "gateway",
    description: "Helicone AI Gateway",
  },
  {
    id: "poe",
    label: "Poe",
    baseUrl: "https://api.poe.com/v1",
    protocol: "openai",
    category: "gateway",
    description: "Poe multi-model API",
  },

  // Cloud Model Labs & Fast Inference
  {
    id: "groq",
    label: "Groq",
    baseUrl: "https://api.groq.com/openai/v1",
    protocol: "openai",
    category: "cloud",
    description: "Ultra-fast LPU inference",
  },
  {
    id: "deepseek",
    label: "DeepSeek",
    baseUrl: "https://api.deepseek.com",
    protocol: "openai",
    category: "cloud",
    description: "DeepSeek Chat & Reasoner",
  },
  {
    id: "xai",
    label: "xAI (Grok)",
    baseUrl: "https://api.x.ai/v1",
    protocol: "openai",
    category: "cloud",
    description: "Grok models by xAI",
  },
  {
    id: "mistral",
    label: "Mistral",
    baseUrl: "https://api.mistral.ai/v1",
    protocol: "openai",
    category: "cloud",
    description: "Mistral Large, Small & Codestral",
  },
  {
    id: "together",
    label: "Together AI",
    baseUrl: "https://api.together.xyz/v1",
    protocol: "openai",
    category: "cloud",
    description: "Open-weight model cloud",
  },
  {
    id: "fireworks",
    label: "Fireworks AI",
    baseUrl: "https://api.fireworks.ai/inference/v1",
    protocol: "openai",
    category: "cloud",
    description: "Low-latency serverless inference",
  },
  {
    id: "cerebras",
    label: "Cerebras",
    baseUrl: "https://api.cerebras.ai/v1",
    protocol: "openai",
    category: "cloud",
    description: "Wafer-scale fast inference",
  },
  {
    id: "perplexity",
    label: "Perplexity",
    baseUrl: "https://api.perplexity.ai",
    protocol: "openai",
    category: "cloud",
    description: "Sonar search-grounded models",
  },
  {
    id: "huggingface",
    label: "Hugging Face",
    baseUrl: "https://router.huggingface.co/v1",
    protocol: "openai",
    category: "cloud",
    description: "HF Inference Providers router",
  },
  {
    id: "moonshot",
    label: "Moonshot (Kimi)",
    baseUrl: "https://api.moonshot.ai/v1",
    protocol: "openai",
    category: "cloud",
    description: "Kimi long-context models",
  },
  {
    id: "minimax",
    label: "MiniMax",
    baseUrl: "https://api.minimax.io/anthropic/v1",
    protocol: "anthropic",
    category: "cloud",
    description: "MiniMax Anthropic-compatible API",
  },
  {
    id: "zai",
    label: "Z.AI (GLM)",
    baseUrl: "https://api.z.ai/api/paas/v4",
    protocol: "openai",
    category: "cloud",
    description: "Zhipu GLM international API",
  },
  {
    id: "deepinfra",
    label: "DeepInfra",
    baseUrl: "https://api.deepinfra.com/v1/openai",
    protocol: "openai",
    category: "cloud",
    description: "Serverless open-weight GPUs",
  },
  {
    id: "cohere",
    label: "Cohere",
    baseUrl: "https://api.cohere.ai/compatibility/v1",
    protocol: "openai",
    category: "cloud",
    description: "Command A & Rerank models",
  },
  {
    id: "venice",
    label: "Venice AI",
    baseUrl: "https://api.venice.ai/api/v1",
    protocol: "openai",
    category: "cloud",
    description: "Private zero-retention inference",
  },
  {
    id: "nvidia",
    label: "NVIDIA NIM",
    baseUrl: "https://integrate.api.nvidia.com/v1",
    protocol: "openai",
    category: "cloud",
    description: "NVIDIA hosted NIM endpoints",
  },
  {
    id: "alibaba",
    label: "Alibaba (Qwen)",
    baseUrl: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
    protocol: "openai",
    category: "cloud",
    description: "Qwen DashScope international",
  },
  {
    id: "nebius",
    label: "Nebius",
    baseUrl: "https://api.tokenfactory.nebius.com/v1",
    protocol: "openai",
    category: "cloud",
    description: "Nebius AI Token Factory",
  },
  {
    id: "sambanova",
    label: "SambaNova",
    baseUrl: "https://api.sambanova.ai/v1",
    protocol: "openai",
    category: "cloud",
    description: "Fast RDU open-weight models",
  },
  {
    id: "sap-ai-core",
    label: "SAP AI Core",
    baseUrl: "https://api.ai.prod.eu-central-1.aws.ml.hana.ondemand.com",
    protocol: "sap-ai-core",
    category: "cloud",
    authType: "service-key",
    description: "SAP BTP AI Core service key & live deployments",
  },
  {
    id: "ollama-cloud",
    label: "Ollama Cloud",
    baseUrl: "https://ollama.com/v1",
    protocol: "openai",
    category: "cloud",
    description: "Hosted Ollama cloud models",
  },

  // Local Servers (no API key required)
  {
    id: "ollama",
    label: "Ollama",
    baseUrl: "http://127.0.0.1:11434/v1",
    protocol: "openai",
    category: "local",
    description: "Local models on :11434",
  },
  {
    id: "lmstudio",
    label: "LM Studio",
    baseUrl: "http://127.0.0.1:1234/v1",
    protocol: "openai",
    category: "local",
    description: "Local server on :1234",
  },
  {
    id: "vllm",
    label: "vLLM",
    baseUrl: "http://127.0.0.1:8000/v1",
    protocol: "openai",
    category: "local",
    description: "Local vLLM engine on :8000",
  },
  {
    id: "llamacpp",
    label: "llama.cpp",
    baseUrl: "http://127.0.0.1:8080/v1",
    protocol: "openai",
    category: "local",
    description: "Local llama-server on :8080",
  },
];

export const CURATED_PROVIDER_MAP = Object.fromEntries(
  CURATED_PROVIDERS.map((p) => [p.id, p])
);

const CATALOG_ALIASES = {
  kilocode: "kilo",
  "kilo-code": "kilo",
  togetherai: "together",
  "fireworks-ai": "fireworks",
  moonshotai: "moonshot",
  kimi: "moonshot",
  zhipuai: "zai",
  glm: "zai",
  qwen: "alibaba",
  dashscope: "alibaba",
  grok: "xai",
  hf: "huggingface",
};

export function lookupCatalogProvider(rawId) {
  if (!rawId || typeof rawId !== "string") return null;
  const clean = rawId.trim().toLowerCase();
  const mapped = CATALOG_ALIASES[clean] || clean;
  return CURATED_PROVIDER_MAP[mapped] || null;
}

const MODELS_DEV_URL = "https://models.dev/api.json";
const CACHE_TTL_MS = 24 * 60 * 60 * 1000;
const ID_RE = /^[a-z0-9][a-z0-9_-]{0,31}$/;

function parseModelsDevPayload(raw) {
  if (!raw || typeof raw !== "object") return [];
  const list = [];
  for (const [rawId, entry] of Object.entries(raw)) {
    const id = rawId.trim().toLowerCase();
    if (!ID_RE.test(id)) continue;
    if (CURATED_PROVIDER_MAP[id] || CATALOG_ALIASES[id]) continue;
    const api = typeof entry?.api === "string" ? entry.api.trim().replace(/\/+$/, "") : "";
    if (!api || (!api.startsWith("https://") && !api.startsWith("http://"))) continue;
    // Skip providers requiring custom host template substitution like `${DATABRICKS_HOST}`
    if (api.includes("${") || api.includes("<")) continue;
    const npm = String(entry?.npm || "").toLowerCase();
    const protocol = npm.includes("anthropic") ? "anthropic" : "openai";
    const modelCount = entry?.models && typeof entry.models === "object"
      ? Object.keys(entry.models).length
      : 0;
    const label = String(entry?.name || id).trim();
    list.push({
      id,
      label,
      baseUrl: api,
      protocol,
      category: modelCount >= 60 ? "gateway" : "cloud",
      modelCount,
      description: modelCount > 0 ? `${modelCount} models (models.dev)` : "OpenAI-compatible (models.dev)",
      source: "models.dev",
    });
  }
  return list.sort((a, b) => (b.modelCount || 0) - (a.modelCount || 0) || a.label.localeCompare(b.label));
}

export async function getFullProviderCatalog({
  dataDir,
  forceRefresh = false,
  fetchImpl = fetch,
} = {}) {
  const cachePath = dataDir ? path.join(dataDir, "catalog-cache.json") : null;
  let extra = [];
  let cacheValid = false;

  if (!forceRefresh && cachePath && fs.existsSync(cachePath)) {
    try {
      const cached = JSON.parse(fs.readFileSync(cachePath, "utf8"));
      if (Array.isArray(cached.items) && Date.now() - (cached.fetchedAt || 0) < CACHE_TTL_MS) {
        extra = cached.items;
        cacheValid = true;
      }
    } catch {}
  }

  if (!cacheValid) {
    try {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), 3500);
      const res = await fetchImpl(MODELS_DEV_URL, {
        headers: { accept: "application/json", "user-agent": "local-llm-proxy/0.2.0" },
        signal: controller.signal,
      });
      clearTimeout(timer);
      if (res.ok) {
        const json = await res.json();
        extra = parseModelsDevPayload(json);
        if (cachePath) {
          fs.mkdirSync(path.dirname(cachePath), { recursive: true, mode: 0o700 });
          fs.writeFileSync(
            cachePath,
            JSON.stringify({ fetchedAt: Date.now(), items: extra }),
            { mode: 0o600 }
          );
        }
      }
    } catch {
      // Fall back cleanly to stale cache or curated built-in list
      if (cachePath && fs.existsSync(cachePath)) {
        try {
          const stale = JSON.parse(fs.readFileSync(cachePath, "utf8"));
          if (Array.isArray(stale.items)) extra = stale.items;
        } catch {}
      }
    }
  }

  return [...CURATED_PROVIDERS, ...extra];
}
