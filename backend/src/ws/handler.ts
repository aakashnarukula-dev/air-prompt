import { randomUUID } from "node:crypto";
import type { WebSocket } from "ws";
import { PROTOCOL_VERSION, type ServerMessage, type Device, type Mode } from "../../../shared/src/protocol.js";
import type { SessionStore, Session } from "../sessions.js";
import type { createCleaner } from "../gemini.js";
import type { TokenBucket } from "../rate-limit.js";
import { parseClientMessage } from "./messages.js";
import { openDeepgramStream, type DeepgramStream } from "../stt-deepgram.js";
import { applyCorrections } from "../corrections.js";

// Single-user no-auth mode: every Mac hello is treated as this user.
const LOCAL_USER_ID = "00000000-0000-0000-0000-000000000001";

interface ConnCtx {
  socket: WebSocket;
  userId?: string;
  device?: Device;
  sessionId?: string;
  dg?: DeepgramStream;
  // Accumulate Deepgram finals across pauses within a single audio_start..audio_stop
  // window so a single tap-Stop produces one transcript, not per-utterance ones.
  segmentBuffer?: string[];
  currentInterim?: string;
  audioStartAt?: number;
  firstResultLogged?: boolean;
}

export interface HandlerDeps {
  cleaner: ReturnType<typeof createCleaner>;
  sessions: SessionStore;
  rateLimit: TokenBucket;
  appBaseUrl: string;
  deepgram: { apiKey: string; model: string };
}

