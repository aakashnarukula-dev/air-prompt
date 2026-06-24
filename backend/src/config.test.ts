import { describe, it, expect } from "vitest";
import { loadConfig } from "./config.js";

describe("loadConfig", () => {
  it("throws if required env missing", () => {
    expect(() => loadConfig({})).toThrow(/GEMINI_API_KEY/);
  });

  it("returns config with defaults", () => {
    const cfg = loadConfig({
      GEMINI_API_KEY: "gk",
      DEEPGRAM_API_KEY: "dg",
    });
    expect(cfg.port).toBe(8787);
    expect(cfg.appBaseUrl).toBe("http://localhost:5173");
    expect(cfg.geminiModel).toBe("gemini-2.5-flash-lite");
  });
});
