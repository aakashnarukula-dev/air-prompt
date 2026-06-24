import { describe, it, expect } from "vitest";
import { applyCorrections } from "./corrections.js";

describe("applyCorrections", () => {
  it("fixes common name mishears", () => {
    expect(applyCorrections("Akash Nakula")).toBe("Aakash Narukula");
    expect(applyCorrections("akash narukula")).toBe("Aakash Narukula");
    expect(applyCorrections("aakash narakula")).toBe("Aakash Narukula");
    expect(applyCorrections("my name is Akash Nakula here")).toBe("my name is Aakash Narukula here");
  });

  it("leaves already-correct name untouched", () => {
    expect(applyCorrections("Aakash Narukula")).toBe("Aakash Narukula");
  });

  it("leaves unrelated text alone", () => {
    expect(applyCorrections("clone the repo and run it")).toBe("clone the repo and run it");
  });

  const devCases: Array<[string, string]> = [
    ["deploy to super base", "deploy to Supabase"],
    ["push to get hub", "push to GitHub"],
    ["open a git lab merge request", "open a GitLab merge request"],
    ["build with next js", "build with Next.js"],
    ["run on node js", "run on Node.js"],
    ["write it in type script", "write it in TypeScript"],
    ["style with tail wind", "style with Tailwind"],
    ["query the post grease database", "query the Postgres database"],
    ["use my sequel", "use MySQL"],
    ["fetch via graph q l", "fetch via GraphQL"],
    ["set up o auth", "set up OAuth"],
    ["register a web hook", "register a webhook"],
    ["serve on local host", "serve on localhost"],
    ["proxy through engine x", "proxy through nginx"],
    ["run cube control apply", "run kubectl apply"],
    ["install with p n p m", "install with pnpm"],
    ["open v s code", "open VS Code"],
  ];

  for (const [input, expected] of devCases) {
    it(`fixes dev term: ${input}`, () => {
      expect(applyCorrections(input)).toBe(expected);
    });
  }

  it("is idempotent on already-correct dev text", () => {
    const correct = "Deploy the Next.js app to Vercel using pnpm and Postgres.";
    expect(applyCorrections(correct)).toBe(correct);
  });

  it("running twice equals running once", () => {
    const raw = "build the super base next js app with type script";
    expect(applyCorrections(applyCorrections(raw))).toBe(applyCorrections(raw));
  });

  it("leaves plain English with no dev jargon unchanged", () => {
    const plain = "please review the document and send it back to me later today";
    expect(applyCorrections(plain)).toBe(plain);
  });
});
