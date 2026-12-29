<p align="center">
  <img src="docs/logo.png" alt="Local LLM Proxy logo" width="84" height="84">
</p>

<h1 align="center">Local LLM Proxy</h1>

<p align="center">
  <strong>Keep your real AI credentials in macOS Keychain — and your private data, telemetry &amp; fingerprints off cloud logs.</strong><br>
  One zero-dependency local gateway for OpenAI, ChatGPT Plus/Pro, Claude, Gemini, and 300+ providers with scoped virtual tokens, quotas, live cost tracking, zero-trust header scrubbing, and sub-millisecond PII &amp; secret masking. Free, open source, and 100% on your Mac.
</p>

<p align="center">
  <a href="https://github.com/markushaug/local-llm-proxy/releases/latest">
    <img src="https://img.shields.io/github/v/release/markushaug/local-llm-proxy?label=Download%20for%20Mac&style=flat-square" alt="Download for Mac">
  </a>
  <a href="https://github.com/markushaug/local-llm-proxy/actions/workflows/ci.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/markushaug/local-llm-proxy/ci.yml?branch=main&style=flat-square&label=CI" alt="CI">
  </a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-black?style=flat-square&logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Privacy-100%25%20On--Device-10b981?style=flat-square" alt="100% On-Device">
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License">
  </a>
</p>

<p align="center">
  <img src="docs/hero.png" alt="Local LLM Proxy macOS Settings window and menu bar popover showing Local Privacy Shield, virtual key quotas, and live cost tracking" width="920">
</p>

---

## Why Local LLM Proxy?

Coding agents, SDKs, and local tools ask for raw `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, and `GEMINI_API_KEY` values — scattering live billing credentials across `.env` files while silently attaching project folder names, session IDs, OS/CPU fingerprints, W3C trace headers, image EXIF GPS tags, and unredacted PII to every request.

**Local LLM Proxy (`llmp`)** sits quietly on `127.0.0.1:8787` between your tools and your model providers:

- **Keys & OAuth stay in macOS Keychain** — Store API keys once in Keychain (`OpenAI`, `Claude`, `Gemini`, `Kilo Gateway`, `OpenRouter`, `Groq`, `Ollama`, or **300+ providers via `models.dev`**), or **Sign in with ChatGPT (Plus / Pro)** via PKCE OAuth. Hand apps disposable `llmp_...` virtual tokens you can scope, cap, or revoke in one click.
- **Sub-millisecond PII, secret & tool-schema shield** — Blocks leaked API/PEM/DB secrets (`400` before transmission) and masks emails, Luhn cards, Mod-97 IBANs, local `/Users/…` paths (across prompts *and* `tools` JSON Schema descriptions), names (on-device Apple `NaturalLanguage`), and custom client aliases — then **rehydrates real values back into streaming SSE responses**.
- **Zero-trust wire & EXIF scrubbing** — Enforces a strict outbound HTTP header allowlist on raw `node:https` sockets (dropping `x-stainless-*`, `x-opencode-*`, `client-id`, `session-id`, `traceparent`, `user-agent`, `x-title`, and `referer`), strips body `user`/`metadata`, HMAC-anonymizes `prompt_cache_key`, requests zero-retention (`store: false` / `data_collection: "deny"`), and losslessly strips EXIF/XMP/comment chunks from Base64 PNG & JPEG images.
- **RAM-only Deep Inspect & Shield HUD** — Temporarily inspect masked items, incoming vs. outbound headers, and full sanitized JSON payloads in RAM (auto-purged on timer expiry, never written to disk), plus non-intrusive macOS Shield HUD alerts.
- **Quotas, live USD cost & IP tunnel** — Set per-key request/token limits, track live spend, and optionally tunnel upstream calls through any `HTTP`, `HTTPS`, or `SOCKS5` IP proxy with fail-closed leak protection.

---

## Install

Requires **macOS 14+** and **Node.js >= 22**.

### Homebrew Cask *(Installs `LocalLLMProxy.app` + `llmp` CLI)*

```bash
brew tap markushaug/local-llm-proxy https://github.com/markushaug/local-llm-proxy
brew install --cask local-llm-proxy
```

### Or Download Directly
Download **`LocalLLMProxy-v*-macos-arm64.zip`** from [**Releases**](https://github.com/markushaug/local-llm-proxy/releases/latest) and move **LocalLLMProxy.app** to `/Applications`.

> Signed and notarized with Apple, with verified automatic updates built in.

---

## Use It in 30 Seconds

Open **Local LLM Proxy** from your menu bar (or run `llmp panel`), connect a provider, and mint a virtual token — or from terminal:

```bash
llmp provider add gemini --paste     # or: llmp provider login chatgpt
llmp start
llmp key mint opencode --copy
```

Point any tool or SDK to **`http://127.0.0.1:8787/v1`** with your `llmp_...` token:

```bash
curl http://127.0.0.1:8787/v1/chat/completions \
  -H "Authorization: Bearer llmp_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model":"gemini-2.5-flash","messages":[{"role":"user","content":"Hello"}]}'
```

*(OpenAI `/v1/chat/completions` & `/v1/responses`, native Gemini `/v1beta/*`, native Claude `/v1/messages`, `<provider>/<model>` prefixes, and `/<provider>/*` routes all work on the same port.)*

---

## Declarative YAML Config

Settings sync two-way with `~/.local-llm-proxy/config.yaml` (secrets stay strictly in macOS Keychain):

```yaml
version: 1
privacy:
  mode: standard              # off | standard | strict
  rehydrate: true             # restore masked PII & aliases in streaming responses
  maskLocalPaths: true        # /Users/<you>/... -> /Users/markus/... (prompts + tool schemas)
  stripClientHeaders: true    # strict header allowlist + body tracking & image EXIF scrub
  forceZeroRetention: true    # inject store: false / data_collection: "deny"
  ner: false                  # on-device Apple NaturalLanguage name/address NER
  detectors:
    secrets: block            # off | redact | block
    emails: redact
    ibans: redact
    creditCards: redact
  aliases:
    AcmeBank: ProjectAtlas
  scopes:
    providers:
      ollama:
        mode: off             # local model, bypass masking
```

---

## CLI Essentials

| Command | What it does |
|---|---|
| `llmp` | Status, Keychain providers, virtual keys, quotas, shield & cost |
| `llmp panel` | Open the native macOS Settings window |
| `llmp monitor` / `llmp monitor -v` | Watch live requests (simple or `-v` verbose) |
| `llmp provider login chatgpt` | Sign in with ChatGPT Plus/Pro via PKCE OAuth (Keychain) |
| `llmp provider catalog [search]` | Browse & search 300+ providers synced from `models.dev` |
| `llmp provider add <id> [--paste]` | Save `gemini`, `claude`, `openai`, `kilo`, `openrouter`, `groq`, `ollama`, or custom `--base-url` |
| `llmp models [id]` | Inspect available models and context limits per provider |
| `llmp key mint <name> [--copy]` | Mint a virtual token (`--providers`, `--max-requests`, `--max-tokens`) |
| `llmp privacy <off\|standard\|strict>` | Switch privacy shield mode or `llmp privacy test "<text>"` |
| `llmp yaml [edit]` | View or edit `~/.local-llm-proxy/config.yaml` |
| `llmp proxy set <url>` | Tunnel upstream traffic through an `http://` or `socks5://` IP proxy |

---

## License

[MIT](./LICENSE) © 2026 **Markus Haug** — [haugmarkus.com](https://haugmarkus.com) · [@markushaug_](https://x.com/markushaug_)
