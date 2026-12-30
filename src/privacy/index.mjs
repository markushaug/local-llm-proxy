import crypto from "node:crypto";
import {
  defaultPrivacyConfig,
  normalizePrivacyConfig,
  PRIVACY_PRESETS,
  resolveEffectivePrivacy,
  scanSensitiveSpans,
} from "./scanner.mjs";
import {
  createPrivacyVault,
  createSseRehydrator,
  rehydrateJsonResponseText,
  rehydrateText,
} from "./rehydrator.mjs";
import {
  stripBase64ImageMetadata,
  stripDataUrlMetadata,
  stripJpegMetadata,
  stripPngMetadata,
} from "./image-sanitizer.mjs";

export {
  PRIVACY_PRESETS,
  defaultPrivacyConfig,
  normalizePrivacyConfig,
  resolveEffectivePrivacy,
  scanSensitiveSpans,
  createPrivacyVault,
  createSseRehydrator,
  rehydrateJsonResponseText,
  rehydrateText,
  stripBase64ImageMetadata,
  stripDataUrlMetadata,
  stripJpegMetadata,
  stripPngMetadata,
};
export * from "./validators.mjs";
const EPHEMERAL_CACHE_SALT = crypto.randomBytes(16);

function anonymizeCacheKey(rawKey) {
  return `cache_${crypto.createHmac("sha256", EPHEMERAL_CACHE_SALT).update(rawKey).digest("hex").slice(0, 24)}`;
}

export async function sanitizeText(text, effectivePolicy, vault, { captureDetails = false } = {}) {
  if (!text || typeof text !== "string" || !effectivePolicy?.active) {
    return { text, blocked: null, counts: {}, totalMasked: 0, details: [] };
  }

  if (!captureDetails) {
    const cached = vault.getCachedBlock?.(effectivePolicy.policyFingerprint, text);
    if (cached) {
      return cached;
    }
  }

  const spans = await scanSensitiveSpans(text, effectivePolicy);
  const hasKnown = typeof vault.knownEntities === "function" && (vault.size?.() || 0) > 0;
  if (spans.length === 0 && !hasKnown) {
    const cleanRes = { text, blocked: null, counts: {}, totalMasked: 0, details: [] };
    if (!captureDetails) vault.setCachedBlock?.(effectivePolicy.policyFingerprint, text, cleanRes);
    return cleanRes;
  }

  const blockedSpan = spans.find((s) => s.action === "block");
  if (blockedSpan) {
    const details = captureDetails
      ? [
          {
            category: blockedSpan.category,
            action: "block",
            original: blockedSpan.raw,
            replacement: "[BLOCKED]",
          },
        ]
      : [];
    return {
      text,
      blocked: {
        category: blockedSpan.category,
        message: `Privacy Shield blocked outbound request containing a ${blockedSpan.category} (policy: block).`,
      },
      counts: { [blockedSpan.category]: 1 },
      totalMasked: 0,
      details,
    };
  }

  const counts = {};
  const details = [];
  let out = "";
  let cursor = 0;

  for (const span of spans) {
    out += text.slice(cursor, span.start);
    const surrogate = vault.mintSurrogate(span.category, span.raw, span.fixedAlias || null);
    out += surrogate;
    counts[span.category] = (counts[span.category] || 0) + 1;
    if (captureDetails && details.length < 200) {
      details.push({
        category: span.category,
        action: "redact",
        original: span.raw,
        replacement: surrogate,
      });
    }
    cursor = span.end;
  }
  out += text.slice(cursor);

  // Session consistency sweep: if an entity (>= 5 chars) was already identified anywhere in this document/session,
  // replace any remaining literal mentions (e.g. inside structured `key=value` log lines) with its exact surrogate.
  if (typeof vault.knownEntities === "function") {
    const known = [...vault.knownEntities()]
      .filter((e) => e.raw && e.raw.length >= 5 && e.category !== "path")
      .sort((a, b) => b.raw.length - a.raw.length);
    for (const entry of known) {
      if (!out.includes(entry.raw)) continue;
      const parts = out.split(entry.raw);
      const hits = parts.length - 1;
      if (hits > 0) {
        out = parts.join(entry.surrogate);
        counts[entry.category] = (counts[entry.category] || 0) + hits;
        if (captureDetails && details.length < 200) {
          details.push({
            category: entry.category,
            action: "redact",
            original: entry.raw,
            replacement: entry.surrogate,
          });
        }
      }
    }
  }

  const totalMasked = Object.values(counts).reduce((a, b) => a + b, 0);
  const result = { text: out, blocked: null, counts, totalMasked, details };
  if (!captureDetails) vault.setCachedBlock?.(effectivePolicy.policyFingerprint, text, result);
  return result;
}

