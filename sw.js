/* VELVET PWA service worker: offline shell, updates, local + web-push notifications. */
// v1.61: VERSION синхронна с APP_VERSION/APP_BUILD в index.html
// (1.77.0 / velvet-v81-max). Бамп чистит старые shell-кэши (v74 и раньше); картинки в стабильном assets-кэше при активации;
// обновление ждёт согласия игрока (без skipWaiting на install, ниже).
const VERSION = 'velvet-v81-max';
const SHELL = VERSION + '-shell';
const RUNTIME = 'velvet-assets-v1'; // стабильный: shell версионный и чистится, неизменные картинки не перекачиваются
// Лёгкий precache: только оболочка + офлайн + иконки + эмблема первого
// экрана/офлайн-страницы. splash-bg/texture/hero/локации/модели (12 x ~8КБ)
// НЕ в precache: с выросшей оболочкой v1.51 они раздували установку и
// обновление за бюджет; догреваются в runtime-кэш на idle из pwa.js
// (warmRuntime, без saveData/2G) и дальше отдаются cache-first ниже.
const PRECACHE = [
  '/index.html', '/offline.html', '/manifest.webmanifest', '/pwa.js', '/rp-pass-b.js',
  '/assets/velvet-emblem-v2.webp', '/assets/velvet-splash-bg.webp', // v1.66 первый экран офлайн целостный (+9КБ)
  '/icons/icon-192.png', '/icons/favicon-32.png', '/icons/favicon-16.png' // favicon: офлайн-страница и push-badge без сети
];
const CORE_PRECACHE = ['/index.html','/offline.html','/manifest.webmanifest','/pwa.js','/rp-pass-b.js']; // v1.70 core обязателен: неполная оболочка не активируется
const RUNTIME_KEEP = new Set(["/assets/velvet-accessories.webp", "/assets/velvet-boutique.webp", "/assets/velvet-emblem-v2.webp", "/assets/velvet-emblem.webp", "/assets/velvet-gifts.webp", "/assets/velvet-gt-night.webp", "/assets/velvet-hero.webp", "/assets/velvet-salon.webp", "/assets/velvet-splash-bg.webp", "/assets/velvet-texture.webp", "/assets/locations/cafe.webp", "/assets/locations/cinema.webp", "/assets/locations/jaffa.webp", "/assets/locations/market.webp", "/assets/locations/park.webp", "/assets/locations/promenade.webp", "/assets/locations/restaurant.webp", "/assets/locations/rooftop.webp", "/assets/models/man-bald.webp", "/assets/models/man-bob.webp", "/assets/models/man-curly.webp", "/assets/models/man-long.webp", "/assets/models/man-mohawk.webp", "/assets/models/man-short.webp", "/assets/models/woman-bald.webp", "/assets/models/woman-bob.webp", "/assets/models/woman-curly.webp", "/assets/models/woman-long.webp", "/assets/models/woman-mohawk.webp", "/assets/models/woman-short.webp", "/icons/apple-splash-1125x2436.png", "/icons/apple-splash-1170x2532.png", "/icons/apple-splash-1179x2556.png", "/icons/apple-splash-1206x2622.png", "/icons/apple-splash-1242x2208.png", "/icons/apple-splash-1242x2688.png", "/icons/apple-splash-1260x2736.png", "/icons/apple-splash-1284x2778.png", "/icons/apple-splash-1290x2796.png", "/icons/apple-splash-1320x2868.png", "/icons/apple-splash-1334x750.png", "/icons/apple-splash-1488x2266.png", "/icons/apple-splash-1536x2048.png", "/icons/apple-splash-1640x2360.png", "/icons/apple-splash-1668x2388.png", "/icons/apple-splash-1668x2420.png", "/icons/apple-splash-1792x828.png", "/icons/apple-splash-2048x1536.png", "/icons/apple-splash-2048x2732.png", "/icons/apple-splash-2064x2752.png", "/icons/apple-splash-2208x1242.png", "/icons/apple-splash-2266x1488.png", "/icons/apple-splash-2360x1640.png", "/icons/apple-splash-2388x1668.png", "/icons/apple-splash-2420x1668.png", "/icons/apple-splash-2436x1125.png", "/icons/apple-splash-2532x1170.png", "/icons/apple-splash-2556x1179.png", "/icons/apple-splash-2622x1206.png", "/icons/apple-splash-2688x1242.png", "/icons/apple-splash-2732x2048.png", "/icons/apple-splash-2736x1260.png", "/icons/apple-splash-2752x2064.png", "/icons/apple-splash-2778x1284.png", "/icons/apple-splash-2796x1290.png", "/icons/apple-splash-2868x1320.png", "/icons/apple-splash-750x1334.png", "/icons/apple-splash-828x1792.png", "/icons/apple-touch-icon.png", "/icons/favicon-16.png", "/icons/favicon-32.png", "/icons/icon-120.png", "/icons/icon-144.png", "/icons/icon-152.png", "/icons/icon-167.png", "/icons/icon-192.png", "/icons/icon-512.png", "/icons/icon-maskable-192.png", "/icons/icon-maskable-512.png", "/icons/screenshot-mobile.jpg", "/icons/screenshot-wide.jpg"]); // v1.76 манифест текущих ассетов
const RUNTIME_MAX = 96; // v1.77 KEEP-набор влезает целиком // потолок runtime-кэша: старые записи вытесняются первыми
const REVAL_MS = 30 * 60 * 1000; // ассеты ревалидируем не чаще раза в 30 мин на жизнь SW
const lastReval = new Map(); // pathname -> время последней SWR-ревалидации (дедуп скролла)
let runtimePuts = 0; // trim runtime-кэша проверяем не на каждой картинке, а раз в 10 записей
// Матчим ТОЛЬКО свои кэши: caches.match() ищет по всем кэшам, включая
// precache ждущей новой версии — старая страница подтягивала бы новые
// index/pwa.js до активации обновления (смешанная версия в чате).
let ownCachePs = null; // Cache-объекты своих кэшей: caches.open() на каждый ассет — лишний IPC в Cache Storage
const matchOwn = async (request, opts) => {
  // Параллельно: большинство картинок живёт в RUNTIME, последовательный
  // поиск платил два round-trip в Cache Storage на каждый ассет.
  // Приоритет прежний: SHELL важнее RUNTIME при хите в обоих.
  // ignoreVary: precache-fetch и <img>/<script> шлют разные Accept, а Vercel
  // может отдать Vary — без этого офлайн-хит по живой записи превращался в промах.
  const matchOpts = Object.assign({ ignoreVary: true }, opts || {});
  if (!ownCachePs) ownCachePs = [SHELL, RUNTIME].map((name) => caches.open(name).catch(() => null));
  const hits = await Promise.all(ownCachePs.map((p) =>
    p.then((c) => (c ? c.match(request, matchOpts) : null)).catch(() => null)));
  return hits[0] || hits[1] || null;
};
// Номер сборки из имени кэша (velvet-v49-max-shell -> 47); null — legacy без номера.
const cacheBuild = (name) => { const m = /^velvet-v(\d+)(?:-|$)/.exec(name); return m ? +m[1] : null; };
const OWN_BUILD = cacheBuild(VERSION);
// Авто-чистка НЕ трогает кэши сборки новее своей: precache устанавливающейся/
// ждущей версии для старого SW выглядит «чужим velvet-* кэшем», и purge по
// таймеру/запуску сносил обновление ещё до активации (гонка install vs purge).
const purgeOldCaches = () => caches.keys()
  .then((keys) => Promise.all(keys.filter((k) => {
      if (!k.startsWith('velvet-') || k === SHELL || k === RUNTIME) return false;
      const b = cacheBuild(k);
      return b === null || OWN_BUILD === null || b < OWN_BUILD;
    }).map((k) => caches.delete(k).catch(() => false))))
  .catch(() => {}); // одна упавшая чистка не блокирует activate/claim/обновление
