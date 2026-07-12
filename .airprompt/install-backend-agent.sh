#!/usr/bin/env bash
set -euo pipefail
# Installs a per-user LaunchAgent that keeps ONLY the Air Prompt backend alive on
# :8787 (no ngrok tunnel). RunAtLoad + KeepAlive → starts at login, auto-restarts
# on crash, survives sleep/reboot. For Mac-local dictation this makes the backend
# permanently reliable (the widget connects to localhost:8787). Add a tunnel
# separately for phone access. Safe to re-run.
#
# Uninstall:  launchctl bootout gui/$(id -u)/com.airprompt.backend
#             rm ~/Library/LaunchAgents/com.airprompt.backend.plist

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NODE="/opt/homebrew/opt/node@22/bin/node"
ENTRY="$ROOT/backend/dist/backend/src/server.js"
LABEL="com.airprompt.backend"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$ROOT/.run/backend-launchd.log"

[ -x "$NODE" ] || { echo "node@22 not found at $NODE — run: brew install node@22"; exit 1; }
[ -f "$ROOT/backend/.env" ] || { echo "Missing backend/.env (needs GEMINI_API_KEY + DEEPGRAM_API_KEY)"; exit 1; }

# Build the backend if the compiled entry is missing.
if [ ! -f "$ENTRY" ]; then
  echo "Building backend…"
  ( cd "$ROOT/backend" && PATH="/opt/homebrew/opt/node@22/bin:$PATH" npm run build )
fi

mkdir -p "$ROOT/.run" "$HOME/Library/LaunchAgents"

# Free :8787 from any manually-started backend so launchd owns the port.
for pid in $(lsof -tiTCP:8787 -sTCP:LISTEN 2>/dev/null); do kill "$pid" 2>/dev/null || true; done
sleep 1

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$NODE</string>
    <string>$ENTRY</string>
  </array>
  <key>WorkingDirectory</key><string>$ROOT/backend</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>/opt/homebrew/opt/node@22/bin:/opt/homebrew/bin:/usr/bin:/bin</string></dict>
</dict>
</plist>
PLIST

uid="$(id -u)"
launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$uid" "$PLIST"
launchctl enable "gui/$uid/$LABEL"
launchctl kickstart -k "gui/$uid/$LABEL"

echo "Installed LaunchAgent: $PLIST"
printf "Waiting for backend on :8787 "
for _ in {1..40}; do
  if curl -sf http://127.0.0.1:8787/health >/dev/null 2>&1; then
    echo
    echo "SUCCESS — backend is up and managed by launchd (auto-restart + survives reboot)."
    echo "Logs:      $LOG"
    echo "Uninstall: launchctl bootout gui/$uid/$LABEL && rm '$PLIST'"
    exit 0
  fi
  printf "."; sleep 1
done
echo
echo "FAILURE: backend didn't respond on :8787 within ~40s. Check $LOG" >&2
exit 1
