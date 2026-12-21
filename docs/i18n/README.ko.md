# Keys

**바이브 코딩과 AI 코딩 에이전트(Claude Code, Codex, Antigravity)를 위한 macOS 통합 API 키 금고.**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

저장소마다 흩어진 `.env` 파일과 `~/.zshrc` 전역 노출을 끝내세요. **Keys** 는 macOS Keychain 에 비밀 키를 안전하게 보관하고, 프로젝트별로 접근 권한을 분리하며, AI 에이전트가 **원본 키 값을 보지 않고** MCP 또는 CLI 로 명령을 실행할 수 있게 해줍니다.

## 주요 기능

- **하나의 Keychain 금고:** 비밀 키와 프로젝트 권한 규칙을 `com.sanil.keys.vault` 에 함께 저장합니다.
- **저장소 간 중복 병합 (`fp:...` 지문):** 여러 저장소의 동일한 키 값은 HMAC-SHA256 지문과 함께 **하나의 키**로 병합되어 다중 저장소 권한을 가집니다.
- **안전한 MCP & CLI 연동:** 앱 내장 HTTP MCP (`http://127.0.0.1:27182/mcp`) 및 stdio (`keys mcp`) 지원. 실행 출력의 키 값은 자동 마스킹됩니다.
- **Touch ID 승인:** 키 추가, 가져오기, 권한 부여, 앱 내 보기/복사, 삭제 시 Touch ID 또는 macOS 암호가 필요합니다.
- **복사본 스캔 및 정리:** `.env`, 빌드 산출물, 에이전트 기록 및 `git log` 에서 키 복사본을 찾아 정리합니다.

## 빠른 시작

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issue 및 PR 참여

**한국어로 Issue 와 Pull Request 를 자유롭게 올려주세요!**
- **Issue 열기:** [Issue 템플릿](https://github.com/sanil-23/keys/issues/new/choose)
- **PR 열기:** [CONTRIBUTING.md](../../CONTRIBUTING.md)

[Apache License 2.0](../../LICENSE) 라이선스를 따릅니다.