export function attachHandler(socket: WebSocket, deps: HandlerDeps) {
  const ctx: ConnCtx = { socket };
  let binCount = 0;
  console.log(JSON.stringify({ level: "info", msg: "ws connected" }));

  // Serialize message handling so hello completes before later messages (e.g.
  // create_session) are processed. Otherwise Node's `ws` fires concurrently
  // and create_session can race ahead of hello.
  let chain: Promise<void> = Promise.resolve();

  const handleOne = async (raw: Buffer, isBinary: boolean): Promise<void> => {
    if (isBinary) {
      if (ctx.dg) {
        ctx.dg.send(raw);
        binCount++;
        if (binCount % 50 === 1) console.log(JSON.stringify({ level: "info", msg: "audio chunk", n: binCount, bytes: raw.length, sid: ctx.sessionId }));
      } else {
        console.log(JSON.stringify({ level: "warn", msg: "audio chunk dropped - no dg", sid: ctx.sessionId }));
      }
      return;
    }
    const parsed = parseClientMessage(raw);
    if (!parsed.ok) {
      send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: parsed.code, message: parsed.message });
      return;
    }
    const msg = parsed.msg;

    if (msg.type === "hello") {
      console.log(JSON.stringify({ level: "info", msg: "hello", device: msg.device, hasPairToken: !!msg.pairToken }));
      try {
        if (msg.device === "mobile" && msg.pairToken) {
          const s = deps.sessions.attachMobileViaPairToken(msg.pairToken, socket);
          ctx.userId = s.ownerUserId;
          ctx.device = "mobile";
          ctx.sessionId = s.id;
          send(socket, { type: "paired", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, peerConnected: bothConnected(s) });
          notifyPeer(s, socket, { type: "paired", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, peerConnected: bothConnected(s) });
          return;
        }
        ctx.userId = LOCAL_USER_ID;
        ctx.device = msg.device;
        if (msg.sessionId) {
          const s = msg.device === "mac"
            ? deps.sessions.attachMac(msg.sessionId, ctx.userId, socket)
            : deps.sessions.attachMobile(msg.sessionId, ctx.userId, socket);
          ctx.sessionId = s.id;
          send(socket, { type: "paired", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, peerConnected: bothConnected(s) });
          notifyPeer(s, socket, { type: "paired", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, peerConnected: bothConnected(s) });
        }
      } catch (e: any) {
        const code = String(e.message).startsWith("not_found") ? "not_found" : "bad_request";
        console.log(JSON.stringify({ level: "warn", msg: "hello failed", code, error: e.message }));
        send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code, message: e.message });
        socket.close();
      }
      return;
    }

    if (!ctx.userId) {
      send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "bad_request", message: "say hello first" });
      return;
    }

    switch (msg.type) {
      case "create_session": {
        if (ctx.device !== "mac") {
          send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "forbidden", message: "mac only" });
          return;
        }
        // Reuse the user's most recent active session if one exists, instead of piling on new ones.
        let s = deps.sessions.findLatestActive(ctx.userId);
        if (!s) s = deps.sessions.create(ctx.userId);
        deps.sessions.touch(s);
        deps.sessions.attachMac(s.id, ctx.userId, socket);
        ctx.sessionId = s.id;
        const joinUrl = `${deps.appBaseUrl}/?session=${s.id}&pt=${s.pairToken}`;
        console.log(JSON.stringify({ level: "info", msg: "session ready", sessionId: s.id, pending: s.pendingForMac.length }));
        send(socket, { type: "session_created", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, joinUrl, pairToken: s.pairToken });
        if (s.pendingForMac.length > 0) {
          const queued = s.pendingForMac.splice(0, s.pendingForMac.length);
          for (const raw of queued) {
            try { socket.send(raw); } catch { /* ignore */ }
          }
        }
        break;
      }
      case "join_session": {
        if (ctx.device !== "mobile") {
          send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "forbidden", message: "mobile only" });
          return;
        }
        try {
          const s = deps.sessions.attachMobile(msg.sessionId, ctx.userId, socket);
          ctx.sessionId = s.id;
          send(socket, { type: "paired", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, peerConnected: Boolean(s.mac) });
          if (s.mac) notifyPeer(s, socket, { type: "paired", protocolVersion: PROTOCOL_VERSION, sessionId: s.id, peerConnected: true });
        } catch (e: any) {
          const code = String(e.message).startsWith("forbidden") ? "forbidden" : "not_found";
          send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code, message: e.message });
        }
        break;
      }
      case "transcript": {
        let s = ctx.sessionId ? deps.sessions.find(ctx.sessionId) : undefined;
        if (!s) {
          // Session was reaped, or the client reconnected with a stale sessionId.
          // Don't silently drop the transcript (that hangs the widget forever) —
          // re-attach a session for this connection so cleanup still runs and a
          // `final` is delivered. Mirror the create_session code path.
          if (ctx.device === "mac") {
            s = deps.sessions.findLatestActive(ctx.userId) ?? deps.sessions.create(ctx.userId);
            deps.sessions.attachMac(s.id, ctx.userId, socket);
            ctx.sessionId = s.id;
            console.log(JSON.stringify({ level: "warn", msg: "transcript: session missing, re-attached", sessionId: s.id }));
          } else {
            // Non-mac (e.g. mobile) can't safely be re-created here — tell the
            // client so it stops spinning and reconnects instead of hanging.
            send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "not_found", message: "session not found" });
            return;
          }
        }
        deps.sessions.touch(s);
        const corrected = applyCorrections(msg.text);
        let outText = corrected;
        let cleanerFallback = false;
        if (msg.mode === "prompt") {
          if (!deps.rateLimit.take(ctx.userId)) {
            send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "rate_limit", message: "too many cleanup requests" });
            return;
          }
          try {
            const r = await deps.cleaner(corrected);
            outText = r.text;
            cleanerFallback = r.fallback;
          } catch (e: any) {
            send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "internal", message: e?.message ?? "cleanup failed" });
            return;
          }
        }
        const deliveryId = randomUUID();
        const final: ServerMessage = { type: "final", protocolVersion: PROTOCOL_VERSION, text: outText, mode: msg.mode, deliveryId, fallback: cleanerFallback };
        if (s.mac) send(s.mac, final);
        break;
      }
      case "mode": {
        if (!ctx.sessionId) return;
        const s = deps.sessions.find(ctx.sessionId);
        if (s) s.mode = msg.mode;
        break;
      }
      case "audio_start": {
        if (ctx.device !== "mobile" || !ctx.sessionId) {
          console.log(JSON.stringify({ level: "warn", msg: "audio_start rejected", device: ctx.device, hasSession: !!ctx.sessionId }));
          return;
        }
        if (ctx.dg) { try { ctx.dg.close(); } catch { /* ignore */ } ctx.dg = undefined; }
        const sid = ctx.sessionId;
        console.log(JSON.stringify({ level: "info", msg: "audio_start", sampleRate: msg.sampleRate, sid }));
        ctx.segmentBuffer = [];
        ctx.currentInterim = "";
        ctx.audioStartAt = performance.now();
        ctx.firstResultLogged = false;
        ctx.dg = openDeepgramStream(
          { apiKey: deps.deepgram.apiKey, model: deps.deepgram.model, sampleRate: msg.sampleRate || 16000 },
          {
            onInterim: (text) => {
              if (!ctx.firstResultLogged && ctx.audioStartAt != null) {
                ctx.firstResultLogged = true;
                console.log(JSON.stringify({ level: "info", msg: "dg first result", sinceAudioStartMs: Math.round(performance.now() - ctx.audioStartAt), sid }));
              }
              ctx.currentInterim = text;
              const running = [...(ctx.segmentBuffer ?? []), text].filter((t) => t.length > 0).join(" ");
              send(socket, { type: "interim", protocolVersion: PROTOCOL_VERSION, text: running });
            },
            onFinal: (text) => {
              const s = deps.sessions.find(sid);
              if (!s) return;
              deps.sessions.touch(s);
              if (text.trim().length > 0) {
                (ctx.segmentBuffer ??= []).push(text);
              }
              ctx.currentInterim = "";
              const running = (ctx.segmentBuffer ?? []).join(" ");
              send(socket, { type: "interim", protocolVersion: PROTOCOL_VERSION, text: running });
            },
            onError: (err) => {
              send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "internal", message: `stt: ${err}` });
            },
            onClose: () => { /* noop */ },
          },
        );
        break;
      }
      case "audio_stop": {
        const stopAt = performance.now();
        console.log(JSON.stringify({ level: "info", msg: "audio_stop", sid: ctx.sessionId, segments: ctx.segmentBuffer?.length ?? 0, pending: (ctx.currentInterim ?? "").length }));
        if (ctx.dg) { try { ctx.dg.close(); } catch { /* ignore */ } ctx.dg = undefined; }
        if (!ctx.sessionId || ctx.device !== "mobile") {
          ctx.segmentBuffer = undefined;
          ctx.currentInterim = undefined;
          break;
        }
        const sid = ctx.sessionId;
        const s = deps.sessions.find(sid);
        const segments = ctx.segmentBuffer ?? [];
        const pending = ctx.currentInterim ?? "";
        const combined = applyCorrections([...segments, pending].filter((t) => t.trim().length > 0).join(" ").trim());
        ctx.segmentBuffer = undefined;
        ctx.currentInterim = undefined;
        if (!s || combined.length === 0) {
          console.log(JSON.stringify({ level: "info", msg: "audio_stop: nothing to send", sid, hasSession: !!s, combinedLen: combined.length }));
          break;
        }
        const mode: Mode = s.mode;
        console.log(JSON.stringify({ level: "info", msg: "audio_stop: prepared", sid, mode, combinedLen: combined.length, combinedPreview: combined.slice(0, 80) }));
        let outText = combined;
        let cleanerFallback = false;
        if (mode === "prompt") {
          if (!deps.rateLimit.take(ctx.userId)) {
            send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "rate_limit", message: "too many cleanup requests" });
            break;
          }
          if (s.mac && (s.mac as any).readyState === 1) {
            send(s.mac, { type: "state", protocolVersion: PROTOCOL_VERSION, value: "processing" });
          }
          const cleanStart = performance.now();
          try {
            const r = await deps.cleaner(combined);
            outText = r.text;
            cleanerFallback = r.fallback;
            console.log(JSON.stringify({ level: "info", msg: "cleaned", sid, inLen: combined.length, outLen: outText.length, cleanMs: Math.round(performance.now() - cleanStart), sinceStopMs: Math.round(performance.now() - stopAt), outPreview: outText.slice(0, 120) }));
          } catch (e: any) {
            console.log(JSON.stringify({ level: "error", msg: "cleaner failed", sid, error: e?.message ?? String(e) }));
            send(socket, { type: "error", protocolVersion: PROTOCOL_VERSION, code: "internal", message: e?.message ?? "cleanup failed" });
            if (s.mac && (s.mac as any).readyState === 1) {
              send(s.mac, { type: "state", protocolVersion: PROTOCOL_VERSION, value: "ready" });
            }
            break;
          }
        }
        const deliveryId = randomUUID();
        const final: ServerMessage = { type: "final", protocolVersion: PROTOCOL_VERSION, text: outText, mode, deliveryId, fallback: cleanerFallback };
        if (s.mac && (s.mac as any).readyState === 1) {
          send(s.mac, final);
        } else {
          s.pendingForMac.push(JSON.stringify(final));
          console.log(JSON.stringify({ level: "info", msg: "final buffered for mac", sid }));
        }
        const mobileFinal: ServerMessage = { type: "final", protocolVersion: PROTOCOL_VERSION, text: outText, mode, deliveryId: randomUUID(), fallback: cleanerFallback };
        send(socket, mobileFinal);
        break;
      }
      case "ack":
        break;
      case "ping": {
        // Keep the session alive: the widget pings every ~12s to hold the socket
        // open, so an actively-pinging client must never be reaped mid-idle.
        if (ctx.sessionId) {
          const s = deps.sessions.find(ctx.sessionId);
          if (s) deps.sessions.touch(s);
        }
        send(socket, { type: "pong", protocolVersion: PROTOCOL_VERSION, ts: msg.ts });
        break;
      }
    }
  };

  socket.on("message", (raw: Buffer, isBinary: boolean) => {
    chain = chain.then(() => handleOne(raw, isBinary)).catch(() => {});
  });

  socket.on("close", (code, reason) => {
    console.log(JSON.stringify({ level: "info", msg: "ws closed", code, reason: reason?.toString(), device: ctx.device, sessionId: ctx.sessionId }));
    if (ctx.dg) { try { ctx.dg.close(); } catch { /* ignore */ } ctx.dg = undefined; }
    deps.sessions.detach(socket);
  });
}

function send(socket: WebSocket, msg: ServerMessage) {
  if (socket.readyState !== socket.OPEN) return;
  socket.send(JSON.stringify(msg));
}

function bothConnected(s: Session) {
  return Boolean(s.mac && s.mobile);
}

function notifyPeer(s: Session, sender: WebSocket, msg: ServerMessage) {
  const peer = s.mac === sender ? s.mobile : s.mac;
  if (peer) send(peer, msg);
}
