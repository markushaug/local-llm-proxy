import os from "node:os";
import { detectAppleNerSpans } from "../ner-bridge.mjs";
import {
  ibanValid,
  ipv4Valid,
  isLikelyPlaceholder,
  luhnValid,
  PURE_HEX_RE,
  shannonEntropy,
  ssnValid,
} from "./validators.mjs";

const PRIORITY = {
  alias: 100,
  secret: 95,
  iban: 90,
  creditCard: 88,
  ssn: 85,
  email: 82,
  path: 78,
  phone: 72,
  ip: 68,
  neural_secret: 66,
  financial: 64,
  gov_id: 62,
  contact: 60,
  network_id: 58,
  dob: 57,
  record_id: 56,
  person: 55,
  address: 52,
  organization: 50,
  location: 46,
  date: 44,
  age: 42,
  demographic: 40,
  other: 38,
};

export const PRIVACY_PRESETS = {
  off: {
    mode: "off",
    rehydrate: true,
    stripClientHeaders: false,
    forceZeroRetention: false,
    requireOutboundProxy: false,
    maskLocalPaths: false,
    ner: false,
    detectors: {
      secrets: "off",
      emails: "off",
      phones: "off",
      ips: "off",
      creditCards: "off",
      ibans: "off",
      ssns: "off",
    },
  },
  standard: {
    mode: "standard",
    rehydrate: true,
    stripClientHeaders: true,
    forceZeroRetention: false,
    requireOutboundProxy: false,
    maskLocalPaths: true,
    ner: false,
    detectors: {
      secrets: "block",
      emails: "redact",
      phones: "redact",
      ips: "redact",
      creditCards: "redact",
      ibans: "redact",
      ssns: "redact",
    },
  },
  strict: {
    mode: "strict",
    rehydrate: true,
    stripClientHeaders: true,
    forceZeroRetention: true,
    requireOutboundProxy: false,
    maskLocalPaths: true,
    ner: true,
    nerEngine: "auto",
    detectors: {
      secrets: "block",
      emails: "redact",
      phones: "redact",
      ips: "redact",
      creditCards: "redact",
      ibans: "redact",
      ssns: "redact",
    },
  },
  neural: {
    mode: "neural",
    rehydrate: true,
    stripClientHeaders: true,
    forceZeroRetention: true,
    requireOutboundProxy: false,
    maskLocalPaths: true,
    ner: true,
    nerEngine: "neural",
    detectors: {
      secrets: "block",
      emails: "redact",
      phones: "redact",
      ips: "redact",
      creditCards: "redact",
      ibans: "redact",
      ssns: "redact",
    },
  },
};

export function defaultPrivacyConfig() {
  return {
    ...structuredClone(PRIVACY_PRESETS.standard),
    notifications: {
      onBlocked: true,
      onMasked: true,
      sound: false,
    },
    aliases: {},
    scopes: {
      providers: {
        ollama: { mode: "off" },
      },
      models: {},
    },
  };
}