export async function sanitizeRequestPayload(
  bodyJson,
  effectivePolicy,
  vault,
  { provider, captureDetails = false } = {}
) {
  if (!bodyJson || typeof bodyJson !== "object" || !effectivePolicy?.active) {
    return { bodyJson, mutated: false, blocked: null, counts: {}, totalMasked: 0, details: [] };
  }

  const cloned = structuredClone(bodyJson);
  let mutated = false;
  let blocked = null;
  const aggCounts = {};
  const aggDetails = [];
  let totalMasked = 0;

  async function cleanStr(val) {
    if (typeof val !== "string" || !val || blocked) return val;
    const res = await sanitizeText(val, effectivePolicy, vault, { captureDetails });
    if (res.blocked) {
      blocked = res.blocked;
      if (captureDetails && res.details?.length) {
        aggDetails.push(...res.details);
      }
      return val;
    }
    if (res.totalMasked > 0) {
      mutated = true;
      totalMasked += res.totalMasked;
      for (const [cat, n] of Object.entries(res.counts)) {
        aggCounts[cat] = (aggCounts[cat] || 0) + n;
      }
      if (captureDetails && res.details?.length && aggDetails.length < 200) {
        aggDetails.push(...res.details.slice(0, 200 - aggDetails.length));
      }
    }
    return res.text;
  }

  function recordImageStrip(strippedBytes) {
    if (strippedBytes <= 0) return;
    mutated = true;
    totalMasked += 1;
    aggCounts.image_exif = (aggCounts.image_exif || 0) + 1;
    if (captureDetails && aggDetails.length < 200) {
      aggDetails.push({
        category: "image_exif",
        action: "redact",
        original: `Image EXIF/metadata (${strippedBytes} bytes)`,
        replacement: "[stripped]",
      });
    }
  }

  async function cleanJsonValue(val) {
    if (blocked || val === null || val === undefined) return val;
    if (typeof val === "string") return cleanStr(val);
    if (Array.isArray(val)) {
      for (let i = 0; i < val.length; i += 1) {
        val[i] = await cleanJsonValue(val[i]);
      }
      return val;
    }
    if (typeof val === "object") {
      for (const [k, v] of Object.entries(val)) {
        val[k] = await cleanJsonValue(v);
      }
    }
    return val;
  }

  async function cleanJsonArgumentsStr(argStr) {
    if (typeof argStr !== "string" || !argStr || blocked) return argStr;
    try {
      const parsed = JSON.parse(argStr);
      if (parsed && typeof parsed === "object") {
        const beforeMasked = totalMasked;
        const cleaned = await cleanJsonValue(parsed);
        if (blocked) return argStr;
        return totalMasked > beforeMasked ? JSON.stringify(cleaned) : argStr;
      }
    } catch {
      // Not valid JSON — fall back to plain string sanitization
    }
    return cleanStr(argStr);
  }

  async function cleanUnknownContent(node) {
    if (blocked || node === null || node === undefined) return node;
    if (typeof node === "string") return cleanStr(node);
    if (Array.isArray(node)) {
      for (let i = 0; i < node.length; i += 1) {
        node[i] = await cleanUnknownContent(node[i]);
      }
      return node;
    }
    if (typeof node === "object") {
      if (typeof node.text === "string") node.text = await cleanStr(node.text);
      if (typeof node.content === "string" || Array.isArray(node.content)) {
        node.content = await cleanUnknownContent(node.content);
      }
      if (typeof node.arguments === "string") node.arguments = await cleanJsonArgumentsStr(node.arguments);
      if (node.input && typeof node.input === "object") {
        node.input = await cleanJsonValue(node.input);
      }

      // Lossless Base64 image EXIF / PNG metadata stripping across OpenAI, Responses, Anthropic & Gemini
      if (typeof node.image_url === "string" && node.image_url.startsWith("data:image/")) {
        const stripped = stripDataUrlMetadata(node.image_url);
        if (stripped.strippedBytes > 0) {
          node.image_url = stripped.url;
          recordImageStrip(stripped.strippedBytes);
        }
      } else if (
        node.image_url &&
        typeof node.image_url === "object" &&
        typeof node.image_url.url === "string" &&
        node.image_url.url.startsWith("data:image/")
      ) {
        const stripped = stripDataUrlMetadata(node.image_url.url);
        if (stripped.strippedBytes > 0) {
          node.image_url.url = stripped.url;
          recordImageStrip(stripped.strippedBytes);
        }
      }
      if (
        node.source &&
        typeof node.source === "object" &&
        node.source.type === "base64" &&
        typeof node.source.data === "string"
      ) {
        const stripped = stripBase64ImageMetadata(node.source.data, node.source.media_type);
        if (stripped.strippedBytes > 0) {
          node.source.data = stripped.data;
          recordImageStrip(stripped.strippedBytes);
        }
      }
      const inlineObj = node.inlineData || node.inline_data;
      if (inlineObj && typeof inlineObj === "object" && typeof inlineObj.data === "string") {
        const stripped = stripBase64ImageMetadata(
          inlineObj.data,
          inlineObj.mimeType || inlineObj.mime_type
        );
        if (stripped.strippedBytes > 0) {
          inlineObj.data = stripped.data;
          recordImageStrip(stripped.strippedBytes);
        }
      }
    }
    return node;
  }

  async function cleanToolSchemaNode(schema) {
    if (blocked || !schema || typeof schema !== "object") return;
    if (Array.isArray(schema)) {
      for (const item of schema) await cleanToolSchemaNode(item);
      return;
    }
    if (typeof schema.description === "string") {
      schema.description = await cleanStr(schema.description);
    }
    if (schema.properties && typeof schema.properties === "object") {
      for (const propSchema of Object.values(schema.properties)) {
        await cleanToolSchemaNode(propSchema);
      }
    }
    if (schema.items) await cleanToolSchemaNode(schema.items);
    if (Array.isArray(schema.anyOf)) await cleanToolSchemaNode(schema.anyOf);
    if (Array.isArray(schema.oneOf)) await cleanToolSchemaNode(schema.oneOf);
    if (Array.isArray(schema.allOf)) await cleanToolSchemaNode(schema.allOf);
    if (schema.$defs && typeof schema.$defs === "object") {
      for (const defSchema of Object.values(schema.$defs)) {
        await cleanToolSchemaNode(defSchema);
      }
    }
    if (schema.definitions && typeof schema.definitions === "object") {
      for (const defSchema of Object.values(schema.definitions)) {
        await cleanToolSchemaNode(defSchema);
      }
    }
  }

  if (typeof cloned.prompt === "string") cloned.prompt = await cleanStr(cloned.prompt);
  if (typeof cloned.instructions === "string") cloned.instructions = await cleanStr(cloned.instructions);
  if (cloned.system !== undefined) cloned.system = await cleanUnknownContent(cloned.system);
  if (cloned.input !== undefined) cloned.input = await cleanUnknownContent(cloned.input);

  if (Array.isArray(cloned.messages)) {
    for (const msg of cloned.messages) {
      if (!msg || typeof msg !== "object") continue;
      if (msg.content !== undefined) msg.content = await cleanUnknownContent(msg.content);
      if (Array.isArray(msg.tool_calls)) {
        for (const tc of msg.tool_calls) {
          if (typeof tc?.function?.arguments === "string") {
            tc.function.arguments = await cleanJsonArgumentsStr(tc.function.arguments);
          }
        }
      }
    }
  }

  if (cloned.systemInstruction?.parts) {
    cloned.systemInstruction.parts = await cleanUnknownContent(cloned.systemInstruction.parts);
  }
  if (Array.isArray(cloned.contents)) {
    for (const c of cloned.contents) {
      if (Array.isArray(c?.parts)) {
        c.parts = await cleanUnknownContent(c.parts);
      }
    }
  }

  // Sanitize tool descriptions & JSON Schema parameter descriptions (where harnesses often embed `/Users/<you>/...`, repo paths, or MCP secrets)
  if (Array.isArray(cloned.tools)) {
    for (const tool of cloned.tools) {
      if (blocked || !tool || typeof tool !== "object") continue;
      if (typeof tool.description === "string") {
        tool.description = await cleanStr(tool.description);
      }
      if (tool.parameters) await cleanToolSchemaNode(tool.parameters);
      if (tool.input_schema) await cleanToolSchemaNode(tool.input_schema);
      if (tool.function && typeof tool.function === "object") {
        if (typeof tool.function.description === "string") {
          tool.function.description = await cleanStr(tool.function.description);
        }
        if (tool.function.parameters) await cleanToolSchemaNode(tool.function.parameters);
      }
      if (Array.isArray(tool.functionDeclarations)) {
        for (const decl of tool.functionDeclarations) {
          if (!decl || typeof decl !== "object") continue;
          if (typeof decl.description === "string") {
            decl.description = await cleanStr(decl.description);
          }
          if (decl.parameters) await cleanToolSchemaNode(decl.parameters);
        }
      }
    }
  }

  if (effectivePolicy.stripClientHeaders) {
    if ("user" in cloned && typeof cloned.user === "string") {
      delete cloned.user;
      mutated = true;
    }
    if ("metadata" in cloned && cloned.metadata && typeof cloned.metadata === "object") {
      delete cloned.metadata;
      mutated = true;
    }
    if (typeof cloned.prompt_cache_key === "string" && cloned.prompt_cache_key) {
      cloned.prompt_cache_key = anonymizeCacheKey(cloned.prompt_cache_key);
      mutated = true;
    }
  }

  if (effectivePolicy.forceZeroRetention) {
    if (provider === "openai" && cloned.store === undefined && Array.isArray(cloned.messages)) {
      cloned.store = false;
      mutated = true;
    }
    if (provider === "openrouter") {
      cloned.provider = { ...(cloned.provider || {}), data_collection: "deny" };
      mutated = true;
    }
  }

  return { bodyJson: cloned, mutated, blocked, counts: aggCounts, totalMasked, details: aggDetails };
}

