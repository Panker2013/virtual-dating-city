// v6.2.0 / velvet-v143-max VERSION синхронна с APP_VERSION/APP_BUILD; network-first навигация исключают зависание на старом кэше

const VERSION = 'velvet-v143-max';
const SHELL = VERSION + '-shell';
const RUNTIME = 'velvet-assets-v1';
const MUSIC_CACHE = 'velvet-music-v1'; // v5.1 стабильный кэш настоящих Suno MP3, не чистится с shell // стабильный: shell версионный и чистится, неизменные картинки не перекачиваются
const PRECACHE = [
  '/index.html', '/styles.css?v=6.2.0', '/offline.html', '/manifest.webmanifest', '/pwa.js?v=6.2.0', // v1.95 city-data/rp-pass-b не precache: гость город не скачивает
  '/assets/velvet-emblem-v2.webp', '/assets/velvet-splash-bg.webp', // v1.66 первый экран офлайн целостный (+9КБ)
  '/icons/icon-192.png?v=6.2.0', '/icons/favicon-32.png?v=6.2.0', '/icons/favicon-16.png?v=6.2.0', '/assets/fonts/manrope-cyrillic.woff2', '/assets/fonts/manrope-latin.woff2', '/assets/fonts/playfair-cyrillic.woff2', '/assets/fonts/playfair-latin.woff2' // favicon: офлайн-страница и push-badge без сети
];
const CORE_PRECACHE = ['/index.html','/styles.css?v=6.2.0','/offline.html','/manifest.webmanifest','/pwa.js?v=6.2.0']; // v3.5 styles.css core: оболочка без стилей не активируется // v1.70 core обязателен: неполная оболочка не активируется
const RUNTIME_KEEP = new Set(["/assets/fonts/manrope-cyrillic.woff2","/assets/fonts/manrope-latin.woff2","/assets/fonts/playfair-cyrillic.woff2","/assets/fonts/playfair-latin.woff2","/assets/velvet-accessories.webp", "/assets/velvet-boutique.webp", "/assets/velvet-emblem-v2.webp", "/assets/velvet-gifts.webp", "/assets/velvet-gt-night.webp", "/assets/velvet-hero.webp", "/assets/velvet-salon.webp", "/assets/velvet-splash-bg.webp", "/assets/velvet-texture.webp", "/assets/locations/cafe.webp", "/assets/locations/cinema.webp", "/assets/locations/jaffa.webp", "/assets/locations/market.webp", "/assets/locations/park.webp", "/assets/locations/promenade.webp", "/assets/locations/restaurant.webp", "/assets/locations/rooftop.webp", "/assets/models/man-bald.webp", "/assets/models/man-bob.webp", "/assets/models/man-curly.webp", "/assets/models/man-long.webp", "/assets/models/man-mohawk.webp", "/assets/models/man-short.webp", "/assets/models/woman-bald.webp", "/assets/models/woman-bob.webp", "/assets/models/woman-curly.webp", "/assets/models/woman-long.webp", "/assets/models/woman-mohawk.webp", "/assets/models/woman-short.webp", "/assets/wardrobe/man-evening.webp", "/assets/wardrobe/woman-evening.webp", "/assets/wardrobe/man-suit.webp", "/assets/wardrobe/woman-velvet.webp", "/assets/wardrobe/man-promenade.webp", "/assets/wardrobe/woman-emerald.webp", "/assets/boutique/bags.webp", "/assets/boutique/beauty.webp", "/assets/boutique/beauty2.webp", "/assets/boutique/books.webp", "/assets/boutique/cars.webp", "/assets/boutique/dates.webp", "/assets/boutique/flowers.webp", "/assets/boutique/gadgets.webp", "/assets/boutique/gifts.webp", "/assets/boutique/glasses.webp", "/assets/boutique/home.webp", "/assets/boutique/jewelry.webp", "/assets/boutique/music.webp", "/assets/boutique/sport.webp", "/assets/boutique/sweets.webp", "/assets/boutique/travel.webp", "/assets/boutique/watches.webp", "/assets/boutique/wine.webp", "/icons/apple-touch-icon.png?v=6.2.0", "/icons/favicon-16.png?v=6.2.0", "/icons/favicon-32.png?v=6.2.0", "/icons/icon-120.png?v=6.2.0", "/icons/icon-144.png?v=6.2.0", "/icons/icon-152.png?v=6.2.0", "/icons/icon-167.png?v=6.2.0", "/icons/icon-192.png?v=6.2.0", "/icons/icon-512.png?v=6.2.0", "/icons/icon-maskable-192.png?v=6.2.0", "/icons/icon-maskable-512.png?v=6.2.0", "/icons/screenshot-mobile.jpg", "/icons/screenshot-wide.jpg"]); // v4.2.0 манифест текущих ассетов
const RUNTIME_MAX = 128; // v1.77 KEEP-набор влезает целиком // потолок runtime-кэша: старые записи вытесняются первыми
const REVAL_MS = 30 * 60 * 1000; // ассеты ревалидируем не чаще раза в 30 мин на жизнь SW
const lastReval = new Map();
const revalInFlight = new Map(); // v1.83 дедуп SWR
const revalFailAt = new Map(); // v1.83 backoff при ошибке // pathname -> время последней SWR-ревалидации (дедуп скролла)
let runtimePuts = 0; // trim runtime-кэша проверяем не на каждой картинке, а раз в 10 записей
let ownCachePs = null; // Cache-объекты своих кэшей: caches.open() на каждый ассет — лишний IPC в Cache Storage
const matchOwn = async (request, opts) => {
  const matchOpts = Object.assign({ ignoreVary: true }, opts || {});
  if (!ownCachePs) ownCachePs = [SHELL, RUNTIME].map((name) => caches.open(name).catch(() => null));
  const hits = await Promise.all(ownCachePs.map((p) =>
    p.then((c) => (c ? c.match(request, matchOpts) : null)).catch(() => null)));
  return hits[0] || hits[1] || null;
};
const cacheBuild = (name) => { const m = /^velvet-v(\d+)(?:-|$)/.exec(name); return m ? +m[1] : null; };
const OWN_BUILD = cacheBuild(VERSION);
const purgeOldCaches = () => caches.keys()
  .then((keys) => Promise.all(keys.filter((k) => {
      if (!k.startsWith('velvet-') || k === SHELL || k === RUNTIME || k === MUSIC_CACHE) return false;
      const b = cacheBuild(k);
      return b === null || OWN_BUILD === null || b !== OWN_BUILD; // v1.85 откат чистит новые shell тоже
    }).map((k) => caches.delete(k).catch(() => false))))
  .catch(() => {}); // одна упавшая чистка не блокирует activate/claim/обновление
