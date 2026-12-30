#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$SCRIPT_DIR/LocalLLMProxy.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
RUNTIME_DIR="$RESOURCES_DIR/runtime"
BUILD_TMP="$SCRIPT_DIR/.build"

ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macos14.0"
APP_VERSION="$(node -p "JSON.parse(require('fs').readFileSync('$PROJECT_DIR/package.json', 'utf8')).version")"

if [[ "${RELEASE_BUILD:-0}" == "1" ]]; then
  NODE_BIN=""
  SERVER_PATH=""
else
  NODE_BIN="$(command -v node || true)"
  SERVER_PATH="$PROJECT_DIR/src/server.mjs"
fi

rm -rf "$APP_DIR" "$BUILD_TMP"
mkdir -p "$MACOS_DIR" "$RUNTIME_DIR/src" "$RUNTIME_DIR/bin" "$BUILD_TMP"

# 1. Generate Retina AppIcon.icns from vector source
/usr/bin/swift "$SCRIPT_DIR/GenerateIcon.swift" "$BUILD_TMP/AppIcon.iconset"
/usr/bin/iconutil -c icns "$BUILD_TMP/AppIcon.iconset" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$BUILD_TMP"

# 2. Bundle zero-dependency Node runtime (including subdirectories) so the .app and Homebrew Cask `llmp` binary work standalone
cp "$PROJECT_DIR/package.json" "$RUNTIME_DIR/package.json"
cp -R "$PROJECT_DIR/src/." "$RUNTIME_DIR/src/"
cp "$PROJECT_DIR/bin/llmp.mjs" "$RUNTIME_DIR/bin/llmp.mjs"
chmod +x "$RUNTIME_DIR/bin/llmp.mjs"

# 3. Write Info.plist
cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>LocalLLMProxy</string>
  <key>CFBundleIdentifier</key>
  <string>com.haugmarkus.local-llm-proxy</string>
  <key>CFBundleName</key>
  <string>Local LLM Proxy</string>
  <key>CFBundleDisplayName</key>
  <string>Local LLM Proxy</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_VERSION}</string>
  <key>NSHumanReadableCopyright</key>
  <string>MIT License · © 2026 Markus Haug (haugmarkus.com · @markushaug_)</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>LLMPNodePath</key>
  <string>${NODE_BIN}</string>
  <key>LLMPServerPath</key>
  <string>${SERVER_PATH}</string>
</dict>
</plist>
EOF

# 4. Compile native macOS companion binary & on-device Apple NaturalLanguage NER helper
CODESIGN_ID="${CODESIGN_IDENTITY:--}"
CODESIGN_FLAGS=(--force --deep --sign "$CODESIGN_ID")
if [[ "$CODESIGN_ID" != "-" ]]; then
  CODESIGN_FLAGS+=(--options runtime --timestamp)
fi

/usr/bin/swiftc \
  -O \
  -target "$TARGET" \
  -framework Foundation \
  -framework NaturalLanguage \
  -framework CoreML \
  "$SCRIPT_DIR"/PrivacyNER/*.swift \
  -o "$MACOS_DIR/PrivacyNER"

/usr/bin/swiftc \
  -O \
  -target "$TARGET" \
  -parse-as-library \
  -framework AppKit \
  -framework SwiftUI \
  -framework Security \
  -framework CoreML \
  "$SCRIPT_DIR"/Sources/*.swift \
  -o "$MACOS_DIR/LocalLLMProxy"

if [[ "$CODESIGN_ID" != "-" ]]; then
  /usr/bin/codesign --force --sign "$CODESIGN_ID" --options runtime --timestamp "$MACOS_DIR/PrivacyNER"
  /usr/bin/codesign "${CODESIGN_FLAGS[@]}" "$APP_DIR"
  /usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_DIR"
else
  /usr/bin/codesign "${CODESIGN_FLAGS[@]}" "$MACOS_DIR/PrivacyNER" >/dev/null 2>&1 || true
  /usr/bin/codesign "${CODESIGN_FLAGS[@]}" "$APP_DIR" >/dev/null 2>&1 || true
fi

echo "Built $APP_DIR ($TARGET)"
