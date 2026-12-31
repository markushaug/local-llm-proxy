import crypto from "node:crypto";

// Ephemeral in-memory session pseudonymization vault + JSON & finite-state SSE stream rehydrator.

export function createPrivacyVault({ maxEntries = 2000, ttlMs = 30 * 60 * 1000 } = {}) {
  const forward = new Map();
  const reverse = new Map();
  const counters = new Map();
  const blockCache = new Map();

  function pruneIfNeeded() {
    const now = Date.now();
    if (forward.size > maxEntries) {
      for (const [k, entry] of forward) {
        if (now - entry.ts > ttlMs || forward.size > maxEntries * 0.8) {
          forward.delete(k);
          reverse.delete(entry.surrogate);
        }
      }
    }
    if (blockCache.size > 512) {
      const oldest = blockCache.keys().next().value;
      if (oldest) blockCache.delete(oldest);
    }
  }

  function mintSurrogate(category, raw, fixedAlias = null) {
    if (fixedAlias) {
      reverse.set(fixedAlias, raw);
      return fixedAlias;
    }
    const key = `${category}:${raw}`;
    const existing = forward.get(key);
    if (existing) {
      existing.ts = Date.now();
      return existing.surrogate;
    }

    const n = (counters.get(category) || 0) + 1;
    counters.set(category, n);

    let surrogate;
    switch (category) {
      case "email":
        surrogate = `user_${n}@anon.local`;
        break;
      case "path":
        surrogate = `/Users/user_${n}`;
        break;
      case "iban":
        surrogate = `DE00ANON${String(n).padStart(14, "0")}`;
        break;
      case "creditCard":
        surrogate = `[CARD_${n}]`;
        break;
      case "phone":
        surrogate = `+1000000${String(n).padStart(4, "0")}`;
        break;
      case "ip":
        surrogate = `198.51.100.${((n - 1) % 250) + 1}`;
        break;
      case "ssn":
        surrogate = `[SSN_${n}]`;
        break;
      case "person":
        surrogate = `[PERSON_${n}]`;
        break;
      case "organization":
        surrogate = `[ORG_${n}]`;
        break;
      case "address":
        surrogate = `[ADDR_${n}]`;
        break;
      case "location":
        surrogate = `[LOC_${n}]`;
        break;
      case "contact":
        surrogate = `[CONTACT_${n}]`;
        break;
      case "gov_id":
        surrogate = `[GOV_ID_${n}]`;
        break;
      case "financial":
        surrogate = `[FIN_${n}]`;
        break;
      case "network_id":
        surrogate = `[NET_ID_${n}]`;
        break;
      case "record_id":
        surrogate = `[REC_ID_${n}]`;
        break;
      case "dob":
        surrogate = `[DOB_${n}]`;
        break;
      case "date":
        surrogate = `[DATE_${n}]`;
        break;
      case "age":
        surrogate = `[AGE_${n}]`;
        break;
      case "demographic":
        surrogate = `[DEMO_${n}]`;
        break;
      case "other":
        surrogate = `[PII_${n}]`;
        break;
      case "secret":
      case "neural_secret":
        surrogate = `[REDACTED_SECRET_${n}]`;
        break;
      default:
        surrogate = `[ANON_${category.toUpperCase()}_${n}]`;
    }

    pruneIfNeeded();
    forward.set(key, { surrogate, raw, category, ts: Date.now() });
    if (category !== "secret" && category !== "neural_secret") {
      reverse.set(surrogate, raw);
    }
    return surrogate;
  }

  function cacheKeyFor(policyFingerprint, text) {
    if (!policyFingerprint || text.length < 64) return null;
    const digest = crypto
      .createHash("sha1")
      .update(policyFingerprint)
      .update(`:${forward.size}\0`)
      .update(text)
      .digest("hex");
    return digest;
  }

  return {
    mintSurrogate,
    reverseMap: reverse,
    knownEntities() {
      return forward.values();
    },
    getCachedBlock(policyFingerprint, text) {
      const k = cacheKeyFor(policyFingerprint, text);
      return k ? blockCache.get(k) || null : null;
    },
    setCachedBlock(policyFingerprint, text, result) {
      const k = cacheKeyFor(policyFingerprint, text);
      if (k) {
        pruneIfNeeded();
        blockCache.set(k, result);
      }
    },
    size() {
      return forward.size;
    },
    clear() {
      forward.clear();
      reverse.clear();
      counters.clear();
      blockCache.clear();
    },
  };
}