const ctOf = (res) => ((res && res.headers && res.headers.get && res.headers.get('content-type')) || '').toLowerCase();
const typeOkFor = (pathname, res) => { pathname=String(pathname).split('?')[0]; // v3.5 query версии не обходит проверку типа
  const ct = ctOf(res);
  if (!ct) return true;
  if (pathname.endsWith('.js')) return ct.includes('javascript') || ct.includes('ecmascript');
  if (pathname.endsWith('.html') || pathname === '/') return ct.includes('text/html');
  if (pathname.endsWith('.webmanifest')) return ct.includes('json') || ct.includes('manifest');
  if (/\.(?:webp|png|jpe?g|gif|svg|ico|avif)$/.test(pathname)) return ct.startsWith('image/');
  if (/\.(?:woff2?|ttf|otf|eot)$/.test(pathname))
    return ct.startsWith('font/') || ct.includes('font') || ct === 'application/octet-stream';
  if (pathname.endsWith('.css')) return ct.includes('text/css');
  return true;
};
const unredirect = (res) => {
  if (!res || !res.redirected) return res;
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers: res.headers });
};
const shellBodyOk = (res) => {
  const len = res && res.headers && res.headers.get && res.headers.get('content-length');
  return len === null || len === undefined || len === '' || +len >= 4096;
};

