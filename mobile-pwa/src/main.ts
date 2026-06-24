import { AudioCapture } from "./audio-capture.js";
import { WsClient } from "./ws-client.js";
import { extractSessionId, extractPairToken } from "./qr.js";

type Mode = "raw" | "prompt";

const WS_URL = import.meta.env.VITE_BACKEND_WS_URL || `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws`;
const SW_VERSION_EXPECTED = "v12";

// First thing: if the controlling SW is older than what we shipped, nuke it so
// /health and /ws aren't intercepted by stale logic. This was the root cause of
// "HTTP works but WS handshake failed" — old SW (v6/v7) had no /ws skip rule.
(async () => {
  if (!("serviceWorker" in navigator) || !navigator.serviceWorker.controller) return;
  try {
    const ver = await new Promise<string | null>((resolve) => {
      const ch = new MessageChannel();
      const t = setTimeout(() => resolve(null), 600);
      ch.port1.onmessage = (e) => { clearTimeout(t); resolve(e.data?.version ?? null); };
      navigator.serviceWorker.controller!.postMessage({ type: "version" }, [ch.port2]);
    });
    if (ver !== SW_VERSION_EXPECTED) {
      const regs = await navigator.serviceWorker.getRegistrations();
      await Promise.all(regs.map((r) => r.unregister()));
      if ("caches" in window) {
        const keys = await caches.keys();
        await Promise.all(keys.map((k) => caches.delete(k)));
      }
      location.reload();
    }
  } catch { /* ignore */ }
})();

const recordView = document.getElementById("record-view") as HTMLElement;
const statusEl = document.getElementById("status") as HTMLElement;
const interimEl = document.getElementById("interim") as HTMLElement;
const talkBtn = document.getElementById("talk-btn") as HTMLButtonElement;
const rawModeBtn = document.getElementById("mode-raw") as HTMLButtonElement;
const promptModeBtn = document.getElementById("mode-prompt") as HTMLButtonElement;
const canvasEl = document.getElementById("visualizer") as HTMLCanvasElement;

const capture = new AudioCapture();
const ws = new WsClient();

async function copyToClipboard(text: string) {
  if (!text) return;
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return;
    }
  } catch { /* fall through */ }
  try {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    document.execCommand("copy");
    document.body.removeChild(ta);
  } catch { /* ignore */ }
}

let mode: Mode = (localStorage.getItem("airprompt-mode") as Mode) || "prompt";
const sessionId = extractSessionId(location.href);
const pairToken = extractPairToken(location.href);

let visualizerAnimId: number | null = null;
let visualizerEnergy = 0;
let chunkCount = 0;
let sawTranscript = false;

function show(el: HTMLElement) { el.hidden = false; }

function updateModeUi() {
  const isPrompt = mode === "prompt";
  rawModeBtn.classList.toggle("active", !isPrompt);
  promptModeBtn.classList.toggle("active", isPrompt);
  rawModeBtn.setAttribute("aria-selected", String(!isPrompt));
  promptModeBtn.setAttribute("aria-selected", String(isPrompt));
}
updateModeUi();

function setMode(next: Mode) {
  if (mode === next) return;
  mode = next;
  localStorage.setItem("airprompt-mode", mode);
  updateModeUi();
  ws.sendMode(mode);
}
rawModeBtn.addEventListener("click", () => setMode("raw"));
promptModeBtn.addEventListener("click", () => setMode("prompt"));

let isTalking = false;
talkBtn.textContent = "Speak";
talkBtn.addEventListener("click", () => {
  if (isTalking) stopTalk(); else startTalk();
});

async function startTalk() {
  if (isTalking) return;
  isTalking = true;
  chunkCount = 0;
  talkBtn.classList.add("live");
  talkBtn.textContent = "Stop";
  statusEl.textContent = "Listening";
  interimEl.textContent = "Listening… speak now.";
  startVisualizer();
  try {
    await capture.start({
      onChunk: (pcm) => {
        chunkCount++;
        if (!ws.isOpen()) {
          interimEl.textContent = `WS not open — chunks dropped (${chunkCount})`;
          return;
        }
        ws.sendBinary(pcm);
        if (chunkCount === 1) interimEl.textContent = "Streaming audio…";
      },
      onError: (msg) => { statusEl.textContent = `Mic error: ${msg}`; interimEl.textContent = msg; stopTalk(); },
    });
    ws.audioStart(capture.sampleRate);
    // safety: if no interim within 4s, surface a diagnostic
    setTimeout(() => {
      if (isTalking && chunkCount > 0 && !sawTranscript) {
        interimEl.textContent = `Sent ${chunkCount} chunks but no transcript yet — check backend reachability.`;
      }
    }, 4000);
  } catch {
    stopTalk();
  }
}

