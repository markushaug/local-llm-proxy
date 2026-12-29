# Changelog

All notable changes to this project are documented in this file.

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
