// RealPOS service worker: fast repeat loads and an offline fallback for the app shell.
// Only same-site files and the pinned Supabase library are cached. API calls and payments are never touched.
const CACHE = "realpos-v6";
const CDN = "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.52.0";

self.addEventListener("install", e => {
  e.waitUntil(
    caches.open(CACHE)
      .then(c => Promise.all(["./", "index.html", "login.html", "pos.html", "account.html", "reset.html", "salesman.html", "css/upgrade.css", "js/upgrade.js", "js/account.js", "css/styles.css", "css/store.css", "js/carousel.js", "js/app.js", "js/bill.js", "js/pay.js", "manifest.webmanifest"]
        .map(u => c.add(u).catch(() => {}))))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k.startsWith("realpos-") && k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});

self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);

  // Pinned library: cache first
  if (req.url.startsWith(CDN)) {
    e.respondWith(caches.match(req).then(hit => hit || fetch(req).then(res => { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); return res; })));
    return;
  }
  // Same-site files: network first (always fresh when online), cached copy when offline
  if (url.origin === self.location.origin) {
    e.respondWith(
      fetch(req).then(res => { if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); } return res; })
        .catch(() => caches.match(req).then(hit => hit || (req.mode === "navigate" ? caches.match("login.html") : Response.error())))
    );
  }
  // everything else (Supabase API, Razorpay, fonts) goes straight to the network
});
