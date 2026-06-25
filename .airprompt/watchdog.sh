#!/usr/bin/env bash
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_DIR="$ROOT/.run"
BACKEND_DIR="$ROOT/backend"
BACKEND_LOG="$RUN_DIR/backend.log"
TUNNEL_LOG="$RUN_DIR/ngrok.log"
PUBLIC_URL_FILE="$RUN_DIR/public_url"
DEMO_CONFIG_FILE="$RUN_DIR/demo-config.json"
# ngrok static domain — OPTIONAL. Set NGROK_DOMAIN in backend/.env (free tier
# gives one) to expose the backend for mobile pairing. Absent/empty is fine: the
# backend still runs on localhost for the Mac widget; only the tunnel is skipped.
# A hard `:?` requirement here used to abort the whole watchdog — and with it the
# backend the Mac depends on — whenever the var was missing, so the widget loaded
# forever. Degrade gracefully instead.
[ -f "$BACKEND_DIR/.env" ] && set -a && . "$BACKEND_DIR/.env" && set +a
NGROK_DOMAIN="${NGROK_DOMAIN:-}"
if [ -n "$NGROK_DOMAIN" ]; then
  TUNNEL_ENABLED=1
  PUBLIC_URL="https://$NGROK_DOMAIN"
else
  TUNNEL_ENABLED=0
  PUBLIC_URL="http://localhost:8787"
fi
mkdir -p "$RUN_DIR"
if [[ -f "$RUN_DIR/watchdog.pid" ]]; then
  prev="$(cat "$RUN_DIR/watchdog.pid" 2>/dev/null || true)"
  [[ -n "$prev" && "$prev" != "$$" ]] && /bin/ps -p "$prev" >/dev/null 2>&1 && /bin/kill "$prev" 2>/dev/null || true
fi
echo $$ > "$RUN_DIR/watchdog.pid"

is_backend_up() { /usr/bin/curl -sf http://127.0.0.1:8787/health >/dev/null 2>&1; }
ngrok_alive() { /usr/bin/pgrep -f "ngrok http 8787 --domain=$NGROK_DOMAIN" >/dev/null 2>&1; }
is_tunnel_up() { ngrok_alive && /usr/bin/curl -sf --max-time 6 "$PUBLIC_URL/health" >/dev/null 2>&1; }

start_backend() {
  for pid in $(/usr/sbin/lsof -ti tcp:8787 2>/dev/null); do
    pname=$(/bin/ps -p "$pid" -o comm= 2>/dev/null || true)
    case "$pname" in *node*) /bin/kill "$pid" 2>/dev/null || true;; esac
  done
  sleep 2
  ( cd "$BACKEND_DIR"; APP_BASE_URL="$PUBLIC_URL" /opt/homebrew/bin/npm run dev >>"$BACKEND_LOG" 2>&1 ) &
  echo $! > "$RUN_DIR/backend.pid"
  for _ in {1..25}; do is_backend_up && return 0; sleep 1; done
  return 1
}

start_tunnel() {
  /usr/bin/pkill -f "ngrok http" 2>/dev/null || true
  sleep 1
  : > "$TUNNEL_LOG"
  /opt/homebrew/bin/ngrok http 8787 --domain="$NGROK_DOMAIN" --log=stdout >>"$TUNNEL_LOG" 2>&1 &
  echo $! > "$RUN_DIR/ngrok.pid"
  for _ in {1..30}; do
    if /usr/bin/curl -sf --max-time 4 "$PUBLIC_URL/health" >/dev/null 2>&1; then
      echo "$PUBLIC_URL" > "$PUBLIC_URL_FILE"
      cat > "$DEMO_CONFIG_FILE" <<JSON
{"mobileURL":"$PUBLIC_URL","backendURL":"http://localhost:8787"}
JSON
      return 0
    fi
    sleep 1
  done
  return 1
}

ensure_config_files() {
  if [[ ! -s "$PUBLIC_URL_FILE" ]]; then
    echo "$PUBLIC_URL" > "$PUBLIC_URL_FILE"
  fi
  if [[ ! -s "$DEMO_CONFIG_FILE" ]]; then
    cat > "$DEMO_CONFIG_FILE" <<JSON
{"mobileURL":"$PUBLIC_URL","backendURL":"http://localhost:8787"}
JSON
  fi
}

while true; do
  if [[ "$TUNNEL_ENABLED" == "1" ]]; then
    is_tunnel_up || start_tunnel
  fi
  is_backend_up || start_backend
  ensure_config_files
  sleep 15
done