export function normalizePrivacyConfig(raw) {
  const base = defaultPrivacyConfig();
  if (!raw || typeof raw !== "object") return base;

  const mode = ["off", "standard", "strict", "neural", "custom"].includes(raw.mode)
    ? raw.mode
    : base.mode;
  const presetBase =
    mode === "off"
      ? PRIVACY_PRESETS.off
      : mode === "neural"
        ? PRIVACY_PRESETS.neural
        : mode === "strict"
          ? PRIVACY_PRESETS.strict
          : PRIVACY_PRESETS.standard;

  const detectors = { ...presetBase.detectors };
  if (raw.detectors && typeof raw.detectors === "object") {
    for (const k of Object.keys(detectors)) {
      const v = raw.detectors[k];
      if (v === "off" || v === "redact" || v === "block") {
        detectors[k] = v;
      }
    }
  }

  const aliases = {};
  if (raw.aliases && typeof raw.aliases === "object") {
    for (const [k, v] of Object.entries(raw.aliases)) {
      const rk = String(k || "").trim();
      const rv = String(v || "").trim();
      if (rk && rv && rk !== rv) aliases[rk] = rv;
    }
  }

  const scopes = {
    providers: { ...(base.scopes.providers || {}) },
    models: {},
  };
  if (raw.scopes?.providers && typeof raw.scopes.providers === "object") {
    for (const [pid, ov] of Object.entries(raw.scopes.providers)) {
      if (ov && typeof ov === "object") scopes.providers[pid] = { ...ov };
    }
  }
  if (raw.scopes?.models && typeof raw.scopes.models === "object") {
    for (const [pat, ov] of Object.entries(raw.scopes.models)) {
      if (ov && typeof ov === "object") scopes.models[pat] = { ...ov };
    }
  }

  const notifications = {
    onBlocked:
      raw.notifications?.onBlocked !== undefined
        ? Boolean(raw.notifications.onBlocked)
        : base.notifications.onBlocked,
    onMasked:
      raw.notifications?.onMasked !== undefined
        ? Boolean(raw.notifications.onMasked)
        : base.notifications.onMasked,
    sound:
      raw.notifications?.sound !== undefined
        ? Boolean(raw.notifications.sound)
        : base.notifications.sound,
  };

  return {
    mode,
    rehydrate: raw.rehydrate !== undefined ? Boolean(raw.rehydrate) : presetBase.rehydrate,
    stripClientHeaders:
      raw.stripClientHeaders !== undefined
        ? Boolean(raw.stripClientHeaders)
        : presetBase.stripClientHeaders,
    forceZeroRetention:
      raw.forceZeroRetention !== undefined
        ? Boolean(raw.forceZeroRetention)
        : presetBase.forceZeroRetention,
    requireOutboundProxy:
      raw.requireOutboundProxy !== undefined
        ? Boolean(raw.requireOutboundProxy)
        : presetBase.requireOutboundProxy,
    maskLocalPaths:
      raw.maskLocalPaths !== undefined ? Boolean(raw.maskLocalPaths) : presetBase.maskLocalPaths,
    ner: raw.ner !== undefined ? Boolean(raw.ner) : presetBase.ner,
    maskQuasiIdentifiers:
      raw.maskQuasiIdentifiers !== undefined ? Boolean(raw.maskQuasiIdentifiers) : false,
    nerEngine: ["auto", "neural", "apple"].includes(raw.nerEngine)
      ? raw.nerEngine
      : presetBase.nerEngine || "auto",
    detectors,
    notifications,
    aliases,
    scopes,
  };
}

function globMatch(pattern, value) {
  if (!pattern || !value) return false;
  const escaped = pattern
    .toLowerCase()
    .replace(/[.+^${}()|[\]\\]/g, "\\$&")
    .replace(/\*/g, ".*");
  return new RegExp(`^${escaped}$`).test(value.toLowerCase());
}