function stopTalk() {
  if (!isTalking) return;
  isTalking = false;
  try { ws.audioStop(); } catch { /* ignore */ }
  capture.stop();
  stopVisualizer();
  talkBtn.classList.remove("live");
  talkBtn.textContent = "Speak";
  if (statusEl.textContent === "Listening") statusEl.textContent = "Idle";
}

show(recordView);
if (sessionId && pairToken) {
  resizeCanvas();
  bootstrap(sessionId, pairToken);
} else {
  // No QR params — try to discover an active Mac session via the backend. This
  // makes a single bookmarked tunnel URL work as a stable entry point: the
  // status indicator below shows Active / Expired based on whether the Mac
  // widget is currently online.
  resizeCanvas();
  discoverActiveSession();
}

async function discoverActiveSession() {
  statusEl.textContent = "Checking…";
  interimEl.textContent = "Looking for your Mac…";
  talkBtn.disabled = true;
  const poll = async () => {
    try {
      const r = await fetch("/api/active-session?t=" + Date.now(), { cache: "no-store" });
      if (!r.ok) throw new Error("status " + r.status);
      const data = await r.json();
      if (data.active && data.sessionId && data.pairToken) {
        statusEl.textContent = "Active";
        interimEl.textContent = "Mac is online. Tap Speak to dictate.";
        bootstrap(data.sessionId, data.pairToken);
        return;
      }
      statusEl.textContent = "Expired";
      interimEl.innerHTML = `<b>Mac app is not open.</b><br><br>Launch <b>Air Prompt</b> on your Mac, then refresh this page.<br><br><button id="retry-btn" style="padding:14px 24px;border-radius:12px;border:0;background:#48bbff;color:#000;font-size:16px;font-weight:700;margin-top:8px">Retry</button>`;
      talkBtn.disabled = true;
      document.getElementById("retry-btn")?.addEventListener("click", discoverActiveSession);
    } catch (e: any) {
      statusEl.textContent = "Offline";
      interimEl.textContent = `Cannot reach server: ${e?.message ?? e}`;
      talkBtn.disabled = true;
    }
  };
  await poll();
}

async function recoverFromBadCache(message: string) {
  // Re-probe /health WITHOUT the ngrok-skip header so we see whether the tunnel
  // is actually serving the abuse-interstitial page (cookie missing).
  let healthBody = "";
  let healthOk = false;
  try {
    const r = await fetch("/health?t=" + Date.now(), { cache: "no-store" });
    healthBody = await r.text();
    if (r.ok) {
      try { healthOk = JSON.parse(healthBody).ok === true; } catch { /* not JSON */ }
    }
  } catch { /* ignore */ }

  // If the body looks like ngrok's interstitial, we need the user to click
  // "Visit Site" to set the cookie that lets WS through.
  const isNgrokWarning = healthBody.includes("ngrok-free.dev") && (healthBody.includes("You are about to visit") || healthBody.includes("ERR_NGROK_6024") || healthBody.includes("data-payload"));
  if (!healthOk && isNgrokWarning) {
    statusEl.textContent = "Tap to accept";
    interimEl.innerHTML = `<b>ngrok is showing its security warning.</b><br><br>Tap the button below — it opens the same URL in a new tab. Tap <b>Visit Site</b> on the page that appears, then come back to this tab and tap <b>Reload</b>.<br><br><button id="fix-btn" style="padding:14px 24px;border-radius:12px;border:0;background:#48bbff;color:#000;font-size:16px;font-weight:700;margin-top:8px">Open ngrok page</button> &nbsp; <button id="reload-btn" style="padding:14px 24px;border-radius:12px;border:1px solid #555;background:transparent;color:#fff;font-size:16px;font-weight:700">Reload</button>`;
    talkBtn.disabled = true;
    document.getElementById("fix-btn")?.addEventListener("click", () => {
      window.open(location.origin + "/", "_blank");
    });
    document.getElementById("reload-btn")?.addEventListener("click", () => {
      doFullReset();
    });
    return;
  }
  if (!healthOk) {
    await showBadHost(message);
    return;
  }
  // Health works but WS fails — likely missing ngrok cookie or SW cached an old
  // /health response. Offer a one-tap fix.
  statusEl.textContent = "WS blocked";
  interimEl.innerHTML = `<b>HTTP works but WebSocket is blocked.</b><br><br>Most likely the ngrok security cookie is missing. Tap <b>Fix it</b> to clear cached state and reload.<br><br><button id="fix-btn" style="padding:14px 24px;border-radius:12px;border:0;background:#48bbff;color:#000;font-size:16px;font-weight:700;margin-top:8px">Fix it</button>`;
  talkBtn.disabled = true;
  document.getElementById("fix-btn")?.addEventListener("click", doFullReset);
}

