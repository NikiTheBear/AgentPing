#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DEST="$HOME/Applications/AgentPing.app"
BUILD_TMP="$(mktemp -d)"
trap 'rm -rf "$BUILD_TMP"' EXIT

echo "[1/5] Generating AppIcon.icns..."
ICONSET="$BUILD_TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
ICON_PY="/usr/bin/python3"
if command -v python3 >/dev/null 2>&1 && python3 -c "import PIL" 2>/dev/null; then
  ICON_PY="$(command -v python3)"
fi
"$ICON_PY" - "$ICONSET" <<'PY'
import sys
from pathlib import Path
# Pure Python PNG fallback or use Pillow if present
out = Path(sys.argv[1])
try:
    from PIL import Image, ImageDraw
except ImportError:
    sys.exit(0)

def render_icon(size: int):
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    pad = int(size * 0.08)
    r = int(size * 0.22)
    d.rounded_rectangle([pad, pad, size - pad, size - pad], radius=r, fill=(24, 24, 27, 255), outline=(63, 63, 70, 255), width=max(1, size // 42))
    # Minimalist monochrome bell silhouette
    cx, cy = size * 0.5, size * 0.49
    bw = size * 0.40
    bh = size * 0.34
    d.pieslice([cx - bw/2, cy - bh/2 - size*0.04, cx + bw/2, cy + bh/2], 180, 360, fill=(244, 244, 245, 255))
    d.rectangle([cx - bw/2, cy - size*0.02, cx + bw/2, cy + bh*0.40], fill=(244, 244, 245, 255))
    d.rounded_rectangle([cx - bw*0.60, cy + bh*0.34, cx + bw*0.60, cy + bh*0.48], radius=max(2, size//32), fill=(244, 244, 245, 255))
    d.ellipse([cx - size*0.065, cy + bh*0.49, cx + size*0.065, cy + bh*0.66], fill=(212, 212, 216, 255))
    # Subtle sage status dot
    dr = size * 0.095
    dx, dy = size * 0.72, size * 0.26
    d.ellipse([dx - dr, dy - dr, dx + dr, dy + dr], fill=(52, 179, 138, 255), outline=(24, 24, 27, 255), width=max(2, size // 36))
    return img

sizes = [16, 32, 64, 128, 256, 512]
for s in sizes:
    render_icon(s).save(out / f"icon_{s}x{s}.png")
    render_icon(s * 2).save(out / f"icon_{s}x{s}@2x.png")
PY

if [ -f "$ICONSET/icon_512x512.png" ]; then
  iconutil -c icns "$ICONSET" -o "$BUILD_TMP/AppIcon.icns" || true
fi

echo "[2/5] Compiling AgentPing.swift..."
mkdir -p "$BUILD_TMP/AgentPing.app/Contents/MacOS"
mkdir -p "$BUILD_TMP/AgentPing.app/Contents/Resources"

swiftc -O \
  "$ROOT/macos/AgentPing.swift" \
  -o "$BUILD_TMP/AgentPing.app/Contents/MacOS/AgentPing" \
  -framework Cocoa \
  -framework WebKit \
  -framework AVFoundation \
  -framework Carbon

echo "[3/5] Bundling Info.plist, icon, and Python engine..."
cp "$ROOT/macos/Info.plist" "$BUILD_TMP/AgentPing.app/Contents/Info.plist"
if [ -f "$BUILD_TMP/AppIcon.icns" ]; then
  cp "$BUILD_TMP/AppIcon.icns" "$BUILD_TMP/AgentPing.app/Contents/Resources/AppIcon.icns"
fi
cp -R "$ROOT/engine" "$BUILD_TMP/AgentPing.app/Contents/Resources/engine"
find "$BUILD_TMP/AgentPing.app/Contents/Resources/engine" -name '__pycache__' -exec rm -rf {} +

echo "[4/5] Signing & installing to $APP_DEST..."
codesign --force --deep --sign - "$BUILD_TMP/AgentPing.app" >/dev/null 2>&1 || true

# Stop old instance & engine if running
pkill -x AgentPing 2>/dev/null || true
pkill -f "engine\.server --stdio-bridge" 2>/dev/null || true
sleep 0.5

mkdir -p "$HOME/Applications"
rm -rf "$APP_DEST"
mv "$BUILD_TMP/AgentPing.app" "$APP_DEST"

echo "[5/5] Configuring LaunchAgent auto-start..."
PLIST="$HOME/Library/LaunchAgents/com.local.agentping.plist"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.local.agentping</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP_DEST/Contents/MacOS/AgentPing</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
EOF

echo "Installed successfully: $APP_DEST"
echo "LaunchAgent enabled: $PLIST"
