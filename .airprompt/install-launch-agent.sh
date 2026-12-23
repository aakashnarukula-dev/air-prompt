#!/usr/bin/env bash
set -euo pipefail

# Installs a per-user LaunchAgent that auto-starts Air Prompt Widget at login
# (RunAtLoad). KeepAlive is intentionally FALSE: quitting the app stays quit
# rather than relaunching. Trade-off: the CoreAudio USB-mic-button listener no
# longer survives a quit, so the physical mic button only works while the app
# is open. Set KeepAlive back to true if you want quit-to-revive behavior.

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Prefer the installed app in /Applications (the canonical copy you update by
# reinstalling the DMG). The path is stable across uninstall/reinstall, so the
# agent keeps working. Fall back to the repo build on a dev machine with no
# installed copy.
if [[ -d "/Applications/Air Prompt.app" ]]; then
  WIDGET_APP="/Applications/Air Prompt.app"
else
  WIDGET_APP="$ROOT/mac-widget/.build/standalone.noindex/Air Prompt.app"
fi
WIDGET_BIN="$WIDGET_APP/Contents/MacOS/AirPrompt"
LABEL="com.airprompt.widget"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/$LABEL.plist"
LOG_DIR="$ROOT/.run"
STDOUT_LOG="$LOG_DIR/widget.stdout.log"
STDERR_LOG="$LOG_DIR/widget.stderr.log"

if [[ ! -x "$WIDGET_BIN" ]]; then
  echo "Widget binary missing at $WIDGET_BIN. Run .airprompt/build-widget-app.sh first." >&2
  exit 1
fi

mkdir -p "$PLIST_DIR" "$LOG_DIR"

# bootout first so re-running picks up an updated plist (paths, env, etc.).
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$WIDGET_BIN</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>StandardOutPath</key>
  <string>$STDOUT_LOG</string>
  <key>StandardErrorPath</key>
  <string>$STDERR_LOG</string>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/$UID" "$PLIST_PATH"
launchctl enable "gui/$UID/$LABEL"
launchctl kickstart -k "gui/$UID/$LABEL"

echo "Installed LaunchAgent: $PLIST_PATH"
echo "Widget will now auto-start at login. Quitting it stays quit."
echo "To remove: launchctl bootout gui/$UID/$LABEL && rm \"$PLIST_PATH\""
