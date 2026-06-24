#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WIDGET_DIR="$ROOT/mac-widget"
APP_DIR="$ROOT/Air Prompt.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
SWIFT_BIN="/usr/bin/swift"
ICON_FILE="$ROOT/assets/icon/AirPrompt.icns"
CODESIGN_BIN="/usr/bin/codesign"

cd "$WIDGET_DIR"
"$SWIFT_BIN" build >/dev/null

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$WIDGET_DIR/.build/debug/AirPrompt" "$MACOS_DIR/AirPrompt"
chmod +x "$MACOS_DIR/AirPrompt"
cp "$ICON_FILE" "$RESOURCES_DIR/AirPrompt.icns"
# Menu bar icon resource used at runtime
if [[ -f "$ROOT/.airprompt/Air Prompt Widget.app/Contents/Resources/MenuBarTemplateIcon.png" ]]; then
  cp "$ROOT/.airprompt/Air Prompt Widget.app/Contents/Resources/MenuBarTemplateIcon.png" "$RESOURCES_DIR/MenuBarTemplateIcon.png"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>AirPrompt</string>
  <key>CFBundleIdentifier</key>
  <string>com.airprompt.widget</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleIconFile</key>
  <string>AirPrompt.icns</string>
  <key>CFBundleName</key>
  <string>Air Prompt</string>
  <key>CFBundleDisplayName</key>
  <string>Air Prompt</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>LSMultipleInstancesProhibited</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Air Prompt records your voice to transcribe speech.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Air Prompt uses on-device speech recognition to transcribe your voice privately.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>com.airprompt.widget</string>
      <key>CFBundleURLSchemes</key>
      <array><string>airprompt</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Sign with the stable self-signed "AirPrompt Local Dev" identity so cdhash
# is consistent across rebuilds — keeps macOS Accessibility / TCC permission
# from invalidating on every build. Falls back to ad-hoc if the identity is
# missing (run .airprompt/setup-signing.sh once to create it).
if /usr/bin/security find-identity -v -p codesigning 2>/dev/null | grep -q "AirPrompt Local Dev"; then
  "$CODESIGN_BIN" --force --deep --sign "AirPrompt Local Dev" "$APP_DIR" >/dev/null 2>&1 || \
    "$CODESIGN_BIN" --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
else
  "$CODESIGN_BIN" --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
fi

echo "$APP_DIR"
