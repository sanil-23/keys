# Keys Guide

**Keys** keeps your API keys, tokens, and database URLs in one macOS Keychain vault, controls which project may use which key, logs every use, tracks down stray copies on disk and in Git history, and lets AI agents run commands without ever seeing raw key values.

---

## 1. Build & Install

From `~/Projects/keys`:

```bash
./scripts/build-app.sh
./scripts/install.sh
```

This creates `/Applications/Keys.app` (ad-hoc signed so no third-party dev certificate can impersonate it to Keychain).

Then open **Keys** from `/Applications` and go to the **Setup** tab (or run the bundled CLI directly):

- **Command line (`keys`)**: links `~/.local/bin/keys` to `/Applications/Keys.app/Contents/MacOS/Keys`. Make sure `~/.local/bin` is in your `PATH`.
- **Agent connections (MCP)**: registers `keys` (In-App HTTP or Stdio) in **Claude Code** (`~/.claude.json`), **Antigravity** (`~/.gemini/config/mcp_config.json`), and **Codex** (`~/.codex/config.toml`), with per-agent install guides right inside the **Setup** tab.
- **Hourly copy scan**: installs a `LaunchAgent` (`com.sanil.keys.scan`) that checks modified files once an hour and runs a full scan once a week.

You can also toggle these from the terminal:

```bash
keys setup
keys setup command
keys setup claude [--http|--stdio]
keys setup antigravity [--http|--stdio]
keys setup codex [--http|--stdio]
keys setup hourly
```

---

## 2. Adding & Importing Keys

Adding, allowing, disallowing, editing notes, cleaning files, and removing keys all prompt for **Touch ID or your macOS password**.

### Add a key by hand

In the **Keys** tab, click **+ Add Key**, or run:

```bash
keys add OPENROUTER_API_KEY --note "Personal OpenRouter key" --project ~/Projects/my-app
```

(`keys add` prompts securely for the value with echo disabled; never pass a secret as a command argument.)

### Import from existing `.env` and shell startup files

In the **Keys** tab, click **Import from Files** to review likely keys discovered in `.env*`, `.envrc`, and shell startup files (`~/.zshenv`, `~/.zshrc`, etc.), or run:

```bash
keys import ~/Projects/my-app/.env
```

- Importing **does not modify** the files.
- Keys found inside a project folder are automatically granted to that project's Git root (shared across worktrees).
- Keys found in global files like `~/.zshenv` or `~/.zshrc` are imported with **no project access** so you can assign them explicitly.

---

## 3. Project Access & Worktrees

- Granting a key to a repository's root covers all **Git worktrees** of that repository automatically.
- To restrict a key to one specific worktree or subfolder:
  - In the app: check **Exact folder/worktree only** before clicking **Allow Project…**
  - In the CLI: `keys allow NAME ~/Projects/app-two --exact`
- A rule on a parent folder never leaks into a separate nested Git repository inside it.
- If two allowed keys map to the same environment variable (for example, `LANGFUSE_SECRET_KEY@a` and `LANGFUSE_SECRET_KEY@b`), `keys` refuses to guess and asks you to pick with `--use NAME` (or narrow the rules).

---

## 4. Running Commands (`keys run`)

Run commands with only the current project's allowed keys:

```bash
keys run -- npm test
keys run --only OPENAI_API_KEY -- python script.py
keys run --use LANGFUSE_SECRET_KEY@my-app -- ./run.sh
```

What `keys run` does:
1. Checks the Touch ID–protected **Command Execution Policy** (blocks direct `env`/`printenv` dumpers by default, optional toggle to disable `sh -c` shell wrappers, and optional per-project command allowlists in **Projects** or via `keys policy`).
2. Resolves allowed keys for the current folder.
3. Strips **all other vault key values** from the child environment (even if exported by `~/.zshenv` or `~/.zshrc`).
4. Logs the run (`used` or `refused`, with project and agent/session info) **before** starting the command.
5. Masks any vault key values (raw, JSON-escaped, URL-encoded, Base64, or hex) if they appear in stdout or stderr when output is piped (for example, when called by an agent).

---

## 5. How AI Agents Use Keys

Keys supports MCP in two ways:

1. **In-app / CLI HTTP MCP server (always-on while `Keys.app` is open, or started from CLI):**
   - `Keys.app` automatically serves MCP over loopback HTTP at `http://127.0.0.1:27182/mcp` (configurable in **Setup**).
   - Or start the same HTTP server from a terminal:
     ```bash
     keys mcp --http
     keys mcp --http --port 27182
     ```
   - Example client registration:
     ```bash
     claude mcp add --transport http --scope user keys http://127.0.0.1:27182/mcp
     ```
2. **Stdio MCP (`keys mcp`):**
   - Spawned automatically by Claude Code / Codex when connected via **Setup** (`keys setup claude` / `keys setup codex`), even when `Keys.app` is closed.

Both transports expose the same five tools—none of which can read or return key values:

- `keys_list` — list keys in the vault or keys allowed in a specific folder.
- `keys_where` — see which projects use a key, who ran it last, and which files hold copies.
- `keys_run` — run a command with a project's keys and masked output.
- `keys_import` — scan `.env` / shell files or a project folder, merge duplicate values across repos into one key with multi-repo access, and queue an import request in the **Requests** tab (requires mandatory `note` / `notes` remarks from the agent).
- `keys_request` — ask to allow a key in a project (`access`), add a new key by hand (`add`, requires mandatory `note`), or remove a key (`removal`) via the **Requests** tab.

---

## 6. Finding & Removing Copies

### Scan for copies

```bash
keys scan          # incremental: only files changed since last scan
keys scan --full   # full scan across all configured roots
```

Or click **Scan** in the app. Files in `node_modules`, `target`, `.venv`, `venv`, `.cargo`, `.rustup`, `.git/objects`, and iCloud dataless placeholders are skipped.

### Clean or remove a key

- **Clean** (`keys clean NAME` or **Clean Files…**): removes copies from disk while keeping the key in Keychain.
- **Remove** (`keys remove NAME` or **Remove Key…**): removes copies from disk and deletes the key from Keychain.

How each file type is handled:
- `.env` and shell startup files: the assignment line is deleted.
- Agent session logs (`.claude`, `.codex`, `.hermes`) and other text/build files: the secret value is overwritten in place with `*` characters of the same length (preserving file offsets and timestamps).
- SQLite databases and non-text binaries: left untouched and reported. If copies remain, the key stays in the vault with **no project access** so future scans can still track them (pass `--anyway` or check the override box to delete it regardless).

### Check Git history

```bash
keys history [NAME]
```

Searches `git log --all` across linked repositories and reports commits containing a key value (and whether those commits are on known remote branches). History is never rewritten automatically.

---

## 7. Security Boundaries & Limits

- **Prevents mix-ups and accidental leaks**, not a determined malicious process running under your own macOS user account (any command given a key at runtime can exfiltrate it).
- Does **not** rotate or revoke keys at external providers—removing a key here removes it from your vault and local files only.
- Scanner skips encrypted, compressed, or differently encoded copies.
- Because the app is ad-hoc signed, rebuilding `Keys.app` may cause macOS Keychain to ask once for access to the existing vault item.
