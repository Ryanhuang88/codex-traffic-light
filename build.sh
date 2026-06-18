#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

APP_DIR="CodexTrafficLight.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RESOURCES_DIR="$APP_DIR/Contents/Resources"

rm -rf "$APP_DIR"
rm -f CodexTrafficLight
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

swiftc \
  -O \
  -framework AppKit \
  -framework Foundation \
  CodexTrafficLight.swift \
  -o "$MACOS_DIR/CodexTrafficLight"

cp CodexTrafficBridge.py "$RESOURCES_DIR/CodexTrafficBridge.py"
chmod +x "$RESOURCES_DIR/CodexTrafficBridge.py"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>CodexTrafficLight</string>
  <key>CFBundleIdentifier</key>
  <string>local.codex.traffic-light</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Codex Traffic Light</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>Codex Traffic Light 需要读取 iTerm 会话文本，用于判断 Codex 是否正在运行或等待确认。</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR" >/dev/null

echo "Built: $(pwd)/$APP_DIR"
echo "Run: open $(pwd)/$APP_DIR"