const precacheOne = async (cache, u) => { /* v6.2 стабильные ассеты в runtime, не перекачиваются с обновлением */
  const stable = RUNTIME_KEEP.has(u.split('?')[0]);
  const target = stable ? await caches.open(RUNTIME).catch(() => cache) : cache;
  if (stable) { const hit = await target.match(u, { ignoreSearch: true }).catch(() => null); if (hit) return; }
  const res = await fetch(u, { cache: stable ? 'default' : 'reload' });
  if (!res || !res.ok || !typeOkFor(u, res) || (u === '/index.html' && !shellBodyOk(res)))
    throw new Error('precache ' + u);
  return target.put(u, unredirect(res));
};

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SHELL)
      .then((cache) => precacheOne(cache, '/index.html').catch(() =>
          new Promise((r) => setTimeout(r, 600)).then(() => precacheOne(cache, '/index.html')))
        .then(() => Promise.all(PRECACHE.filter((u) => u !== '/index.html')
          .map((u) => precacheOne(cache, u).catch(() =>
            new Promise((r) => setTimeout(r, 600)).then(() => precacheOne(cache, u))
              .catch((e) => { if (CORE_PRECACHE.includes(u)) throw e; }))))))
  );
});

const purgeRuntimeStale = () => caches.open(RUNTIME)
  .then((c) => c.keys().then((reqs) => Promise.all(reqs
    .filter((r) => !RUNTIME_KEEP.has(new URL(r.url).pathname))
    .map((r) => c.delete(r))))) // v1.76 переименованные/удалённые картинки не живут вечно
  .catch(() => {});
self.addEventListener('activate', (event) => {
  event.waitUntil(
    purgeOldCaches().then(() => purgeRuntimeStale())
      .then(() => (self.registration && self.registration.navigationPreload
        ? self.registration.navigationPreload.disable().catch(() => {})  : null))
      .then(() => self.clients.claim())
      .then(() => self.clients.matchAll({type:'window',includeUncontrolled:true}))
      .then((cs) => cs.forEach((c) => c.postMessage({type:'VELVET_SW_ACTIVATED',version:VERSION})))
  );
});

self.addEventListener('message', (event) => {
  if (!event.data) return;
  if (event.data.type === 'SKIP_WAITING') event.waitUntil(self.skipWaiting());
  if (event.data.type === 'GET_VERSION' && event.source) event.source.postMessage({type:'VELVET_SW_VERSION',version:VERSION});
  if (event.data.type === 'PURGE_CACHES' &&
      !(self.registration && self.registration.waiting) &&
      !(self.registration && self.registration.installing))
    event.waitUntil(purgeOldCaches());
});

