# Keys

**Ein macOS-Keychain-Tresor für deine API-Keys — entwickelt für Vibe Coding und KI-Coding-Agenten (Claude Code, Codex, Antigravity).**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

Schluss mit verstreuten `.env`-Dateien in zig Repositories. **Keys** speichert Secrets im macOS-Keychain, regelt den Zugriff pro Projekt, lässt Agenten Befehle über **MCP** oder CLI ausführen **ohne jemals Klartext-Keys zu sehen**, und entfernt alte Kopien von der Festplatte.

## Highlights

- **Ein Keychain-Tresor:** Secrets und Projektregeln liegen gemeinsam in `com.sanil.keys.vault`.
- **Deduplizierung über Repos (`fp:...`):** Identische Werte werden zu einem Key mit Multi-Repo-Freigabe zusammengeführt.
- **Sicher für KI-Agenten (MCP + CLI):** Integrierter HTTP-MCP-Server (`http://127.0.0.1:27182/mcp`) und `keys mcp` (stdio) mit automatischer Ausgabemaskierung.
- **Touch ID Schutz:** Jede Änderung oder Anzeige erfordert Touch ID oder macOS-Passwort.
- **Kopien-Scanner & Git-Verlauf:** Findet und bereinigt Kopien in `.env`, Agent-Logs und `git log`.

## Schnellstart

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issues & Pull Requests

Issues und Pull Requests auf **Deutsch** sind herzlich willkommen!
- **Issue erstellen:** [Issue-Vorlagen](https://github.com/sanil-23/keys/issues/new/choose)
- **PR erstellen:** [CONTRIBUTING.md](../../CONTRIBUTING.md)

Lizenziert unter [Apache License 2.0](../../LICENSE).
