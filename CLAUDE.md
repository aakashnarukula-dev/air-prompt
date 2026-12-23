# CLAUDE.md — Air Prompt

Cross-device dictation. Speak on your phone (on-device speech-to-text via **Deepgram**),
the transcript is AI-cleaned (**Gemini**) and auto-pasted into the focused Mac app. Three
parts + shared types:

| Path | What | Stack |
|------|------|-------|
| `backend/` | WebSocket relay + AI cleanup | Node / TypeScript |
| `mobile-pwa/` | Phone capture UI | Vite / TypeScript PWA |
| `mac-widget/` | Menu-bar widget (the "app") | SwiftUI (SwiftPM), `LSUIElement` |
| `shared/` | Protocol types | TypeScript |

## Installing on a fresh Mac — "clone and install the app" (READ FIRST)

When the user says **"clone this repo and install the app"**, they mean: build the **Mac
menu-bar widget** as a **double-clickable `/Applications/Air Prompt.app`** — NOT just
`npm install`. The widget is a menu-bar app (`LSUIElement` → **no Dock icon**; it shows a
waveform icon in the menu bar). It is a CLIENT — to actually dictate it needs the backend
running + macOS permissions (see "To actually USE it" below).

**Two apps exist in this repo — build the WIDGET, not the launcher:**
- **widget** (`.airprompt/build-widget-app.sh`) → the standalone menu-bar client
  (`com.airprompt.widget`), defaults to `http://localhost:8787`. **This is what "install
  the app" means.**
- launcher (`.airprompt/build-launcher-app.sh`) → a dev-Mac-only wrapper that boots the
  local backend+ngrok+widget via `Setup.command`. It is not a distributable app; do NOT
  install this one to `/Applications`.

### Environment gotchas (verified 2026-07)
- **Clone with `gh`** — private repo; `git clone https://…` fails (no creds / no SSH keys).
  Use `gh repo clone aakashnarukula-dev/air-prompt`.
- **Node 22 LTS for backend/PWA npm work.** System `node` may be too new (v26+). Prepend
  `export PATH="/opt/homebrew/opt/node@22/bin:$PATH"` (`brew install node@22`).
- **Swift toolchain** builds the widget — `/usr/bin/swift` (Xcode Command Line Tools),
  already present. No full Xcode needed.
- **Signing.** Run `.airprompt/setup-signing.sh` once for this Mac. Local updates
  use the same login keychain certificate and bundle identifier. Keep the fingerprint
  under Application Support. The widget builder includes both icons before signing.
  Preserve that signature when copying the app to Applications.

### Full install (copy-paste)
```bash
export PATH="/opt/homebrew/opt/node@22/bin:$PATH"
cd ~/developer
gh repo clone aakashnarukula-dev/air-prompt
cd air-prompt
( cd backend && npm install ) && ( cd mobile-pwa && npm install )

# --- build the menu-bar widget as /Applications/Air Prompt.app ---
./.airprompt/setup-signing.sh
widget="$(./.airprompt/build-widget-app.sh)"
ditto "$widget" "/Applications/Air Prompt.app"

# --- make the icon render + register the app ---
touch "/Applications/Air Prompt.app"
/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -f "/Applications/Air Prompt.app"
killall Finder Dock 2>/dev/null || true
```
First launch: right-click → **Open**; it appears as a **waveform icon in the menu bar**
(no Dock icon — by design). If the `/Applications` icon is blank, it's a Finder icon cache;
the `lsregister` + `killall Finder Dock` above fixes it.

### To actually USE it (needs backend + permissions — the user supplies secrets)
- Run **`./Setup.command`** once (double-click) — installs Homebrew/ngrok, writes
  `backend/.env` (prompts for your **Deepgram** + **Gemini** + **ngrok** keys), builds
  everything, and starts backend+tunnel+widget. All BYO-key; nothing is hardcoded. Do NOT
  guess or invent these secrets.
- Grant macOS **Microphone**, **Speech Recognition**, **Accessibility**
  (System Settings → Privacy & Security) and enable **Dictation** (Keyboard).
- Backend URL resolution (`mac-widget/Sources/AirPrompt/AppConfig.swift`):
  `~/Library/Application Support/Air Prompt/config.json` (`backendURL`) if present, else
  `$AIR_PROMPT_BACKEND_URL`, else `http://localhost:8787` (correct on the dev Mac).

## Widget UI (current — `WidgetView.swift`)

The pill sits bottom-right and **follows the cursor across monitors** (`ScreenFollower`
polls `NSEvent.mouseLocation` every 400ms and moves the window to the cursor's display's
bottom-right on a monitor change; pauses while focused/hovered). Left→right it has:

- **Waveform** = the mic/record toggle (there is **no separate mic icon** anymore). Tap to
  start/stop; white at rest, **red while recording**, animates while recording/speaking.
  Wrapped with `.contentShape(Rectangle())` so the whole area is clickable (thin bars alone
  missed taps).
- **AI copy** — filled clipboard with a blue **`sparkles`** badge + blue chip; pastes the
  Gemini-**cleaned** text (`store.lastText`).
- **Raw copy** — plain outline clipboard; pastes the **raw** transcript (`store.lastRawText`).
- **✕** — close (`stopDemo`).

On launch, `applicationDidFinishLaunching` calls `AccessibilityService.requestIfNeeded()`.
If auto-paste access is missing, macOS receives the request and the app opens
the settings pane. The user controls the switch. Recheck access before sending ⌘V.

> Grant Accessibility to the installed widget on the first signed install.
> Verify that subsequent builds have the same designated requirement with
> `codesign -d -r- "/Applications/Air Prompt.app"`. The staged DMG copy is signed
> separately and should not replace the locally signed widget on the build Mac.

## Backend runtime — keep it alive (Option 1, recommended)

The backend must be up on **`:8787`** for cleanup + delivery; the widget connects to
`ws://localhost:8787/ws`. **Don't rely on scale-to-zero hosts** (Fly/Render free) — they
idle-stop and the socket goes half-open ("dictation loads forever after idle"). For a
reliable local setup:

```bash
bash .airprompt/install-backend-agent.sh
```
Installs a ngrok-free **`com.airprompt.backend` LaunchAgent** (`RunAtLoad` + `KeepAlive`)
that runs `node backend/dist/backend/src/server.js` (Node 22), auto-restarts on crash, and
survives sleep/reboot. Needs `backend/.env` with **`GEMINI_API_KEY` + `DEEPGRAM_API_KEY`**
(both required or the backend refuses to boot). Uninstall:
`launchctl bootout gui/$(id -u)/com.airprompt.backend && rm ~/Library/LaunchAgents/com.airprompt.backend.plist`.

**Phone** dictation additionally needs a public tunnel to `:8787` — either the repo's ngrok
path (`Setup.command`, needs `NGROK_DOMAIN`) or a Cloudflare **named** tunnel (stable
hostname; better than ngrok-free). Mac-local dictation needs no tunnel.

## Build / test (dev)
Run all npm/build under Node 22 (`export PATH="/opt/homebrew/opt/node@22/bin:$PATH"`).
- Backend: `cd backend && npm run build` (tsc), `npm test` (vitest).
- PWA: `cd mobile-pwa && npm run build`.
- Widget: `cd mac-widget && ./build-app.sh [release]`, or `swift run AirPrompt` for a quick
  dev run (long-running GUI — don't spawn it from an automated/headless context).
