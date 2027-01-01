/* VELVET PWA service worker: offline shell, updates, local + web-push notifications. */
const VERSION = 'velvet-v21-gemini-neon-5';
const SHELL = VERSION + '-shell';
const RUNTIME = VERSION + '-runtime';
const PRECACHE = [
  '/index.html', '/offline.html', '/manifest.webmanifest', '/pwa.js',
  '/assets/velvet-splash-bg.webp', '/assets/velvet-hero.webp', '/assets/velvet-emblem-v2.webp', '/assets/velvet-texture.webp',
  '/icons/icon-192.png'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SHELL)
      // cache:'reload' — мимо HTTP-кэша (/assets/ живёт 7 дней), иначе новый hero не дойдёт до вернувшихся игроков.
      .then((cache) => Promise.all(PRECACHE.map((u) =>
        fetch(u, { cache: 'reload' }).then((res) => {
          if (!res || !res.ok) throw new Error('precache ' + u);
          return cache.put(u, res);
        }))))
      // No skipWaiting on install: update waits until the player accepts it outside chat/meeting.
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
          if (res && res.ok) {
            const copy = res.clone();
            caches.open(SHELL).then((c) => c.put('/index.html', copy));
          }
          return res;
        })
        .catch(async () => (await caches.match('/index.html')) || caches.match('/offline.html'))
    );
    return;
  }

  // Cache-first for images/icons/fonts (freshness via VERSION bump + precache reload);
  // stale-while-revalidate for the rest (pwa.js, manifest).
  const cacheFirst = ['image', 'font'].includes(request.destination) ||
    url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/');
  event.respondWith(
    caches.match(request, { ignoreSearch: true }).then((cached) => {
      if (cached && cacheFirst) return cached;
      const network = fetch(request).then((res) => {
        if (res && res.status === 200) {
          const copy = res.clone();
          caches.open(RUNTIME).then((c) => c.put(url.pathname, copy));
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
