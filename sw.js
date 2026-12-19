/* BIO NERDS — অফলাইনে শুধু আগের খোলা পেজ দেখায়; সবসময় আগে নেট থেকে নতুনটা আনে */
const C = "bn-v31";
self.addEventListener("install", e => { self.skipWaiting(); e.waitUntil(caches.open(C).then(c => c.addAll(["./", "icon-192.png", "icon-512.png"]).catch(()=>{}))); });
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));
self.addEventListener("fetch", e => {
  const u = new URL(e.request.url);
  if (e.request.method !== "GET" || u.origin !== location.origin) return;
  // পেজ (index.html) সবসময় সার্ভারে যাচাই করে আনে — নতুন আপডেট সাথে সাথে দেখা যাবে
  const net = e.request.mode === "navigate" || u.pathname.endsWith("/") || u.pathname.endsWith(".html")
    ? fetch(u.href, {cache: "no-cache", credentials: "same-origin"}) : fetch(e.request);
  e.respondWith(net.then(r => { const cp = r.clone(); caches.open(C).then(c => c.put(e.request, cp)); return r; })
    .catch(() => caches.match(e.request).then(r => r || caches.match("./"))));
});
