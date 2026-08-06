/*
 * AgentOS app-shell service worker
 * Strategy:
 *   - navigations: network-first, offline fallback to cached shell ("/")
 *   - same-origin GET static assets (icons, splash): stale-while-revalidate
 *   - API (/api/*, /health, /metrics) and non-GET requests: network only, never cached
 * Bump SHELL_VERSION whenever the app shell (index.html) changes structurally.
 */
var SHELL_VERSION = "agentos-shell-v1";
var SHELL_URLS = [
  "/",
  "/manifest.webmanifest",
  "/icons/icon-192.png",
  "/icons/icon-512.png",
  "/icons/apple-touch-icon.png"
];

self.addEventListener("install", function (event) {
  event.waitUntil(
    caches.open(SHELL_VERSION).then(function (cache) {
      return cache.addAll(SHELL_URLS);
    }).then(function () {
      return self.skipWaiting();
    })
  );
});

self.addEventListener("activate", function (event) {
  event.waitUntil(
    caches.keys().then(function (keys) {
      return Promise.all(
        keys.filter(function (key) {
          return key !== SHELL_VERSION;
        }).map(function (key) {
          return caches.delete(key);
        })
      );
    }).then(function () {
      return self.clients.claim();
    })
  );
});

self.addEventListener("fetch", function (event) {
  var request = event.request;

  // Never touch non-GET requests (API POSTs, WebSocket upgrades, etc.)
  if (request.method !== "GET") return;

  var url;
  try {
    url = new URL(request.url);
  } catch (e) {
    return;
  }

  // Cross-origin requests: let the network handle them untouched.
  if (url.origin !== self.location.origin) return;

  // API and health endpoints: network only, never cached.
  if (url.pathname.indexOf("/api/") === 0 ||
      url.pathname === "/health" ||
      url.pathname === "/metrics") {
    return;
  }

  // HTML navigations: network-first with offline fallback to the cached shell.
  if (request.mode === "navigate") {
    event.respondWith(
      fetch(request).then(function (response) {
        var copy = response.clone();
        caches.open(SHELL_VERSION).then(function (cache) {
          cache.put("/", copy);
        });
        return response;
      }).catch(function () {
        return caches.match("/", { ignoreSearch: true }).then(function (cached) {
          return cached || caches.match(request);
        });
      })
    );
    return;
  }

  // Static assets: stale-while-revalidate.
  event.respondWith(
    caches.match(request).then(function (cached) {
      var network = fetch(request).then(function (response) {
        if (response && response.status === 200) {
          var copy = response.clone();
          caches.open(SHELL_VERSION).then(function (cache) {
            cache.put(request, copy);
          });
        }
        return response;
      }).catch(function () {
        return cached;
      });
      return cached || network;
    })
  );
});
