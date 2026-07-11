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
- **Signing.** The build **ad-hoc** signs by default, which works. The repo's
  `.airprompt/setup-signing.sh` creates a stable self-signed "AirPrompt Local Dev" identity
  so macOS Accessibility permission survives rebuilds — but its keychain-partition step
  needs the user's **login password INTERACTIVELY**, so it can't be automated headlessly and
  falls back to ad-hoc. Ad-hoc is fine; the only cost is re-granting Accessibility after a
  rebuild. Tell the user they can run `setup-signing.sh` in a real Terminal once for the
  stable identity.
- **Menu-bar icon.** `build-widget-app.sh` only copies `MenuBarTemplateIcon.png` if a
  prebuilt `.airprompt/Air Prompt Widget.app` already exists. On a fresh clone it doesn't,
  so copy `assets/icon/MenuBarTemplateIcon.png` into the built bundle's `Resources/` and
  **RE-SIGN** (adding a file after signing invalidates the signature).

### Full install (copy-paste)
```bash
export PATH="/opt/homebrew/opt/node@22/bin:$PATH"
cd ~/developer
gh repo clone aakashnarukula-dev/air-prompt
cd air-prompt
( cd backend && npm install ) && ( cd mobile-pwa && npm install )

# --- build the menu-bar widget as /Applications/Air Prompt.app ---
./.airprompt/build-widget-app.sh            # → ./Air Prompt.app (ad-hoc signed)
cp assets/icon/MenuBarTemplateIcon.png "Air Prompt.app/Contents/Resources/" 2>/dev/null || true
xattr -cr "Air Prompt.app"
codesign --force --deep --sign - --identifier com.airprompt.widget "Air Prompt.app"   # re-sign after adding the icon
rm -rf "/Applications/Air Prompt.app"
cp -R "Air Prompt.app" /Applications/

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

## Build / test (dev)
Run all npm/build under Node 22 (`export PATH="/opt/homebrew/opt/node@22/bin:$PATH"`).
- Backend: `cd backend && npm run build` (tsc), `npm test` (vitest).
- PWA: `cd mobile-pwa && npm run build`.
- Widget: `cd mac-widget && ./build-app.sh [release]`, or `swift run AirPrompt` for a quick
  dev run (long-running GUI — don't spawn it from an automated/headless context).
