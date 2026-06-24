#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="$ROOT/Air Prompt.app"
DMG_PATH="$ROOT/Air Prompt.dmg"
STAGE_DIR="$ROOT/.run/dmg-staging"
RW_DMG_GLOB="$ROOT"/rw.*.Air\ Prompt.dmg
BACKGROUND_SVG="$ROOT/assets/dmg/background.svg"
BACKGROUND_PNG="$ROOT/assets/dmg/background.png"
LN_BIN="/bin/ln"
CP_BIN="/bin/cp"
RM_BIN="/bin/rm"
MKDIR_BIN="/bin/mkdir"
QLMANAGE_BIN="/usr/bin/qlmanage"
CREATE_DMG_BIN="/opt/homebrew/bin/create-dmg"
CODESIGN_BIN="/usr/bin/codesign"
XATTR_BIN="/usr/bin/xattr"

# Ship the WIDGET (the standalone menu-bar client that connects to the backend),
# NOT the launcher. The launcher runs .airprompt/start-demo.sh to boot a LOCAL
# backend+ngrok — correct on the dev Mac, useless on a second Mac that should
# instead connect to the dev Mac's backend (set its URL in
# ~/Library/Application Support/Air Prompt/config.json — see AppConfigLoader).
"$ROOT/.airprompt/build-widget-app.sh" >/dev/null

"/usr/bin/hdiutil" detach "/Volumes/Air Prompt" 2>/dev/null || true
"$RM_BIN" -rf "$STAGE_DIR" "$DMG_PATH"
"$RM_BIN" -f $RW_DMG_GLOB 2>/dev/null || true
"$MKDIR_BIN" -p "$STAGE_DIR/.background"
"$QLMANAGE_BIN" -t -s 500 -o "$ROOT/assets/dmg" "$BACKGROUND_SVG" >/dev/null
"$CP_BIN" "$BACKGROUND_SVG.png" "$BACKGROUND_PNG"
"$CP_BIN" -R "$APP_PATH" "$STAGE_DIR/"
"$CP_BIN" "$BACKGROUND_PNG" "$STAGE_DIR/.background/background.png"

# Ship a CLEAN AD-HOC signature on the bundled app — exactly what screenshotx
# does (Tauri signingIdentity "-"). The local "AirPrompt Local Dev" cert lives
# only on THIS Mac, so a bundle signed with it is rejected as "damaged /
# unidentified developer" on a friend's Mac. Ad-hoc has no identity to verify,
# so friends get the standard, bypassable Gatekeeper prompt instead. We re-sign
# the STAGED copy only; the working app keeps its dev cert for stable local
# TCC/Accessibility permissions. xattr -cr strips stray quarantine/Finder attrs
# so the signature is over a clean bundle.
"$XATTR_BIN" -cr "$STAGE_DIR/Air Prompt.app"
"$CODESIGN_BIN" --force --sign - --timestamp=none "$STAGE_DIR/Air Prompt.app"
"$CODESIGN_BIN" --verify --verbose "$STAGE_DIR/Air Prompt.app"

"$CREATE_DMG_BIN" \
  --volname "Air Prompt" \
  --background "$BACKGROUND_PNG" \
  --window-pos 200 120 \
  --window-size 500 340 \
  --icon-size 116 \
  --icon "Air Prompt.app" 130 160 \
  --icon "Applications" 370 160 \
  --hide-extension "Air Prompt.app" \
  --app-drop-link 370 160 \
  "$DMG_PATH" \
  "$STAGE_DIR" >/dev/null

"$RM_BIN" -f $RW_DMG_GLOB 2>/dev/null || true

echo "$DMG_PATH"
