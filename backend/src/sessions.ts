import { randomUUID, randomBytes } from "node:crypto";
import type { WebSocket } from "ws";

export interface Session {
  id: string;
  ownerUserId: string;
  pairToken: string;
  mac?: WebSocket;
  mobile?: WebSocket;
  expiresAt: number;
  mode: "raw" | "prompt";
  pendingForMac: string[];
}

export interface SessionStoreOptions {
  ttlMs: number;
}

export class SessionStore {
  private map = new Map<string, Session>();
  constructor(private opts: SessionStoreOptions) {}

  create(ownerUserId: string): Session {
    const id = randomUUID();
    const session: Session = {
      id,
      ownerUserId,
      pairToken: randomBytes(16).toString("hex"),
      expiresAt: Date.now() + this.opts.ttlMs,
      mode: "raw",
      pendingForMac: [],
    };
    this.map.set(id, session);
    return session;
  }

  find(id: string): Session | undefined {
    const session = this.map.get(id);
    return session && session.expiresAt > Date.now() ? session : undefined;
  }

  findByPairToken(token: string): Session | undefined {
    if (!token) return undefined;
    const now = Date.now();
    for (const s of this.map.values()) {
      if (s.pairToken === token && s.expiresAt > now) return s;
    }
    return undefined;
  }

  attachMobileViaPairToken(token: string, ws: WebSocket): Session {
    const s = this.findByPairToken(token);
    if (!s) throw new Error("not_found: pair token invalid or expired");
    s.mobile = ws;
    this.touch(s);
    return s;
  }

  attachMac(id: string, userId: string, ws: WebSocket): Session {
    const s = this.assertOwner(id, userId);
    s.mac = ws;
    this.touch(s);
    return s;
  }

  attachMobile(id: string, userId: string, ws: WebSocket): Session {
    const s = this.assertOwner(id, userId);
    s.mobile = ws;
    this.touch(s);
    return s;
  }

  touch(s: Session) {
    s.expiresAt = Date.now() + this.opts.ttlMs;
  }

  detach(ws: WebSocket) {
    for (const s of this.map.values()) {
      if (s.mac === ws) s.mac = undefined;
      if (s.mobile === ws) s.mobile = undefined;
    }
  }

  countActive(ownerUserId: string): number {
    let count = 0;
    const now = Date.now();
    for (const s of this.map.values()) {
      if (s.ownerUserId === ownerUserId && s.expiresAt > now) count++;
    }
    return count;
  }

  findLatestActive(ownerUserId: string): Session | undefined {
    const now = Date.now();
    let best: Session | undefined;
    for (const s of this.map.values()) {
      if (s.ownerUserId !== ownerUserId) continue;
      if (s.expiresAt <= now) continue;
      if (!best || s.expiresAt > best.expiresAt) best = s;
    }
    return best;
  }

  reap() {
    const now = Date.now();
    for (const [id, s] of this.map.entries()) {
      if (s.expiresAt <= now) this.map.delete(id);
    }
  }

  private assertOwner(id: string, userId: string): Session {
    const s = this.find(id);
    if (!s) throw new Error("not_found: session not found");
    if (s.ownerUserId !== userId) throw new Error("forbidden: session owner mismatch");
    return s;
  }
}
