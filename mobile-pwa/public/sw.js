const CACHE = "air-prompt-v12";
const VERSION = "v12";

self.addEventListener("install", () => {
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys().then((keys) => Promise.all(keys.map((key) => caches.delete(key))))
  );
  self.clients.claim();
});

self.addEventListener("message", (event) => {
  if (event.data && event.data.type === "version") {
    event.ports[0]?.postMessage({ version: VERSION });
  }
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  // Never intercept dynamic endpoints — they must always hit network.
  if (url.pathname === "/health" || url.pathname === "/ws" || url.pathname.startsWith("/api/") || url.pathname.startsWith("/__")) {
    return;
  }
  event.respondWith(
    fetch(event.request)
      .then((response) => {
        if (response.ok && event.request.method === "GET") {
          const clone = response.clone();
          caches.open(CACHE).then((cache) => cache.put(event.request, clone));
        }
        return response;
      })
      .catch(() => caches.match(event.request))
  );
});
