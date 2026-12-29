import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const MAX_RECENT = 250;

export function createActivityLogger({ dataDir } = {}) {
  const filePath = dataDir ? path.join(dataDir, "activity.jsonl") : null;
  const listeners = new Set();
  let recent = [];
  let deepInspectUntil = 0;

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

  function stripInspectionForDisk(entry) {
    // Deep inspection details (raw masked strings, headers & payload) stay strictly in RAM — never written to disk!
    const { inspection, httpTrace, ...diskSafe } = entry;
    return diskSafe;
  }

  function rewriteDiskFile() {
    if (!filePath) return;
    try {
      if (recent.length === 0) {
        if (fs.existsSync(filePath)) fs.unlinkSync(filePath);
        return;
      }
      fs.mkdirSync(path.dirname(filePath), { recursive: true, mode: 0o700 });
      const payload = recent.map((e) => JSON.stringify(stripInspectionForDisk(e))).join("\n") + "\n";
      fs.writeFileSync(filePath, payload, { mode: 0o600 });
    } catch {}
  }

  function persistAppend(entry) {
    if (!filePath) return;
    try {
      fs.mkdirSync(path.dirname(filePath), { recursive: true, mode: 0o700 });
      if (recent.length >= MAX_RECENT && recent.length % 50 === 0) {
        rewriteDiskFile();
      } else {
        fs.appendFileSync(filePath, `${JSON.stringify(stripInspectionForDisk(entry))}\n`, {
          mode: 0o600,
        });
      }
    } catch {}
  }

  function purgeExpiredInspection() {
    if (deepInspectUntil > 0 && Date.now() >= deepInspectUntil) {
      deepInspectUntil = 0;
      for (const item of recent) {
        if (item.inspection) delete item.inspection;
        if (item.httpTrace) delete item.httpTrace;
      }
    }
  }

  return {
    isDeepInspectActive() {
      purgeExpiredInspection();
      return deepInspectUntil > Date.now();
    },

    getDeepInspectStatus() {
      purgeExpiredInspection();
      const active = deepInspectUntil > Date.now();
      return {
        active,
        expiresAt: active ? new Date(deepInspectUntil).toISOString() : null,
        remainingSeconds: active ? Math.max(0, Math.ceil((deepInspectUntil - Date.now()) / 1000)) : 0,
      };
    },

    setDeepInspectMinutes(minutes) {
      const m = Number(minutes) || 0;
      if (m <= 0) {
        deepInspectUntil = 0;
        for (const item of recent) {
          if (item.inspection) delete item.inspection;
          if (item.httpTrace) delete item.httpTrace;
        }
      } else {
        const clamped = Math.min(60, Math.max(1, Math.round(m)));
        deepInspectUntil = Date.now() + clamped * 60 * 1000;
      }
      return this.getDeepInspectStatus();
    },

    record(partial) {
      purgeExpiredInspection();
      const includeInspection =
        deepInspectUntil > Date.now() &&
        Array.isArray(partial.inspection) &&
        partial.inspection.length > 0;
      const includeHttpTrace =
        deepInspectUntil > Date.now() &&
        partial.httpTrace &&
        typeof partial.httpTrace === "object";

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
        privacyMasked: Number(partial.privacyMasked) || 0,
        privacyBlocked: partial.privacyBlocked || null,
        privacyCategories: Array.isArray(partial.privacyCategories) ? partial.privacyCategories : null,
        ...(includeInspection ? { inspection: partial.inspection.slice(0, 200) } : {}),
        ...(includeHttpTrace ? { httpTrace: partial.httpTrace } : {}),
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
        } catch {}
      }
      return entry;
    },

    list(limit = 50) {
      purgeExpiredInspection();
      const n = Math.max(1, Math.min(MAX_RECENT, Number(limit) || 50));
      return recent.slice(-n);
    },

    deleteById(id) {
      const idx = recent.findIndex((item) => item.id === id);
      if (idx === -1) return false;
      recent.splice(idx, 1);
      rewriteDiskFile();
      return true;
    },

    clear() {
      recent = [];
      if (filePath && fs.existsSync(filePath)) {
        try {
          fs.unlinkSync(filePath);
        } catch {}
      }
    },

    subscribe(fn) {
      listeners.add(fn);
      return () => listeners.delete(fn);
    },
  };
}