// Защита от «пустого контента»: 200 с чужим типом (HTML-заглушка деплоя вместо
// JS/картинки) или пустое тело оболочки нельзя класть в кэш и показывать
// вместо живого кэша — иначе пустой экран живёт до следующей версии.
// Пустой content-type (нет заголовка) не считаем браком: брак — явный чужой тип.
const ctOf = (res) => ((res && res.headers && res.headers.get && res.headers.get('content-type')) || '').toLowerCase();
const typeOkFor = (pathname, res) => {
  const ct = ctOf(res);
  if (!ct) return true;
  if (pathname.endsWith('.js')) return ct.includes('javascript') || ct.includes('ecmascript');
  if (pathname.endsWith('.html') || pathname === '/') return ct.includes('text/html');
  if (pathname.endsWith('.webmanifest')) return ct.includes('json') || ct.includes('manifest');
  if (/\.(?:webp|png|jpe?g|gif|svg|ico|avif)$/.test(pathname)) return ct.startsWith('image/');
  // HTML-заглушка вместо шрифта/CSS иначе кэшировалась как «шрифт» и
  // жила cache-first: брак — явный чужой тип, как у картинок выше.
  if (/\.(?:woff2?|ttf|otf|eot)$/.test(pathname))
    return ct.startsWith('font/') || ct.includes('font') || ct === 'application/octet-stream';
  if (pathname.endsWith('.css')) return ct.includes('text/css');
  return true;
};
// Оболочка города — сотни КБ даже в gzip; явный крошечный content-length = пустой/обрезанный ответ.
// Redirected-ответ нельзя отдавать на navigation (браузер отклоняет) и
// класть в precache как оболочку: пересобираем обычный Response с тем же
// телом/заголовками, но без флага redirected.
const unredirect = (res) => {
  if (!res || !res.redirected) return res;
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers: res.headers });
};
const shellBodyOk = (res) => {
  const len = res && res.headers && res.headers.get && res.headers.get('content-length');
  return len === null || len === undefined || len === '' || +len >= 4096;
};

