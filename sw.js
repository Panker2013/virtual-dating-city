/* VELVET PWA service worker: offline shell, updates, local + web-push notifications. */
// COORDINATOR (v1.49): bump to 'velvet-v53-max' TOGETHER with APP_VERSION/
// APP_BUILD in index.html at merge — not alone here, or version sync tests and
// the in-app build label diverge. Any sw.js byte change already triggers the
// update check; the bump is what purges v52 runtime assets on activate.
const VERSION = 'velvet-v53-max';
const SHELL = VERSION + '-shell';
const RUNTIME = VERSION + '-runtime'; // версионный: при обновлении старые кэши чистятся полностью
// Лёгкий precache: только оболочка + splash/эмблема первого экрана.
// hero/texture/локации/модели подтянутся lazy в runtime-кэш при первом показе
// (cache-first ниже), а не тормозят установку и обновление у всех игроков.
const PRECACHE = [
  '/index.html', '/offline.html', '/manifest.webmanifest', '/pwa.js', '/rp-pass-b.js',
  '/assets/velvet-splash-bg.webp', '/assets/velvet-emblem-v2.webp', '/assets/velvet-texture.webp',
  '/icons/icon-192.png', '/icons/favicon-32.png', '/icons/favicon-16.png', // favicon: офлайн-страница и push-badge без сети
  // Модели кастомизации: 12 x ~10КБ. Предпросмотр персонажа и карточки
  // жителей мгновенны и офлайн, смена пола/причёски без сети и мерцания.
  '/assets/models/man-short.webp', '/assets/models/man-long.webp', '/assets/models/man-bob.webp',
  '/assets/models/man-curly.webp', '/assets/models/man-mohawk.webp', '/assets/models/man-bald.webp',
  '/assets/models/woman-short.webp', '/assets/models/woman-long.webp', '/assets/models/woman-bob.webp',
  '/assets/models/woman-curly.webp', '/assets/models/woman-mohawk.webp', '/assets/models/woman-bald.webp'
];
const RUNTIME_MAX = 80; // потолок runtime-кэша: старые записи вытесняются первыми
const REVAL_MS = 30 * 60 * 1000; // ассеты ревалидируем не чаще раза в 30 мин на жизнь SW
const lastReval = new Map(); // pathname -> время последней SWR-ревалидации (дедуп скролла)
let runtimePuts = 0; // trim runtime-кэша проверяем не на каждой картинке, а раз в 10 записей
// Матчим ТОЛЬКО свои кэши: caches.match() ищет по всем кэшам, включая
// precache ждущей новой версии — старая страница подтягивала бы новые
// index/pwa.js до активации обновления (смешанная версия в чате).
const matchOwn = async (request, opts) => {
  for (const name of [SHELL, RUNTIME]) {
    const hit = await caches.open(name).then((c) => c.match(request, opts)).catch(() => null);
    if (hit) return hit;
  }
  return null;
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
      .then((cache) => precacheOne(cache, '/index.html')
        // Остальное — best-effort параллельно: один упавший ассет не должен
        // отменять весь SW и оставлять игроков без офлайна/обновлений.
        // Иконки могут ещё не быть задеплоены (порядок деплоя: код раньше
        // icons/) — их 404 здесь пропуск, а не провал установки; runtime
        // подтянет их SWR-ом, как только появятся на домене.
        .then(() => Promise.all(PRECACHE.filter((u) => u !== '/index.html')
          .map((u) => precacheOne(cache, u).catch(() => {})))))
      // БЕЗ skipWaiting на install: обновление ждёт в waiting, пока игрок
      // сам не нажмёт «Обновить сейчас» (SKIP_WAITING ниже) или не закроет
      // все вкладки. Иначе новый SW активировался и чистил кэши прямо
      // посреди чата/встречи, а deferred-reload в pwa.js держал старую
      // страницу поверх уже новых кэшей (смешанные версии ассетов).
      // Первая установка активируется сама: старого контроллера нет.
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    // Авто-чистка: удаляем ВСЕ старые кэши, остаются только текущие shell+runtime.
    purgeOldCaches()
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
  // Аудио не кэшируем: mp3 тяжёлые, стримятся range-запросами и раздували бы кэш.
  if (request.destination === 'audio' || url.pathname.endsWith('.mp3')) return;
  // Range (видео/аудио, Safari): частичный ответ нельзя класть/отдавать из кэша как целый.
  if (request.headers.has('range')) return;

  if (request.mode === 'navigate') {
    // Network-first pages, offline fallback to cached shell.
    // По таймауту запрос обрываем: иначе медленная сеть качает 500КБ оболочки
    // в фоне второй раз поверх уже показанного кэша (трафик+батарея).
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), 1200);
    event.respondWith(
      fetch(request, { signal: ctl.signal })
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
          if (res && !res.ok && (isShellPage || url.pathname==='/offline.html')) {
            const shell = await matchOwn(url.pathname==='/offline.html' ? '/offline.html' : '/index.html');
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
          // Прямой заход на /offline.html офлайн — сама офлайн-страница,
          // а не город; остальные пути — оболочка города (SPA-вход).
          if (url.pathname==='/offline.html') {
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

  // Оболочка (pwa.js/rp-pass-b.js/manifest/offline): network-first, как страницы.
  // SWR отдавал бы старую версию ещё одну загрузку после обновления без бампа
  // версии — изменения PWA должны проявляться сразу; офлайн — из кэша.
  if (['/pwa.js','/rp-pass-b.js','/manifest.webmanifest','/offline.html'].includes(url.pathname)) {
    // Медленная сеть не вешает загрузку скриптов оболочки при живом кэше:
    // 1.5с на сеть, дальше — кэш; кэша нет — повтор без таймаута.
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), 1500);
    event.respondWith(
      fetch(request,{cache:'no-cache',signal:ctl.signal}).then(async (res) => {
        clearTimeout(timer);
        res = unredirect(res);
        if (res && res.status === 200 && typeOkFor(url.pathname, res)) {
          const copy = res.clone();
          event.waitUntil(caches.open(SHELL).then((c) => c.put(url.pathname, copy)).catch(() => {}));
          return res;
        }
        // Ошибка или HTML-заглушка вместо JS/manifest: живой кэш лучше
        // пустого/битого скрипта (иначе PWA/RP молча не загружаются).
        const cached = await matchOwn(url.pathname);
        return cached || res;
      }).catch(async () => {
        clearTimeout(timer);
        const cached = await matchOwn(url.pathname);
        if (cached) return cached;
        try { return await fetch(request,{cache:'no-cache'}); }
        catch (e) { return new Response('', { status: 504 }); }
      })
    );
    return;
  }

  // Cache-first for images/icons/fonts (freshness via VERSION bump + precache reload);
  // stale-while-revalidate for assets.
  const cacheFirst = ['image', 'font'].includes(request.destination) ||
    url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/');
  // Остальной same-origin GET (fetch/данные/чужие скрипты) SW не трогает:
  // браузер идёт в сеть напрямую — без respondWith-оверхеда, без риска
  // закэшировать персонализированный/устаревший ответ в runtime.
  if (!cacheFirst) return;
  event.respondWith(
    matchOwn(request, { ignoreSearch: true }).then((cached) => {
      // Иконки тоже SWR (как assets): заменённая иконка доходит без бампа
      // версии, а не живёт cache-first вечно. Шрифты — cache-first.
      if (cached && cacheFirst && !url.pathname.startsWith('/assets/') && !url.pathname.startsWith('/icons/')) return cached;
      // Модели персонажа — cache-first как шрифты: свежесть через VERSION
      // bump + precache reload, а не SWR-запрос на каждое предпросмотр/карточку.
      if (cached && url.pathname.startsWith('/assets/models/')) return cached;
      // Скролл по карточкам не должен дёргать сеть на каждую картинку:
      // ассет из кэша ревалидируем максимум раз в REVAL_MS (свежий precache
      // при обновлении SW всё равно подтянется cache:'reload' в install).
      if (cached && (url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/'))) {
        const last = lastReval.get(url.pathname) || 0;
        if (Date.now() - last < REVAL_MS) return cached;
        if (lastReval.size > 200) lastReval.clear(); // карта не растёт от чужих путей
        lastReval.set(url.pathname, Date.now());
      }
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
            if(keys.length>RUNTIME_MAX)await Promise.all(keys.slice(0,keys.length-60).map((k)=>c.delete(k)));
          }).catch(() => {});
          try { event.waitUntil(putP); } catch (e) { /* put уже запущен */ }
        }
        // Неудачная ревалидация (в т.ч. иконка ещё не задеплоена, 404) НЕ
        // сбрасывает lastReval: иначе каждый рендер дёргал бы сеть заново
        // вместо одной попытки в REVAL_MS; кэш при этом отдаётся как был.
        if (cached && (!res || !res.ok || !typeOk)) return cached;
        if (!cached && res && (!res.ok || !typeOk) &&
            (request.destination === 'image' || url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/')))
          return imagePlaceholder();
        return res;
      }).catch(() => cached || (request.destination === 'image' || url.pathname.startsWith('/assets/') || url.pathname.startsWith('/icons/')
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
const safePushUrl = (u) => (typeof u === 'string' && u.length <= 200 && u.startsWith('/') &&
  !u.startsWith('//') && !u.includes('\\') && !/[\u0000-\u0020\u007f]/.test(u)) ? u : '/?source=push';
self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = { body: event.data && event.data.text() }; }
  if (!data || typeof data !== 'object' || Array.isArray(data)) data = {}; // json null/строка/массив не роняют push
  // Payload серверный, но капим длины: гигантский title/body/tag не должен
  // раздувать уведомление и ломать рендер шторки.
  const cap = (v, n, dflt) => (typeof v === 'string' && v ? v.slice(0, n) : dflt);
  const title = cap(data.title, 80, 'VELVET');
  event.waitUntil(self.registration.showNotification(title, {
    body: cap(data.body, 240, 'В городе VELVET что-то происходит. Загляните ✦'),
    icon: '/icons/icon-192.png',
    badge: '/icons/favicon-32.png',
    tag: cap(data.tag, 64, 'velvet'),
    renotify: true,
    vibrate: [80, 40, 80],
    data: { url: safePushUrl(data.url) }
  }));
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
        try { const u = new URL(client.url); here = u.pathname + u.search; } catch (e) {}
        // Уже на целевом экране: только фокус. navigate перезагрузил бы
        // город и прервал чат/черновик ради того же самого экрана.
        if (here === target) return client.focus();
        // navigate может упасть (неконтролируемая вкладка): цель не теряем.
        return client.navigate(target).then(() => client.focus())
          .catch(() => self.clients.openWindow(target));
      }
      return self.clients.openWindow(target);
    })
  );
});
