#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_DIR="$ROOT/.run"
BACKEND_DIR="$ROOT/backend"
WIDGET_DIR="$ROOT/mac-widget"
WIDGET_APP_PATH="$ROOT/Air Prompt.app"
BACKEND_LOG="$RUN_DIR/backend.log"
TUNNEL_LOG="$RUN_DIR/ngrok.log"
PUBLIC_URL_FILE="$RUN_DIR/public_url"
DEMO_CONFIG_FILE="$RUN_DIR/demo-config.json"
NPM_BIN="/opt/homebrew/bin/npm"
NGROK_BIN="/opt/homebrew/bin/ngrok"
CURL_BIN="/usr/bin/curl"
LSOF_BIN="/usr/sbin/lsof"
KILL_BIN="/bin/kill"
PKILL_BIN="/usr/bin/pkill"
OPEN_BIN="/usr/bin/open"
APP_BUNDLE="$WIDGET_APP_PATH"
BUILT_WIDGET_BINARY="$WIDGET_DIR/.build/debug/AirPrompt"

# ngrok static domain — set NGROK_DOMAIN in backend/.env. ngrok's free tier gives
# one static domain per account: https://dashboard.ngrok.com/domains
[ -f "$BACKEND_DIR/.env" ] && set -a && . "$BACKEND_DIR/.env" && set +a
NGROK_DOMAIN="${NGROK_DOMAIN:?Set NGROK_DOMAIN in backend/.env (your free ngrok static domain)}"
PUBLIC_URL="https://$NGROK_DOMAIN"

mkdir -p "$RUN_DIR"

# Fast-path: cooperate with the com.airprompt.backend LaunchAgent.
# If the watchdog already has the backend AND the public tunnel healthy, don't
# fight it (no killing the watchdog / port). Just make sure the config files and
# widget are in place, open the widget, and exit cleanly.
if "$CURL_BIN" -sf http://127.0.0.1:8787/health >/dev/null 2>&1 \
   && "$CURL_BIN" -sf --max-time 5 "$PUBLIC_URL/health" >/dev/null 2>&1; then

  if [[ ! -s "$PUBLIC_URL_FILE" ]]; then
    echo "$PUBLIC_URL" > "$PUBLIC_URL_FILE"
  fi
  if [[ ! -s "$DEMO_CONFIG_FILE" ]]; then
    cat > "$DEMO_CONFIG_FILE" <<JSON
{"mobileURL":"$PUBLIC_URL","backendURL":"http://localhost:8787"}
JSON
  fi

  # Rebuild the widget only if sources/icon are newer than the built app.
  fp_needs_rebuild=0
  if [[ ! -x "$APP_BUNDLE/Contents/MacOS/AirPrompt" || ! -x "$BUILT_WIDGET_BINARY" ]]; then
    fp_needs_rebuild=1
  elif [[ "$BUILT_WIDGET_BINARY" -nt "$APP_BUNDLE/Contents/MacOS/AirPrompt" ]]; then
    fp_needs_rebuild=1
  elif find "$WIDGET_DIR/Sources" "$WIDGET_DIR/Package.swift" "$ROOT/assets/icon/AirPrompt.icns" -newer "$APP_BUNDLE/Contents/MacOS/AirPrompt" -print -quit 2>/dev/null | grep -q .; then
    fp_needs_rebuild=1
  fi

  if [[ "$fp_needs_rebuild" -eq 1 ]]; then
    FP_APP_PATH="$("$ROOT/.airprompt/build-widget-app.sh")"
  else
    FP_APP_PATH="$APP_BUNDLE"
  fi

  "$OPEN_BIN" "$FP_APP_PATH"
  echo "$FP_APP_PATH" > "$RUN_DIR/widget.path"

  echo "Air Prompt already running (managed by LaunchAgent); opened widget."
  exit 0
fi

cleanup_port() {
  local port="$1"
  local pids
  pids="$("$LSOF_BIN" -ti tcp:"$port" 2>/dev/null || true)"
  if [[ -n "$pids" ]]; then
    "$KILL_BIN" $pids 2>/dev/null || true
  fi
}

cleanup_name() {
  local pattern="$1"
  "$PKILL_BIN" -f "$pattern" 2>/dev/null || true
}

