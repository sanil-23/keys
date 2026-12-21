# Keys

**专为 macOS 打造的统一 API 密钥保险库 —— 面向 Vibe Coding 与 AI 编程助手（Claude Code、Codex、Antigravity）。**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

告别到处散落的 `.env` 文件和 `~/.zshrc` 全局密钥泄露。**Keys** 将所有密钥安全存储在 macOS 登录钥匙串（Keychain）中，按项目仓库隔离访问权限（支持 Git worktree 共享），让 AI 助手通过 **MCP** 或命令行安全运行命令而**永远看不到明文密钥**，并能扫描和清理磁盘上的残留副本。

## 核心特性

- **单一加密保险库：** 所有密钥与项目访问规则共同保存在 macOS Keychain（`com.sanil.keys.vault`）中。
- **跨仓库自动去重（`fp:...` 指纹）：** 不同仓库中相同的密钥值会自动合并为**同一个密钥**并授权给多个仓库，附带基于 HMAC-SHA256 的不可逆指纹 `fp:...`。
- **对 AI 助手安全（MCP + CLI）：** 支持应用内本地 HTTP MCP（`http://127.0.0.1:27182/mcp`）和标准输入输出 `keys mcp`。助手只能运行命令（`keys_run`）或发起导入/添加/授权请求（`keys_import`、`keys_request`），命令输出中的密钥值会自动打码隐藏。
- **Touch ID 审批：** 添加、导入、授权、应用内查看/复制密钥、清理或删除密钥均需 Touch ID 或系统密码确认。
- **副本扫描与清理：** 扫描 `.env`、构建产物和 Agent 记录，删除 `.env` 行，用 `*` 就地脱敏日志，并检查 `git log` 历史。

## 快速开始

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

打开 **Setup（设置）** 标签页即可一键安装 `keys` 命令、注册 Claude Code / Antigravity / Codex MCP，并开启每小时后台扫描。

## 参与贡献（Issue & PR）

欢迎直接用**中文**提交 Issue 和 Pull Request！
- **提交 Issue：** [选择 Issue 模板](https://github.com/sanil-23/keys/issues/new/choose)（请勿粘贴真实密钥）
- **提交 PR：** 查看 [CONTRIBUTING.md](../../CONTRIBUTING.md)

基于 [Apache License 2.0](../../LICENSE) 开源。
