# Keys

**Un coffre macOS Keychain pour vos clés API — conçu pour le vibe coding et les agents IA (Claude Code, Codex, Antigravity).**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

Fini les fichiers `.env` éparpillés dans tous vos dépôts. **Keys** stocke vos secrets dans le trousseau macOS, limite l'accès par projet, permet aux agents d'exécuter des commandes via **MCP** ou CLI **sans jamais lire les valeurs brutes**, et nettoie les copies sur le disque.

## Fonctionnalités clés

- **Un seul coffre Keychain :** Secrets et règles d'accès stockés ensemble dans `com.sanil.keys.vault`.
- **Déduplication multi-dépôts (`fp:...`) :** Les valeurs identiques fusionnent en une seule clé autorisée sur plusieurs dépôts.
- **MCP & CLI sécurisés :** Serveur MCP HTTP intégré (`http://127.0.0.1:27182/mcp`) et `keys mcp` (stdio), avec masquage automatique des sorties.
- **Validation Touch ID :** Chaque ajout, import, autorisation, affichage ou suppression exige Touch ID ou le mot de passe macOS.
- **Scanner de copies & historique Git :** Détecte et nettoie les copies dans `.env`, journaux d'agents et `git log`.

## Démarrage rapide

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issues & Pull Requests

Les Issues et Pull Requests en **français** sont les bienvenues !
- **Ouvrir une Issue :** [Modèles d'Issue](https://github.com/sanil-23/keys/issues/new/choose)
- **Ouvrir une PR :** [CONTRIBUTING.md](../../CONTRIBUTING.md)

Sous licence [Apache License 2.0](../../LICENSE).
