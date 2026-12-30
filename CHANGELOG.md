# Changelog

All notable changes to this project are documented in this file.

## [0.3.0] - 2026-12-30

### Added
- **Apple Neural Engine CoreML PII Classifier (`macos/PrivacyNER/`)** — Optional 1-click on-device FP16 multilingual token classifier (`llmp privacy download` or **Privacy → Multilingual AI…**) running natively in compiled Swift on the Apple Neural Engine (`~2.5 ms`, zero Python/Docker/ONNX Runtime) with pure-Swift SentencePiece Unigram Viterbi tokenization, Marginalized BIO Bayes decoding, and neural-prior-guarded document coreference across 7+ languages.
- **Redesigned macOS `Privacy` pane** — Single-line uncluttered layout with `(i)` technical popovers on every setting, per-category **Personal & Financial Data** drill-down sheet, dedicated **On-Device Multilingual AI** sheet with live progress bar, **Word Replacements** manager, and **Test Shield** sheet.
- **Expanded deterministic detectors & recursive tool-JSON AST scrubber** — Added recursive JSON argument parsing for nested `tool_calls`, IPv6 & MAC address detection, expanded NANP/international phone formats, formal case/docket reference grammar, and prefixed `.env`/log secret matching.
- **Modular codebase refactor** — Split monolithic Swift and Node modules into focused, single-responsibility files (`macos/PrivacyNER/*`, `macos/Sources/*`, `src/proxy-*.mjs`, `src/cli-ui.mjs`, `src/neural-model.mjs`).

## [0.2.1] - 2026-12-29

### Changed
- **Bundle & LaunchAgent identifier:** Migrated macOS `CFBundleIdentifier` and LaunchAgent label to reverse-DNS `com.haugmarkus.local-llm-proxy` (with automatic cleanup of legacy `local.llmp.companion.plist`).

## [0.2.0] - 2026-12-29

### Added
- **Local Privacy & Secret Shield (`src/privacy/`)** — Sub-millisecond on-device detection (`~0.10ms` Standard, `~1.5ms` warm Strict with Apple `NaturalLanguage` `PrivacyNER`) blocking leaked API/PEM/DB secrets (`400`) and masking emails, Luhn credit cards, Mod-97 IBANs, `/Users/<you>/...` paths, names, and custom aliases across prompts *and* `tools` JSON Schema descriptions, with reversible holdback SSE streaming rehydration.
- **Zero-trust outbound wire & EXIF scrubbing** — Raw `node:https` / `node:http` socket transport (`createDirectFetch`) with strict HTTP header allowlisting (eliminating `x-stainless-*`, `x-opencode-*`, `client-id`, `session-id`, `traceparent`, `user-agent`, `x-title`, `referer`, and Undici runtime headers), JSON body `user`/`metadata` removal, HMAC-salted `prompt_cache_key` anonymization, zero-retention flags (`store: false` / `data_collection: "deny"`), and lossless Base64 PNG & JPEG EXIF/XMP/comment stripping.
- **Sign in with ChatGPT (Plus / Pro OAuth)** — Official PKCE browser OAuth flow and `~/.codex/auth.json` import stored in macOS Keychain with automatic `/v1/chat/completions` ↔ Responses API translation.
- **300+ providers via `models.dev` & native SVG logos** — Searchable provider catalog (including Kilo Gateway, OpenRouter, OpenCode, Groq, DeepSeek, Ollama, and enterprise/custom endpoints) with cached monochrome template logos adapting to Light & Dark Mode.
- **Timed RAM-only Deep Inspect & log controls** — Auto-expiring (5 / 15 / 30 min) RAM-only inspection of masked items, incoming vs. outbound HTTP headers, and full uncropped JSON payloads (never written to disk), per-entry disk log deletion, browsable log filters, and floating macOS Shield HUD notifications.
- **Two-way `~/.local-llm-proxy/config.yaml` sync** — Declarative privacy policies, custom aliases, and per-provider overrides.

## [0.1.0] - 2026-12-29

### Added
- **Local-only LLM proxy (`127.0.0.1:8787`)** with zero npm runtime dependencies.
- **macOS Keychain secret storage** (`service: local-llm-proxy`) for OpenAI, Claude (Anthropic), Gemini (Google), custom OpenAI/Anthropic-compatible providers (OpenRouter, Groq, DeepSeek, xAI, Mistral, Ollama, custom gateways), and outbound proxy credentials.
- **Virtual API tokens (`llmp_...`)** stored only as SHA-256 hashes with provider scoping, instant revocation, and per-key request & token quotas (`429` enforcement).
- **Unified single-port routing** across `/v1/*` (OpenAI SDK compatible across Gemini, Claude, and OpenAI) as well as native `/v1beta/*` (Gemini) and `/v1/messages` (Claude) endpoints, including full SSE streaming and reasoning/thinking effort pass-through.
- **Cost & usage tracking** in USD across total traffic, per provider, per virtual key, and per request.
- **Model inspector** per configured provider (`llmp models` and native macOS **Models** sheet).
- **Outbound IP proxy tunneling** over HTTP `CONNECT`, HTTPS, and `SOCKS5` (with remote DNS resolution and exit-IP verification).
- **Live request monitor** (`llmp monitor` simple stream and `llmp monitor -v` verbose inspector).
- **Native macOS companion (`LocalLLMProxy.app`)** built with AppKit & SwiftUI — menu bar extra, native preference-toolbar Settings window (`Keys`, `Providers`, `Log`, `About`), and `Start at Login`.
