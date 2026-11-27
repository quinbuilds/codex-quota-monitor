#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$ROOT/build.sh"

DEST="$HOME/Applications/CodexTokenMonitor.app"
mkdir -p "$HOME/Applications"
if [[ -e "$DEST" || -L "$DEST" ]]; then
  echo "Move the existing app out of $DEST before reinstalling." >&2
  exit 1
fi
cp -R "$ROOT/CodexTokenMonitor.app" "$DEST"

echo "Installed $DEST"
echo "Open it with: open \"$DEST\""