async function doFullReset() {
  statusEl.textContent = "Resetting…";
  interimEl.textContent = "Clearing service worker + caches…";
  try {
    if ("serviceWorker" in navigator) {
      const regs = await navigator.serviceWorker.getRegistrations();
      await Promise.all(regs.map((r) => r.unregister()));
    }
    if ("caches" in window) {
      const keys = await caches.keys();
      await Promise.all(keys.map((k) => caches.delete(k)));
    }
  } catch { /* ignore */ }
  setTimeout(() => location.reload(), 300);
}

async function bootstrap(sid: string, pt: string) {
  // First probe WITHOUT the ngrok bypass header — that way if ngrok is showing
  // its warning interstitial (cookie missing), we detect it before trying WS,
  // because WS upgrades can't include custom headers from a browser.
  try {
    const r = await fetch("/health?t=" + Date.now(), { cache: "no-store" });
    const text = await r.text();
    if (text.includes("ngrok-free.dev") && (text.includes("You are about to visit") || text.includes("ERR_NGROK_6024") || text.includes("data-payload"))) {
      return showNgrokWarningUI();
    }
    let json: any;
    try { json = JSON.parse(text); } catch {
      return showBadHost("/health did not return JSON — wrong tunnel?");
    }
    if (!json || json.ok !== true) {
      return showBadHost(`/health returned ${text.slice(0, 80)}`);
    }
  } catch (e: any) {
    statusEl.textContent = "Offline";
    interimEl.textContent = `Cannot reach server: ${e?.message ?? e}`;
    talkBtn.disabled = true;
    return;
  }
  connectWs(sid, pt);
}

function showNgrokWarningUI() {
  statusEl.textContent = "Tap to accept";
  interimEl.innerHTML = `<b>ngrok is showing its security warning.</b><br><br>Tap <b>Open ngrok page</b>. On the new tab, tap <b>Visit Site</b>. Then come back here and tap <b>Reload</b>.<br><br><button id="fix-btn" style="padding:14px 24px;border-radius:12px;border:0;background:#48bbff;color:#000;font-size:16px;font-weight:700;margin:8px 4px">Open ngrok page</button><button id="reload-btn" style="padding:14px 24px;border-radius:12px;border:1px solid #555;background:transparent;color:#fff;font-size:16px;font-weight:700;margin:8px 4px">Reload</button>`;
  talkBtn.disabled = true;
  document.getElementById("fix-btn")?.addEventListener("click", () => {
    window.open(location.origin + "/", "_blank");
  });
  document.getElementById("reload-btn")?.addEventListener("click", () => {
    location.reload();
  });
}

async function showBadHost(detail: string) {
  statusEl.textContent = "WRONG HOST";
  interimEl.innerHTML = `<b>This page loaded from <code>${location.host}</code>, which isn't serving the backend.</b><br><br>${detail}<br><br>Scan the QR from your Mac widget for the current URL.`;
  talkBtn.disabled = true;
  try {
    if ("serviceWorker" in navigator) {
      const regs = await navigator.serviceWorker.getRegistrations();
      await Promise.all(regs.map((r) => r.unregister()));
    }
    if ("caches" in window) {
      const keys = await caches.keys();
      await Promise.all(keys.map((k) => caches.delete(k)));
    }
  } catch { /* ignore */ }
}

