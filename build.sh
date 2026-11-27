#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$ROOT/CodexTokenMonitor.app"
BIN="$APP/Contents/MacOS/CodexTokenMonitor"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Sources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Sources/demo-quota.json" "$APP/Contents/Resources/demo-quota.json"
MACOSX_DEPLOYMENT_TARGET=13.0 swiftc "$ROOT/Sources/CodexTokenMonitor.swift" "$ROOT/Sources/main.swift" \
  -framework Cocoa \
  -o "$BIN"
chmod +x "$BIN"
cp "$ROOT/Sources/codex_quota_status.py" "$APP/Contents/Resources/codex_quota_status.py"
chmod +x "$APP/Contents/Resources/codex_quota_status.py"

echo "Built $APP"
