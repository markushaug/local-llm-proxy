// Estimated USD per 1,000,000 tokens (input / output)
// Matched by longest normalized model prefix.
const MODEL_RATES = [
  // Gemini
  { prefix: "gemini-2.5-flash-lite", inPerM: 0.1, outPerM: 0.4 },
  { prefix: "gemini-2.5-flash", inPerM: 0.3, outPerM: 2.5 },
  { prefix: "gemini-2.5-pro", inPerM: 1.25, outPerM: 10.0 },
  { prefix: "gemini-2.0-flash-lite", inPerM: 0.075, outPerM: 0.3 },
  { prefix: "gemini-2.0-flash", inPerM: 0.1, outPerM: 0.4 },
  { prefix: "gemini-1.5-flash", inPerM: 0.075, outPerM: 0.3 },
  { prefix: "gemini-1.5-pro", inPerM: 1.25, outPerM: 5.0 },
  { prefix: "gemini-3.1-flash-lite", inPerM: 0.1, outPerM: 0.4 },
  { prefix: "gemini-3-flash", inPerM: 0.3, outPerM: 2.5 },
  { prefix: "gemini-3-pro", inPerM: 2.0, outPerM: 12.0 },
  { prefix: "gemini-4", inPerM: 2.0, outPerM: 12.0 },
  { prefix: "gemini-helium", inPerM: 0.3, outPerM: 2.5 },
  { prefix: "gemini-embedding", inPerM: 0.15, outPerM: 0.0 },

  // Claude (Anthropic)
  { prefix: "claude-opus-4", inPerM: 15.0, outPerM: 75.0 },
  { prefix: "claude-opus-5", inPerM: 15.0, outPerM: 75.0 },
  { prefix: "claude-sonnet-4", inPerM: 3.0, outPerM: 15.0 },
  { prefix: "claude-sonnet-5", inPerM: 3.0, outPerM: 15.0 },
  { prefix: "claude-haiku-4", inPerM: 0.8, outPerM: 4.0 },
  { prefix: "claude-haiku-5", inPerM: 0.8, outPerM: 4.0 },
  { prefix: "claude-3-5-sonnet", inPerM: 3.0, outPerM: 15.0 },
  { prefix: "claude-3-5-haiku", inPerM: 0.8, outPerM: 4.0 },
  { prefix: "claude-3-opus", inPerM: 15.0, outPerM: 75.0 },

  // OpenAI
  { prefix: "gpt-4o-mini", inPerM: 0.15, outPerM: 0.6 },
  { prefix: "gpt-4o", inPerM: 2.5, outPerM: 10.0 },
  { prefix: "gpt-4.1-nano", inPerM: 0.1, outPerM: 0.4 },
  { prefix: "gpt-4.1-mini", inPerM: 0.4, outPerM: 1.6 },
  { prefix: "gpt-4.1", inPerM: 2.0, outPerM: 8.0 },
  { prefix: "gpt-5-nano", inPerM: 0.1, outPerM: 0.4 },
  { prefix: "gpt-5-mini", inPerM: 0.25, outPerM: 2.0 },
  { prefix: "gpt-5", inPerM: 1.25, outPerM: 10.0 },
  { prefix: "o4-mini", inPerM: 1.1, outPerM: 4.4 },
  { prefix: "o3-mini", inPerM: 1.1, outPerM: 4.4 },
  { prefix: "o3", inPerM: 2.0, outPerM: 8.0 },
  { prefix: "o1-mini", inPerM: 1.1, outPerM: 4.4 },
  { prefix: "o1", inPerM: 15.0, outPerM: 60.0 },
  { prefix: "text-embedding-3-small", inPerM: 0.02, outPerM: 0.0 },
  { prefix: "text-embedding-3-large", inPerM: 0.13, outPerM: 0.0 },

  // Common custom provider models (DeepSeek, Grok, Mistral, Llama)
  { prefix: "deepseek-reasoner", inPerM: 0.55, outPerM: 2.19 },
  { prefix: "deepseek-r1", inPerM: 0.55, outPerM: 2.19 },
  { prefix: "deepseek-chat", inPerM: 0.27, outPerM: 1.1 },
  { prefix: "deepseek-v3", inPerM: 0.27, outPerM: 1.1 },
  { prefix: "grok-3-mini", inPerM: 0.3, outPerM: 0.5 },
  { prefix: "grok-3", inPerM: 3.0, outPerM: 15.0 },
  { prefix: "grok-2", inPerM: 2.0, outPerM: 10.0 },
  { prefix: "mistral-large", inPerM: 2.0, outPerM: 6.0 },
  { prefix: "mistral-small", inPerM: 0.1, outPerM: 0.3 },
  { prefix: "codestral", inPerM: 0.3, outPerM: 0.9 },
  { prefix: "llama-3.3-70b", inPerM: 0.59, outPerM: 0.79 },
  { prefix: "llama-3.1-8b", inPerM: 0.05, outPerM: 0.08 },
];

const PROVIDER_FALLBACK_RATES = {
  gemini: { inPerM: 0.3, outPerM: 2.5 },
  anthropic: { inPerM: 3.0, outPerM: 15.0 },
  openai: { inPerM: 2.0, outPerM: 8.0 },
  ollama: { inPerM: 0.0, outPerM: 0.0 },
  lmstudio: { inPerM: 0.0, outPerM: 0.0 },
  local: { inPerM: 0.0, outPerM: 0.0 },
};

export function lookupModelRate(provider, model) {
  if (provider === "ollama" || provider === "lmstudio") {
    return { inPerM: 0.0, outPerM: 0.0 };
  }

  // Strip optional vendor prefix like `anthropic/claude-sonnet-4` on OpenRouter
  const raw = String(model || "").trim().toLowerCase().replace(/^models\//, "");
  const candidates = raw.includes("/") ? [raw, raw.split("/").pop()] : [raw];

  for (const clean of candidates) {
    if (!clean) continue;
    let best = null;
    for (const entry of MODEL_RATES) {
      if (clean.startsWith(entry.prefix)) {
        if (!best || entry.prefix.length > best.prefix.length) {
          best = entry;
        }
      }
    }
    if (best) return { inPerM: best.inPerM, outPerM: best.outPerM };
  }

  return PROVIDER_FALLBACK_RATES[provider] || { inPerM: 0.5, outPerM: 1.5 };
}

export function estimateCostUsd(provider, model, { inputTokens = 0, outputTokens = 0 } = {}) {
  const inp = Math.max(0, Number(inputTokens) || 0);
  const out = Math.max(0, Number(outputTokens) || 0);
  if (inp === 0 && out === 0) return 0;

  const rate = lookupModelRate(provider, model);
  const cost = (inp * rate.inPerM + out * rate.outPerM) / 1_000_000;
  return Math.round(cost * 1_000_000) / 1_000_000;
}

export function formatUsd(amount) {
  const v = Number(amount) || 0;
  if (v <= 0) return "$0.00";
  if (v < 0.0001) return "<$0.0001";
  if (v < 0.01) return `$${v.toFixed(4)}`;
  return `$${v.toFixed(2)}`;
}
