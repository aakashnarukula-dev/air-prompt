#!/usr/bin/env bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
case "${2:-standalone}" in
  standalone) APP="$ROOT/mac-widget/.build/standalone.noindex/Air Prompt.app" ;;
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
# A self-signed local identity need not be globally trusted. Use its pinned
# fingerprint and let codesign fail if the key is unavailable or inaccessible.
pin="$HOME/Library/Application Support/Air Prompt/signing-identity.sha1"
keychain="$HOME/Library/Keychains/login.keychain-db"
if [[ -f "$pin" ]]; then
  identity="$(cat "$pin")"
  if ! [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
    echo "Invalid Air Prompt signing fingerprint. Check $pin" >&2
    exit 1
  fi
  /usr/bin/codesign --force --timestamp=none --keychain "$keychain" --sign "$identity" "$APP" >&2
  /usr/bin/codesign --verify --strict \
    -R="identifier \"com.airprompt.widget\" and certificate leaf = H\"$identity\"" "$APP"
elif /usr/bin/security find-identity -p codesigning "$keychain" 2>/dev/null | grep -F '"AirPrompt Local Dev"' >/dev/null; then
  echo "Run .airprompt/setup-signing.sh once to select your existing Air Prompt signing key." >&2
  exit 1
else
  echo "Ad-hoc build. Run .airprompt/setup-signing.sh before installing to keep permissions across updates." >&2
  /usr/bin/codesign --force --timestamp=none --sign - "$APP" >&2
  /usr/bin/codesign --verify --strict "$APP"
fi
echo "$APP"
