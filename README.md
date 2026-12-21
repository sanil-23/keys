# Keys

**One macOS Keychain vault for your API keys — built for vibe coding and AI coding agents (Claude Code, Codex, Antigravity).**

[English](README.md) · [简体中文](docs/i18n/README.zh-CN.md) · [日本語](docs/i18n/README.ja.md) · [한국어](docs/i18n/README.ko.md) · [Español](docs/i18n/README.es.md) · [हिन्दी](docs/i18n/README.hi.md) · [Português](docs/i18n/README.pt-BR.md) · [Deutsch](docs/i18n/README.de.md) · [Français](docs/i18n/README.fr.md)

[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black.svg)](#requirements)
[![Open Issues](https://img.shields.io/github/issues/sanil-23/keys)](https://github.com/sanil-23/keys/issues/new/choose)
[![Pull Requests](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](CONTRIBUTING.md)

Stop scattering `.env` files across repositories or leaking keys globally in `~/.zshrc`. **Keys** stores secrets in your macOS login Keychain, scopes each key to specific projects (shared across Git worktrees), lets AI agents run commands via **MCP** or CLI without ever reading raw values, and cleans up stray copies from disk.

## Download and demo

Watch the [Keys explainer video](https://github.com/sanil-23/keys/releases/download/v1.0.1/keys-explainer-zoom-fast.mp4) and download the latest macOS build from the [Keys v1.0.1 release](https://github.com/sanil-23/keys/releases/tag/v1.0.1), or download the [Apple Silicon ZIP directly](https://github.com/sanil-23/keys/releases/download/v1.0.1/Keys-v1.0.1-macOS-arm64.zip).

---

## Why Keys?

- **One vault, zero plaintext `.env` sprawl:** All secrets live in one macOS Keychain item (`com.sanil.keys.vault`) together with their project access rules.
- **Deduplicated across repos (`fp:...` fingerprints):** Identical secret values imported from different repositories automatically merge into **one key** with multi-repo access and a keyed HMAC-SHA256 fingerprint (`fp:...`), even if two projects use different env variable names.
- **Safe for AI agents (MCP + CLI):** Agents connect via the in-app loopback HTTP MCP server (`http://127.0.0.1:27182/mcp`) or `keys mcp` (stdio). Agents can list key names, run commands (`keys_run`), and queue import/access/add/removal requests (`keys_import`, `keys_request`), while **never seeing raw key values**—stdout/stderr are masked (raw, JSON, URL, Base64, and hex), and Touch ID–protected run policies let you block `env`/`printenv`, toggle `sh -c` wrappers, or set per-project command allowlists.
- **Touch ID approval for every change:** Adding, importing, granting access, revealing/copying a key in the UI, cleaning files, or removing keys all require Touch ID or your macOS password.
- **Copy scanner & remover:** Finds stray copies in `.env` files, build outputs, and agent transcripts (`.claude`, `.codex`, `.hermes`), deletes `.env` lines, masks text/log files in place with `*`, and searches `git log` history without rewriting it.

---

## Quick Start

### Requirements
- macOS 14+ (Sonoma or newer)
- Xcode / Swift 5.10+ (`swift --version`)

### Build & Install

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

Open the **Setup** tab inside `Keys.app` to:
1. Install the `keys` CLI symlink (`~/.local/bin/keys`).
2. Register **Keys MCP** in **Claude Code**, **Antigravity**, and **Codex** (via In-App HTTP `http://127.0.0.1:27182/mcp` or Stdio `keys mcp`).
3. Enable the optional hourly background copy scan (`LaunchAgent`).

For the full walkthrough, see [GUIDE.md](GUIDE.md).

---

## MCP Tools

| Tool | What it does | Reads secret values? |
| --- | --- | --- |
| `keys_list` | Lists key names, `fp:...` fingerprints, notes, and allowed projects | Never |
| `keys_where` | Shows usage counts, last agent/session, and files holding copies | Never |
| `keys_run` | Runs a command with only the project's allowed keys; masks output | Never |
| `keys_import` | Scans `.env`/settings files, requires mandatory `note` remarks, queues Touch ID import | Never |
| `keys_request` | Requests `access`, `add` (with mandatory `note`), or `removal` in the Keys app | Never |

---

## CLI Cheat Sheet

```bash
keys list
keys here
keys run -- npm test
keys run --only OPENAI_API_KEY -- python app.py
keys scan
keys where OPENROUTER_API_KEY
keys history
keys mcp --http
```

---

## Contributing, Issues & Pull Requests

Contributions, bug reports, feature requests, and translations are welcome in **any language** (English, 中文, 日本語, 한국어, Español, हिन्दी, Português, Deutsch, Français, and more)!

- **Open an Issue:** [Choose an Issue Template](https://github.com/sanil-23/keys/issues/new/choose) (multilingual forms for Bug Reports, Feature Requests, and Questions / Translations)
- **Open a Pull Request:** See [CONTRIBUTING.md](CONTRIBUTING.md) and our [Pull Request Template](.github/PULL_REQUEST_TEMPLATE.md)

---

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
