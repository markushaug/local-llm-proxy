import fs from "node:fs";
import https from "node:https";
import os from "node:os";
import path from "node:path";

// Optional Apple Neural Engine CoreML PII Model Manager (`~/.local-llm-proxy/models/pii-ane-256`).
// Downloads the BSD-3-Clause `crp4222/privaite-pii-minilm` FP16 CoreML ANE package pinned to an
// immutable commit SHA so `LocalLLMProxy.app` stays 1.9 MB out of the box while offering >90%
// multilingual PII accuracy on the Apple Neural Engine with zero Python or Docker dependencies.

export const NEURAL_MODEL_REPO = "crp4222/privaite-pii-minilm";
export const NEURAL_MODEL_REVISION = "e7ea9dd38cd6d03198aeba57174a1d6d3a95618d";
export const NEURAL_MODEL_LICENSE = "BSD-3-Clause";

const FILES = [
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
  {
    remote: "coreml/pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
    local: "pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
  },
];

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
  const weightOk = fs.existsSync(
    path.join(dir, "pilot_ane_256.mlpackage", "Data", "com.apple.CoreML", "weights", "weight.bin")
  );
  return tokOk && cfgOk && (compiledOk || weightOk);
}

export function getNeuralModelStatus(dataDir) {
  const dir = getNeuralModelDir(dataDir);
  const installed = isNeuralModelInstalled(dataDir);
  const compiled = fs.existsSync(path.join(dir, "pilot_ane_256.mlmodelc"));
  let sizeBytes = 0;
  if (installed) {
    const weightPath = path.join(
      dir,
      "pilot_ane_256.mlpackage",
      "Data",
      "com.apple.CoreML",
      "weights",
      "weight.bin"
    );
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

function downloadFileHttps(url, destPath, onBytes, redirectsLeft = 6) {
  return new Promise((resolve, reject) => {
    const req = https.get(url, { headers: { "user-agent": "local-llm-proxy" } }, (res) => {
      if (
        (res.statusCode === 301 ||
          res.statusCode === 302 ||
          res.statusCode === 303 ||
          res.statusCode === 307 ||
          res.statusCode === 308) &&
        res.headers.location
      ) {
        res.resume();
        if (redirectsLeft <= 0) return reject(new Error("Too many redirects downloading model"));
        const nextUrl = new URL(res.headers.location, url).toString();
        return resolve(downloadFileHttps(nextUrl, destPath, onBytes, redirectsLeft - 1));
      }
      if (res.statusCode !== 200) {
        res.resume();
        return reject(new Error(`HTTP ${res.statusCode} downloading ${url}`));
      }

      fs.mkdirSync(path.dirname(destPath), { recursive: true });
      const tmpPath = `${destPath}.${process.pid}.part`;
      const out = fs.createWriteStream(tmpPath);
      res.on("data", (chunk) => {
        if (onBytes) onBytes(chunk.length);
      });
      res.pipe(out);
      out.on("finish", () => {
        out.close(() => {
          try {
            fs.renameSync(tmpPath, destPath);
            resolve();
          } catch (err) {
            reject(err);
          }
        });
      });
      out.on("error", (err) => {
        try {
          fs.unlinkSync(tmpPath);
        } catch {}
        reject(err);
      });
    });
    req.on("error", reject);
  });
}

export async function downloadNeuralModel({ dataDir, onProgress } = {}) {
  const dir = getNeuralModelDir(dataDir);
  fs.mkdirSync(dir, { recursive: true });
  const base = `https://huggingface.co/${NEURAL_MODEL_REPO}/resolve/${NEURAL_MODEL_REVISION}`;
  let downloadedBytes = 0;

  for (let i = 0; i < FILES.length; i += 1) {
    const f = FILES[i];
    const dest = path.join(dir, f.local);
    if (fs.existsSync(dest) && fs.statSync(dest).size > 0) {
      downloadedBytes += fs.statSync(dest).size;
      onProgress?.({ file: f.local, index: i + 1, totalFiles: FILES.length, downloadedBytes });
      continue;
    }
    await downloadFileHttps(`${base}/${f.remote}`, dest, (n) => {
      downloadedBytes += n;
      onProgress?.({ file: f.local, index: i + 1, totalFiles: FILES.length, downloadedBytes });
    });
  }

  return getNeuralModelStatus(dataDir);
}
