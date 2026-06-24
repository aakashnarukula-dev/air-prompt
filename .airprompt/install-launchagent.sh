#!/usr/bin/env bash
set -euo pipefail

# Installs a per-user LaunchAgent that makes the Air Prompt backend permanently
# self-healing: it runs the persistent watchdog (which keeps the backend on
# :8787 and the ngrok tunnel up), auto-starts at login (RunAtLoad), relaunches
# the watchdog if it ever exits (KeepAlive), and survives sleep/reboot.
# Safe to re-run: it boots out any existing instance and re-bootstraps.

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_DIR="$ROOT/.run"
WATCHDOG="$ROOT/.airprompt/watchdog.sh"
LABEL="com.airprompt.backend"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/$LABEL.plist"
LAUNCHD_LOG="$RUN_DIR/launchd.log"

if [[ ! -f "$WATCHDOG" ]]; then
  echo "Watchdog script missing at $WATCHDOG" >&2
  exit 1
fi

mkdir -p "$RUN_DIR" "$PLIST_DIR"

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$WATCHDOG</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>WorkingDirectory</key>
  <string>$ROOT</string>
  <key>StandardOutPath</key>
  <string>$LAUNCHD_LOG</string>
  <key>StandardErrorPath</key>
  <string>$LAUNCHD_LOG</string>
  <key>ProcessType</key>
  <string>Background</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
</dict>
</plist>
PLIST

uid="$(id -u)"

# bootout first so re-running picks up an updated plist (paths, env, etc.).
launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$uid" "$PLIST_PATH"
launchctl enable "gui/$uid/$LABEL"
launchctl kickstart -k "gui/$uid/$LABEL"

echo "Installed LaunchAgent: $PLIST_PATH"
echo "Watching: $WATCHDOG"
echo "Waiting for backend to come up on http://127.0.0.1:8787 ..."

health=""
for _ in {1..40}; do
  if health="$(curl -sf http://127.0.0.1:8787/health 2>/dev/null)"; then
    break
  fi
  health=""
  sleep 1
done

if [[ -n "$health" ]]; then
  echo "SUCCESS: backend is up."
  echo "  /health -> $health"
  echo "The backend is now managed by launchd and will auto-restart and survive reboot."
  echo "To remove: $ROOT/.airprompt/uninstall-launchagent.sh"
  exit 0
else
  echo "FAILURE: backend did not respond on http://127.0.0.1:8787/health within ~40s." >&2
  echo "Check logs:" >&2
  echo "  launchd: $LAUNCHD_LOG" >&2
  echo "  backend: $RUN_DIR/backend.log" >&2
  exit 1
fi