export function resolveEffectivePrivacy(
  config,
  { provider, isLocalProvider = false, model = null } = {}
) {
  const norm = normalizePrivacyConfig(config);
  let effective = structuredClone(norm);

  const explicitProv = provider ? norm.scopes?.providers?.[provider] : null;
  if (isLocalProvider && !explicitProv) {
    return { ...effective, ...structuredClone(PRIVACY_PRESETS.off), aliases: {}, active: false };
  }

  function applyOverride(ov) {
    if (!ov || typeof ov !== "object") return;
    if (ov.mode === "off") {
      effective = { ...effective, ...structuredClone(PRIVACY_PRESETS.off) };
      return;
    }
    if (ov.mode === "standard" || ov.mode === "strict" || ov.mode === "neural") {
      const p = PRIVACY_PRESETS[ov.mode];
      effective = {
        ...effective,
        ...structuredClone(p),
        detectors: { ...p.detectors },
      };
    }
    if (["auto", "neural", "apple"].includes(ov.nerEngine)) {
      effective.nerEngine = ov.nerEngine;
    }
    for (const boolKey of [
      "rehydrate",
      "stripClientHeaders",
      "forceZeroRetention",
      "requireOutboundProxy",
      "maskLocalPaths",
      "ner",
      "maskQuasiIdentifiers",
    ]) {
      if (ov[boolKey] !== undefined) effective[boolKey] = Boolean(ov[boolKey]);
    }
    if (ov.detectors && typeof ov.detectors === "object") {
      effective.detectors = { ...effective.detectors, ...ov.detectors };
    }
  }

  if (explicitProv) applyOverride(explicitProv);

  if (model && norm.scopes?.models) {
    for (const [pat, ov] of Object.entries(norm.scopes.models)) {
      if (globMatch(pat, model)) applyOverride(ov);
    }
  }

  const anyDetectorOn = Object.values(effective.detectors).some((v) => v !== "off");
  const hasAliases = Object.keys(effective.aliases || {}).length > 0;
  const active =
    effective.mode !== "off" &&
    (anyDetectorOn ||
      hasAliases ||
      effective.maskLocalPaths ||
      effective.ner ||
      effective.stripClientHeaders ||
      effective.forceZeroRetention);

  const policyFingerprint = JSON.stringify({
    d: effective.detectors,
    m: effective.maskLocalPaths,
    n: effective.ner,
    mq: effective.maskQuasiIdentifiers,
    ne: effective.nerEngine,
    a: effective.aliases,
  });

  return { ...effective, active, policyFingerprint };
}

// Precompiled detection patterns
const PEM_KEY_RE =
  /-----BEGIN (?:RSA |EC |OPENSSH |DSA |PGP |ENCRYPTED )?PRIVATE KEY-----[\s\S]{32,}?-----END (?:RSA |EC |OPENSSH |DSA |PGP |ENCRYPTED )?PRIVATE KEY-----/g;

const KNOWN_TOKEN_RE =
  /\b(?:sk-proj-[A-Za-z0-9_-]{20,}|sk-svcacct-[A-Za-z0-9_-]{20,}|sk-ant-[A-Za-z0-9_-]{20,}|sk-or-v1-[a-f0-9]{48,}|sk-(?:live|test)-[A-Za-z0-9]{20,}|(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{24,}|AIza[0-9A-Za-z_-]{35}|AQ\.[0-9A-Za-z_-]{24,}|gh[pousr]_[A-Za-z0-9]{24,}|github_pat_[A-Za-z0-9_]{28,}|(?:AKIA|ASIA)[0-9A-Z]{16}|xox[baprs]-[0-9A-Za-z-]{16,}|gsk_[A-Za-z0-9]{28,}|hf_[A-Za-z0-9]{28,}|npm_[A-Za-z0-9]{28,}|pypi-[A-Za-z0-9_-]{32,}|sbp_[a-f0-9]{32,}|tvly-[A-Za-z0-9_-]{20,}|SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{20,}|eyJ[A-Za-z0-9_-]{12,}\.eyJ[A-Za-z0-9_-]{12,}\.[A-Za-z0-9_-]{12,})\b/g;

const DB_URI_SECRET_RE =
  /\b(?:postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|redis|rediss|amqp|amqps):\/\/[^:\s/@"']+:([^@\s/"']{4,})@[^\s"']+/gi;

const CONTEXT_SECRET_RE =
  /(?:\b|[A-Za-z0-9]+[_-])(?:password|passwd|pwd|secret|api[_-]?key|access[_-]?token|auth[_-]?token|refresh[_-]?token|client[_-]?secret|private[_-]?key|signing[_-]?key|presented[_-]?key)\b\s*[:=]\s*(?:"([^"\r\n]{10,128})"|'([^'\r\n]{10,128})'|([^\s"',;}\]\r\n]{10,128}))/gi;