// Один precache-файл: cache:'reload' — мимо HTTP-кэша, иначе заменённый
// в том же имени ассет/иконка не дойдёт до вернувшихся игроков.
const precacheOne = (cache, u) => fetch(u, { cache: 'reload' }).then((res) => {
  // Битый/пустой/404 ответ не кэшируем и честно бросаем: вызывающий решает,
  // фатально это (index) или пропуск (всё остальное, включая иконки).
  if (!res || !res.ok || !typeOkFor(u, res) || (u === '/index.html' && !shellBodyOk(res)))
    throw new Error('precache ' + u);
  return cache.put(u, unredirect(res));
});

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SHELL)
      // Оболочка первой и единственная обязательная: её 800КБ не конкурируют
      // с двумя десятками мелких файлов, а упавший index отменяет install
      // (старый SW продолжит отдавать живой город).
      // Один повтор и для оболочки: одиночный блип сети на index иначе
      // отменял весь install и обновление ждало следующего reg.update().
      .then((cache) => precacheOne(cache, '/index.html').catch(() =>
          new Promise((r) => setTimeout(r, 600)).then(() => precacheOne(cache, '/index.html')))
        // Остальное — best-effort параллельно: один упавший ассет не должен
        // отменять весь SW и оставлять игроков без офлайна/обновлений.
        // Иконки могут ещё не быть задеплоены (порядок деплоя: код раньше
        // icons/) — их 404 здесь пропуск, а не провал установки; runtime
        // подтянет их SWR-ом, как только появятся на домене.
        .then(() => Promise.all(PRECACHE.filter((u) => u !== '/index.html')
          // Один повтор: одиночный сетевой блип на pwa.js/rp-pass-b.js иначе
          // оставлял офлайн-оболочку без PWA/RP до следующего обновления версии.
          .map((u) => precacheOne(cache, u).catch(() =>
            new Promise((r) => setTimeout(r, 600)).then(() => precacheOne(cache, u))
              .catch((e) => { if (CORE_PRECACHE.includes(u)) throw e; })))))) // v1.70 core-precache обязателен, картинки best-effort
      // БЕЗ skipWaiting на install: обновление ждёт в waiting, пока игрок
      // сам не нажмёт «Обновить сейчас» (SKIP_WAITING ниже) или не закроет
      // все вкладки. Иначе новый SW активировался и чистил кэши прямо
      // посреди чата/встречи, а deferred-reload в pwa.js держал старую
      // страницу поверх уже новых кэшей (смешанные версии ассетов).
      // Первая установка активируется сама: старого контроллера нет.
  );
});