# Ensure no stale ngrok/start-demo/watchdog instances are left over —
# multiples would otherwise compete on port 8787 and the reserved domain.
cleanup_name "ngrok http"
cleanup_name "$ROOT/.airprompt/watchdog.sh"
# Don't kill the start-demo.sh we're currently in. Kill *other* start-demo.sh
# instances by PID, not by pattern, to avoid suicide.
for pid in $("$PKILL_BIN" -lf "$ROOT/.airprompt/start-demo.sh" 2>/dev/null | awk '{print $1}' || true); do
  [[ "$pid" != "$$" ]] && "$KILL_BIN" "$pid" 2>/dev/null || true
done

ensure_ngrok() {
  if [[ ! -x "$NGROK_BIN" ]]; then
    echo "ngrok not installed. Install with: brew install ngrok" >&2
    return 1
  fi
  # If a tunnel on the reserved domain is already healthy, reuse it.
  if "$CURL_BIN" -sf --max-time 3 "$PUBLIC_URL/health" >/dev/null 2>&1; then
    return 0
  fi
  cleanup_name "ngrok http"
  : > "$TUNNEL_LOG"
  "$NGROK_BIN" http 8787 --domain="$NGROK_DOMAIN" --log=stdout >>"$TUNNEL_LOG" 2>&1 &
  echo $! > "$RUN_DIR/ngrok.pid"
  for _ in {1..30}; do
    if "$CURL_BIN" -sf --max-time 3 "$PUBLIC_URL/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

needs_widget_rebuild() {
  [[ ! -x "$APP_BUNDLE/Contents/MacOS/AirPrompt" ]] && return 0
  [[ ! -x "$BUILT_WIDGET_BINARY" ]] && return 0
  [[ "$BUILT_WIDGET_BINARY" -nt "$APP_BUNDLE/Contents/MacOS/AirPrompt" ]] && return 0

  if find "$WIDGET_DIR/Sources" "$WIDGET_DIR/Package.swift" "$ROOT/assets/icon/AirPrompt.icns" -newer "$APP_BUNDLE/Contents/MacOS/AirPrompt" -print -quit 2>/dev/null | grep -q .; then
    return 0
  fi
  return 1
}

start_backend() {
  (
    cd "$BACKEND_DIR"
    APP_BASE_URL="$PUBLIC_URL" "$NPM_BIN" run dev >"$BACKEND_LOG" 2>&1
  ) &
  BACKEND_PID=$!
  echo "$BACKEND_PID" > "$RUN_DIR/backend.pid"
}

echo "Starting Air Prompt..."
cleanup_port 8787
cleanup_name "swift run AirPrompt"
cleanup_name "$APP_BUNDLE/Contents/MacOS/AirPrompt"

echo "1/3 Starting backend..."
start_backend
for _ in {1..30}; do
  "$CURL_BIN" -sf http://127.0.0.1:8787/health >/dev/null 2>&1 && break
  sleep 1
done
if ! "$CURL_BIN" -sf http://127.0.0.1:8787/health >/dev/null 2>&1; then
  echo "Backend failed to start. See $BACKEND_LOG"
  exit 1
fi

echo "2/3 Opening ngrok tunnel ($PUBLIC_URL)..."
if ! ensure_ngrok; then
  echo "ngrok failed to start. See $TUNNEL_LOG"
  [[ -f "$TUNNEL_LOG" ]] && sed -n '1,120p' "$TUNNEL_LOG"
  exit 1
fi
echo "$PUBLIC_URL" > "$PUBLIC_URL_FILE"
echo "Tunnel: $PUBLIC_URL"

cat > "$DEMO_CONFIG_FILE" <<JSON
{"mobileURL":"$PUBLIC_URL","backendURL":"http://localhost:8787"}
JSON

echo "3/3 Launching widget..."
if needs_widget_rebuild; then
  APP_PATH="$("$ROOT/.airprompt/build-widget-app.sh")"
else
  APP_PATH="$APP_BUNDLE"
fi
"$OPEN_BIN" "$APP_PATH"
echo "$APP_PATH" > "$RUN_DIR/widget.path"

echo
echo "Air Prompt is running."
echo "Public URL: $PUBLIC_URL"
echo
echo "Logs:"
echo "  backend: $BACKEND_LOG"
echo "  ngrok:   $TUNNEL_LOG"
echo "  app:     $APP_PATH"
