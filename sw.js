/* VELVET PWA service worker: offline shell, updates, local + web-push notifications. */
const VERSION = 'velvet-v11-app-screens-aligned';
const SHELL = VERSION + '-shell';
const RUNTIME = VERSION + '-runtime';
const PRECACHE = [
  '/', '/index.html', '/offline.html', '/manifest.webmanifest', '/pwa.js',
  '/assets/velvet-emblem.webp', '/assets/velvet-splash-bg.webp', '/assets/velvet-hero.webp',
  '/icons/icon-192.png', '/icons/icon-512.png',
  '/icons/icon-maskable-192.png', '/icons/icon-maskable-512.png',
  '/icons/apple-touch-icon.png',
  '/assets/locations/promenade.webp','/assets/locations/jaffa.webp','/assets/locations/market.webp','/assets/locations/cafe.webp','/assets/locations/restaurant.webp','/assets/locations/rooftop.webp','/assets/locations/park.webp','/assets/locations/cinema.webp',
  '/assets/models/man-short.webp', '/assets/models/man-long.webp', '/assets/models/man-bob.webp', '/assets/models/man-curly.webp', '/assets/models/man-mohawk.webp', '/assets/models/man-bald.webp', '/assets/models/woman-short.webp', '/assets/models/woman-long.webp', '/assets/models/woman-bob.webp', '/assets/models/woman-curly.webp', '/assets/models/woman-mohawk.webp', '/assets/models/woman-bald.webp'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SHELL)
      .then((cache) => cache.addAll(PRECACHE))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => !k.startsWith(VERSION)).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('message', (event) => {
  if (event.data && event.data.type === 'SKIP_WAITING') self.skipWaiting();
});

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  // Never cache API / Supabase / config: always fresh, credentials stay live.
  if (url.origin !== self.location.origin || url.pathname === '/config.js' || url.pathname === '/sw.js') return;

  if (request.mode === 'navigate') {
    // Network-first pages, offline fallback to cached shell.
    event.respondWith(
      fetch(request)
        .then((res) => {
          const copy = res.clone();
          caches.open(SHELL).then((c) => c.put('/index.html', copy));
          return res;
        })
        .catch(async () => (await caches.match('/index.html')) || caches.match('/offline.html'))
    );
    return;
  }

  // Stale-while-revalidate for same-origin static assets (images, icons, pwa.js).
  event.respondWith(
    caches.match(request).then((cached) => {
      const network = fetch(request).then((res) => {
        if (res && res.status === 200) {
          const copy = res.clone();
          caches.open(RUNTIME).then((c) => c.put(request, copy));
        }
        return res;
      }).catch(() => cached);
      return cached || network;
    })
  );
});

/* Web Push: works once a server sends pushes with VAPID keys (see README).
   Payload JSON: {title, body, url, tag} — all optional. */
self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = { body: event.data && event.data.text() }; }
  const title = data.title || 'VELVET';
  event.waitUntil(self.registration.showNotification(title, {
    body: data.body || 'В городе VELVET что-то происходит. Загляните 💜',
    icon: '/icons/icon-192.png',
    badge: '/icons/favicon-32.png',
    tag: data.tag || 'velvet',
    renotify: true,
    vibrate: [80, 40, 80],
    data: { url: data.url || '/?source=push' }
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const target = (event.notification.data && event.notification.data.url) || '/';
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      for (const client of clients) {
        if ('focus' in client) { client.navigate(target); return client.focus(); }
      }
      return self.clients.openWindow(target);
    })
  );
});
