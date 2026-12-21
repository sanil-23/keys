#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/app/Keys.app"
CONTENTS="$APP/Contents"

cd "$ROOT"

echo "Building Keys (release)..."
swift build -c release --disable-sandbox
BIN="$(swift build -c release --disable-sandbox --show-bin-path)/Keys"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp "$BIN" "$CONTENTS/MacOS/Keys"
chmod +x "$CONTENTS/MacOS/Keys"
cp "$ROOT/scripts/Info.plist" "$CONTENTS/Info.plist"

echo "Generating AppIcon.icns..."
swift -module-cache-path "${CLANG_MODULE_CACHE_PATH:-/tmp/clang-cache}" "$ROOT/scripts/make-icon.swift" "$CONTENTS/Resources/AppIcon.icns"

# Ad-hoc sign only so third-party dev certificates cannot impersonate the app in Keychain.
codesign --force --deep --sign - "$APP"

echo "Built $APP"
