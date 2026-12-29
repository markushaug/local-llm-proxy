# Security Policy

## Architecture & Threat Model

`local-llm-proxy` is designed exclusively for **single-user, local-machine isolation** on macOS:

- **Loopback-only binding:** The proxy binds strictly to `127.0.0.1` (default port `8787`) and rejects non-local `Host` headers. Do not expose it directly to untrusted networks.
- **macOS Keychain storage:** Real upstream API keys (`gemini`, `anthropic`, `openai`) and outbound IP proxy credentials are stored in the user's macOS Keychain (`service: local-llm-proxy`) via `/usr/bin/security -i` (stdin mode so secrets never appear in process arguments).
- **Hashed virtual tokens:** Virtual tokens (`llmp_...`) are shown once at mint time; only their SHA-256 digests, masked prefixes, quotas, and usage counters are persisted in `~/.local-llm-proxy/state.json` (`0600`).
- **Authenticated local IPC:** Local management routes (`/_llmp/*`) require a timing-safe match against `~/.local-llm-proxy/admin.token` (`0600`), preventing cross-origin browser requests from mutating proxy state.
- **Zero-trust outbound scrubbing & RAM-only Deep Inspect:** Outbound requests enforce a strict HTTP header allowlist over raw `node:https` sockets, scrub body tracking fields (`user`, `metadata`, `prompt_cache_key`), sanitize `tools` schema descriptions, strip Base64 PNG/JPEG EXIF chunks losslessly, and keep temporary **Deep Inspect** traces strictly in RAM (never written to `activity.jsonl`).

## Reporting a Vulnerability

Please report security issues privately to **Markus Haug** at **mh@haugmarkus.com** rather than opening a public issue.
