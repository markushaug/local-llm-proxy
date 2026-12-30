<p align="center">
  <img src="docs/logo.png" alt="Local LLM Proxy" width="80" height="80">
</p>

<h1 align="center">Local LLM Proxy</h1>

<p align="center">
  <strong>Keep your AI API keys in macOS Keychain — and your private data on your Mac.</strong><br>
  One menu bar app for Claude, ChatGPT, Gemini, and 300+ AI providers. Stops secret leaks, masks personal data before it leaves your Mac, and puts it back into the reply.
</p>

<p align="center">
  <a href="https://github.com/markushaug/local-llm-proxy/releases/latest"><img src="https://img.shields.io/github/v/release/markushaug/local-llm-proxy?label=Download%20for%20Mac&style=flat-square" alt="Download for Mac"></a>
  <a href="https://github.com/markushaug/local-llm-proxy/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/markushaug/local-llm-proxy/ci.yml?branch=main&style=flat-square&label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?style=flat-square&logo=apple" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <img src="docs/hero.png" alt="Local LLM Proxy for macOS" width="900">
</p>

---

## Why

```text
Your app sends:          Email the Acme quote to jane@acme.example
The AI provider sees:    Email the ProjectAtlas quote to <EMAIL_1>
Your app gets back:      Here is the Acme quote for jane@acme.example.
```

- **Keys stay in macOS Keychain:** Connect ChatGPT (Plus/Pro), Claude, Gemini, OpenAI, OpenRouter, Ollama, or 300+ providers once. Give apps disposable `llmp_...` keys with spending or request limits.
- **Private data stays local:** Emails, names, cards, IBANs, local `/Users/...` paths, and custom client names are masked on the way out and restored in streamed replies. Accidental `.env` secrets are blocked before leaving your Mac.
- **No silent tracking:** Strips hidden device, project, session, and screenshot GPS metadata that coding tools attach in the background.
- **Native & lightweight:** 1.9 MB signed Mac app — optional 1-click **Apple Neural Engine (CoreML)** upgrade for multilingual name, address &amp; ID detection in ~2.5 ms (no Docker, no Python).

---

## Quick Start

```bash
brew tap markushaug/local-llm-proxy https://github.com/markushaug/local-llm-proxy
brew install --cask local-llm-proxy
```

1. Open **Local LLM Proxy** in your menu bar, connect a provider, and click **New Key**.
2. Point Claude Code, Codex, OpenCode, Cursor, or any SDK to `http://127.0.0.1:8787/v1` (or `http://127.0.0.1:8787` for Anthropic SDKs) with your `llmp_...` key.

<details>
<summary>Direct download, terminal-only setup &amp; build from source</summary>

<br>

**Direct `.zip` download** (macOS 14+, Node.js 22+)  
Grab `LocalLLMProxy-v*-macos-arm64.zip` from [Releases](https://github.com/markushaug/local-llm-proxy/releases/latest) and move `LocalLLMProxy.app` to `/Applications`.

**Terminal-only quick start**
```bash
llmp provider add gemini --paste     # or: llmp provider login chatgpt
llmp start
llmp key mint agent --copy
```

**Build from source**
```bash
git clone https://github.com/markushaug/local-llm-proxy.git && cd local-llm-proxy
npm test && npm run build:macos
open macos/LocalLLMProxy.app
```

</details>

---

## CLI Essentials

| Command | What it does |
|---|---|
| `llmp` | Status, Keychain providers, virtual keys, shield &amp; spend |
| `llmp panel` | Open the macOS Settings window |
| `llmp monitor` | Watch live requests in terminal (`-v` for details) |
| `llmp provider login chatgpt` | Sign in with ChatGPT Plus / Pro |
| `llmp provider add <id> [--paste]` | Connect `gemini`, `claude`, `openai`, `openrouter`, `ollama`, or 300+ (`llmp provider catalog`) |
| `llmp key mint <name> [--copy]` | Create a scoped virtual key (`--providers`, `--max-requests`, `--max-tokens`) |
| `llmp privacy <off\|standard\|strict>` | Switch shield level, test text (`llmp privacy test "..."`), or enable CoreML ANE (`llmp privacy download`) |

<details>
<summary>Declarative YAML config &amp; IP proxy (<code>~/.local-llm-proxy/config.yaml</code>)</summary>

<br>

Settings sync two-way with `~/.local-llm-proxy/config.yaml` (secrets stay in macOS Keychain). Outbound `http://` or `socks5://` IP proxy tunneling can be enabled in the **Privacy** tab or via `llmp proxy set <url>`.

```yaml
version: 1
privacy:
  mode: standard              # off | standard | strict (Apple Neural Engine / NaturalLanguage)
  rehydrate: true             # restore masked values in streamed replies
  maskLocalPaths: true        # /Users/<you>/... -> /Users/anon/...
  stripClientHeaders: true    # strip SDK tracking headers, metadata & image EXIF
  forceZeroRetention: true    # request zero data retention where supported
  detectors:
    secrets: block            # off | redact | block
    emails: redact
    ibans: redact
    creditCards: redact
  aliases:
    Acme: ProjectAtlas
```

</details>

---

## License

[MIT](./LICENSE) © **Markus Haug** — [haugmarkus.com](https://haugmarkus.com) · [@markushaug_](https://x.com/markushaug_)
