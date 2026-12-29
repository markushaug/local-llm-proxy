// Pure mathematical checksum & entropy validators for zero-false-positive PII & secret detection.

const IBAN_LENGTHS = {
  AD: 24, AE: 23, AT: 20, BE: 16, BG: 22, CH: 21, CY: 28, CZ: 24,
  DE: 22, DK: 18, EE: 20, ES: 24, FI: 18, FR: 27, GB: 22, GI: 23,
  GR: 27, HR: 21, HU: 28, IE: 22, IS: 26, IT: 27, LI: 21, LT: 20,
  LU: 20, LV: 21, MC: 27, MT: 31, NL: 18, NO: 15, PL: 28, PT: 25,
  RO: 24, SE: 24, SI: 19, SK: 24, SM: 27, TR: 26,
};

const PLACEHOLDER_RE =
  /^(?:your[_-]?|example|changeme|password|secret|placeholder|redacted|todo|fixme|none|null|undefined|test|dummy|sample|xxxx+|<\w+>|\$\{[^}]+\}|\{\{[^}]+\}\}|\*{4,})/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const PURE_HEX_RE = /^[0-9a-f]{16,64}$/i;

export function shannonEntropy(str) {
  if (!str || str.length === 0) return 0;
  const counts = new Map();
  for (let i = 0; i < str.length; i += 1) {
    const ch = str[i];
    counts.set(ch, (counts.get(ch) || 0) + 1);
  }
  let entropy = 0;
  const len = str.length;
  for (const c of counts.values()) {
    const p = c / len;
    entropy -= p * Math.log2(p);
  }
  return entropy;
}

export function isLikelyPlaceholder(raw) {
  const s = String(raw || "").trim().replace(/^["'`]|["'`,;]$/g, "");
  if (s.length < 10) return true;
  if (PLACEHOLDER_RE.test(s)) return true;
  if (UUID_RE.test(s)) return true;
  if (s.startsWith("llmp_")) return true;
  if (s.includes("/") && (s.startsWith("/") || s.startsWith("./") || s.startsWith("http"))) return true;
  if (/^(.)\1{5,}$/.test(s)) return true;
  // Reject source-code expressions (function calls, env lookups, property chains like `NSPasteboard.general.string(` or `process.env.KEY`)
  if (/[()[\]{}]/.test(s)) return true;
  if (/^(?:process\.env|os\.environ|ENV\[|UserDefaults|NSPasteboard|Bundle\.|Keychain|String\(|document\.)/.test(s)) {
    return true;
  }
  if (/^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*){1,}$/.test(s)) return true;
  return false;
}

export function luhnValid(digits) {
  if (digits.length < 13 || digits.length > 19) return false;
  if (/^(.)\1+$/.test(digits)) return false;

  const p2 = Number(digits.slice(0, 2));
  const p4 = Number(digits.slice(0, 4));
  const validIin =
    digits[0] === "4" ||
    (p2 >= 51 && p2 <= 55) ||
    (p4 >= 2221 && p4 <= 2720) ||
    p2 === 34 ||
    p2 === 37 ||
    p4 === 6011 ||
    p2 === 65 ||
    (p4 >= 3528 && p4 <= 3589);
  if (!validIin) return false;

  let sum = 0;
  let alt = false;
  for (let i = digits.length - 1; i >= 0; i -= 1) {
    let d = digits.charCodeAt(i) - 48;
    if (d < 0 || d > 9) return false;
    if (alt) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
    alt = !alt;
  }
  return sum % 10 === 0;
}

export function ibanValid(candidate) {
  const compact = candidate.replace(/\s+/g, "").toUpperCase();
  if (compact.length < 15 || compact.length > 34) return false;
  if (compact.includes("ANON")) return false;
  const country = compact.slice(0, 2);
  const expectedLen = IBAN_LENGTHS[country];
  if (!expectedLen || compact.length !== expectedLen) return false;

  const checkDigits = Number(compact.slice(2, 4));
  if (!Number.isInteger(checkDigits) || checkDigits < 2 || checkDigits > 98) return false;

  const rearranged = compact.slice(4) + compact.slice(0, 4);
  let numeric = "";
  for (let i = 0; i < rearranged.length; i += 1) {
    const code = rearranged.charCodeAt(i);
    if (code >= 48 && code <= 57) {
      numeric += rearranged[i];
    } else if (code >= 65 && code <= 90) {
      numeric += String(code - 55);
    } else {
      return false;
    }
  }
  try {
    return BigInt(numeric) % 97n === 1n;
  } catch {
    return false;
  }
}

export function ssnValid(candidate) {
  const parts = candidate.split("-");
  if (parts.length !== 3) return false;
  const [area, group, serial] = parts.map(Number);
  if (!area || area === 666 || area >= 900) return false;
  if (!group || !serial) return false;
  return true;
}

export function ipv4Valid(candidate) {
  const parts = candidate.split(".");
  if (parts.length !== 4) return false;
  const nums = parts.map((p) => (p.length > 1 && p.startsWith("0") ? -1 : Number(p)));
  if (nums.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return false;
  if (nums[0] === 127 || nums[0] === 0 || (nums[0] === 255 && nums[1] === 255)) return false;
  if (nums[0] === 198 && nums[1] === 51 && nums[2] === 100) return false;
  return true;
}
