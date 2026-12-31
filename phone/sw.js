// The page opens without the Mac: from what is kept, while a newer one is fetched for the next time. The songs are
// kept by app.js, which knows when they change.
const KEPT = 'page 3'
const FILES = ['/', '/app.js', '/practice.js', '/manifest.webmanifest', '/icon-192.png']

self.addEventListener('install', (e) => e.waitUntil(caches.open(KEPT).then((c) => c.addAll(FILES)).then(() => self.skipWaiting())))
self.addEventListener('activate', (e) => e.waitUntil(caches.keys().then((all) => Promise.all(all.filter((x) => x.startsWith('page') && x !== KEPT).map((x) => caches.delete(x)))).then(() => self.clients.claim())))
self.addEventListener('fetch', (e) => {
  const url = new URL(e.request.url)
  if (e.request.method !== 'GET' || url.origin !== location.origin || !FILES.includes(url.pathname)) return
  // A shared video comes as a question behind the address.
  const fresh = fetch(url.pathname, { cache: 'no-cache' }).then(async (r) => {
    if (r.ok) await (await caches.open(KEPT)).put(url.pathname, r.clone())
    return r
  })
  e.waitUntil(fresh.catch(() => {}))
  e.respondWith(caches.match(url.pathname).then((kept) => kept || fresh))
})
