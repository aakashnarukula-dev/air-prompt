import { describe, it, expect } from "vitest";
import { KEYTERMS, keyterms } from "./vocabulary.js";

describe("keyterms", () => {
  it("has no case-insensitive duplicates", () => {
    const list = keyterms();
    const lowered = list.map((t) => t.toLowerCase());
    expect(new Set(lowered).size).toBe(list.length);
  });

  it("stays within a sane size for Deepgram keyterm prompting", () => {
    expect(keyterms().length).toBeGreaterThan(60);
    expect(keyterms().length).toBeLessThanOrEqual(250);
  });

  it("includes expanded dev vocab and custom stack terms", () => {
    const list = keyterms();
    for (const t of ["Supabase", "kubectl", "Drizzle", "tRPC", "Air Prompt", "Aakash Narukula"]) {
      expect(list).toContain(t);
    }
  });

  it("KEYTERMS itself has no internal duplicates", () => {
    const lowered = KEYTERMS.map((t) => t.toLowerCase());
    expect(new Set(lowered).size).toBe(KEYTERMS.length);
  });
});