const purgeRuntimeStale = () => caches.open(RUNTIME)
  .then((c) => c.keys().then((reqs) => Promise.all(reqs
    .filter((r) => !RUNTIME_KEEP.has(new URL(r.url).pathname))
    .map((r) => c.delete(r))))) // v1.76 переименованные/удалённые картинки не живут вечно
  .catch(() => {});
self.addEventListener('activate', (event) => {
  event.waitUntil(
    // Авто-чистка: удаляем ВСЕ старые кэши, остаются только текущие shell+runtime.
    purgeOldCaches().then(() => purgeRuntimeStale())
      // Navigation preload: браузер тянет оболочку параллельно со стартом
      // SW, а не после него — холодный запуск города не ждёт пробуждения SW.
      .then(() => (self.registration && self.registration.navigationPreload
        ? self.registration.navigationPreload.disable().catch(() => {}) /* v1.71 preload не потреблялся cache-first навигацией */ : null))
      .then(() => self.clients.claim())
      .then(() => self.clients.matchAll({type:'window',includeUncontrolled:true}))
      .then((cs) => cs.forEach((c) => c.postMessage({type:'VELVET_SW_ACTIVATED',version:VERSION})))
  );
});

self.addEventListener('message', (event) => {
  if (!event.data) return;
  if (event.data.type === 'SKIP_WAITING') event.waitUntil(self.skipWaiting());
  if (event.data.type === 'GET_VERSION' && event.source) event.source.postMessage({type:'VELVET_SW_VERSION',version:VERSION});
  // Клиент просит чистку при каждом запуске: старый SW мог пересоздать свой
  // runtime-кэш fetch-ом уже после purge в activate — добиваем здесь.
  // PURGE от старого контроллера снёс бы precache ждущей новой версии
  // (для него она «чужой velvet-* кэш») — при waiting И installing чистку
  // не делаем (installing ещё не waiting, а precache уже пишется), её
  // сделает activate новой версии; purgeOldCaches дополнительно бережёт
  // кэши сборки новее своей на случай гонки уже запущенной чистки.
  if (event.data.type === 'PURGE_CACHES' &&
      !(self.registration && self.registration.waiting) &&
      !(self.registration && self.registration.installing))
    event.waitUntil(purgeOldCaches());
});

