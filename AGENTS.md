# Air Prompt

Air Prompt contains a macOS dictation widget, a phone PWA and a Node backend. Start with the [fresh Mac installer](README.md#install-on-a-fresh-mac) or run the checks below for the component you are changing. Use the [project notes](CLAUDE.md) for pairing, signing, and demo lifecycle.

- Backend: from `backend/` run `npm ci`, `npm test`, and `npm run dev` when you need the local API.
- Phone PWA: follow the [local development commands](README.md#local-development) from `mobile-pwa/`.
- Widget: from `mac-widget/` run `swift run AirPrompt` after setting up the Mac prerequisites.

Use the documented local environment for speech keys and the tunnel token. Check local health and pairing with sample audio before exposing the demo.
