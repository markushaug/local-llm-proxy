import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const MAX_RECENT = 250;

export function createActivityLogger({ dataDir } = {}) {
  const filePath = dataDir ? path.join(dataDir, "activity.jsonl") : null;
  const listeners = new Set();
  let recent = [];

  if (filePath && fs.existsSync(filePath)) {
    try {
      const lines = fs
        .readFileSync(filePath, "utf8")
        .split("\n")
        .filter(Boolean)
        .slice(-MAX_RECENT);
      recent = lines
        .map((line) => {
          try {
            return JSON.parse(line);
          } catch {
            return null;
          }
        })
        .filter(Boolean);
    } catch {
      recent = [];
    }
  }

  function persistAppend(entry) {
    if (!filePath) return;
    try {
      fs.mkdirSync(path.dirname(filePath), { recursive: true, mode: 0o700 });
      if (recent.length >= MAX_RECENT && recent.length % 50 === 0) {
        const payload = recent.map((e) => JSON.stringify(e)).join("\n") + "\n";
        fs.writeFileSync(filePath, payload, { mode: 0o600 });
      } else {
        fs.appendFileSync(filePath, `${JSON.stringify(entry)}\n`, { mode: 0o600 });
      }
    } catch {
      // ignore disk logging errors
    }
  }

  return {
    record(partial) {
      const entry = {
        id: `req_${crypto.randomBytes(5).toString("hex")}`,
        ts: new Date().toISOString(),
        method: partial.method || "GET",
        path: partial.path || "/",
        provider: partial.provider || null,
        mode: partial.mode || null,
        upstreamUrl: partial.upstreamUrl || null,
        model: partial.model || null,
        keyId: partial.keyId || null,
        keyName: partial.keyName || null,
        status: Number(partial.status) || 0,
        durationMs: Math.max(0, Math.round(Number(partial.durationMs) || 0)),
        stream: Boolean(partial.stream),
        inputTokens: Number(partial.inputTokens) || 0,
        outputTokens: Number(partial.outputTokens) || 0,
        totalTokens: Number(partial.totalTokens) || 0,
        costUsd: Number(partial.costUsd) || 0,
        quotaRequests: partial.quotaRequests || null,
        quotaTokens: partial.quotaTokens || null,
        error: partial.error || null,
      };

      recent.push(entry);
      if (recent.length > MAX_RECENT) {
        recent = recent.slice(-MAX_RECENT);
      }
      persistAppend(entry);

      for (const fn of listeners) {
        try {
          fn(entry);
        } catch {
          // ignore subscriber errors
        }
      }
      return entry;
    },

    list(limit = 50) {
      const n = Math.max(1, Math.min(MAX_RECENT, Number(limit) || 50));
      return recent.slice(-n);
    },

    clear() {
      recent = [];
      if (filePath && fs.existsSync(filePath)) {
        try {
          fs.writeFileSync(filePath, "", { mode: 0o600 });
        } catch {}
      }
    },

    subscribe(fn) {
      listeners.add(fn);
      return () => listeners.delete(fn);
    },
  };
}
