import fs from "node:fs";
import http from "node:http";
import https from "node:https";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";

// Optional Apple Neural Engine CoreML PII Model Manager (`~/.local-llm-proxy/models/pii-ane-256`).
// Downloads the BSD-3-Clause `crp4222/privaite-pii-minilm` FP16 CoreML ANE package pinned to an
// immutable commit SHA using 6 parallel resumable HTTP `Range` segments + transparent gzip
// decompression + 300s idle stall timeouts + 4x exponential-backoff retries so slow residential
// or mobile connections never time out or lose progress.

export const NEURAL_MODEL_REPO = "crp4222/privaite-pii-minilm";
export const NEURAL_MODEL_REVISION = "e7ea9dd38cd6d03198aeba57174a1d6d3a95618d";
export const NEURAL_MODEL_LICENSE = "BSD-3-Clause";

const SMALL_FILES = [
  { remote: "LICENSE", local: "LICENSE" },
  { remote: "NOTICE", local: "NOTICE" },
  { remote: "config.json", local: "config.json" },
  { remote: "tokenizer.json", local: "tokenizer.json" },
  {
    remote: "coreml/pilot_ane_256.mlpackage/Manifest.json",
    local: "pilot_ane_256.mlpackage/Manifest.json",
  },
  {
    remote: "coreml/pilot_ane_256.mlpackage/Data/com.apple.CoreML/model.mlmodel",
    local: "pilot_ane_256.mlpackage/Data/com.apple.CoreML/model.mlmodel",
  },
];

const WEIGHT_FILE = {
  remote: "coreml/pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
  local: "pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
};

const SEGMENT_BYTES = 16 * 1024 * 1024; // 16 MB per Range segment
const PARALLEL_WORKERS = 6;
const MAX_RETRIES = 4;
const IDLE_TIMEOUT_MS = 300_000; // 5 minutes of zero bytes received before chunk retry

export function getNeuralModelDir(dataDir = path.join(os.homedir(), ".local-llm-proxy")) {
  if (process.env.LLMP_NEURAL_MODEL_DIR) {
    return process.env.LLMP_NEURAL_MODEL_DIR;
  }
  return path.join(dataDir, "models", "pii-ane-256");
}

export function isNeuralModelInstalled(dataDir) {
  const dir = getNeuralModelDir(dataDir);
  const tokOk = fs.existsSync(path.join(dir, "tokenizer.json"));
  const cfgOk = fs.existsSync(path.join(dir, "config.json"));
  const compiledOk = fs.existsSync(path.join(dir, "pilot_ane_256.mlmodelc"));
  const weightPath = path.join(dir, WEIGHT_FILE.local);
  const weightOk = fs.existsSync(weightPath) && fs.statSync(weightPath).size > 200_000_000;
  return tokOk && cfgOk && (compiledOk || weightOk);
}

export function getNeuralModelStatus(dataDir) {
  const dir = getNeuralModelDir(dataDir);
  const installed = isNeuralModelInstalled(dataDir);
  const compiled = fs.existsSync(path.join(dir, "pilot_ane_256.mlmodelc"));
  let sizeBytes = 0;
  if (installed) {
    const weightPath = path.join(dir, WEIGHT_FILE.local);
    const tokPath = path.join(dir, "tokenizer.json");
    try {
      if (fs.existsSync(weightPath)) sizeBytes += fs.statSync(weightPath).size;
      if (fs.existsSync(tokPath)) sizeBytes += fs.statSync(tokPath).size;
    } catch {}
  }
  return {
    installed,
    compiled,
    dir,
    sizeBytes,
    modelId: NEURAL_MODEL_REPO,
    revision: NEURAL_MODEL_REVISION,
    license: NEURAL_MODEL_LICENSE,
  };
}

function clientFor(url) {
  return url.startsWith("http://") ? http : https;
}

