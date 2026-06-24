import type { IncomingMessage, ServerResponse } from "node:http";

export async function handleHealth(_req: IncomingMessage, res: ServerResponse) {
  res.setHeader("content-type", "application/json");
  res.end(JSON.stringify({ ok: true, uptime: process.uptime() }));
}
