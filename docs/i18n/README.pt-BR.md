# Keys

**Um cofre no macOS Keychain para suas chaves de API — feito para vibe coding e agentes de IA (Claude Code, Codex, Antigravity).**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

Chega de arquivos `.env` espalhados pelos repositórios. O **Keys** guarda seus segredos no Keychain do macOS, controla quais projetos podem acessar cada chave, permite que agentes executem comandos via **MCP** ou CLI **sem nunca ler os valores reais**, e limpa cópias antigas do disco.

## Recursos

- **Cofre único no Keychain:** Segredos e permissões por projeto salvos juntos em `com.sanil.keys.vault`.
- **Deduplicação entre repositórios (`fp:...`):** Valores idênticos em vários repos viram uma única chave com acesso multi-repositório.
- **MCP e CLI seguros:** Servidor HTTP MCP integrado (`http://127.0.0.1:27182/mcp`) e `keys mcp` (stdio), com mascaramento automático de saída.
- **Aprovação por Touch ID:** Toda alteração ou visualização exige Touch ID ou senha do macOS.
- **Scanner de cópias e histórico Git:** Localiza e limpa cópias em `.env`, registros de agentes e `git log`.

## Início Rápido

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issues e Pull Requests

Contribuições, Issues e Pull Requests em **português** são muito bem-vindos!
- **Abrir Issue:** [Modelos de Issue](https://github.com/sanil-23/keys/issues/new/choose)
- **Abrir PR:** [CONTRIBUTING.md](../../CONTRIBUTING.md)

Licenciado sob [Apache License 2.0](../../LICENSE).
