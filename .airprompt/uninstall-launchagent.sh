#!/usr/bin/env bash
set -euo pipefail

# Off-switch for the self-healing backend LaunchAgent. Tears down the launchd
# service and stops the watchdog + ngrok tunnel so nothing relaunches them.

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="$ROOT/.airprompt/watchdog.sh"
LABEL="com.airprompt.backend"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"

uid="$(id -u)"

launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
rm -f "$PLIST_PATH"

# Stop the supervisor and tunnel so the backend stays down.
pkill -f "$WATCHDOG" 2>/dev/null || true
pkill -f "ngrok http 8787" 2>/dev/null || true

echo "Uninstalled LaunchAgent: $LABEL"
echo "Removed plist: $PLIST_PATH"
echo "Stopped watchdog and ngrok tunnel."
echo "The backend will no longer auto-start. Re-enable with: $ROOT/.airprompt/install-launchagent.sh"
