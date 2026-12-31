<p align="center">
  <img src="assets/icon/air-prompt-icon.svg" width="120" alt="Air Prompt">
</p>

<h1 align="center">Air Prompt</h1>

<p align="center">
  <b>Dictate on your Mac. Paste the cleaned text into your active app.</b>
</p>

Air Prompt is a native SwiftUI menu-bar app with a floating, draggable window.
Mac dictation uses Apple Speech, which may process audio on the device or on Apple servers.
The default cleanup model is **GPT-6.2 Sol** with low reasoning effort through the locally installed Codex CLI
signed in with ChatGPT. When recording starts, the widget prepares a temporary Codex session over
standard input and output. It sends one cleanup request on the standard service tier
after Apple Speech finishes. Only the final transcript is sent to Codex. No audio
or interim guesses are sent. The session closes after use. Each cleanup counts
toward the signed-in plan's Codex usage. If the session cannot be prepared, the
widget can still use `codex exec` before any cleanup request has been sent.

## Install on a fresh Mac

For Mac-only use, install the standalone Apple Command Line Tools and a current
[Codex CLI](https://developers.openai.com/codex/cli/). Sign in with ChatGPT using
`codex login`. Confirm that `codex login status` shows ChatGPT and that your plan
has access to `gpt-6.2-sol`. For local installs, set up signing once per Mac, then
build the release widget from the repository root.

```bash
./.airprompt/setup-signing.sh
widget="$(./.airprompt/build-widget-app.sh)"
ditto "$widget" "/Applications/Air Prompt.app"
open "/Applications/Air Prompt.app"
```

The setup script creates a local code-signing key in the login keychain and records
the certificate fingerprint in `~/Library/Application Support/Air Prompt/signing-identity.sha1`.
Keep the key and fingerprint for subsequent builds. The first switch from ad-hoc
signing may require granting Accessibility again. For updates, quit the widget,
rebuild and replace the app at the same path. The builder stops if the configured
key cannot sign. A fresh checkout without signing setup can still build ad hoc.

The standalone widget needs
macOS 14 or later. It works without Node, ngrok, Gemini or Deepgram credentials.
The CLI must be installed in `~/.local/bin`, a standard Homebrew bin directory or
the Codex app's Resources directory.

## Daily use

Right-click the **menu-bar waveform** and select **Use Notch Mode** to switch
from the floating widget to a strip at the top of each display. Select
**Use Widget** to switch back, or **Hide Notch** to hide the strip temporarily.
The choice survives relaunches. The character naps when idle, with little mint
Zs drifting from its mouth. It cups its ear when listening.
During processing it taps its chin while the mint waveform ripples.
After successful cleanup, the mint waveform glow fades in 0.6 seconds.
The character raises both hands, bounces and settles back to sleep.
With Reduce Motion enabled, the poses and processing waveform stay still.
Click the waveform on its right to start or stop. The strip fits around the
camera and mirrors the same controls in each external display’s menu bar.
All displays share one recording session. You can start on one and stop on another.
The floating widget has two manual paste buttons and remembers its position
when you drag it.

Click the character once for a wink. Two or three quick taps surprise it.
Four or more rapid taps make it grumpy. Leave it alone for a moment to let it
settle. These clicks never toggle dictation. The character stays silent while
the mic is open. To mute just the tap sounds, right-click the menu-bar waveform
in Notch Mode and turn off **Character Sounds**.

1. Drag anywhere on the widget, including the buttons, to move it. Click without dragging to use a button. It remembers a location per display. With Accessibility access enabled, you can park it in the space on either side of the bottom Dock.
2. Click the waveform to start and stop, or double-tap Control. A rising chime
   confirms the microphone is on. A descending sound plays when it stops.
   Right-click the menu-bar waveform and uncheck **Microphone Sounds** for silence.
   Grant Microphone and Speech Recognition when asked. Enable Dictation in
   System Settings if needed.
3. On launch, Air Prompt checks auto-paste access. If missing, it requests access
   and opens **Device Control and Data Access** (called **Accessibility** on earlier
   macOS versions). Enable **Air Prompt** manually. The next paste checks again.
   Use **Enable Auto-Paste…** in the waveform menu to reopen the pane while running.
   The sparkle button pastes cleaned text and the plain clipboard pastes raw text.
4. While recording, the mint green bars follow microphone volume and flatten during pauses.
   During processing, a mint green ripple travels across the bars (steady with Reduce Motion).
   The floating widget also shows a rotating mint border. After successful cleanup,
   the thin border and waveform glow fade in 0.6 seconds.
   After 30 seconds without new speech, Air Prompt stops the Mac microphone,
   cleans the transcript and pastes it. New words restart the countdown. If
   sound is present at the deadline, speech recognition gets one extra second.
   If no words were recognized, Air Prompt leaves the clipboard untouched.
   If ChatGPT fails or takes more than eight seconds, the widget pastes the original
   transcript once. A late result cannot paste a second copy. If you change apps or
   copy something while waiting, choose the appropriate clipboard button to paste.
   Hover over the waveform for details. Air Prompt never falls back to a paid API key.
5. Right-click the menu-bar waveform and choose **Hide Widget** to hide it. Reopen it
   with a left-click or choose **Show Widget** from the menu. The menu also lets you choose the
   cleanup provider, opt into login startup or quit.

## Optional phone and server setup

**Setup.command** installs and builds the phone demo, Node backend, ngrok tunnel,
launcher and separate widget. It prompts for service credentials. The demo launcher
is built at the repository root. Standalone builds stay in a hidden build directory.
The launcher opens its client from `.airprompt/Air Prompt Widget.app`.

For phone pairing, enable **Connect Phone Backend** on the Mac and open the configured
tunnel URL on your phone. Keep the URL private. Anyone who can reach this single-user
server can request the active session. Sessions expire after 30 minutes without activity.

Phone audio goes to Deepgram (default `nova-3`). Phone Prompt mode uses Gemini
(default `gemini-2.5-flash-lite`). Phone requests never invoke the Mac's Codex CLI.
Unchecking **Use ChatGPT for Mac Dictation** also routes Mac transcripts through the
configured Gemini backend. The backend requires both service keys in `backend/.env`.

## Repo layout

- `mobile-pwa/` — phone-side PWA (Deepgram audio, html5-qrcode)
- `backend/` — Node + WebSocket + Gemini cleanup (local only)
- `mac-widget/` — SwiftUI widget + launcher
- `shared/` — versioned WS protocol types
- `.airprompt/` — bootstrap scripts (start-demo, watchdog, build, signing)
- `Setup.command` — one-click setup for a fresh Mac

## Phone demo prerequisites (handled by Setup.command)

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
cd ../mac-widget && swift test
# Optional live test consumes signed-in ChatGPT usage
AIR_PROMPT_LIVE_TEST=1 swift test --filter liveSubscriptionCleanup
```

## License

MIT.