// Strict zero-trust header allowlist: ONLY forward what the HTTP & LLM wire protocol actually requires.
// Drops `x-opencode-*`, `client-id`, `session-id`, `traceparent`, `x-stainless-*`, `user-agent`, `x-title`, `referer`, etc.
const CORE_ALLOWED_HEADERS = new Set(["content-type", "accept"]);
const ANTHROPIC_ALLOWED_HEADERS = new Set([
  "anthropic-version",
  "anthropic-beta",
  "anthropic-workspace-id",
]);
const OPENAI_ALLOWED_HEADERS = new Set([
  "openai-beta",
  "openai-organization",
  "openai-project",
]);

export function scrubOutboundHeaders(headers, { mode = "" } = {}) {
  const isAnthropic = mode === "anthropic-native" || mode === "anthropic-openai";
  const isOpenAi = mode === "openai";

  const keysToDelete = [];
  for (const [k] of headers.entries()) {
    const lower = k.toLowerCase();
    if (CORE_ALLOWED_HEADERS.has(lower)) continue;
    if (isAnthropic && ANTHROPIC_ALLOWED_HEADERS.has(lower)) continue;
    if (isOpenAi && OPENAI_ALLOWED_HEADERS.has(lower)) continue;
    keysToDelete.push(k);
  }
  for (const k of keysToDelete) {
    headers.delete(k);
  }
  return keysToDelete;
}