const EMAIL_RE = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,18}\b/g;
const CARD_RE = /(?<!\d)(?:\d[ -]?){13,18}\d(?!\d)/g;
const IBAN_RE = /\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b/g;
const SSN_RE = /\b\d{3}-\d{2}-\d{4}\b/g;
const IPV4_RE = /(?<![\d.vV])(?:\d{1,3}\.){3}\d{1,3}(?!\.\d|\d)/g;
const MAC_ADDR_RE = /\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b/g;
const IPV6_RE =
  /\b(?:(?:[0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}|(?:[0-9A-Fa-f]{1,4}:){1,6}:[0-9A-Fa-f]{1,4}|[0-9A-Fa-f]{1,4}::(?:[0-9A-Fa-f]{1,4}:){0,5}[0-9A-Fa-f]{1,4})\b/g;
const PHONE_RE =
  /(?:(?<=\s|^|[("':])(\+\d{1,3}[\s.-]?(?:\(0?\d{1,4}\)[\s.-]?)?\d{1,4}(?:[\s.-]?\d{2,4}){2,4}(?:\s*(?:ext\.?|x)\s*\d{1,6})?)(?=\s|$|[)"',;.]|\b)|\b((?:1[\s.-])?\([2-9]\d{2}\)\s*\d{3}[\s.-]\d{4}(?:\s*(?:ext\.?|x)\s*\d{1,6})?|\b[2-9]\d{2}[\s.-]\d{3}[\s.-]\d{4}(?:\s*(?:ext\.?|x)\s*\d{1,6})?)\b)/gi;
const CASE_DOCKET_RE =
  /(?:\b(?:applications?|cases?|dockets?|files?|claims?|affaires?|requêtes?|beschwerden?)\s+(?:nos?\.?|n°|nr\.?)\s*|\(\s*(?:nos?\.?|n°|nr\.?)\s*)(\d{3,7}\/\d{2,4}(?:\s*(?:,|and|et|und)\s*\d{3,7}\/\d{2,4})*)/gi;

const SYSTEM_USER = (() => {
  try {
    return os.userInfo().username || "";
  } catch {
    return "";
  }
})();

const LOCAL_PATH_RE = (() => {
  const escaped = SYSTEM_USER
    ? SYSTEM_USER.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
    : "[A-Za-z0-9._-]+";
  return new RegExp(`\\/(?:Users|home)\\/${escaped}(?=\\/|\\b)`, "g");
})();

function resolveNonOverlapping(spans, text = "") {
  if (spans.length <= 1) return spans;
  const sorted = [...spans].sort((a, b) => {
    if (a.start !== b.start) return a.start - b.start;
    if (b.end !== a.end) return b.end - a.end;
    return (PRIORITY[b.category] || 10) - (PRIORITY[a.category] || 10);
  });

  const merged = [];
  for (const cand of sorted) {
    if (merged.length === 0) {
      merged.push({ ...cand });
      continue;
    }
    const cur = merged[merged.length - 1];
    if (cand.start >= cur.end) {
      merged.push({ ...cand });
      continue;
    }

    // Overlapping spans: preserve `block` policy and higher-priority category while taking same-line union so no character of an identifier leaks
    const curPrio = PRIORITY[cur.category] || 10;
    const candPrio = PRIORITY[cand.category] || 10;
    if (cand.action === "block") cur.action = "block";
    if (candPrio > curPrio) {
      cur.category = cand.category;
      if (cand.fixedAlias) cur.fixedAlias = cand.fixedAlias;
    }
    if (cand.end > cur.end && cur.category !== "alias" && cand.category !== "alias") {
      const unionSlice = text ? text.slice(cur.start, cand.end) : "";
      if (!unionSlice.includes("\n")) {
        cur.end = cand.end;
        if (text) cur.raw = unionSlice;
      }
    }
  }
  return merged;
}

export async function scanSensitiveSpans(text, effectivePolicy) {
  if (!text || typeof text !== "string" || !effectivePolicy?.active) return [];
  const spans = [];
  const det = effectivePolicy.detectors || {};

  // 1. Custom Aliases
  const aliasEntries = Object.entries(effectivePolicy.aliases || {}).sort(
    (a, b) => b[0].length - a[0].length
  );
  for (const [realTerm, safeAlias] of aliasEntries) {
    if (!realTerm || !safeAlias) continue;
    const escaped = realTerm.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const re = new RegExp(escaped, "gi");
    let m;
    while ((m = re.exec(text)) !== null) {
      spans.push({
        category: "alias",
        action: "redact",
        start: m.index,
        end: m.index + m[0].length,
        raw: m[0],
        fixedAlias: safeAlias,
      });
    }
  }

  // 2. Local macOS Paths
  if (effectivePolicy.maskLocalPaths) {
    LOCAL_PATH_RE.lastIndex = 0;
    let m;
    while ((m = LOCAL_PATH_RE.exec(text)) !== null) {
      if (m[0].startsWith("/Users/user_")) continue;
      spans.push({
        category: "path",
        action: "redact",
        start: m.index,
        end: m.index + m[0].length,
        raw: m[0],
      });
    }
  }

  // 3. Secrets & Credentials
  if (det.secrets && det.secrets !== "off") {
    const action = det.secrets;

    PEM_KEY_RE.lastIndex = 0;
    let m;
    while ((m = PEM_KEY_RE.exec(text)) !== null) {
      spans.push({ category: "secret", action, start: m.index, end: m.index + m[0].length, raw: m[0] });
    }

    KNOWN_TOKEN_RE.lastIndex = 0;
    while ((m = KNOWN_TOKEN_RE.exec(text)) !== null) {
      if (m[0].startsWith("llmp_")) continue;
      spans.push({ category: "secret", action, start: m.index, end: m.index + m[0].length, raw: m[0] });
    }

    DB_URI_SECRET_RE.lastIndex = 0;
    while ((m = DB_URI_SECRET_RE.exec(text)) !== null) {
      const pwd = m[1];
      if (pwd && !isLikelyPlaceholder(pwd) && pwd.length >= 4) {
        spans.push({ category: "secret", action, start: m.index, end: m.index + m[0].length, raw: m[0] });
      }
    }

    CONTEXT_SECRET_RE.lastIndex = 0;
    while ((m = CONTEXT_SECRET_RE.exec(text)) !== null) {
      const val = m[1] || m[2] || m[3] || "";
      if (!val || PURE_HEX_RE.test(val) || isLikelyPlaceholder(val)) continue;
      const minEntropy = val.length <= 18 ? 3.15 : 3.45;
      if (shannonEntropy(val) >= minEntropy) {
        const valOffset = m[0].lastIndexOf(val);
        const start = m.index + (valOffset >= 0 ? valOffset : 0);
        spans.push({ category: "secret", action, start, end: start + val.length, raw: val });
      }
    }
  }

  // 4. Emails
  if (det.emails && det.emails !== "off") {
    EMAIL_RE.lastIndex = 0;
    let m;
    while ((m = EMAIL_RE.exec(text)) !== null) {
      const candidate = m[0];
      const lower = candidate.toLowerCase();
      if (lower.endsWith("@anon.local") || lower.endsWith("@example.test")) continue;
      if (/@\d+\.\d+/.test(candidate)) continue;
      spans.push({
        category: "email",
        action: det.emails,
        start: m.index,
        end: m.index + candidate.length,
        raw: candidate,
      });
    }
  }

  // 5. IBANs (ISO 13616 + Mod-97-10)
  if (det.ibans && det.ibans !== "off") {
    IBAN_RE.lastIndex = 0;
    let m;
    while ((m = IBAN_RE.exec(text)) !== null) {
      if (ibanValid(m[0])) {
        spans.push({ category: "iban", action: det.ibans, start: m.index, end: m.index + m[0].length, raw: m[0] });
      }
    }
  }

  // 6. Payment Cards (Luhn + IIN)
  if (det.creditCards && det.creditCards !== "off") {
    CARD_RE.lastIndex = 0;
    let m;
    while ((m = CARD_RE.exec(text)) !== null) {
      if (luhnValid(m[0].replace(/\D/g, ""))) {
        spans.push({
          category: "creditCard",
          action: det.creditCards,
          start: m.index,
          end: m.index + m[0].length,
          raw: m[0],
        });
      }
    }
  }

  // 7. US SSNs
  if (det.ssns && det.ssns !== "off") {
    SSN_RE.lastIndex = 0;
    let m;
    while ((m = SSN_RE.exec(text)) !== null) {
      if (ssnValid(m[0])) {
        spans.push({ category: "ssn", action: det.ssns, start: m.index, end: m.index + m[0].length, raw: m[0] });
      }
    }
  }

  // 8. Phone Numbers
  if (det.phones && det.phones !== "off") {
    PHONE_RE.lastIndex = 0;
    let m;
    while ((m = PHONE_RE.exec(text)) !== null) {
      const candidate = (m[1] || m[2] || "").trim();
      if (!candidate || candidate.startsWith("+1000000")) continue;
      const digits = candidate.replace(/\D/g, "");
      if (digits.length < 8 || digits.length > 15) continue;
      const start = m.index + m[0].indexOf(candidate);
      spans.push({ category: "phone", action: det.phones, start, end: start + candidate.length, raw: candidate });
    }
  }

  // 9. Network Identifiers (IPv4, IPv6, MAC Addresses) & Numbered Case/Docket IDs
  if (det.ips && det.ips !== "off") {
    IPV4_RE.lastIndex = 0;
    let m;
    while ((m = IPV4_RE.exec(text)) !== null) {
      if (ipv4Valid(m[0])) {
        spans.push({ category: "ip", action: det.ips, start: m.index, end: m.index + m[0].length, raw: m[0] });
      }
    }
    MAC_ADDR_RE.lastIndex = 0;
    while ((m = MAC_ADDR_RE.exec(text)) !== null) {
      spans.push({ category: "network_id", action: det.ips, start: m.index, end: m.index + m[0].length, raw: m[0] });
    }
    IPV6_RE.lastIndex = 0;
    while ((m = IPV6_RE.exec(text)) !== null) {
      spans.push({ category: "network_id", action: det.ips, start: m.index, end: m.index + m[0].length, raw: m[0] });
    }
  }

  // Numbered legal/administrative case & application references (e.g. `application no. 12345/06`, `(no. 48291/99)`)
  if (effectivePolicy.mode !== "off") {
    CASE_DOCKET_RE.lastIndex = 0;
    let m;
    while ((m = CASE_DOCKET_RE.exec(text)) !== null) {
      const group = m[1];
      if (!group) continue;
      const groupOffset = m.index + m[0].lastIndexOf(group);
      const idRe = /\d{3,7}\/\d{2,4}/g;
      let sub;
      while ((sub = idRe.exec(group)) !== null) {
        const s = groupOffset + sub.index;
        spans.push({
          category: "record_id",
          action: "redact",
          start: s,
          end: s + sub[0].length,
          raw: sub[0],
        });
      }
    }
  }

  // 10. Optional On-Device Neural Engine (CoreML) or Apple NaturalLanguage NER
  if (effectivePolicy.ner) {
    const nerSpans = await detectAppleNerSpans(text, {
      engine: effectivePolicy.nerEngine || "auto",
      includeQuasi: Boolean(effectivePolicy.maskQuasiIdentifiers),
    });
    for (const s of nerSpans) {
      if (s.start >= 0 && s.end <= text.length && s.end > s.start) {
        const raw = text.slice(s.start, s.end);
        if (/^(?:Person|Org|Address|Location|Contact)_\d+$/.test(raw)) continue;
        if (
          /^\[(?:PERSON|ORG|ADDR|LOC|CONTACT|CARD|SSN|GOV_ID|FIN|NET_ID|REC_ID|DOB|DATE|AGE|DEMO|PII|REDACTED_SECRET)_\d+\]$/.test(
            raw
          )
        ) {
          continue;
        }
        spans.push({ category: s.category, action: "redact", start: s.start, end: s.end, raw });
      }
    }
  }

  return resolveNonOverlapping(spans, text);
}