async function connectWs(sid: string, pt: string) {
  await ws.connect(WS_URL, { pairToken: pt }, "mobile", sid, {
    onPaired: (_sid, peerConnected) => {
      statusEl.textContent = peerConnected ? "Paired" : "Waiting for widget";
      talkBtn.disabled = false;
      // Server-side session.mode defaults to "raw". Push the phone's current
      // toggle on every pair so Gemini cleanup actually runs when the user
      // expects Prompt mode.
      ws.sendMode(mode);
    },
    onFinal: (text, _mode, deliveryId) => {
      sawTranscript = true;
      interimEl.textContent = text;
      ws.ack(deliveryId);
      copyToClipboard(text);
    },
    onInterim: (text) => { sawTranscript = true; interimEl.textContent = text; },
    onError: (code, message) => {
      if (code === "not_found") {
        statusEl.textContent = "Pairing expired";
        interimEl.textContent = "Rescan the QR code from your Mac widget.";
        talkBtn.disabled = true;
      } else if (code === "ws_fail") {
        recoverFromBadCache(message);
      } else {
        statusEl.textContent = `Err ${code}`;
        interimEl.textContent = message || code;
      }
    },
    onClose: (code, reason) => {
      if (statusEl.textContent === "Paired" || statusEl.textContent === "Waiting for widget") {
        statusEl.textContent = `Reconnecting ${code ?? ""}`.trim();
      } else if (!statusEl.textContent?.startsWith("Err") && statusEl.textContent !== "Pairing expired") {
        statusEl.textContent = `Reconnecting ${code ?? ""}`.trim();
      }
      if (reason && reason !== "no-paired") interimEl.textContent = `WS ${code}: ${reason}`;
    },
  });
}

function resizeCanvas() {
  if (!canvasEl) return;
  canvasEl.width = canvasEl.clientWidth * window.devicePixelRatio;
  canvasEl.height = canvasEl.clientHeight * window.devicePixelRatio;
}
window.addEventListener("resize", resizeCanvas);

function startVisualizer() {
  drawVisualizer();
}

function stopVisualizer() {
  if (visualizerAnimId) cancelAnimationFrame(visualizerAnimId);
  visualizerAnimId = null;
  visualizerEnergy = 0;
  const ctx = canvasEl?.getContext("2d");
  if (ctx) ctx.clearRect(0, 0, canvasEl.width, canvasEl.height);
}

function drawVisualizer() {
  const ctx = canvasEl.getContext("2d");
  if (!ctx) return;
  const bufLen = 64;
  const tick = () => {
    visualizerAnimId = requestAnimationFrame(tick);
    const { width, height } = canvasEl;
    ctx.clearRect(0, 0, width, height);
    ctx.lineWidth = 3 * window.devicePixelRatio;
    ctx.lineCap = "round";
    const colors = ["rgba(72, 187, 255, 0.9)", "rgba(156, 230, 255, 0.7)", "rgba(255, 255, 255, 0.4)"];
    const target = isTalking ? 1 : 0;
    visualizerEnergy += (target - visualizerEnergy) * 0.08;
    for (let j = 0; j < 3; j++) {
      ctx.beginPath();
      const slice = width / (bufLen - 1);
      const phase = j * 0.5;
      const amp = (1 - j * 0.2) * visualizerEnergy;
      for (let i = 0; i < bufLen; i++) {
        const dampen = Math.min(i / 8, (bufLen - i) / 8, 1);
        const sway = Math.sin((i / bufLen) * Math.PI * 4 + Date.now() / 250 + phase) * height * 0.32;
        const wobble = Math.sin((i / bufLen) * Math.PI * 8 + Date.now() / 140 + phase * 1.7) * height * 0.12;
        const y = height / 2 + (sway * amp + wobble * amp) * dampen;
        const x = i * slice;
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
      }
      ctx.strokeStyle = colors[j];
      ctx.stroke();
    }
  };
  tick();
}
