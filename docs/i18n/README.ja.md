# Keys

**Claude Code・Codex・Antigravity などの AI コーディングエージェント＆バイブコーディング向け macOS 統合 API キー保管庫。**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

リポジトリごとに散らばった `.env` や `~/.zshrc` でのグローバル公開をなくします。**Keys** は秘密鍵を macOS Keychain に一元管理し、プロジェクトごとにアクセス権を制御し、AI エージェントが**生のキー値を一切見ずに** MCP や CLI でコマンドを実行できるようにします。

## 主な機能

- **macOS Keychain 一元管理:** キー値とプロジェクト許可ルールを Keychain（`com.sanil.keys.vault`）に保存。
- **リポジトリ間の重複統合（`fp:...` フィンガープリント）:** 同じ値を持つキーは 1 つに統合され、複数リポジトリに権限を付与できます。
- **AI エージェント連携（MCP + CLI）:** アプリ内 HTTP MCP（`http://127.0.0.1:27182/mcp`）および stdio（`keys mcp`）に対応。出力内のシークレットは自動でマスクされます。
- **Touch ID 承認:** 追加・インポート・アクセス許可・閲覧・削除には Touch ID または macOS パスワードが必要です。
- **コピー検索＆クリーンアップ:** `.env` やエージェント履歴、Git 履歴内のコピーを検出し安全に削除・マスクします。

## クイックスタート

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issue・PR について

**日本語での Issue や Pull Request を大歓迎します！**
- **Issue を作成:** [Issue テンプレート](https://github.com/sanil-23/keys/issues/new/choose)
- **PR を作成:** [CONTRIBUTING.md](../../CONTRIBUTING.md)

[Apache License 2.0](../../LICENSE) のもとで公開されています。
