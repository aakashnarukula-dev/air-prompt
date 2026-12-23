#!/usr/bin/env bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
case "${2:-standalone}" in
  standalone) APP="$ROOT/Air Prompt.app" ;;
  launcher) APP="$ROOT/.airprompt/Air Prompt Widget.app" ;;
  *) exit 2 ;;
esac

cd "$ROOT/mac-widget"
swift build -c "$CONFIG" --product AirPrompt >&2
BIN="$(swift build -c "$CONFIG" --show-bin-path)/AirPrompt"
CONTENTS="$APP/Contents"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN" "$CONTENTS/MacOS/AirPrompt"
if [[ "$CONFIG" == release ]]; then
  /usr/bin/strip -x "$CONTENTS/MacOS/AirPrompt"
fi
cp Sources/AirPrompt/Info.plist "$CONTENTS/Info.plist"
cp "$ROOT/assets/icon/"{AirPrompt.icns,MenuBarTemplateIcon.png} "$CONTENTS/Resources/"
revision="$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo local)"
/usr/bin/plutil -insert AirPromptRevision -string "$revision" "$CONTENTS/Info.plist"
identity=-
if /usr/bin/security find-identity -v -p codesigning | grep -q "AirPrompt Local Dev"; then
  identity="AirPrompt Local Dev"
fi
codesign --force --timestamp=none --sign "$identity" "$APP" >&2
codesign --verify --strict "$APP"
echo "$APP"
