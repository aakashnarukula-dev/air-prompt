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
