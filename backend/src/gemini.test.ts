import { describe, it, expect, vi } from "vitest";
import { createCleaner } from "./gemini.js";

describe("createCleaner", () => {
  it("returns cleaned text on success", async () => {
    const fetchFn = vi.fn().mockResolvedValue({
      ok: true,
      status: 200,
      json: async () => ({
        candidates: [{ content: { parts: [{ text: "cleaned text" }] } }],
        usageMetadata: { promptTokenCount: 10, candidatesTokenCount: 5 },
      }),
    });
    const cleaner = createCleaner({
      apiKey: "k",
      model: "m",
      fetch: fetchFn as any,
    });
    const result = await cleaner("raw text");
    expect(result.text).toBe("cleaned text");
    expect(result.fallback).toBe(false);
    expect(result.tokensIn).toBe(10);
    expect(result.tokensOut).toBe(5);
  });

  it("throws on http error after retries", async () => {
    const fetchFn = vi.fn().mockResolvedValue({
      ok: false,
      status: 500,
      text: async () => "boom",
    });
    const cleaner = createCleaner({
      apiKey: "k",
      model: "m",
      fetch: fetchFn as any,
      retries: 1,
    });
    await expect(cleaner("raw text")).rejects.toThrow(/gemini/);
    expect(fetchFn).toHaveBeenCalledTimes(2);
  });

  it("throws on network error after retries", async () => {
    const fetchFn = vi.fn().mockRejectedValue(new Error("net"));
    const cleaner = createCleaner({
      apiKey: "k",
      model: "m",
      fetch: fetchFn as any,
      retries: 1,
    });
    await expect(cleaner("raw text")).rejects.toThrow(/gemini/);
  });

  it("aborts a hung attempt via timeout and retries on a fresh attempt", { timeout: 1500 }, async () => {
    // First attempt never settles unless its abort signal fires (simulates the
    // post-idle hang). Without a per-attempt timeout the cleaner awaits forever
    // and this test times out (red). With the timeout it aborts, retries, and the
    // fresh second attempt succeeds.
    const fetchFn = vi
      .fn()
      .mockImplementationOnce(
        (_url: string, init: any) =>
          new Promise((_resolve, reject) => {
            init?.signal?.addEventListener("abort", () => reject(new Error("aborted")));
          }),
      )
      .mockResolvedValueOnce({
        ok: true,
        status: 200,
        json: async () => ({
          candidates: [{ content: { parts: [{ text: "cleaned" }] } }],
        }),
      });
    const cleaner = createCleaner({
      apiKey: "k",
      model: "m",
      fetch: fetchFn as any,
      timeoutMs: 30,
    });
    const result = await cleaner("raw text");
    expect(result.text).toBe("cleaned");
    expect(result.fallback).toBe(false);
    expect(fetchFn).toHaveBeenCalledTimes(2);
  });

  it("stops retrying once the total time budget is exhausted", { timeout: 2000 }, async () => {
    // Every attempt hangs until aborted. The total budget must cap wall-clock well
    // under the Mac's 13s processing watchdog so the spinner never outlives it.
    const fetchFn = vi.fn().mockImplementation(
      (_url: string, init: any) =>
        new Promise((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () => reject(new Error("aborted")));
        }),
    );
    const cleaner = createCleaner({
      apiKey: "k",
      model: "m",
      fetch: fetchFn as any,
      timeoutMs: 30,
      totalBudgetMs: 80,
      retries: 100,
    });
    await expect(cleaner("raw text")).rejects.toThrow(/gemini/);
    // 80ms budget / 30ms per attempt => at most ~3 attempts, not 101.
    expect(fetchFn.mock.calls.length).toBeLessThan(5);
  });

  it("bounds the first attempt even when its timeout exceeds the budget", { timeout: 1000 }, async () => {
    const fetchFn = vi.fn((_url: unknown, init?: RequestInit) =>
      new Promise<Response>((_, reject) => {
        init?.signal?.addEventListener("abort", () => reject(new Error("aborted")));
      }),
    );
    const cleaner = createCleaner({ apiKey: "k", model: "m", fetch: fetchFn, totalBudgetMs: 40 });
    await expect(cleaner("raw text")).rejects.toThrow(/gemini/);
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });

  it("does not retry on 4xx (except 429)", async () => {
    const fetchFn = vi.fn().mockResolvedValue({
      ok: false,
      status: 400,
      text: async () => "bad",
    });
    const cleaner = createCleaner({
      apiKey: "k",
      model: "m",
      fetch: fetchFn as any,
      retries: 3,
    });
    await expect(cleaner("raw text")).rejects.toThrow(/gemini/);
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });
});
