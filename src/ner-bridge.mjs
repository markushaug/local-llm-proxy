import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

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

export async function detectAppleNerSpans(text, timeoutMs = 600) {
  if (!text || text.length < 3 || text.length > 32768) return [];
  const proc = ensureWorker();
  if (!proc) return [];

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
      proc.stdin.write(`${JSON.stringify({ id, text })}\n`);
    } catch {
      clearTimeout(timer);
      pending.delete(id);
      updateHandleRefs();
      resolve([]);
    }
  });
}

export function closeNerWorker() {
  if (workerProc) {
    try {
      workerProc.kill();
    } catch {}
    workerProc = null;
  }
}
