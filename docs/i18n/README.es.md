# Keys

**Una bóveda de macOS Keychain para tus claves API — diseñada para vibe coding y agentes de IA (Claude Code, Codex, Antigravity).**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

Deja de dispersar archivos `.env` por todos tus repositorios. **Keys** guarda tus secretos en macOS Keychain, restringe qué proyecto puede usar cada clave, permite que los agentes ejecuten comandos vía **MCP** o CLI **sin ver jamás los valores reales**, y limpia copias olvidadas en disco.

## Características principales

- **Un solo almacén en Keychain:** Secretos y reglas por proyecto guardados juntos en `com.sanil.keys.vault`.
- **Deduplicación entre repos (`fp:...`):** Claves idénticas en varios repos se fusionan en una sola clave con acceso multi-repositorio.
- **MCP y CLI seguros:** Servidor HTTP MCP integrado (`http://127.0.0.1:27182/mcp`) y `keys mcp` (stdio), con enmascaramiento automático de salida.
- **Aprobación con Touch ID:** Toda modificación o visualización requiere Touch ID o contraseña de macOS.
- **Escáner de copias e historial Git:** Encuentra y limpia copias en `.env`, registros de agentes y `git log`.

## Inicio rápido

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issues y Pull Requests

¡Puedes abrir Issues y Pull Requests en **español**!
- **Abrir Issue:** [Plantillas de Issues](https://github.com/sanil-23/keys/issues/new/choose)
- **Abrir PR:** [CONTRIBUTING.md](../../CONTRIBUTING.md)

Bajo licencia [Apache License 2.0](../../LICENSE).
