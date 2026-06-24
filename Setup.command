#!/bin/bash
# ===============================================================
# Air Prompt — one-click setup.
# Double-click this file on a fresh Mac. It will install everything,
# configure ngrok, write the backend .env, build the widget, and
# launch the demo. Safe to re-run; each step is idempotent.
# ===============================================================
set -uo pipefail

# Derive repo root from this script's location so the file works no matter
# where the user puts the folder.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

clear
echo "============================================================"
echo "  Air Prompt — first-run setup"
echo "  Repo: $ROOT"
echo "============================================================"
echo

step() { echo; echo ">>> $1"; }
ok()   { echo "    ✓ $1"; }
fail() { echo "    ✗ $1"; exit 1; }

# ---------- credentials: bring your own keys ----------
# Air Prompt is BYO-key and open-source — nothing is hardcoded. Grab free keys,
# then paste them when prompted (press Enter to keep an existing value):
#   • Deepgram (mobile speech-to-text):  https://console.deepgram.com
#   • Gemini   (transcript cleanup):     https://aistudio.google.com/apikey
#   • ngrok    (phone↔Mac tunnel):       https://dashboard.ngrok.com
#       authtoken: https://dashboard.ngrok.com/get-started/your-authtoken
#       static domain (free, 1/account): https://dashboard.ngrok.com/domains
step "API keys & ngrok (bring your own)"
ENV_FILE="$ROOT/backend/.env"
# Reuse anything already configured in backend/.env.
[ -f "$ENV_FILE" ] && set -a && . "$ENV_FILE" && set +a
ask() {  # ask VARNAME "human prompt"
  local _n="$1" _p="$2" _cur="${!1:-}" _in
  if [ -n "$_cur" ]; then ok "$_n already set (keeping)"; return; fi
  read -r -p "    $_p: " _in
  [ -z "$_in" ] && fail "$_n is required"
  printf -v "$_n" '%s' "$_in"
}
ask DEEPGRAM_API_KEY "Deepgram API key"
ask GEMINI_API_KEY   "Gemini API key"
ask NGROK_AUTHTOKEN  "ngrok authtoken"
ask NGROK_DOMAIN     "ngrok static domain (e.g. your-name.ngrok-free.dev)"
DEBUG_TOKEN="${DEBUG_TOKEN:-$(openssl rand -hex 16)}"
GEMINI_MODEL="${GEMINI_MODEL:-gemini-2.5-flash-lite}"
DEEPGRAM_MODEL="${DEEPGRAM_MODEL:-nova-3}"

# ---------- 1. Xcode CLI tools ----------
step "Xcode Command Line Tools"
if xcode-select -p >/dev/null 2>&1; then
  ok "already installed"
else
  echo "    Triggering install (a system dialog will appear)..."
  xcode-select --install 2>/dev/null || true
  echo "    Waiting for install to finish — accept the dialog if you see one."
  until xcode-select -p >/dev/null 2>&1; do sleep 5; done
  ok "installed"
fi

# ---------- 2. Homebrew ----------
step "Homebrew"
if command -v brew >/dev/null 2>&1; then
  ok "already installed"
else
  echo "    Installing Homebrew (you may be prompted for your password)..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || fail "Homebrew install failed"
fi
# Make sure brew is on PATH for the rest of this session (Apple Silicon default).
if [[ -x /opt/homebrew/bin/brew ]]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
  eval "$(/usr/local/bin/brew shellenv)"
fi
ok "brew at $(command -v brew)"

# ---------- 3. brew packages ----------
step "Required brew packages (node, ngrok)"
for pkg in node ngrok; do
  if brew list "$pkg" >/dev/null 2>&1; then
    ok "$pkg present"
  else
    echo "    Installing $pkg..."
    brew install "$pkg" || fail "brew install $pkg failed"
  fi
done

# ---------- 4. ngrok authtoken ----------
step "ngrok authtoken (shared)"
if ngrok config check 2>/dev/null | grep -q "$NGROK_AUTHTOKEN"; then
  ok "already configured"
else
  ngrok config add-authtoken "$NGROK_AUTHTOKEN" || fail "ngrok config failed"
  ok "configured"
fi

# ---------- 5. backend .env ----------
step "backend/.env"
cat > "$ENV_FILE" <<EOF
PORT=8787
APP_BASE_URL=https://$NGROK_DOMAIN
ALLOWED_ORIGINS=http://localhost:5173,http://localhost:8787,https://$NGROK_DOMAIN
SESSION_TTL_MS=1800000
NGROK_DOMAIN=$NGROK_DOMAIN

GEMINI_API_KEY=$GEMINI_API_KEY
GEMINI_MODEL=$GEMINI_MODEL

DEEPGRAM_API_KEY=$DEEPGRAM_API_KEY
DEEPGRAM_MODEL=$DEEPGRAM_MODEL
DEBUG_TOKEN=$DEBUG_TOKEN
EOF
ok "wrote $ENV_FILE"

# ---------- 6. Stable codesign identity ----------
step "Self-signed codesign identity (keeps Accessibility permission across rebuilds)"
"$ROOT/.airprompt/setup-signing.sh" || fail "setup-signing.sh failed"

# ---------- 7. npm install ----------
step "Installing npm dependencies"
( cd "$ROOT/backend"    && npm install --silent ) || fail "backend npm install failed"
ok "backend"
( cd "$ROOT/mobile-pwa" && npm install --silent ) || fail "mobile-pwa npm install failed"
ok "mobile-pwa"

# ---------- 8. Build mobile PWA ----------
step "Building mobile PWA"
( cd "$ROOT/mobile-pwa" && npm run build --silent ) || fail "mobile-pwa build failed"
ok "mobile-pwa/dist ready"

# ---------- 9. Build Mac widget + launcher .app ----------
step "Building Mac widget + launcher"
( cd "$ROOT/mac-widget" && ./build-app.sh ) >/dev/null || fail "widget build failed"
"$ROOT/.airprompt/build-launcher-app.sh" >/dev/null || fail "launcher build failed"
ok "Air Prompt.app + .airprompt/Air Prompt Widget.app rebuilt"

# ---------- 10. Launch the demo ----------
step "Starting backend, tunnel, and widget..."
echo
echo "    First-run permission prompts you'll need to grant:"
echo "      • Microphone           (when you first record)"
echo "      • Speech Recognition   (System Settings → Privacy & Security)"
echo "      • Accessibility        (System Settings → Privacy & Security → Accessibility)"
echo "      • Dictation enabled    (System Settings → Keyboard → Dictation)"
echo
echo "    The Terminal window can be closed once the widget appears."
echo

"$ROOT/.airprompt/start-demo.sh"

status=$?
echo
if [ $status -eq 0 ]; then
  echo "============================================================"
  echo "  Air Prompt is running. Look for the menubar waveform icon."
  echo "============================================================"
  exit 0
else
  echo "============================================================"
  echo "  Setup finished with status $status. Review the messages above."
  echo "============================================================"
  read -n 1 -s -r -p "Press any key to close..."
fi
