<p align="center">
  <img src="assets/icon/air-prompt-icon.svg" width="120" alt="Air Prompt">
</p>

<h1 align="center">Air Prompt</h1>

<p align="center">
  <b>Speak on your phone. Cleaned text pastes on your Mac.</b><br>
  On-device speech recognition · AI cleanup · QR pairing · auto-paste.
</p>

<p align="center">
  <img src="assets/walkthrough/00-hero.png" alt="Air Prompt hero">
</p>

---

## What it is

A cross-device dictation tool. Hold a button on your phone, speak, and the cleaned transcription appears in whichever Mac app has focus — email, Slack, code editor.

Audio never leaves the phone. The phone does on-device speech recognition (Deepgram via WebSocket); only the resulting text is relayed through a local Node backend to the Mac widget.

## How it works

1. Open the menu-bar widget on your Mac.
2. Tap the QR icon — the widget shows a pairing QR.
3. Scan it with your phone. The PWA opens.
4. Press and hold **Hold to talk**. Speak. Release.
5. Cleaned text auto-pastes into whichever Mac app was focused.

<p align="center">
  <img src="assets/walkthrough/07-prompt-vs-raw.png" alt="Raw vs Prompt mode">
</p>

## Install on a fresh Mac

**Double-click `Setup.command` at the repo root.** It installs Xcode CLI tools, Homebrew, Node, ngrok, configures your shared ngrok authtoken, writes `backend/.env`, sets up a stable codesign identity, installs npm deps, builds the mobile PWA, builds the Mac widget + launcher, and starts the demo.

Re-running is safe — every step is idempotent.

On first record, macOS will ask for Microphone, Speech Recognition, Accessibility, and Dictation permissions. Grant them in System Settings.

## Daily use

After setup, just double-click **`Air Prompt.app`** (or `Launch Air Prompt.command`) to start the backend, ngrok tunnel, and menu-bar widget.

The widget triggers recording on **long-press Control** (held ~0.6 s) or via its menu-bar toolbar.

## Architecture

```
phone PWA              mac widget
(Deepgram audio       (SwiftUI, AX paste)
 stream over WS)             │
     │                       │
     └────── WebSocket ──────┘
                  │
         ┌────────┴────────┐
         │ local Node      │
         │ backend (:8787) │
         └────────┬────────┘
                  │
        ┌─────────┼──────────┐
        │                    │
   Gemini API           Deepgram
   (cleanup,             (speech-to-text)
    prompt mode)
```

- **No auth.** Single-user; the ngrok tunnel URL is the secret.
- **No DB.** Sessions are in-memory with a 30-minute idle TTL.
- **Local only.** Everything runs on the Mac that opens the widget.

## Repo layout

- `mobile-pwa/` — phone-side PWA (Deepgram audio, html5-qrcode)
- `backend/` — Node + WebSocket + Gemini cleanup (local only)
- `mac-widget/` — SwiftUI widget + launcher
- `shared/` — versioned WS protocol types
- `.airprompt/` — bootstrap scripts (start-demo, watchdog, build, signing)
- `Setup.command` — one-click setup for a fresh Mac

## Prerequisites (handled by Setup.command)

- macOS 14+
- Xcode Command Line Tools
- Node 20+
- ngrok (with the shared authtoken)
- A self-signed codesign identity (`.airprompt/setup-signing.sh`)

## Local development

```bash
# Backend
cd backend && npm install && npm run dev

# Mobile PWA
cd mobile-pwa && npm install && npm run dev

# Widget (from Xcode-friendly path)
cd mac-widget && swift run AirPrompt
```

## Tests

```bash
cd backend && npm test
```

## License

MIT.
