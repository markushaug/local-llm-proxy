// Minimal, zero-dependency YAML parser & serializer for `~/.local-llm-proxy/config.yaml`.
// Supports nested maps, string/number/boolean/null scalars, string arrays, and `#` comments,
// and also accepts JSON (valid YAML 1.2).

function formatScalar(val) {
  if (val === null || val === undefined) return "null";
  if (typeof val === "boolean") return val ? "true" : "false";
  if (typeof val === "number") return Number.isFinite(val) ? String(val) : "0";
  const s = String(val);
  if (
    s === "" ||
    /^(?:true|false|null|yes|no|on|off|~|-?\d+(?:\.\d+)?)$/i.test(s) ||
    /[:#\[\]{}&*!|>'"%@`\n\r\t]/.test(s) ||
    /^\s|\s$/.test(s)
  ) {
    return JSON.stringify(s);
  }
  return s;
}

export function stringifyYaml(obj, headerComment = "") {
  const lines = [];
  if (headerComment) {
    for (const c of headerComment.split("\n")) {
      lines.push(c.startsWith("#") || c === "" ? c : `# ${c}`);
    }
  }

  function writeNode(node, indent) {
    const pad = " ".repeat(indent);
    if (Array.isArray(node)) {
      if (node.length === 0) {
        lines.push(`${pad}[]`);
        return;
      }
      for (const item of node) {
        if (item && typeof item === "object" && !Array.isArray(item)) {
          lines.push(`${pad}-`);
          writeNode(item, indent + 2);
        } else {
          lines.push(`${pad}- ${formatScalar(item)}`);
        }
      }
      return;
    }

    const entries = Object.entries(node || {}).filter(([, v]) => v !== undefined);
    for (const [rawKey, val] of entries) {
      const key = /^[A-Za-z0-9_.-]+$/.test(rawKey) ? rawKey : JSON.stringify(rawKey);
      if (val && typeof val === "object" && !Array.isArray(val)) {
        if (Object.keys(val).length === 0) {
          lines.push(`${pad}${key}: {}`);
        } else {
          lines.push(`${pad}${key}:`);
          writeNode(val, indent + 2);
        }
      } else if (Array.isArray(val)) {
        if (val.length === 0) {
          lines.push(`${pad}${key}: []`);
        } else {
          lines.push(`${pad}${key}:`);
          writeNode(val, indent + 2);
        }
      } else {
        lines.push(`${pad}${key}: ${formatScalar(val)}`);
      }
    }
  }

  writeNode(obj, 0);
  return `${lines.join("\n")}\n`;
}

function stripInlineComment(raw) {
  let inSingle = false;
  let inDouble = false;
  let escaped = false;
  for (let i = 0; i < raw.length; i += 1) {
    const ch = raw[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (ch === "\\" && inDouble) {
      escaped = true;
      continue;
    }
    if (ch === "'" && !inDouble) inSingle = !inSingle;
    else if (ch === '"' && !inSingle) inDouble = !inDouble;
    else if (ch === "#" && !inSingle && !inDouble && (i === 0 || /\s/.test(raw[i - 1]))) {
      return raw.slice(0, i).trimEnd();
    }
  }
  return raw.trimEnd();
}

function parseScalar(raw) {
  const s = raw.trim();
  if (s === "" || s === "null" || s === "~") return null;
  if (s === "true") return true;
  if (s === "false") return false;
  if (s === "{}") return {};
  if (s === "[]") return [];
  if ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'"))) {
    if (s.startsWith('"')) {
      try {
        return JSON.parse(s);
      } catch {
        return s.slice(1, -1);
      }
    }
    return s.slice(1, -1).replace(/''/g, "'");
  }
  if (s.startsWith("[") && s.endsWith("]")) {
    try {
      return JSON.parse(s);
    } catch {}
  }
  if (/^-?\d+(?:\.\d+)?$/.test(s)) {
    const n = Number(s);
    if (Number.isFinite(n)) return n;
  }
  return s;
}

function splitKeyValue(content) {
  let inSingle = false;
  let inDouble = false;
  let escaped = false;
  for (let i = 0; i < content.length; i += 1) {
    const ch = content[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (ch === "\\" && inDouble) {
      escaped = true;
      continue;
    }
    if (ch === "'" && !inDouble) inSingle = !inSingle;
    else if (ch === '"' && !inSingle) inDouble = !inDouble;
    else if (ch === ":" && !inSingle && !inDouble && (i + 1 === content.length || /\s/.test(content[i + 1]))) {
      const rawKey = content.slice(0, i).trim();
      const key =
        (rawKey.startsWith('"') && rawKey.endsWith('"')) ||
        (rawKey.startsWith("'") && rawKey.endsWith("'"))
          ? String(parseScalar(rawKey))
          : rawKey;
      const rest = content.slice(i + 1).trim();
      return { key, rest };
    }
  }
  return null;
}

export function parseYaml(text) {
  const trimmed = String(text || "").trim();
  if (!trimmed) return {};
  if (trimmed.startsWith("{")) {
    return JSON.parse(trimmed);
  }

  const rawLines = String(text)
    .split(/\r?\n/)
    .map((line) => stripInlineComment(line))
    .filter((line) => line.trim() !== "");

  let idx = 0;

  function indentOf(line) {
    let n = 0;
    while (n < line.length && line[n] === " ") n += 1;
    return n;
  }

  function parseBlock(minIndent) {
    if (idx >= rawLines.length) return {};
    const firstLine = rawLines[idx];
    const baseIndent = indentOf(firstLine);
    if (baseIndent < minIndent) return {};

    const firstTrim = firstLine.trim();
    if (firstTrim.startsWith("- ") || firstTrim === "-") {
      const arr = [];
      while (idx < rawLines.length) {
        const line = rawLines[idx];
        const ind = indentOf(line);
        if (ind < baseIndent) break;
        const t = line.trim();
        if (!t.startsWith("-")) break;
        const afterDash = t.slice(1).trim();
        idx += 1;
        if (afterDash === "") {
          arr.push(parseBlock(ind + 1));
        } else {
          arr.push(parseScalar(afterDash));
        }
      }
      return arr;
    }

    const obj = {};
    while (idx < rawLines.length) {
      const line = rawLines[idx];
      const ind = indentOf(line);
      if (ind < baseIndent) break;
      if (ind > baseIndent) {
        idx += 1;
        continue;
      }
      const kv = splitKeyValue(line.trim());
      if (!kv) {
        idx += 1;
        continue;
      }
      idx += 1;
      if (kv.rest === "") {
        if (idx < rawLines.length && indentOf(rawLines[idx]) > ind) {
          obj[kv.key] = parseBlock(ind + 1);
        } else {
          obj[kv.key] = {};
        }
      } else {
        obj[kv.key] = parseScalar(kv.rest);
      }
    }
    return obj;
  }

  const parsed = parseBlock(0);
  return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {};
}
