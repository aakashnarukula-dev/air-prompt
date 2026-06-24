import { PROTOCOL_VERSION, type ClientMessage, type ServerMessage } from "../../shared/src/protocol.js";

export interface WsClientEvents {
  onPaired: (sessionId: string, peerConnected: boolean) => void;
  onFinal: (text: string, mode: "raw" | "prompt", deliveryId: string, fallback: boolean) => void;
  onInterim: (text: string) => void;
  onError: (code: string, message: string) => void;
  onClose: (code?: number, reason?: string) => void;
}

export class WsClient {
  private socket: WebSocket | null = null;
  private events: WsClientEvents | null = null;
  private pending: ClientMessage[] = [];
  private url = "";
  private auth: { pairToken?: string } = {};
  private device: "mobile" | "mac" = "mobile";
  private sessionId: string | undefined;
  private explicitClose = false;
  private reconnectAttempt = 0;
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;

  connect(
    url: string,
    auth: { pairToken?: string },
    device: "mobile" | "mac",
    sessionId: string | undefined,
    events: WsClientEvents,
  ): Promise<void> {
    this.events = events;
    this.pending = [];
    this.url = url;
    this.auth = auth;
    this.device = device;
    this.sessionId = sessionId;
    this.explicitClose = false;
    this.reconnectAttempt = 0;
    return this.openSocket();
  }

  private openSocket(): Promise<void> {
    return new Promise((resolve, reject) => {
      const socket = new WebSocket(this.url);
      this.socket = socket;
      let openedAt = 0;
      let pairedReceived = false;
      let lastErrorCode: string | null = null;
      socket.addEventListener("open", () => {
        openedAt = Date.now();
        this.send({
          type: "hello",
          protocolVersion: PROTOCOL_VERSION,
          pairToken: this.auth.pairToken,
          device: this.device,
          sessionId: this.sessionId,
        });
        for (const msg of this.pending) this.send(msg);
        this.pending = [];
        this.startHeartbeat();
        resolve();
      });
      socket.addEventListener("message", (e) => {
        try {
          const msg = JSON.parse(e.data) as ServerMessage;
          if (msg.type === "paired") { pairedReceived = true; this.reconnectAttempt = 0; }
          if (msg.type === "error") lastErrorCode = msg.code;
          this.handle(msg);
        } catch {
          // ignore malformed
        }
      });
      socket.addEventListener("error", () => reject(new Error("ws connection error")));
      socket.addEventListener("close", (e: CloseEvent) => {
        this.stopHeartbeat();
        this.events?.onClose(e.code, e.reason);
        if (this.explicitClose) return;
        const fatal = lastErrorCode === "not_found";
        const closedFast = openedAt === 0 || (openedAt > 0 && !pairedReceived && Date.now() - openedAt < 1500);
        if (fatal) {
          this.events?.onError(lastErrorCode ?? "not_found", "pairing invalid");
          return;
        }
        if (closedFast) {
          this.events?.onError("ws_fail", `close ${e.code} ${e.reason || "no-paired"}`);
        }
        this.scheduleReconnect();
      });
    });
  }

  private scheduleReconnect() {
    if (this.reconnectTimer) return;
    const delay = Math.min(8000, 500 * Math.pow(2, this.reconnectAttempt));
    this.reconnectAttempt++;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this.openSocket().catch(() => this.scheduleReconnect());
    }, delay);
  }

  joinSession(sessionId: string) {
    this.send({ type: "join_session", protocolVersion: PROTOCOL_VERSION, sessionId });
  }

  sendTranscript(text: string, mode: "raw" | "prompt", seq: number) {
    this.send({ type: "transcript", protocolVersion: PROTOCOL_VERSION, text, mode, seq });
  }

  sendMode(mode: "raw" | "prompt") {
    this.send({ type: "mode", protocolVersion: PROTOCOL_VERSION, mode });
  }

  audioStart(sampleRate: number) {
    this.send({ type: "audio_start", protocolVersion: PROTOCOL_VERSION, sampleRate });
  }

  audioStop() {
    this.send({ type: "audio_stop", protocolVersion: PROTOCOL_VERSION });
  }

  sendBinary(buf: ArrayBuffer) {
    if (this.socket?.readyState === WebSocket.OPEN) {
      this.socket.send(buf);
    }
  }

  isOpen(): boolean {
    return this.socket?.readyState === WebSocket.OPEN;
  }

  ack(deliveryId: string) {
    this.send({ type: "ack", protocolVersion: PROTOCOL_VERSION, deliveryId });
  }

  close() {
    this.explicitClose = true;
    if (this.reconnectTimer) { clearTimeout(this.reconnectTimer); this.reconnectTimer = null; }
    this.stopHeartbeat();
    this.socket?.close();
  }

  private startHeartbeat() {
    this.stopHeartbeat();
    this.heartbeatTimer = setInterval(() => {
      this.send({ type: "ping", protocolVersion: PROTOCOL_VERSION, ts: Date.now() });
    }, 20_000);
  }

  private stopHeartbeat() {
    if (this.heartbeatTimer) { clearInterval(this.heartbeatTimer); this.heartbeatTimer = null; }
  }

  private send(msg: ClientMessage) {
    if (this.socket?.readyState === WebSocket.OPEN) {
      this.socket.send(JSON.stringify(msg));
    } else {
      this.pending.push(msg);
    }
  }

  private handle(msg: ServerMessage) {
    if (!this.events) return;
    switch (msg.type) {
      case "paired":
        this.events.onPaired(msg.sessionId, msg.peerConnected);
        break;
      case "final":
        this.events.onFinal(msg.text, msg.mode, msg.deliveryId, msg.fallback ?? false);
        break;
      case "interim":
        this.events.onInterim(msg.text);
        break;
      case "error":
        this.events.onError(msg.code, msg.message);
        break;
    }
  }
}
