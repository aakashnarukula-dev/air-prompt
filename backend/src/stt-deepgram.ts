import WebSocket from "ws";
import { keyterms } from "./vocabulary.js";

export interface DeepgramOptions {
  apiKey: string;
  model: string;
  sampleRate: number;
}

export interface DeepgramStream {
  send(buf: Buffer): void;
  close(): void;
}

export interface DeepgramEvents {
  onInterim: (text: string) => void;
  onFinal: (text: string) => void;
  onError: (err: string) => void;
  onClose: () => void;
}

export function openDeepgramStream(opts: DeepgramOptions, events: DeepgramEvents): DeepgramStream {
  const params = new URLSearchParams({
    model: opts.model,
    interim_results: "true",
    smart_format: "true",
    encoding: "linear16",
    sample_rate: String(opts.sampleRate),
    channels: "1",
    endpointing: "300",
    vad_events: "false",
  });
  const isNova3 = /nova-3/.test(opts.model);
  // Developer/stack vocabulary that generic STT routinely mangles
  // (e.g. "GitHub" -> "Geeetha"). nova-3 boosts via keyterm prompting; older
  // models via legacy keyword boosting. Single source: vocabulary.ts.
  for (const term of keyterms()) {
    if (isNova3) params.append("keyterm", term);
    else params.append("keywords", `${term.replace(/\s+/g, "")}:2`);
  }
  const url = `wss://api.deepgram.com/v1/listen?${params.toString()}`;
  const connectStart = performance.now();
  const ws = new WebSocket(url, {
    headers: { Authorization: `Token ${opts.apiKey}` },
  });

  const queue: Buffer[] = [];
  let open = false;
  let closed = false;
  let keepAlive: ReturnType<typeof setInterval> | null = null;

  ws.on("open", () => {
    console.log(JSON.stringify({ level: "info", msg: "dg open", connectMs: Math.round(performance.now() - connectStart), model: opts.model }));
    open = true;
    for (const b of queue) ws.send(b);
    queue.length = 0;
    keepAlive = setInterval(() => {
      try { ws.send(JSON.stringify({ type: "KeepAlive" })); } catch { /* ignore */ }
    }, 8_000);
  });

  ws.on("message", (raw: Buffer) => {
    try {
      const msg = JSON.parse(raw.toString());
      if (msg.type === "Results") {
        const alt = msg.channel?.alternatives?.[0];
        const text: string = alt?.transcript ?? "";
        console.log(JSON.stringify({ level: "info", msg: "dg result", is_final: !!msg.is_final, speech_final: !!msg.speech_final, len: text.length }));
        if (!text) return;
        if (msg.is_final) events.onFinal(text);
        else events.onInterim(text);
      } else if (msg.type === "Metadata") {
        // skip
      } else if (msg.type === "Error") {
        console.log(JSON.stringify({ level: "warn", msg: "dg error", description: msg.description }));
        events.onError(msg.description ?? "deepgram error");
      } else {
        console.log(JSON.stringify({ level: "debug", msg: "dg other", type: msg.type }));
      }
    } catch { /* ignore */ }
  });

  ws.on("error", (e) => {
    events.onError(e.message ?? "deepgram ws error");
  });

  ws.on("close", () => {
    closed = true;
    if (keepAlive) { clearInterval(keepAlive); keepAlive = null; }
    events.onClose();
  });

  return {
    send(buf: Buffer) {
      if (closed) return;
      if (!open) { queue.push(buf); return; }
      try { ws.send(buf); } catch { /* ignore */ }
    },
    close() {
      if (closed) return;
      closed = true;
      if (keepAlive) { clearInterval(keepAlive); keepAlive = null; }
      // Tell Deepgram to flush — then let it close us. Don't kill the socket; the
      // remaining final transcripts arrive after CloseStream.
      try { ws.send(JSON.stringify({ type: "CloseStream" })); } catch { /* ignore */ }
      setTimeout(() => { try { ws.close(); } catch { /* ignore */ } }, 2500);
    },
  };
}
