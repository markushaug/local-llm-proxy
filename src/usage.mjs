export function extractUsageFromJson(provider, bodyText) {
  if (!bodyText) return { inputTokens: 0, outputTokens: 0, totalTokens: 0 };
  let data;
  try {
    data = JSON.parse(bodyText);
  } catch {
    return { inputTokens: 0, outputTokens: 0, totalTokens: 0 };
  }
  return extractUsageFromObject(provider, data);
}

/**
 * Extracts token counts across native Gemini (`usageMetadata`),
 * native Anthropic (`usage` / `message.usage`), and OpenAI / OpenAI-compatible
 * (`usage` / `response.usage`) response shapes.
 */
export function extractUsageFromObject(_provider, data) {
  if (!data || typeof data !== "object") {
    return { inputTokens: 0, outputTokens: 0, totalTokens: 0 };
  }

  // 1. Gemini native `usageMetadata`
  if (data.usageMetadata && typeof data.usageMetadata === "object") {
    const u = data.usageMetadata;
    const inputTokens = Number(u.promptTokenCount ?? 0) || 0;
    const outputTokens =
      (Number(u.candidatesTokenCount ?? 0) || 0) + (Number(u.thoughtsTokenCount ?? 0) || 0);
    const totalTokens =
      Number(u.totalTokenCount ?? inputTokens + outputTokens) || inputTokens + outputTokens;
    return { inputTokens, outputTokens, totalTokens };
  }

  // 2. Anthropic `message_start` envelope (`data.message.usage`)
  if (data.message?.usage && typeof data.message.usage === "object") {
    const u = data.message.usage;
    const inputTokens =
      (Number(u.input_tokens ?? 0) || 0) +
      (Number(u.cache_creation_input_tokens ?? 0) || 0) +
      (Number(u.cache_read_input_tokens ?? 0) || 0);
    const outputTokens = Number(u.output_tokens ?? 0) || 0;
    return { inputTokens, outputTokens, totalTokens: inputTokens + outputTokens };
  }

  // 3. OpenAI, OpenAI-compatible (Gemini `/v1beta/openai/*`, Anthropic `/v1/chat/completions`), or Anthropic native `data.usage`
  const u = data.usage || data.response?.usage;
  if (u && typeof u === "object") {
    const hasAnthropicFields =
      u.cache_creation_input_tokens !== undefined ||
      u.cache_read_input_tokens !== undefined ||
      (u.input_tokens !== undefined && u.prompt_tokens === undefined && u.total_tokens === undefined);

    if (hasAnthropicFields) {
      const inputTokens =
        (Number(u.input_tokens ?? 0) || 0) +
        (Number(u.cache_creation_input_tokens ?? 0) || 0) +
        (Number(u.cache_read_input_tokens ?? 0) || 0);
      const outputTokens = Number(u.output_tokens ?? 0) || 0;
      return { inputTokens, outputTokens, totalTokens: inputTokens + outputTokens };
    }

    const inputTokens = Number(u.prompt_tokens ?? u.input_tokens ?? 0) || 0;
    const outputTokens = Number(u.completion_tokens ?? u.output_tokens ?? 0) || 0;
    const totalTokens =
      Number(u.total_tokens ?? inputTokens + outputTokens) || inputTokens + outputTokens;
    return { inputTokens, outputTokens, totalTokens };
  }

  return { inputTokens: 0, outputTokens: 0, totalTokens: 0 };
}

export function createSseUsageTracker(provider) {
  let buffer = "";
  let inputTokens = 0;
  let outputTokens = 0;
  let totalTokens = 0;

  function processLine(line) {
    if (!line.startsWith("data:")) return;
    const payload = line.slice(5).trim();
    if (!payload || payload === "[DONE]") return;
    let obj;
    try {
      obj = JSON.parse(payload);
    } catch {
      return;
    }

    const u = extractUsageFromObject(provider, obj);
    if (u.inputTokens > 0) inputTokens = Math.max(inputTokens, u.inputTokens);
    if (u.outputTokens > 0) outputTokens = Math.max(outputTokens, u.outputTokens);
    if (u.totalTokens > 0) totalTokens = Math.max(totalTokens, u.totalTokens);
  }

  return {
    push(chunkText) {
      buffer += chunkText;
      const lines = buffer.split(/\r?\n/);
      buffer = lines.pop() || "";
      for (const line of lines) {
        processLine(line);
      }
    },
    finish() {
      if (buffer) {
        processLine(buffer);
        buffer = "";
      }
      return {
        inputTokens,
        outputTokens,
        totalTokens: Math.max(totalTokens, inputTokens + outputTokens),
      };
    },
  };
}
