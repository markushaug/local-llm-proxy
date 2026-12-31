<p align="center">
  <img src="docs/logo.png" alt="Local LLM Proxy" width="80" height="80">
</p>

<h1 align="center">Local LLM Proxy</h1>

<p align="center">
  <strong>Use any AI tool on your Mac — without handing out real API keys or leaking private data.</strong>
</p>

<p align="center">
  <a href="https://github.com/markushaug/local-llm-proxy/releases/latest"><img src="https://img.shields.io/github/v/release/markushaug/local-llm-proxy?label=Download%20for%20Mac&style=flat-square" alt="Download for Mac"></a>
  <a href="https://github.com/markushaug/local-llm-proxy/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/markushaug/local-llm-proxy/ci.yml?branch=main&style=flat-square&label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?style=flat-square&logo=apple" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License"></a>
</p>

Every AI coding agent and desktop app asks for your raw API keys — scattering live billing credentials across `.env` files while quietly sending the emails, client names, file paths, device details, and screenshot GPS tags it touches straight to cloud servers.

**Local LLM Proxy** sits on your Mac between your apps and 300+ AI providers. Your real keys stay locked in **macOS Keychain**, accidental secret leaks are stopped before leaving your Mac, and personal data is swapped with placeholders on the way out and put back into the reply.

<p align="center">
  <img src="docs/hero.png" alt="Local LLM Proxy for macOS" width="940">
</p>

---

## How It Works

```text
Your app sends:          Email the Acme quote to sarah@acme.com
The AI provider sees:    Email the ProjectAtlas quote to <EMAIL_1>
Your app gets back:      Here is the Acme quote for sarah@acme.com.
```

- **Keys stay in macOS Keychain:** Connect ChatGPT (Plus/Pro), Claude, Gemini, OpenAI, OpenRouter, Ollama, or 300+ providers once. Give each app its own revocable `llmp_...` key with spending or request limits.
- **Personal data stays on your Mac:** Emails, names, addresses, IBANs, payment cards, `/Users/...` folder paths, and custom client words are masked before leaving your Mac and restored in streamed replies. Leaked `.env` secrets are blocked automatically.
- **Hidden app & photo tracking removed:** Strips silent device, project, and session headers that AI SDKs attach in the background, plus GPS/EXIF location data inside uploaded screenshots and photos.
- **1.9 MB native Mac app:** Runs natively in your menu bar and on Apple Silicon's Neural Engine — no Docker containers, no Python environments, no 3 GB background servers.

---

## Outperforms Heavy Privacy Proxies

Because detection runs natively in compiled Swift on your Mac's **Apple Neural Engine** combined with mathematical checksum validators, Local LLM Proxy catches more personal data in **2.5 ms** than multi-gigabyte Python and Docker privacy gateways:

<p align="center">
  <a href="https://github.com/markushaug/llm-privacy-bench">
    <img src="docs/benchmark.svg" alt="Local LLM Proxy Benchmark — 95.9% Direct PII Masked at 2.5 ms on Apple Neural Engine, 98.9% on Unseen Real Court Text, 0/10 Coding-Agent Wire Leaks" width="920">
  </a>
</p>

Full first-party evaluation across 16 local systems, 7 public datasets (`1,407` documents in 7 languages), `1,272` agent requests, and reproduction scripts: [**`markushaug/llm-privacy-bench`**](https://github.com/markushaug/llm-privacy-bench).

---

## Quick Start

```bash
brew tap markushaug/local-llm-proxy https://github.com/markushaug/local-llm-proxy
brew install --cask local-llm-proxy
```

1. Open **Local LLM Proxy** in your menu bar, connect a provider, and click **New Key**.
2. Point Claude Code, Codex, OpenCode, Cursor, or any SDK to `http://127.0.0.1:8787/v1` (or `http://127.0.0.1:8787` for Anthropic SDKs) using your `llmp_...` key.

<details>
<summary>Direct download, terminal-only setup &amp; build from source</summary>

<br>

**Direct `.zip` download** (macOS 14+, Node.js 22+)  
Download `LocalLLMProxy-v*-macos-arm64.zip` from [Releases](https://github.com/markushaug/local-llm-proxy/releases/latest) and move `LocalLLMProxy.app` to `/Applications`.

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
| `llmp privacy <off\|standard\|strict>` | Switch shield level, test text (`llmp privacy test "..."`), or enable Neural Engine (`llmp privacy download`) |

<details>
<summary>Declarative YAML config &amp; IP proxy (<code>~/.local-llm-proxy/config.yaml</code>)</summary>

<br>

Settings sync two-way with `~/.local-llm-proxy/config.yaml` (secrets stay in macOS Keychain). Outbound `http://` or `socks5://` IP proxy tunneling can be enabled in the **Privacy** tab or via `llmp proxy set <url>`.

```yaml
version: 1
privacy:
  mode: standard              # off | standard | strict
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