const imagePlaceholder = () => new Response('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300"><rect width="400" height="300" fill="#160a14"/><text x="200" y="158" font-family="Georgia,serif" font-size="34" letter-spacing="10" fill="#e8c87a" text-anchor="middle">VELVET</text></svg>',
  { status: 200, headers: { 'Content-Type': 'image/svg+xml' } });

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method === 'HEAD' && new URL(request.url).pathname.endsWith('.mp3')) { // v5.2 HEAD из музыкального кэша офлайн
    event.respondWith((async()=>{const cache=await caches.open(MUSIC_CACHE).catch(()=>null);const hit=cache&&await cache.match(request.url,{ignoreVary:true}).catch(()=>null);
      if(hit)return new Response(null,{status:200,headers:{'Content-Type':hit.headers.get('content-type')||'audio/mpeg'}});
      try{return await fetch(request)}catch(e){return new Response(null,{status:503})}})());return}
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin || url.pathname === '/config.js' || url.pathname === '/sw.js') return;
  if (url.pathname.endsWith('.mp3')) { // v5.2 MP3 cache-first + Range 206 срез из полного кэша, allowlist шести треков
    event.respondWith((async () => {
      const cache = await caches.open(MUSIC_CACHE).catch(() => null);
      let hit = cache && await cache.match(request.url, {ignoreVary:true}).catch(() => null);
      if (!hit) { const res = await fetch(request.url); // полный файл, не Range-кусок
        if (cache && res && res.status === 200 && (ctOf(res).includes('audio')||ctOf(res).includes('octet-stream'))) {
          const copy = res.clone(); event.waitUntil(cache.put(request.url, copy).catch(() => {})); hit = res;
        } else return res; }
      const range = request.headers.get('range');
      if (!range) return hit;
      const buf = await hit.clone().blob(); const total = buf.size; // v5.4 без копии мегабайт в памяти
      const m = /^bytes=(\d*)-(\d*)$/.exec(range.trim()); if (!m) return hit;
      let start = m[1]===''?Math.max(0,total-(+m[2]||0)):+m[1]; let end = m[2]===''?total-1:Math.min(total-1,+m[2]);
      if (start>end||start>=total) return new Response(null,{status:416,headers:{'Content-Range':'bytes */'+total}});
      return new Response(buf.slice(start,end+1),{status:206,headers:{'Content-Type':hit.headers.get('content-type')||'audio/mpeg','Content-Range':'bytes '+start+'-'+end+'/'+total,'Content-Length':String(end-start+1),'Accept-Ranges':'bytes'}});
    })());
    return;
  }
  if (request.destination === 'audio' || request.destination === 'video' ||
      /\.(?:mp4|webm|mov|m4a|ogg|wav)$/.test(url.pathname)) return;
  if (request.headers.has('range')) return;

  if (request.mode === 'navigate') {
    if (url.pathname === '/' || url.pathname === '/index.html' || !/\.[a-z0-9]+$/i.test(url.pathname)) {
      event.respondWith((async () => {
        const cached = await matchOwn('/index.html');
        if (cached) { /* v5.6 SWR boot: оболочка мгновенно из кэша, сеть только лёгкая проверка версии; shell пишет только precache нового SW, «Позже» не обходится */
          const nowMs = Date.now();
          if (nowMs - (self.__velvetVerCheckAt || 0) > 5 * 60 * 1000) {
            self.__velvetVerCheckAt = nowMs;
            event.waitUntil(fetch('/version.json', { cache: 'no-store' }).then((r) => r && r.ok ? r.json() : null)
              .then((v) => { if (v && v.build && v.build !== VERSION) return self.registration.update(); })
              .catch(() => {}));
          }
          return cached;
        }
        const ctl = new AbortController();
        const timer = setTimeout(() => ctl.abort(), 8000);
        try {
          const res = unredirect(await fetch(request, { cache: 'no-cache', signal: ctl.signal }));
          clearTimeout(timer);
          if (res && res.ok && typeOkFor('/index.html', res) && shellBodyOk(res)) {
            const copy = res.clone();
            event.waitUntil(caches.open(SHELL).then((c) => c.put('/index.html', copy)).catch(() => {}));
            return res;
          }
          return res;
        } catch (e) {
          clearTimeout(timer);
          return (await matchOwn('/offline.html')) ||
            (typeof Response !== 'undefined' ? new Response('VELVET: нет сети', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }) : null);
        }
      })());
      return;
    }
    const ctl = new AbortController();
    let timer = 0;
    const netP = (async () => {
      const pre = event.preloadResponse ? await event.preloadResponse.catch(() => null) : null;
      return pre || fetch(request, { signal: ctl.signal });
    })();
    const timedP = Promise.race([netP, new Promise((_, rej) => {
      timer = setTimeout(() => { ctl.abort(); rej(new Error('nav-timeout')); }, 1200);
    })]);
    event.respondWith(
      timedP
        .then(async (res) => { clearTimeout(timer);
          const isShellPage = url.pathname==='/'||url.pathname==='/index.html';
          const shellOk = res && res.ok && typeOkFor('/index.html', res) && shellBodyOk(res);
          res = unredirect(res);
          if (shellOk && isShellPage) {
            const copy = res.clone();
            event.waitUntil(caches.open(SHELL).then((c) => c.put('/index.html', copy)).catch(() => {}));
          }
          if (res && !res.ok && (isShellPage || url.pathname==='/offline.html' || url.pathname==='/offline')) {
            const shell = await matchOwn((url.pathname==='/offline.html' || url.pathname==='/offline') ? '/offline.html' : '/index.html');
            if (shell) return shell;
          }
          if (res && !res.ok && !/\.[a-z0-9]+$/i.test(url.pathname)) {
            const shell = await matchOwn('/index.html');
            if (shell) return shell;
          }
          if (res && res.ok && !shellOk && isShellPage) {
            const shell = await matchOwn('/index.html');
            if (shell) return shell;
          }
          return res;
        })
        .catch(async () => { clearTimeout(timer);
          if (url.pathname === '/' || url.pathname === '/index.html') {
            try { event.waitUntil(netP.then((res) => {
              if (res && res.ok && typeOkFor('/index.html', res) && shellBodyOk(res))
                return caches.open(SHELL).then((c) => c.put('/index.html', unredirect(res)));
            }).catch(() => {})); } catch (e) {  }
          }
          if (url.pathname==='/offline.html' || url.pathname==='/offline') {
            const off = await matchOwn('/offline.html');
            if (off) return off;
          }
          const shell = await matchOwn('/index.html');
          if (shell) return shell;
          try { return await fetch(request); } catch (e) {
            return (await matchOwn('/offline.html')) ||
              new Response('VELVET: нет сети', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
          } })
    );
    return;
  }

  if (['/styles.css','/pwa.js','/rp-pass-b.js','/city-data.js','/changelog.js','/manifest.webmanifest','/offline.html'].includes(url.pathname) /* v1.95 чанк города cache-first после первого логина */) {
    event.respondWith((async () => {
      const cached = await matchOwn(url.pathname + url.search); // v2.1 ключ с версией: старый чанк не подмешивается
      if (cached) return cached;
      try {
        const res = unredirect(await fetch(request, { cache: 'no-cache' }));
        if (res && res.status === 200 && typeOkFor(url.pathname, res)) {
          const copy = res.clone();
          event.waitUntil(caches.open(SHELL).then((c) => c.put(url.pathname + url.search, copy)).catch(() => {}));
        }
        return res;
      } catch (e) { return new Response('', { status: 504 }); }
    })());
    return;
  }

  const cacheFirst = ['image', 'font'].includes(request.destination) ||
    url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/');
  if (!cacheFirst || /\.(?:js|mjs|html|json|webmanifest)$/.test(url.pathname)) return;
  event.respondWith(
    matchOwn(request, { ignoreSearch: true }).then((cached) => {
      if (cached && cacheFirst && !url.pathname.startsWith('/assets/') && !url.pathname.startsWith('/icons/')) return cached;
      if (cached && (url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/'))) {
        const last = lastReval.get(url.pathname) || 0;
        if (Date.now() - last < REVAL_MS) return cached;
        if (revalInFlight.has(url.pathname)) return cached; // v1.83 один fetch на путь
        if (Date.now() - (revalFailAt.get(url.pathname) || 0) < 5 * 60 * 1000) return cached; // v1.83 офлайн-шторм закрыт
        if (lastReval.size > 200) lastReval.clear(); // карта не растёт от чужих путей
        /* v1.81 время ревалидации — только при успехе ниже */
      }
      revalInFlight.set(url.pathname, 1);
      const network = fetch(request) /* v6.2 HTTP-кэш ассетов без шторма после рестарта SW */.then((res) => { revalInFlight.delete(url.pathname); if (!res || !res.ok) revalFailAt.set(url.pathname, Date.now());
        res = unredirect(res);
        const typeOk = typeOkFor(url.pathname, res) &&
          (request.destination !== 'image' || !ctOf(res) || ctOf(res).startsWith('image/'));
        if (res && res.status === 200 && typeOk) { lastReval.set(url.pathname, Date.now()); // v1.81
          const copy = res.clone();
          const target = PRECACHE.includes(url.pathname) ? SHELL : RUNTIME;
          const putP = caches.open(target).then(async (c) => {
            await c.put(url.pathname + url.search, copy);
            if (target !== RUNTIME) return; // shell/precache не триммим никогда
            if (++runtimePuts % 10 !== 1) return; // keys() раз в 10 записей, но и на первой после рестарта SW (счётчик сбрасывается, кэш мог перерасти в прошлой жизни)
            const keys = await c.keys();
            if(keys.length>RUNTIME_MAX){const _excess=keys.length-RUNTIME_MAX;const _nonKeep=keys.filter((k)=>!RUNTIME_KEEP.has(new URL(k.url).pathname));const _victims=[..._nonKeep,...keys.filter((k)=>RUNTIME_KEEP.has(new URL(k.url).pathname))].slice(0,_excess);await Promise.all(_victims.map((k)=>c.delete(k)))} // v1.83 KEEP вытесняется последним
          }).catch(() => {});
          try { event.waitUntil(putP); } catch (e) {  }
        }
        if (cached && (!res || !res.ok || !typeOk)) return cached;
        const wantPlaceholder = request.destination !== 'font' && request.destination !== 'style' &&
          (request.destination === 'image' || url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/'));
        if (!cached && res && (!res.ok || !typeOk) && wantPlaceholder)
          return imagePlaceholder();
        return res;
      }).catch(() => { revalInFlight.delete(url.pathname); revalFailAt.set(url.pathname, Date.now()); return cached || ((request.destination !== 'font' && request.destination !== 'style' &&
          (request.destination === 'image' || url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/')))
        ? imagePlaceholder()
        : new Response('', { status: 504 })); });
      if (cached) event.waitUntil(network.catch(() => {}));
      return cached || network;
    })
  );
});


const VELVET_PUSH_ROUTE = /^#\/(?:city|places|meetings|stories|chat|music|profile|zone|character|auth)(?:\/[a-z0-9-]+){0,2}$/;
const safePushUrl = (u) => { if (typeof u !== 'string') return '/?source=push';
  const hi = u.indexOf('#'); const base = hi >= 0 ? u.slice(0, hi) : u; const hash = hi >= 0 ? u.slice(hi) : '';
  if (hash && !VELVET_PUSH_ROUTE.test(hash)) return '/?source=push'; // v1.92 deep-link в push, #access_token режется
  u = base || '/';
  return (u.length <= 200 && u.startsWith('/') &&
  !u.startsWith('//') && !u.includes('\\') && !/^\/[^?]*%/.test(u) && !/[\u0000-\u0020\u007f]/.test(u) &&
  !/(?:^|\/)(?:\.|%2e){1,2}(?:\/|\?|$)/i.test(u) && !/\.[a-z0-9]{1,10}(?:\?|$)/i.test(u) &&
  !/^\/(?:assets|icons|tests|offline|config|sw|supabase|vercel|readme)(?:[/?]|$)/i.test(u) && (!u.includes('?') || /^\/[^?]*\?source=[a-z0-9-]{1,32}$/.test(u))) ? u + hash : '/?source=push'; };
self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = { body: event.data && event.data.text() }; }
  if (!data || typeof data !== 'object' || Array.isArray(data)) data = {}; // json null/строка/массив не роняют push
  const cap = (v, n, dflt) => (typeof v === 'string' && v ? v.replace(/[\u0000-\u001f\u007f]/g, ' ').slice(0, n) : dflt);
  const contactLike = (v) => {
    const s = v.toLowerCase().replace(/ё/g, 'е')
      .replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x660))
      .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x6F0))
      .replace(/[\uFF10-\uFF19]/g, (d) => String(d.charCodeAt(0) - 0xFF10))
      .replace(/[\u0591-\u05C7\u200B-\u200F\u202A-\u202E\u2060\uFEFF\u00AD]/g, '');
    if (/@|https?:|www\./.test(s) || s.replace(/[^0-9]/g, '').length >= 7) return true;
    if (/(вахидов|vahido|וחידוב|живу\s+(в|на)|мой\s+дом|адрес\s*:|call me on my|меня зовут\s+\S+\s+[а-яёa-z]\.|fifty|sixty|seventy)/.test(s)) return true; // v1.83
    if (/\b[a-z0-9-]+\s*(\.|dot|точка)\s*(com|net|org|io|me|co|il|ru)\b/.test(s)) return true;
    const digitWords = s.split(/[^a-zа-я\u0590-\u05ff]+/)
      .filter((w) => /^(ноль|один|одна|два|две|три|четыре|пять|шесть|семь|восемь|девять|zero|oh|one|two|three|four|five|six|seven|eight|nine|אפס|אחת|אחד|שתיים|שניים|שלוש|שלושה|ארבע|ארבעה|חמש|חמישה|שש|שישה|שבע|שבעה|שמונה|תשע|תשעה|עשר|עשרה)$/.test(w)).length;
    if (digitWords >= 5) return true;
    return /instagram|telegram|whatsapp|facebook|tiktok|discord|gmail|snapchat|viber|skype|телеграм|телеге|инстаграм|инсте|ватсап|вотсап|дискорд|снапчат|вайбер|скайп|фейсбук|тикток|טלגרם|אינסטגרם|וואטסאפ|פייסבוק|טיקטוק|דיסקורד/
      .test(s.replace(/[^a-zа-я0-9\u0590-\u05ff]/g, ''));
  };
  const rawTitle = cap(data.title, 80, 'VELVET');
  const rawBody = cap(data.body, 240, 'В городе VELVET что-то происходит. Загляните ✦');
  const title = contactLike(rawTitle) ? 'VELVET' : rawTitle;
  event.waitUntil(self.registration.showNotification(title, {
    body: contactLike(rawBody) ? 'В городе VELVET что-то происходит. Загляните ✦' : rawBody,
    icon: '/icons/icon-192.png?v=6.2.0',
    badge: '/icons/favicon-32.png?v=6.2.0',
    tag: (typeof data.tag === 'string' && /^[a-z0-9-]{1,32}$/.test(data.tag)) ? data.tag : 'velvet',
    renotify: true,
    timestamp: Date.now(),
    vibrate: [80, 40, 80],
    actions: [{ action: 'open', title: 'Открыть VELVET' }],
    data: { url: safePushUrl(data.url) }
  }).catch(() => {})); // разрешение отозвали между отправкой и доставкой: push не падает ошибкой SW
});

