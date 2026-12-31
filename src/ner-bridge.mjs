import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isNeuralModelInstalled } from "./neural-model.mjs";

const __dirname = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
const PROJECT_ROOT = path.resolve(__dirname, "..");

function findNerBinary() {
  const candidates = [
    path.resolve(PROJECT_ROOT, "..", "..", "MacOS", "PrivacyNER"), // inside LocalLLMProxy.app/Contents/MacOS/PrivacyNER
    path.join(PROJECT_ROOT, "macos", "LocalLLMProxy.app", "Contents", "MacOS", "PrivacyNER"),
    "/Applications/LocalLLMProxy.app/Contents/MacOS/PrivacyNER",
  ];
  for (const p of candidates) {
    try {
      fs.accessSync(p, fs.constants.X_OK);
      return p;
    } catch {}
  }
  return null;
}

let workerProc = null;
let nextId = 1;
const pending = new Map();
let stdoutBuf = "";

function updateHandleRefs() {
  if (!workerProc) return;
  if (pending.size > 0) {
    workerProc.ref?.();
    workerProc.stdout?.ref?.();
  } else {
    workerProc.unref?.();
    workerProc.stdin?.unref?.();
    workerProc.stdout?.unref?.();
  }
}

function ensureWorker() {
  if (workerProc && !workerProc.killed) return workerProc;
  const bin = findNerBinary();
  if (!bin) return null;

  try {
    const child = spawn(bin, [], { stdio: ["pipe", "pipe", "ignore"] });
    stdoutBuf = "";

    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk) => {
      stdoutBuf += chunk;
      const lines = stdoutBuf.split("\n");
      stdoutBuf = lines.pop() || "";
      for (const line of lines) {
        if (!line.trim()) continue;
        try {
          const parsed = JSON.parse(line);
          const waiter = pending.get(parsed.id);
          if (waiter) {
            clearTimeout(waiter.timer);
            pending.delete(parsed.id);
            updateHandleRefs();
            waiter.resolve(Array.isArray(parsed.spans) ? parsed.spans : []);
          }
        } catch {}
      }
    });

    const flushAll = () => {
      workerProc = null;
      for (const [, waiter] of pending) {
        clearTimeout(waiter.timer);
        waiter.resolve([]);
      }
      pending.clear();
    };
    child.on("exit", flushAll);
    child.on("error", flushAll);

    workerProc = child;
    updateHandleRefs();
    return child;
  } catch {
    return null;
  }
}

const APPLE_NER_WINDOW_CHARS = 24_000;
const NER_MAX_TOTAL_CHARS = 262_144;

function callNerRpc(proc, payload, timeoutMs) {
  const id = nextId++;
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      updateHandleRefs();
      resolve([]);
    }, timeoutMs);

    pending.set(id, { resolve, timer });
    updateHandleRefs();
    try {
      proc.stdin.write(`${JSON.stringify({ id, ...payload })}\n`);
    } catch {
      clearTimeout(timer);
      pending.delete(id);
      updateHandleRefs();
      resolve([]);
    }
  });
}

export async function detectAppleNerSpans(
  text,
  { engine = "auto", includeQuasi = true, timeoutMs = 25000 } = {}
) {
  if (!text || text.length < 2 || text.length > NER_MAX_TOTAL_CHARS) return [];
  const proc = ensureWorker();
  if (!proc) return [];

  const useNeural =
    engine === "neural" || (engine === "auto" && isNeuralModelInstalled());

  if (useNeural) {
    // `NeuralPIIEngine` in Swift natively windows into 256-token / 64-overlap slices on the Apple Neural Engine
    return callNerRpc(proc, { text, engine: "neural", includeQuasi }, timeoutMs);
  }

  if (text.length <= APPLE_NER_WINDOW_CHARS) {
    return callNerRpc(proc, { text, engine: "apple", includeQuasi }, timeoutMs);
  }

  const allSpans = [];
  let cursor = 0;
  while (cursor < text.length) {
    let end = Math.min(text.length, cursor + APPLE_NER_WINDOW_CHARS);
    if (end < text.length) {
      const nl = text.lastIndexOf("\n", end);
      if (nl > cursor + 4096) {
        end = nl + 1;
      } else {
        const sp = text.lastIndexOf(" ", end);
        if (sp > cursor + 4096) end = sp + 1;
      }
    }
    const slice = text.slice(cursor, end);
    const chunkSpans = await callNerRpc(proc, { text: slice, engine: "apple", includeQuasi }, timeoutMs);
    for (const s of chunkSpans) {
      allSpans.push({
        category: s.category,
        start: s.start + cursor,
        end: s.end + cursor,
      });
    }
    cursor = end;
  }
  return allSpans;
}

export function closeNerWorker() {
  if (workerProc) {
    try {
      workerProc.kill();
    } catch {}
    workerProc = null;
  }
}