// Элитная заглушка вместо битой картинки (офлайн/404/HTML вместо image).
const imagePlaceholder = () => new Response('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300"><rect width="400" height="300" fill="#160a14"/><text x="200" y="158" font-family="Georgia,serif" font-size="34" letter-spacing="10" fill="#e8c87a" text-anchor="middle">VELVET</text></svg>',
  { status: 200, headers: { 'Content-Type': 'image/svg+xml' } });

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  // Never cache API / Supabase / config: always fresh, credentials stay live.
  if (url.origin !== self.location.origin || url.pathname === '/config.js' || url.pathname === '/sw.js') return;
  // Аудио/видео не кэшируем: тяжёлые, стримятся range-запросами и раздували
  // бы кэш (видео под /assets/ иначе попадало в cache-first целиком).
  if (request.destination === 'audio' || request.destination === 'video' ||
      url.pathname.endsWith('.mp3') || /\.(?:mp4|webm|mov|m4a|ogg|wav)$/.test(url.pathname)) return;
  // Range (видео/аудио, Safari): частичный ответ нельзя класть/отдавать из кэша как целый.
  if (request.headers.has('range')) return;

  if (request.mode === 'navigate') {
    // v1.70 навигация cache-first одной версии: живой собственный shell
    // отдаётся без сети, новая версия приходит только через новый SW.
    if (url.pathname === '/' || url.pathname === '/index.html' || !/\.[a-z0-9]+$/i.test(url.pathname)) {
      event.respondWith((async () => {
        const cached = await matchOwn('/index.html');
        if (cached) return cached;
        try {
          const res = unredirect(await fetch(request));
          if (res && res.ok && typeOkFor('/index.html', res) && shellBodyOk(res)) {
            const copy = res.clone();
            event.waitUntil(caches.open(SHELL).then((c) => c.put('/index.html', copy)).catch(() => {}));
            return res;
          }
          const shell = await matchOwn('/index.html');
          return shell || res;
        } catch (e) {
          // Первый визит без кэша и медленная сеть: один повтор без
          // таймаута, офлайн — только если и повтор упал.
          try {
            const res2 = unredirect(await fetch(request));
            if (res2 && res2.ok && typeOkFor('/index.html', res2) && shellBodyOk(res2)) {
              const copy = res2.clone();
              event.waitUntil(caches.open(SHELL).then((c) => c.put('/index.html', copy)).catch(() => {}));
            }
            return res2;
          } catch (e2) {
            return (await matchOwn('/offline.html')) ||
              (typeof Response !== 'undefined' ? new Response('VELVET: нет сети', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }) : null);
          }
        }
      })());
      return;
    }
    // Остальные страницы (offline.html): network-first, offline fallback.
    // По таймауту запрос обрываем: иначе медленная сеть качает 500КБ оболочки
    // в фоне второй раз поверх уже показанного кэша (трафик+батарея).
    const ctl = new AbortController();
    let timer = 0;
    // Preload-ответ (если включён) уже летит параллельно старту SW:
    // второй fetch той же оболочки был бы двойным трафиком. Preload
    // оборвать нельзя, поэтому таймаут — гонка: по истечении отдаём кэш,
    // а долетевший preload всё равно обновит shell-кэш под waitUntil.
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
          // Пустой/не-HTML 200 оболочки (битый деплой) — тот же тупик, что 500:
          // не кэшируем его поверх живого города и не показываем пустой экран.
          const shellOk = res && res.ok && typeOkFor('/index.html', res) && shellBodyOk(res);
          res = unredirect(res);
          if (shellOk && isShellPage) {
            const copy = res.clone();
            // waitUntil: без него SW могут остановить до записи свежей
            // оболочки, и офлайн остался бы со старой версией.
            event.waitUntil(caches.open(SHELL).then((c) => c.put('/index.html', copy)).catch(() => {}));
          }
          // Серверная ошибка оболочки (500/404 при деплое) — не тупик: отдаём
          // кэшированный город, он сам проверит обновление и подтянет свежее.
          if (res && !res.ok && (isShellPage || url.pathname==='/offline.html' || url.pathname==='/offline')) {
            const shell = await matchOwn((url.pathname==='/offline.html' || url.pathname==='/offline') ? '/offline.html' : '/index.html');
            if (shell) return shell;
          }
          // Deep-link без расширения (/city, /chat/...): на Vercel это 404,
          // а город — SPA на одном index. Онлайн-404 не должен быть тупиком
          // при живом кэше оболочки (офлайн-путь ниже и так отдаёт shell).
          // Пути с расширением не трогаем: честный 404 файла не маскируем.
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
          // Таймаут при живом preload: игрок уже видит кэш, а долетевшая
          // свежая оболочка ляжет в shell-кэш к следующему запуску.
          if (url.pathname === '/' || url.pathname === '/index.html') {
            try { event.waitUntil(netP.then((res) => {
              if (res && res.ok && typeOkFor('/index.html', res) && shellBodyOk(res))
                return caches.open(SHELL).then((c) => c.put('/index.html', unredirect(res)));
            }).catch(() => {})); } catch (e) { /* waitUntil уже закрыт */ }
          }
          // Прямой заход на /offline.html офлайн — сама офлайн-страница,
          // а не город; остальные пути — оболочка города (SPA-вход).
          if (url.pathname==='/offline.html' || url.pathname==='/offline') {
            const off = await matchOwn('/offline.html');
            if (off) return off;
          }
          const shell = await matchOwn('/index.html');
          if (shell) return shell;
          // Кэша ещё нет (первый визит), а сеть просто медленная: таймаут
          // оборвал загрузку — повторяем без таймаута, а не показываем
          // офлайн-страницу при живой сети. Офлайн — только если и повтор упал.
          try { return await fetch(request); } catch (e) {
            return (await matchOwn('/offline.html')) ||
              new Response('VELVET: нет сети', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
          } })
    );
    return;
  }

  // Оболочка (pwa.js/rp-pass-b.js/manifest/offline): cache-first из
  // собственного SHELL — v1.69 смешанная версия при медленной сети
  // невозможна: старый index не подтягивает новые скрипты поверх себя.
  // Свежесть — обязательным бампом VERSION каждый релиз + precache
  // новой версии до активации; сеть — только при промахе кэша.
  if (['/pwa.js','/rp-pass-b.js','/manifest.webmanifest','/offline.html'].includes(url.pathname)) {
    event.respondWith((async () => {
      const cached = await matchOwn(url.pathname);
      if (cached) return cached;
      try {
        const res = unredirect(await fetch(request, { cache: 'no-cache' }));
        if (res && res.status === 200 && typeOkFor(url.pathname, res)) {
          const copy = res.clone();
          event.waitUntil(caches.open(SHELL).then((c) => c.put(url.pathname, copy)).catch(() => {}));
        }
        return res;
      } catch (e) { return new Response('', { status: 504 }); }
    })());
    return;
  }

  // Cache-first for images/icons/fonts (freshness via VERSION bump + precache reload);
  // stale-while-revalidate for assets.
  const cacheFirst = ['image', 'font'].includes(request.destination) ||
    url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/');
  // Остальной same-origin GET (fetch/данные/чужие скрипты) SW не трогает:
  // браузер идёт в сеть напрямую — без respondWith-оверхеда, без риска
  // закэшировать персонализированный/устаревший ответ в runtime.
  if (!cacheFirst || /\.(?:js|mjs|html|json|webmanifest)$/.test(url.pathname)) return;
  event.respondWith(
    matchOwn(request, { ignoreSearch: true }).then((cached) => {
      // Иконки тоже SWR (как assets): заменённая иконка доходит без бампа
      // версии, а не живёт cache-first вечно. Шрифты — cache-first.
      if (cached && cacheFirst && !url.pathname.startsWith('/assets/') && !url.pathname.startsWith('/icons/')) return cached;
      // v1.69 модели персонажа — SWR как остальные assets (дедуп REVAL_MS
      // ниже): заменённый арт с тем же именем доходит, а не живёт вечно.
      // Скролл по карточкам не должен дёргать сеть на каждую картинку:
      // ассет из кэша ревалидируем максимум раз в REVAL_MS (свежий precache
      // при обновлении SW всё равно подтянется cache:'reload' в install).
      if (cached && (url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/'))) {
        const last = lastReval.get(url.pathname) || 0;
        if (Date.now() - last < REVAL_MS) return cached;
        if (lastReval.size > 200) lastReval.clear(); // карта не растёт от чужих путей
        lastReval.set(url.pathname, Date.now());
      }
      // no-cache и для assets: с 'default' SWR-ревалидация упиралась в
      // HTTP-кэш (max-age=86400 в vercel.json) и заменённая картинка с
      // тем же именем не доходила сутки, несмотря на REVAL_MS=30мин.
      // Запрос только при промахе/ревалидации, ответ обычно 304.
      const network = fetch(request,{cache:'no-cache'}).then((res) => {
        res = unredirect(res);
        // HTML-заглушку (200 вместо картинки при кривом деплое) в кэш не
        // кладём и живую кэшированную картинку ею не перекрываем: иначе
        // битая картинка живёт до следующей ревалидации. Тип проверяем и
        // по расширению: у CSS-фонов destination пустой, не 'image'.
        const typeOk = typeOkFor(url.pathname, res) &&
          (request.destination !== 'image' || !ctOf(res) || ctOf(res).startsWith('image/'));
        if (res && res.status === 200 && typeOk) {
          const copy = res.clone();
          const target = PRECACHE.includes(url.pathname) ? SHELL : RUNTIME;
          // Запись в кэш под waitUntil, но не в цепочке ответа: картинка
          // показывается сразу, а SW не остановят до завершения put/trim
          // (раньше put гонялся с остановкой SW и офлайн-копия терялась).
          const putP = caches.open(target).then(async (c) => {
            await c.put(url.pathname, copy);
            if (target !== RUNTIME) return; // shell/precache не триммим никогда
            if (++runtimePuts % 10 !== 1) return; // keys() раз в 10 записей, но и на первой после рестарта SW (счётчик сбрасывается, кэш мог перерасти в прошлой жизни)
            const keys = await c.keys();
            // FIFO-trim: кэш не растёт бесконечно от локаций/моделей/картинок.
            if(keys.length>RUNTIME_MAX)await Promise.all(keys.slice(0,keys.length-RUNTIME_MAX).map((k)=>c.delete(k)));
          }).catch(() => {});
          try { event.waitUntil(putP); } catch (e) { /* put уже запущен */ }
        }
        // Неудачная ревалидация (в т.ч. иконка ещё не задеплоена, 404) НЕ
        // сбрасывает lastReval: иначе каждый рендер дёргал бы сеть заново
        // вместо одной попытки в REVAL_MS; кэш при этом отдаётся как был.
        if (cached && (!res || !res.ok || !typeOk)) return cached;
        // SVG-заглушка — только картинкам: шрифту/CSS она ломала декодирование
        // хуже честного 504 (браузер хотя бы уходит в fallback-шрифт).
        const wantPlaceholder = request.destination !== 'font' && request.destination !== 'style' &&
          (request.destination === 'image' || url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/'));
        if (!cached && res && (!res.ok || !typeOk) && wantPlaceholder)
          return imagePlaceholder();
        return res;
      }).catch(() => cached || ((request.destination !== 'font' && request.destination !== 'style' &&
          (request.destination === 'image' || url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/')))
        ? imagePlaceholder()
        : new Response('', { status: 504 })));
      // SWR-ревалидация под waitUntil: при отдаче из кэша сеть иначе
      // обрывается остановкой SW и кэш никогда не обновляется.
      if (cached) event.waitUntil(network.catch(() => {}));
      return cached || network;
    })
  );
});

/* Web Push: works once a server sends pushes with VAPID keys (see README).
   Payload JSON: {title, body, url, tag} — all optional. */
// Push ведёт только на экран города: без hash (auth-callback в hash —
// фиксация чужой сессии), query — только source=<safe>, без файловых
// расширений и служебных путей (config/sw/sql/tests/assets/icons).
const safePushUrl = (u) => (typeof u === 'string' && u.length <= 200 && u.startsWith('/') && !u.includes('#') &&
  !u.startsWith('//') && !u.includes('\\') && !/^\/[^?]*%/.test(u) && !/[\u0000-\u0020\u007f]/.test(u) &&
  !/(?:^|\/)(?:\.|%2e){1,2}(?:\/|\?|$)/i.test(u) && !/\.[a-z0-9]{1,10}(?:\?|$)/i.test(u) &&
  !/^\/(?:assets|icons|tests|offline|config|sw|supabase|vercel|readme)(?:[/?]|$)/i.test(u) && (!u.includes('?') || /^\/[^?]*\?source=[a-z0-9-]{1,32}$/.test(u))) ? u : '/?source=push';
self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = { body: event.data && event.data.text() }; }
  if (!data || typeof data !== 'object' || Array.isArray(data)) data = {}; // json null/строка/массив не роняют push
  // Payload серверный, но капим длины: гигантский title/body/tag не должен
  // раздувать уведомление и ломать рендер шторки.
  const cap = (v, n, dflt) => (typeof v === 'string' && v ? v.replace(/[\u0000-\u001f\u007f]/g, ' ').slice(0, n) : dflt);
  // Личные данные запрещены до истории+доверия+Mutual Cipher, а push
  // виден на экране блокировки: контакт/ссылка/телефон в payload
  // сендера не показываем вообще, заменяем нейтральным текстом.
  // Тот же второй рубеж, что contactLikeLite в rp-pass-b: арабские/
  // полноширинные цифры, никуд, иврит-платформы, домен с пробелами и
  // телефон словами раньше проходили в push на экран блокировки.
  const contactLike = (v) => {
    const s = v.toLowerCase().replace(/ё/g, 'е')
      .replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x660))
      .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x6F0))
      .replace(/[\uFF10-\uFF19]/g, (d) => String(d.charCodeAt(0) - 0xFF10))
      .replace(/[\u0591-\u05C7\u200B-\u200F\u202A-\u202E\u2060\uFEFF\u00AD]/g, '');
    if (/@|https?:|www\./.test(s) || s.replace(/[^0-9]/g, '').length >= 7) return true;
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
    icon: '/icons/icon-192.png',
    badge: '/icons/favicon-32.png',
    tag: (typeof data.tag === 'string' && /^[a-z0-9-]{1,32}$/.test(data.tag)) ? data.tag : 'velvet',
    renotify: true,
    timestamp: Date.now(),
    vibrate: [80, 40, 80],
    actions: [{ action: 'open', title: 'Открыть VELVET' }],
    data: { url: safePushUrl(data.url) }
  }).catch(() => {})); // разрешение отозвали между отправкой и доставкой: push не падает ошибкой SW
});