self.addEventListener('pushsubscriptionchange', (event) => {
  const key = event.oldSubscription && event.oldSubscription.options &&
    event.oldSubscription.options.applicationServerKey;
  const notifyClients = () => self.clients.matchAll({ type: 'window', includeUncontrolled: true })
    .then((cs) => cs.forEach((c) => c.postMessage({ type: 'VELVET_PUSH_CHANGED' })))
    .catch(() => {});
  if (!key || !self.registration.pushManager) { event.waitUntil(notifyClients()); return; }
  event.waitUntil(self.registration.pushManager
    .subscribe({ userVisibleOnly: true, applicationServerKey: key })
    .then(notifyClients, notifyClients));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const target = safePushUrl(event.notification.data && event.notification.data.url);
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      let _tp = target; try { _tp = new URL(target, self.location.origin).pathname; } catch (e) {}
      const _same = clients.filter((c) => { try { return new URL(c.url).pathname === _tp; } catch (e) { return false; } });
      const client = _same.find((c) => c.focused || c.visibilityState === 'visible') || _same[0]
        || clients.find((c) => c.focused || c.visibilityState === 'visible') || null; // v1.85 чужую вкладку в чате не navigate-им
      if (client && 'focus' in client) {
        let here = '';
        try { const u = new URL(client.url); here = u.pathname; } catch (e) {} // v1.65 ?source=push не перезагружает чат
        let targetPath = target; try { targetPath = new URL(target, self.location.origin).pathname; } catch (e) {}
        if (here === targetPath) { const _h = target.includes('#') ? target.slice(target.indexOf('#')) : '';
          if (_h) { try { client.postMessage({ type: 'VELVET_ROUTE', route: _h }); } catch (e) {} } // v1.92 открытая вкладка применяет роут без перезагрузки
          return client.focus(); }
        return Promise.resolve(client.navigate(target)).then(() => client.focus())
          .catch(() => self.clients.openWindow(target));
      }
      return self.clients.openWindow(target);
    })
  );
});
