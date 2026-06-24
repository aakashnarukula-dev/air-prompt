import "dotenv/config";
import { createServer } from "node:http";
import { WebSocketServer } from "ws";
import { loadConfig } from "./config.js";
import { createCleaner } from "./gemini.js";
import { SessionStore } from "./sessions.js";
import { TokenBucket } from "./rate-limit.js";
import { attachHandler } from "./ws/handler.js";
import { handleHealth } from "./routes/health.js";
import { serveStatic } from "./routes/static.js";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { existsSync } from "node:fs";

const __dirname = dirname(fileURLToPath(import.meta.url));
function findPwaDist(): string {
  if (process.env.PWA_DIST) return process.env.PWA_DIST;
  let dir = __dirname;
  for (let i = 0; i < 8; i++) {
    const candidate = join(dir, "mobile-pwa", "dist");
    if (existsSync(candidate)) return candidate;
    const parent = dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  return join(__dirname, "..", "..", "mobile-pwa", "dist");
}
const PWA_DIST = findPwaDist();

async function main() {
  const config = loadConfig();
  const cleaner = createCleaner({ apiKey: config.geminiApiKey, model: config.geminiModel });
  const sessions = new SessionStore({ ttlMs: config.sessionTtlMs });
  const rateLimit = new TokenBucket({ capacity: 60, refillPerSec: 1 });

  const httpServer = createServer(async (req, res) => {
    const origin = req.headers.origin;
    if (origin && config.allowedOrigins.includes(origin)) {
      res.setHeader("access-control-allow-origin", origin);
      res.setHeader("access-control-allow-credentials", "true");
    }
    res.setHeader("access-control-allow-methods", "GET, POST, OPTIONS");
    res.setHeader("access-control-allow-headers", "content-type");
    if (req.method === "OPTIONS") { res.end(); return; }

    const path = (req.url ?? "/").split("?")[0];
    if (path === "/health") return handleHealth(req, res);
    if (path === "/api/active-session" && req.method === "GET") {
      // Personal-project endpoint: returns the latest active session so the
      // phone can pair from a bookmarked URL without scanning a fresh QR. No
      // auth here — tunnel URL itself is the secret. Pair token still rotates
      // every session (Mac restart).
      const all = (sessions as any).map ? Array.from((sessions as any).map.values()) as any[] : [];
      const now = Date.now();
      const live = all
        .filter((s) => s.expiresAt > now && s.mac && (s.mac as any).readyState === 1)
        .sort((a, b) => b.expiresAt - a.expiresAt);
      const s = live[0];
      res.setHeader("content-type", "application/json");
      res.setHeader("cache-control", "no-store");
      if (!s) {
        res.end(JSON.stringify({ active: false }));
      } else {
        res.end(JSON.stringify({
          active: true,
          sessionId: s.id,
          pairToken: s.pairToken,
          macConnected: true,
          expiresAt: s.expiresAt,
        }));
      }
      return;
    }
    if (path === "/__debug/sessions") {
      // Guard with DEBUG_TOKEN env: anyone reaching the backend (incl. via tunnel)
      // would otherwise get every active pair token in plaintext.
      const expected = process.env.DEBUG_TOKEN;
      const url = new URL(req.url ?? "/", "http://x");
      const provided = url.searchParams.get("token") ?? req.headers["x-debug-token"];
      if (!expected || provided !== expected) {
        res.statusCode = 404; res.end("not found");
        return;
      }
      res.setHeader("content-type", "application/json");
      const list = (sessions as any).map ? Array.from((sessions as any).map.values()).map((s: any) => ({
        id: s.id, ownerUserId: s.ownerUserId, pairToken: s.pairToken, expiresAt: s.expiresAt, hasMac: !!s.mac, hasMobile: !!s.mobile,
      })) : [];
      res.end(JSON.stringify(list));
      return;
    }
    return serveStatic(req, res, PWA_DIST);
  });

  const wss = new WebSocketServer({ noServer: true });

  httpServer.on("upgrade", (req, sock, head) => {
    if ((req.url ?? "").split("?")[0] !== "/ws") { sock.destroy(); return; }
    const origin = req.headers.origin;
    if (origin && !isOriginAllowed(origin, req.headers.host, config.allowedOrigins)) {
      console.warn(JSON.stringify({ level: "warn", msg: "ws origin rejected", origin, host: req.headers.host }));
      sock.write("HTTP/1.1 403 Forbidden\r\n\r\n"); sock.destroy(); return;
    }
    wss.handleUpgrade(req, sock, head, (ws) => {
      attachHandler(ws as any, {
        cleaner, sessions, rateLimit,
        appBaseUrl: config.appBaseUrl,
        deepgram: { apiKey: config.deepgramApiKey, model: config.deepgramModel },
      });
    });
  });

  setInterval(() => sessions.reap(), 30_000).unref();

  httpServer.listen(config.port, () => {
    console.log(JSON.stringify({ level: "info", msg: "backend listening", port: config.port }));
  });
}

function isOriginAllowed(origin: string, host: string | undefined, allowed: string[]): boolean {
  if (allowed.includes(origin)) return true;
  try {
    const u = new URL(origin);
    if (host && u.host === host) return true;
    if (/^https?:\/\/([a-z0-9-]+\.)?ngrok(-free)?\.(app|dev|io)$/i.test(origin)) return true;
    if (/^https?:\/\/([a-z0-9-]+\.)*trycloudflare\.com$/i.test(origin)) return true;
  } catch { /* ignore */ }
  return false;
}

main().catch((err) => {
  console.error(JSON.stringify({ level: "fatal", err: String(err) }));
  process.exit(1);
});
