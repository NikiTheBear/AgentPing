#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-2.0.0}"
OUT="$ROOT/dist"
rm -rf "$OUT"
mkdir -p "$OUT"

# 1. Build macOS app & zip
"$ROOT/macos/build_mac.sh"
(
  cd "$HOME/Applications"
  rm -f "$OUT/AgentPing-v${VERSION}-macOS.zip"
  ditto -c -k --sequesterRsrc --keepParent "AgentPing.app" "$OUT/AgentPing-v${VERSION}-macOS.zip"
)

# 2. Package Windows bundle zip (with pre-generated .ico)
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/AgentPing"
cp -R "$ROOT/engine" "$STAGE/AgentPing/engine"
cp -R "$ROOT/windows" "$STAGE/AgentPing/windows"
cp "$ROOT/README.md" "$ROOT/LICENSE" "$STAGE/AgentPing/"
find "$STAGE/AgentPing" -name '__pycache__' -exec rm -rf {} +
/usr/bin/python3 "$ROOT/engine/icon_gen.py" "$STAGE/AgentPing/windows/agentping.ico" >/dev/null
(
  cd "$STAGE"
  zip -rq "$OUT/AgentPing-v${VERSION}-Windows.zip" "AgentPing"
)

ls -lh "$OUT"