function authHeadersFor(url) {
  const tok = process.env.HF_TOKEN || process.env.HUGGING_FACE_HUB_TOKEN || "";
  const headers = { "user-agent": "local-llm-proxy/0.3" };
  try {
    if (tok && new URL(url).hostname.endsWith("huggingface.co")) {
      headers.authorization = `Bearer ${tok}`;
    }
  } catch {}
  return headers;
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function probeRemoteRangeOnce(url, redirectsLeft = 6) {
  return new Promise((resolve, reject) => {
    const headers = {
      ...authHeadersFor(url),
      range: "bytes=0-0",
      "accept-encoding": "identity",
    };
    const req = clientFor(url).get(url, { headers }, (res) => {
      if ([301, 302, 303, 307, 308].includes(res.statusCode) && res.headers.location) {
        res.resume();
        if (redirectsLeft <= 0) return reject(new Error("Too many redirects probing model"));
        const nextUrl = new URL(res.headers.location, url).toString();
        return resolve(probeRemoteRangeOnce(nextUrl, redirectsLeft - 1));
      }
      const cr = String(res.headers["content-range"] || "");
      const cl = Number(res.headers["content-length"] || 0);
      res.resume();
      if (res.statusCode === 206 && cr.includes("/")) {
        const total = Number(cr.split("/").pop());
        if (Number.isFinite(total) && total > 0) {
          return resolve({ cdnUrl: url, totalBytes: total, supportsRange: true });
        }
      }
      if (res.statusCode === 200 && cl > 0) {
        return resolve({ cdnUrl: url, totalBytes: cl, supportsRange: false });
      }
      reject(new Error(`HTTP ${res.statusCode} probing ${url}`));
    });
    req.setTimeout(45_000, () => req.destroy(new Error("Timeout probing model URL")));
    req.on("error", reject);
  });
}

function streamUrlToPartOnce(url, partPath, { range = null, allowGzip = true, onChunkBytes } = {}, redirectsLeft = 6) {
  return new Promise((resolve, reject) => {
    fs.mkdirSync(path.dirname(partPath), { recursive: true });
    const existing = fs.existsSync(partPath) ? fs.statSync(partPath).size : 0;

    if (range) {
      const expectedLen = range.end - range.start + 1;
      if (existing >= expectedLen) {
        onChunkBytes?.(expectedLen);
        return resolve(expectedLen);
      }
    }

    const headers = { ...authHeadersFor(url) };
    let resumeOffset = 0;
    if (range) {
      resumeOffset = existing;
      headers.range = `bytes=${range.start + existing}-${range.end}`;
      headers["accept-encoding"] = "identity";
    } else if (existing > 262_144) {
      resumeOffset = existing;
      headers.range = `bytes=${existing}-`;
      headers["accept-encoding"] = "identity";
    } else if (allowGzip) {
      headers["accept-encoding"] = "gzip";
    }

    const req = clientFor(url).get(url, { headers }, (res) => {
      if ([301, 302, 303, 307, 308].includes(res.statusCode) && res.headers.location) {
        res.resume();
        if (redirectsLeft <= 0) return reject(new Error("Too many redirects downloading model"));
        const nextUrl = new URL(res.headers.location, url).toString();
        return resolve(
          streamUrlToPartOnce(nextUrl, partPath, { range, allowGzip, onChunkBytes }, redirectsLeft - 1)
        );
      }

      if (res.statusCode === 416) {
        res.resume();
        onChunkBytes?.(existing);
        return resolve(existing);
      }

      if (res.statusCode !== 200 && res.statusCode !== 206) {
        res.resume();
        return reject(new Error(`HTTP ${res.statusCode} downloading ${path.basename(partPath)}`));
      }

      const appending = res.statusCode === 206 && resumeOffset > 0;
      let currentBytes = appending ? resumeOffset : 0;
      onChunkBytes?.(currentBytes);

      const out = fs.createWriteStream(partPath, { flags: appending ? "a" : "w" });
      const isGzip = !appending && String(res.headers["content-encoding"] || "").toLowerCase() === "gzip";
      const sourceStream = isGzip ? res.pipe(zlib.createGunzip()) : res;

      sourceStream.on("data", (chunk) => {
        currentBytes += chunk.length;
        onChunkBytes?.(currentBytes);
      });

      sourceStream.pipe(out);

      let settled = false;
      const fail = (err) => {
        if (settled) return;
        settled = true;
        out.destroy();
        reject(err);
      };

      res.on("aborted", () => fail(new Error("Connection aborted mid-download")));
      res.on("error", fail);
      if (sourceStream !== res) sourceStream.on("error", fail);
      out.on("error", fail);

      out.on("finish", () => {
        out.close(() => {
          if (settled) return;
          settled = true;
          resolve(currentBytes);
        });
      });
    });

    req.setTimeout(IDLE_TIMEOUT_MS, () => {
      req.destroy(new Error(`Idle stall timeout (${IDLE_TIMEOUT_MS / 1000}s) downloading ${path.basename(partPath)}`));
    });
    req.on("error", reject);
  });
}

async function streamWithRetry(urlGetter, partPath, opts = {}) {
  let lastErr;
  for (let attempt = 1; attempt <= MAX_RETRIES; attempt += 1) {
    try {
      const targetUrl = await urlGetter(attempt);
      return await streamUrlToPartOnce(targetUrl, partPath, opts);
    } catch (err) {
      lastErr = err;
      if (attempt < MAX_RETRIES) {
        await sleep(Math.min(2500, 400 * attempt));
      }
    }
  }
  throw lastErr;
}

function migrateLegacyPartIfPresent(destPath, totalBytes, segmentBytes) {
  const legacyCandidates = [`${destPath}.part`];
  const dir = path.dirname(destPath);
  const baseName = path.basename(destPath);
  if (fs.existsSync(dir)) {
    for (const entry of fs.readdirSync(dir)) {
      if (entry.startsWith(`${baseName}.`) && entry.endsWith(".part")) {
        legacyCandidates.push(path.join(dir, entry));
      }
    }
  }
  const firstSeg = `${destPath}.part.00`;
  if (fs.existsSync(firstSeg)) return;

  for (const legacy of legacyCandidates) {
    if (!fs.existsSync(legacy)) continue;
    const sz = fs.statSync(legacy).size;
    if (sz <= 0) {
      try { fs.unlinkSync(legacy); } catch {}
      continue;
    }
    const fd = fs.openSync(legacy, "r");
    try {
      let offset = 0;
      let segIdx = 0;
      while (offset < sz && segIdx * segmentBytes < totalBytes) {
        const segLen = Math.min(segmentBytes, totalBytes - segIdx * segmentBytes);
        const copyLen = Math.min(segLen, sz - offset);
        const buf = Buffer.allocUnsafe(copyLen);
        const read = fs.readSync(fd, buf, 0, copyLen, offset);
        if (read <= 0) break;
        const segPath = `${destPath}.part.${String(segIdx).padStart(2, "0")}`;
        fs.writeFileSync(segPath, read === copyLen ? buf : buf.subarray(0, read));
        offset += read;
        segIdx += 1;
      }
    } finally {
      fs.closeSync(fd);
    }
    try { fs.unlinkSync(legacy); } catch {}
    break;
  }
}

export async function downloadSegmentedFile(
  sourceUrl,
  destPath,
  {
    segmentBytes = SEGMENT_BYTES,
    parallelWorkers = PARALLEL_WORKERS,
    onProgressBytes,
  } = {}
) {
  fs.mkdirSync(path.dirname(destPath), { recursive: true });
  let probed = await probeRemoteRangeOnce(sourceUrl);
  const { totalBytes, supportsRange } = probed;

  if (!supportsRange || totalBytes <= segmentBytes) {
    const partPath = `${destPath}.part`;
    const written = await streamWithRetry(() => sourceUrl, partPath, {
      allowGzip: true,
      onChunkBytes: (b) => onProgressBytes?.(b, totalBytes),
    });
    fs.renameSync(partPath, destPath);
    return written;
  }

  migrateLegacyPartIfPresent(destPath, totalBytes, segmentBytes);

  const segments = [];
  let pos = 0;
  let idx = 0;
  while (pos < totalBytes) {
    const end = Math.min(totalBytes - 1, pos + segmentBytes - 1);
    const partPath = `${destPath}.part.${String(idx).padStart(2, "0")}`;
    segments.push({ idx, start: pos, end, partPath });
    pos = end + 1;
    idx += 1;
  }

  const segProgress = new Array(segments.length).fill(0);
  for (let i = 0; i < segments.length; i += 1) {
    if (fs.existsSync(segments[i].partPath)) {
      segProgress[i] = Math.min(
        segments[i].end - segments[i].start + 1,
        fs.statSync(segments[i].partPath).size
      );
    }
  }
  const emitTotal = () => {
    const sum = segProgress.reduce((a, b) => a + b, 0);
    onProgressBytes?.(sum, totalBytes);
  };
  emitTotal();

  let cursor = 0;
  async function worker() {
    while (cursor < segments.length) {
      const myIdx = cursor;
      cursor += 1;
      const seg = segments[myIdx];
      await streamWithRetry(
        async (attempt) => {
          if (attempt > 1) {
            probed = await probeRemoteRangeOnce(sourceUrl);
          }
          return probed.cdnUrl;
        },
        seg.partPath,
        {
          range: { start: seg.start, end: seg.end },
          allowGzip: false,
          onChunkBytes: (b) => {
            segProgress[myIdx] = b;
            emitTotal();
          },
        }
      );
    }
  }

  const workerCount = Math.min(parallelWorkers, segments.length);
  await Promise.all(Array.from({ length: workerCount }, () => worker()));

  // Stitch verified segments into `destPath.stitching` then atomically rename
  const stitchPath = `${destPath}.stitching`;
  const outFd = fs.openSync(stitchPath, "w");
  let stitchedBytes = 0;
  const copyBuf = Buffer.allocUnsafe(4 * 1024 * 1024);
  try {
    for (const seg of segments) {
      const expectedSegLen = seg.end - seg.start + 1;
      const inFd = fs.openSync(seg.partPath, "r");
      let segRead = 0;
      try {
        while (true) {
          const n = fs.readSync(inFd, copyBuf, 0, copyBuf.length, null);
          if (n <= 0) break;
          fs.writeSync(outFd, copyBuf, 0, n);
          segRead += n;
        }
      } finally {
        fs.closeSync(inFd);
      }
      if (segRead !== expectedSegLen) {
        throw new Error(`Segment ${seg.idx} size mismatch (${segRead} vs ${expectedSegLen})`);
      }
      stitchedBytes += segRead;
    }
  } finally {
    fs.closeSync(outFd);
  }

  if (stitchedBytes !== totalBytes) {
    try { fs.unlinkSync(stitchPath); } catch {}
    throw new Error(`Stitched weight size mismatch (${stitchedBytes} vs ${totalBytes})`);
  }

  fs.renameSync(stitchPath, destPath);
  for (const seg of segments) {
    try { fs.unlinkSync(seg.partPath); } catch {}
  }
  return stitchedBytes;
}

export async function downloadNeuralModel({
  dataDir,
  baseUrl = `https://huggingface.co/${NEURAL_MODEL_REPO}/resolve/${NEURAL_MODEL_REVISION}`,
  onProgress,
} = {}) {
  const dir = getNeuralModelDir(dataDir);
  fs.mkdirSync(dir, { recursive: true });
  const totalFiles = SMALL_FILES.length + 1;
  let completedBaseBytes = 0;
  const startedAt = Date.now();

  for (let i = 0; i < SMALL_FILES.length; i += 1) {
    const f = SMALL_FILES[i];
    const dest = path.join(dir, f.local);
    if (fs.existsSync(dest) && fs.statSync(dest).size > 0) {
      completedBaseBytes += fs.statSync(dest).size;
      onProgress?.({
        file: f.local,
        index: i + 1,
        totalFiles,
        downloadedBytes: completedBaseBytes,
        mbPerSec: 0,
      });
      continue;
    }
    const partPath = `${dest}.part`;
    const written = await streamWithRetry(() => `${baseUrl}/${f.remote}`, partPath, {
      allowGzip: true,
      onChunkBytes: (cur) => {
        const elapsedSec = Math.max(0.1, (Date.now() - startedAt) / 1000);
        const total = completedBaseBytes + cur;
        onProgress?.({
          file: f.local,
          index: i + 1,
          totalFiles,
          downloadedBytes: total,
          mbPerSec: total / (1024 * 1024) / elapsedSec,
        });
      },
    });
    fs.renameSync(partPath, dest);
    completedBaseBytes += written;
  }

  const weightDest = path.join(dir, WEIGHT_FILE.local);
  if (fs.existsSync(weightDest) && fs.statSync(weightDest).size > 200_000_000) {
    completedBaseBytes += fs.statSync(weightDest).size;
    onProgress?.({
      file: WEIGHT_FILE.local,
      index: totalFiles,
      totalFiles,
      downloadedBytes: completedBaseBytes,
      mbPerSec: 0,
    });
  } else {
    const initialBeforeWeight = completedBaseBytes;
    const weightStartAt = Date.now();
    let baselineFromResume = null;
    await downloadSegmentedFile(`${baseUrl}/${WEIGHT_FILE.remote}`, weightDest, {
      onProgressBytes: (segSum, totalWeightBytes) => {
        if (baselineFromResume === null) baselineFromResume = segSum;
        const freshBytes = Math.max(0, segSum - baselineFromResume);
        const elapsedSec = Math.max(0.1, (Date.now() - weightStartAt) / 1000);
        onProgress?.({
          file: WEIGHT_FILE.local,
          index: totalFiles,
          totalFiles,
          downloadedBytes: initialBeforeWeight + segSum,
          totalExpectedBytes: initialBeforeWeight + totalWeightBytes,
          mbPerSec: freshBytes / (1024 * 1024) / elapsedSec,
        });
      },
    });
  }

  return getNeuralModelStatus(dataDir);
}