function escapeRegex(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

export function rehydrateText(text, reverseMap) {
  if (!text || typeof text !== "string" || !reverseMap || reverseMap.size === 0) return text;
  let out = text;
  const entries = [...reverseMap.entries()].sort((a, b) => b[0].length - a[0].length);
  for (const [surrogate, realVal] of entries) {
    if (!out.includes(surrogate)) continue;
    // Prevent digit-ending surrogates (such as path or IP tokens) from matching inside multi-digit tokens
    if (/\d$/.test(surrogate)) {
      const re = new RegExp(`${escapeRegex(surrogate)}(?!\\d)`, "g");
      out = out.replace(re, () => realVal);
    } else {
      out = out.split(surrogate).join(realVal);
    }
  }
  return out;
}

export function rehydrateJsonResponseText(rawText, reverseMap) {
  if (!rawText || !reverseMap || reverseMap.size === 0) return rawText;
  let parsed;
  try {
    parsed = JSON.parse(rawText);
  } catch {
    return rehydrateText(rawText, reverseMap);
  }

  function walk(node) {
    if (typeof node === "string") return rehydrateText(node, reverseMap);
    if (Array.isArray(node)) return node.map(walk);
    if (node && typeof node === "object") {
      for (const [k, v] of Object.entries(node)) {
        if (k === "id" || k === "model" || k === "object" || k === "role" || k === "type") continue;
        node[k] = walk(v);
      }
    }
    return node;
  }

  return JSON.stringify(walk(parsed));
}

const OPEN_DIGIT_TAIL_RE =
  /(?:\/Users\/user_\d+|198\.51\.100\.\d+|(?:Person|Org|Address|Location|Contact)_\d+)$/;

function createFieldHoldbackRehydrator(reverseMap) {
  let carry = "";

  function computeHoldbackLen(rawStr) {
    if (!rawStr || reverseMap.size === 0) return 0;
    const surrogates = [...reverseMap.keys()];
    const maxLen = surrogates.reduce((m, s) => Math.max(m, s.length), 0);

    // 1. Hold back unterminated digit-ending surrogates until a non-digit boundary arrives
    const openDigitMatch = rawStr.match(OPEN_DIGIT_TAIL_RE);
    let bestHold = openDigitMatch ? openDigitMatch[0].length : 0;

    // 2. Hold back any suffix that is a strict prefix of any known surrogate BEFORE replacing shorter prefixes
    const checkMax = Math.min(rawStr.length, Math.max(0, maxLen - 1));
    for (let len = checkMax; len > bestHold; len -= 1) {
      const tail = rawStr.slice(-len);
      if (surrogates.some((s) => s.length > len && s.startsWith(tail))) {
        bestHold = len;
        break;
      }
    }
    return bestHold;
  }

  return {
    push(deltaStr) {
      if (typeof deltaStr !== "string") return deltaStr;
      if (!reverseMap || reverseMap.size === 0) return deltaStr;
      const rawCombined = carry + deltaStr;
      const holdLen = computeHoldbackLen(rawCombined);
      if (holdLen > 0) {
        const safeHead = rawCombined.slice(0, -holdLen);
        carry = rawCombined.slice(-holdLen);
        return safeHead ? rehydrateText(safeHead, reverseMap) : "";
      }
      carry = "";
      return rehydrateText(rawCombined, reverseMap);
    },
    flush() {
      if (!carry) return "";
      const rem = rehydrateText(carry, reverseMap);
      carry = "";
      return rem;
    },
  };
}

export function createSseRehydrator(reverseMap) {
  let lineBuffer = "";
  const fieldBuffers = new Map();
  let lastProtocol = null; // "openai" | "anthropic" | "gemini"

  function fieldFor(key) {
    let fb = fieldBuffers.get(key);
    if (!fb) {
      fb = createFieldHoldbackRehydrator(reverseMap);
      fieldBuffers.set(key, fb);
    }
    return fb;
  }

  function flushAllOpenAiChoiceFields(idx, choiceObj) {
    const remContent = fieldFor(`oa_c_${idx}`).flush();
    if (remContent) {
      choiceObj.delta = { ...(choiceObj.delta || {}), content: (choiceObj.delta?.content || "") + remContent };
    }
    for (const [k, fb] of fieldBuffers.entries()) {
      if (k.startsWith(`oa_t_${idx}_`)) {
        const tIdx = Number(k.split("_").pop()) || 0;
        const remArg = fb.flush();
        if (remArg) {
          if (!Array.isArray(choiceObj.delta?.tool_calls)) {
            choiceObj.delta = { ...(choiceObj.delta || {}), tool_calls: [] };
          }
          let tc = choiceObj.delta.tool_calls.find((item) => (item.index ?? 0) === tIdx);
          if (!tc) {
            tc = { index: tIdx, function: { arguments: "" } };
            choiceObj.delta.tool_calls.push(tc);
          }
          tc.function = { ...(tc.function || {}), arguments: (tc.function?.arguments || "") + remArg };
        }
      }
    }
  }

  function buildSyntheticFlushFrames() {
    const extraFrames = [];
    for (const [k, fb] of fieldBuffers.entries()) {
      const rem = fb.flush();
      if (!rem) continue;
      if (k.startsWith("oa_c_") || lastProtocol === "openai") {
        const idx = Number(k.split("_").pop()) || 0;
        extraFrames.push(`data: ${JSON.stringify({ choices: [{ index: idx, delta: { content: rem } }] })}\n`);
      } else if (k.startsWith("ant_t_")) {
        const bIdx = Number(k.split("_").pop()) || 0;
        extraFrames.push(
          `event: content_block_delta\ndata: ${JSON.stringify({ type: "content_block_delta", index: bIdx, delta: { type: "text_delta", text: rem } })}\n`
        );
      } else if (k.startsWith("ant_j_")) {
        const bIdx = Number(k.split("_").pop()) || 0;
        extraFrames.push(
          `event: content_block_delta\ndata: ${JSON.stringify({ type: "content_block_delta", index: bIdx, delta: { type: "input_json_delta", partial_json: rem } })}\n`
        );
      } else if (k.startsWith("gem_")) {
        extraFrames.push(
          `data: ${JSON.stringify({ candidates: [{ content: { role: "model", parts: [{ text: rem }] } }] })}\n`
        );
      }
    }
    return extraFrames.join("\n");
  }

  function transformSseLine(line) {
    if (!line.startsWith("data:")) return line;
    const rawPayload = line.slice(5).trim();
    if (!rawPayload) return line;
    if (rawPayload === "[DONE]") {
      const flushed = buildSyntheticFlushFrames();
      return flushed ? `${flushed}\n${line}` : line;
    }

    let obj;
    try {
      obj = JSON.parse(rawPayload);
    } catch {
      return line;
    }

    // 1. OpenAI & Custom OpenAI-compat SSE
    if (Array.isArray(obj.choices)) {
      lastProtocol = "openai";
      for (const ch of obj.choices) {
        const idx = ch?.index ?? 0;
        if (typeof ch?.delta?.content === "string") {
          ch.delta.content = fieldFor(`oa_c_${idx}`).push(ch.delta.content);
        }
        if (Array.isArray(ch?.delta?.tool_calls)) {
          for (const tc of ch.delta.tool_calls) {
            const tIdx = tc?.index ?? 0;
            if (typeof tc?.function?.arguments === "string") {
              tc.function.arguments = fieldFor(`oa_t_${idx}_${tIdx}`).push(tc.function.arguments);
            }
          }
        }
        if (ch?.finish_reason) {
          flushAllOpenAiChoiceFields(idx, ch);
        }
      }
      return `data: ${JSON.stringify(obj)}`;
    }

    // 2. Anthropic native SSE (`content_block_delta` & `content_block_stop` / `message_stop`)
    if (obj.type === "content_block_delta" && obj.delta) {
      lastProtocol = "anthropic";
      const bIdx = obj.index ?? 0;
      if (typeof obj.delta.text === "string") {
        obj.delta.text = fieldFor(`ant_t_${bIdx}`).push(obj.delta.text);
      }
      if (typeof obj.delta.partial_json === "string") {
        obj.delta.partial_json = fieldFor(`ant_j_${bIdx}`).push(obj.delta.partial_json);
      }
      return `data: ${JSON.stringify(obj)}`;
    }
    if (obj.type === "content_block_stop" || obj.type === "message_stop") {
      const flushed = buildSyntheticFlushFrames();
      const current = `data: ${JSON.stringify(obj)}`;
      return flushed ? `${flushed}\n${current}` : current;
    }

    // 3. Gemini native SSE (`candidates[].content.parts[].text` + `finishReason`)
    if (Array.isArray(obj.candidates)) {
      lastProtocol = "gemini";
      for (let cIdx = 0; cIdx < obj.candidates.length; cIdx += 1) {
        const cand = obj.candidates[cIdx];
        const parts = cand?.content?.parts;
        const finished = Boolean(cand?.finishReason);
        if (Array.isArray(parts)) {
          for (let pIdx = 0; pIdx < parts.length; pIdx += 1) {
            if (typeof parts[pIdx]?.text === "string") {
              const fb = fieldFor(`gem_${cIdx}_${pIdx}`);
              parts[pIdx].text = fb.push(parts[pIdx].text) + (finished ? fb.flush() : "");
            }
          }
        }
      }
      return `data: ${JSON.stringify(obj)}`;
    }

    return `data: ${JSON.stringify(obj)}`;
  }

  return {
    push(chunkText) {
      if (!reverseMap || reverseMap.size === 0) return chunkText;
      lineBuffer += chunkText;
      const lines = lineBuffer.split(/\r?\n/);
      lineBuffer = lines.pop() || "";
      return lines.map(transformSseLine).join("\n") + (lines.length > 0 ? "\n" : "");
    },
    flush() {
      let out = "";
      if (lineBuffer) {
        out += `${transformSseLine(lineBuffer)}\n`;
        lineBuffer = "";
      }
      const tailFrames = buildSyntheticFlushFrames();
      if (tailFrames) out += `${tailFrames}\n`;
      return out;
    },
  };
}