// Подписка истекла/ротировалась на стороне push-сервиса: без переподписки
// уведомления молча умирали до следующего ручного включения колокольчика.
self.addEventListener('pushsubscriptionchange', (event) => {
  const key = event.oldSubscription && event.oldSubscription.options &&
    event.oldSubscription.options.applicationServerKey;
  // Новая подписка бесполезна, пока сервер знает старый endpoint:
  // будим клиентов, pwa.js пересинхронизирует velvet_push_subs.
  // Нет открытого клиента — синхронизация случится при следующем
  // запуске (subscribePush на регистрации при granted).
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
      // Видимая/фокусная вкладка первой: тап по пушу не должен будить
      // забытую фоновую копию города вместо той, где игрок сейчас.
      const client = clients.find((c) => c.focused || c.visibilityState === 'visible') || clients[0];
      if (client && 'focus' in client) {
        let here = '';
        try { const u = new URL(client.url); here = u.pathname; } catch (e) {} // v1.65 ?source=push не перезагружает чат
        // Уже на целевом экране: только фокус. navigate перезагрузил бы
        // город и прервал чат/черновик ради того же самого экрана.
        let targetPath = target; try { targetPath = new URL(target, self.location.origin).pathname; } catch (e) {}
        if (here === targetPath) return client.focus();
        // navigate может упасть (неконтролируемая вкладка) или вернуть
        // не-промис в старых движках: цель не теряем.
        return Promise.resolve(client.navigate(target)).then(() => client.focus())
          .catch(() => self.clients.openWindow(target));
      }
      return self.clients.openWindow(target);
    })
  );
});
