# Local LLM Proxy

Minimal local LLM proxy for macOS. Keep real provider keys in **macOS Keychain**, hand local tools scoped **virtual tokens** with **quotas**, track **tokens & cost**, and optionally tunnel traffic through an **outbound IP proxy**.

[![Version: 0.1.0](https://img.shields.io/badge/Version-0.1.0-18181b.svg)](./package.json)
[![License: MIT](https://img.shields.io/badge/License-MIT-09090b.svg)](./LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-18181b.svg)](#macos-app)
[![Node.js >= 22](https://img.shields.io/badge/Node.js-%3E%3D22-16a34a.svg)](https://nodejs.org)
[![Dependencies: 0](https://img.shields.io/badge/Dependencies-0-18181b.svg)](./package.json)

---

## Features

- **macOS Keychain secrets** — Real OpenAI, Claude, Gemini, and custom provider keys live in Keychain (`local-llm-proxy`), never in `.env` files or on disk.
- **Built-in + custom providers** — Add any OpenAI- or Anthropic-compatible endpoint (OpenRouter, Groq, DeepSeek, xAI, Mistral, Together, Ollama, vLLM, or private gateways) with one click or command.
- **Scoped virtual tokens (`llmp_...`)** — Mint tokens per app or agent, restrict allowed providers, set request/token quotas (`429` when exceeded), and pause or revoke anytime.
- **One unified local endpoint (`127.0.0.1:8787`)** — Works simultaneously as an OpenAI-compatible `/v1` gateway across all configured providers *and* with native Gemini (`/v1beta/*`) and Claude (`/v1/messages`) SDKs. Reasoning/thinking parameters and SSE streams pass straight through.
- **Token & USD cost tracking** — Live requests, tokens, and estimated USD spend in total, per provider, per virtual key, and per request.
- **Provider model inspector** — Browse, filter, and copy model IDs and context windows per provider from the CLI or macOS app.
- **Outbound IP proxy** — Optional HTTP `CONNECT`, HTTPS, or `SOCKS5` upstream tunnel (credentials stored in Keychain) with exit-IP verification.
- **Zero bloat** — Zero npm dependencies; native SwiftUI/AppKit macOS menu bar & Settings app (~200 KB) + `llmp` CLI. No web dashboard.

---

## Quickstart

Requires **macOS 14+** and **Node.js >= 22**.

### Option A — Homebrew Cask (Installs both `LocalLLMProxy.app` & `llmp` CLI)

```bash
brew tap markushaug/local-llm-proxy https://github.com/markushaug/local-llm-proxy
brew install --cask local-llm-proxy
```

Then open **Local LLM Proxy** from `/Applications` / Spotlight — or run from your terminal:

```bash
llmp provider add gemini
llmp start
llmp key mint local --providers gemini --copy
llmp panel
```

### Option B — Direct `.app` Download
Download **`LocalLLMProxy-v0.1.0-macos-arm64.zip`** from [Releases](https://github.com/markushaug/local-llm-proxy/releases) and move `LocalLLMProxy.app` to `/Applications`.

### Option C — From Source

```bash
git clone https://github.com/markushaug/local-llm-proxy.git
cd local-llm-proxy
npm link
npm run build:macos
llmp panel
```

---

## Routing & SDK Usage

Point any client at **`http://127.0.0.1:8787/v1`** (OpenAI-compatible) or **`http://127.0.0.1:8787`** (native Gemini & Claude) using your virtual token:

```bash
# Unified OpenAI-compatible /v1 (routes automatically by model across Gemini, Claude, OpenAI)
curl http://127.0.0.1:8787/v1/models \
  -H "Authorization: Bearer llmp_YOUR_TOKEN"

curl http://127.0.0.1:8787/v1/chat/completions \
  -H "Authorization: Bearer llmp_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model":"gemini-2.5-flash","messages":[{"role":"user","content":"Hello"}]}'

# Native Gemini API
curl "http://127.0.0.1:8787/v1beta/models?pageSize=100" \
  -H "x-goog-api-key: llmp_YOUR_TOKEN"

# Native Claude (Anthropic) API
curl http://127.0.0.1:8787/v1/messages \
  -H "x-api-key: llmp_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model":"claude-sonnet-4-6","max_tokens":64,"messages":[{"role":"user","content":"Hello"}]}'
```

---

## CLI Reference

| Command | Description |
| :--- | :--- |
| `llmp` | Overview of proxy status, Keychain providers, keys, quotas, and USD cost |
| `llmp start` / `stop` / `restart` | Manage the background proxy daemon (`--fg` for foreground) |
| `llmp monitor` / `llmp monitor -v` | Stream live traffic (simple single-line or `-v` verbose trace) |
| `llmp panel` / `llmp app` | Open the macOS Settings window or launch the menu bar extra |
| `llmp login [on\|off]` | Enable or disable Start at Login |
| `llmp provider add <id> [flags]` | Save built-in (`gemini`, `claude`, `openai`), preset (`openrouter`, `groq`, `deepseek`, `xai`, `mistral`, `ollama`), or custom (`--base-url <url> --name <label>`) provider to Keychain |
| `llmp provider test [id]` | Test upstream connectivity for configured Keychain keys |
| `llmp provider remove <id>` | Delete a provider key (and custom provider entry) from Keychain |
| `llmp models [provider] [--filter <q>]` | Inspect available models and context limits per provider |
| `llmp key mint <name> [flags]` | Mint virtual key (`--providers`, `--max-requests`, `--max-tokens`, `--copy`) |
| `llmp key quota <name> [flags]` | Update `--max-requests`, `--max-tokens` (`none` to clear), or `--reset` |
| `llmp key revoke` / `restore` / `delete` | Pause, re-enable, or delete a virtual key |
| `llmp proxy set <url> [--paste]` | Tunnel upstream requests via `http://`, `https://`, or `socks5://` IP proxy |
| `llmp proxy test` / `on` / `off` / `remove` | Verify exit IP, pause/resume tunneling, or remove proxy from Keychain |

---

## macOS App

Build from source anytime with Swift (`swiftc`, no Xcode project required):

```bash
npm run build:macos
llmp panel
```

- **Menu Bar Popover** — One-click `Start`/`Stop`, copyable `127.0.0.1:8787/v1` pill, live request/token/cost totals, active providers & tunnel status, and per-key usage.
- **Settings Window (`⌘,`)** — Fixed-size native `NSToolbar` window with four panes (`⌘1` **Keys**, `⌘2` **Providers**, `⌘3` **Log**, `⌘4` **About**).

---

## Security

- Binds strictly to `127.0.0.1` and rejects non-local `Host` headers.
- Upstream provider keys and outbound proxy credentials are stored only in **macOS Keychain** (`service: local-llm-proxy`).
- Virtual tokens are stored as **SHA-256 hashes** in `~/.local-llm-proxy/state.json` (`0600`).
- Local IPC (`/_llmp/*`) is authenticated via `~/.local-llm-proxy/admin.token` (`0600`).

See [`SECURITY.md`](./SECURITY.md) for details.

---

## Development & Release Packaging

```bash
npm test                  # Run offline test suite
npm run build:macos       # Build macos/LocalLLMProxy.app
npm run release:package   # Build dist/*.zip, dist/*.tgz, and dist/SHA256SUMS.txt
```

---

## License

[MIT](./LICENSE) © 2026 **Markus Haug** — [haugmarkus.com](https://haugmarkus.com) · [@markushaug_](https://x.com/markushaug_)
