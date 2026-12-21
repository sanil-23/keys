#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/.build/app/Keys.app"
DEST="/Applications/Keys.app"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

"$ROOT/scripts/build-app.sh"

echo "Installing to $DEST..."
rm -rf "$DEST"
cp -R "$SRC" "$DEST"

if [ -x "$LSREG" ]; then
    "$LSREG" -u "$SRC" >/dev/null 2>&1 || true
    "$LSREG" -u "$ROOT/build/Keys.app" >/dev/null 2>&1 || true
    "$LSREG" -f "$DEST" >/dev/null 2>&1 || true
fi

rm -rf "$ROOT/build"

echo "Installed $DEST"
echo "Next:"
echo "  1. Open /Applications/Keys.app"
echo "  2. In the Setup tab (or run '$DEST/Contents/MacOS/Keys setup command'), install the 'keys' CLI, connect Claude Code / Codex, and enable the hourly scan."
