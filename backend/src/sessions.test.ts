import { describe, it, expect, beforeEach } from "vitest";
import { SessionStore } from "./sessions.js";

describe("SessionStore", () => {
  let store: SessionStore;
  beforeEach(() => {
    store = new SessionStore({ ttlMs: 60_000 });
  });

  it("creates a session owned by user", () => {
    const s = store.create("user1");
    expect(s.id).toBeTruthy();
    expect(s.ownerUserId).toBe("user1");
  });

  it("find returns created session", () => {
    const s = store.create("user1");
    expect(store.find(s.id)?.ownerUserId).toBe("user1");
  });

  it("attachMac rejects if wrong owner", () => {
    const s = store.create("user1");
    expect(() => store.attachMac(s.id, "user2", {} as any)).toThrow(/forbidden/);
  });

  it("attachMobile rejects if wrong owner", () => {
    const s = store.create("user1");
    expect(() => store.attachMobile(s.id, "user2", {} as any)).toThrow(/forbidden/);
  });

  it("pair succeeds when both same owner", () => {
    const s = store.create("user1");
    store.attachMac(s.id, "user1", { id: "mac" } as any);
    store.attachMobile(s.id, "user1", { id: "mob" } as any);
    expect(store.find(s.id)?.mac).toBeTruthy();
    expect(store.find(s.id)?.mobile).toBeTruthy();
  });

  it("expired sessions removed by reap", () => {
    const s = store.create("u");
    s.expiresAt = Date.now() - 1000;
    store.reap();
    expect(store.find(s.id)).toBeUndefined();
  });

  it("retires an expired pairing before the next cleanup interval", () => {
    const s = store.create("u");
    s.expiresAt = Date.now() - 1000;
    expect(store.find(s.id)).toBeUndefined();
    expect(store.findByPairToken(s.pairToken)).toBeUndefined();
    expect(() => store.attachMac(s.id, "u", {} as any)).toThrow(/not_found/);
  });

  it("countActive returns only active sessions per owner", () => {
    store.create("user1");
    store.create("user1");
    store.create("user2");
    expect(store.countActive("user1")).toBe(2);
    expect(store.countActive("user2")).toBe(1);
  });
});
