/* VELVET PWA: install prompt (Android/Chrome + iOS guide), notifications, updates.
   Push subscription activates automatically if window.VAPID_PUBLIC_KEY is set
   (e.g. in config.js); without it, local notifications still work fully. */
(function () {
  'use strict';
  var DISMISS_KEY = 'velvet-install-dismissed-at';
  var deferredPrompt = null;
  var registration = null;

  // minimal-ui/WCO — тоже установленное приложение.
  var isStandalone = window.matchMedia('(display-mode: standalone)').matches || window.matchMedia('(display-mode: fullscreen)').matches ||
    window.matchMedia('(display-mode: minimal-ui)').matches ||
    window.matchMedia('(display-mode: window-controls-overlay)').matches ||
    window.navigator.standalone === true;
  var ua = navigator.userAgent || '';
  var isIOS = /iPad|iPhone|iPod/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  var isSafari = /Safari/.test(ua) && !/CriOS|FxiOS|EdgiOS|OPiOS/.test(ua);
  var isIOSInstallable = isIOS && (isSafari || /CriOS|FxiOS|EdgiOS/.test(ua));

  /* ---------- styles ---------- */
  var css = document.createElement('style');
  css.textContent =
    '#velvetInstall{position:fixed;left:calc(12px + env(safe-area-inset-left,0px));right:calc(12px + env(safe-area-inset-right,0px));bottom:calc(var(--navH,59px) + 13px);max-height:max(190px,calc(100dvh - env(safe-area-inset-top,0px) - env(safe-area-inset-bottom,0px) - 132px));overflow-y:auto;z-index:55;' +
    'background:linear-gradient(165deg,rgba(255,244,214,.06),rgba(255,255,255,.01) 45%,rgba(92,23,71,.38)),#17101f;border:1px solid rgba(232,200,122,.55);' +
    'border-radius:24px;padding:16px;box-shadow:0 24px 60px rgba(0,0,0,.65);color:#fff8ea;font-family:Manrope,Inter,system-ui,sans-serif;' +
    'transform:translateY(calc(100% + 120px));visibility:hidden;opacity:0;pointer-events:none;transition:transform .45s cubic-bezier(.2,.9,.25,1),opacity .3s,visibility 0s .45s;max-width:560px;margin:auto}' +
    '#velvetInstall.show{transform:none;visibility:visible;opacity:1;pointer-events:auto;transition:transform .45s cubic-bezier(.2,.9,.25,1),opacity .3s}' +
    '#velvetInstall .row{display:flex;gap:14px;align-items:center}' +
    '#velvetInstall .row>*{flex:none}' +
    '#velvetInstall .row>div{flex:1;min-width:0}' +
    '#velvetInstall img{width:64px;height:64px;aspect-ratio:1/1;object-fit:contain;flex:none;border-radius:16px}' +
    '#velvetInstall b{font-family:Georgia,serif;letter-spacing:.28em;color:#e8c87a}' +
    '#velvetInstall p{margin:4px 0 0;color:#cfc4ae;font-size:14px;line-height:1.45}' +
    '#velvetInstall .btns{display:flex;gap:9px;margin-top:14px;flex-wrap:wrap}' +
    '#velvetInstall button{border-radius:16px;padding:12px 18px;min-height:48px;font-weight:800;font-size:15px;cursor:pointer;border:1px solid rgba(232,200,122,.5);background:rgba(255,255,255,.06);color:#fff8ea}' +
    '#velvetInstall .primary{background:linear-gradient(180deg,#f6e2a8,#dfba68 55%,#b98c34);color:#14101c;border:0;flex:1}' +
    '#velvetInstall .ghost{opacity:.75}' +
    '#velvetIos{position:fixed;inset:0;z-index:56;background:rgba(3,3,7,.82);display:none;align-items:flex-end;justify-content:center}' +
    '#velvetIos.show{display:flex}' +
    '#velvetIos .sheet{background:linear-gradient(165deg,rgba(255,244,214,.06),rgba(92,23,71,.36)),#17101f;border:1px solid rgba(232,200,122,.55);border-bottom:0;' +
    'border-radius:26px 26px 0 0;padding:24px calc(22px + env(safe-area-inset-right,0px)) calc(26px + env(safe-area-inset-bottom,0px)) calc(22px + env(safe-area-inset-left,0px));max-height:max(220px,calc(100dvh - env(safe-area-inset-top,0px) - 12px));overflow-y:auto;max-width:560px;width:100%;color:#fff8ea;font-family:Manrope,Inter,system-ui,sans-serif}' +
    '#velvetIos h3{font-family:Georgia,serif;letter-spacing:.2em;color:#e8c87a;margin:0 0 14px}' +
    '#velvetIos ol{margin:0;padding-left:22px;line-height:1.9;color:#f2e9d4}' +
    '#velvetIos button{width:100%;margin-top:18px;min-height:52px;border:0;border-radius:16px;padding:14px;font-weight:800;font-size:16px;background:linear-gradient(180deg,#f6e2a8,#dfba68 55%,#b98c34);color:#14101c;cursor:pointer}' +
    '@media(max-width:380px){#velvetInstall .btns{display:grid;grid-template-columns:1fr 1fr}#velvetInstall .primary{grid-column:1/-1}#velvetInstall button{width:100%;padding:12px 8px;font-size:14px}}' +
    '.velvetBell{margin-left:10px;border:1px solid rgba(232,200,122,.55);background:rgba(255,255,255,.05);color:#e8c87a;' +
    'border-radius:999px;width:44px;height:44px;min-width:44px;min-height:44px;display:grid;place-items:center;padding:0;font-size:19px;cursor:pointer;flex:none}' +
    '.velvetBell.on{background:linear-gradient(160deg,rgba(122,31,77,.7),rgba(42,14,36,.9));border-color:#e8c87a}' +
    '.velvetBell svg{width:22px;height:22px;fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round}' +
    '#velvetInstall button:focus-visible,#velvetIos button:focus-visible,.velvetBell:focus-visible{outline:2px solid #39e6ff;outline-offset:2px}' +
    '#velvetInstall .btns button{flex:1 1 auto}' +
    '@media(orientation:landscape) and (max-height:500px){#velvetInstall{padding:12px}#velvetInstall img{width:48px;height:48px}#velvetInstall .btns{margin-top:10px}}' +
    '@media(prefers-reduced-motion:reduce){#velvetInstall,#velvetIos .sheet,.velvetBell{transition:none}}';
  document.head.appendChild(css);

  /* Полный экран: реальная высота viewport (URL-бар/клавиатура/поворот) в --vvH. */
  var vvRaf = 0, vvLastH = 0;
  function syncViewportHeight() {
    if (vvRaf) return;
    vvRaf = requestAnimationFrame(function () {
      vvRaf = 0;
      // клавиатура/URL-бар, тело под зум не ужимаем.
      if (window.visualViewport && window.visualViewport.scale > 1.01) return;
      var h = Math.round((window.visualViewport && window.visualViewport.height) || window.innerHeight || 0);
      if (h && h !== vvLastH) { vvLastH = h; document.documentElement.style.setProperty('--vvH', h + 'px');
        if (document.body && document.body.classList.contains('kbOpen')) setTimeout(kbReveal, 60); }
    });
  }
  syncViewportHeight();
  window.addEventListener('resize', syncViewportHeight);
  window.addEventListener('orientationchange', function () { syncViewportHeight(); setTimeout(syncViewportHeight, 300); });
  if (window.visualViewport) { window.visualViewport.addEventListener('resize', syncViewportHeight); window.visualViewport.addEventListener('scroll', syncViewportHeight, { passive: true }); }

  /* Клавиатура на тач-устройствах: body.kbOpen прячет нижнюю навигацию и
     прижимает плеер/тост над клавиатурой (CSS в index.html), иначе на Android
     (interactive-widget=resizes-content) nav сидит прямо над клавиатурой и
     съедает форму, а на iOS поле ввода может остаться под клавиатурой.
     На десктопе с мышью класс не ставится: навигация на месте. */
  var kbTouch = (navigator.maxTouchPoints || 0) > 0 &&
    window.matchMedia && window.matchMedia('(pointer:coarse)').matches;
  function kbEditable(el) {
    if (!el || el.disabled || el.readOnly) return false;
    if (el.isContentEditable) return true;
    return el.tagName === 'TEXTAREA' ||
      (el.tagName === 'INPUT' && !/^(range|checkbox|radio|button|submit|file|color|reset|image|hidden)$/.test(el.type || 'text'));
  }
  function kbReveal() {
    var el = document.activeElement;
    if (!kbEditable(el) || !el.getBoundingClientRect) return;
    var vv = window.visualViewport;
    var vh = (vv && vv.height) || window.innerHeight || 0;
    var top = (vv && vv.offsetTop) || 0;
    var r = el.getBoundingClientRect();
    if (vh && (r.bottom > top + vh - 8 || r.top < top + 64)) el.scrollIntoView({ block: 'nearest' });
  }
  document.addEventListener('focusin', function (e) {
    if (!kbTouch || !kbEditable(e.target)) return;
    document.body.classList.add('kbOpen');
    setTimeout(kbReveal, 280); // после анимации клавиатуры
  });
  document.addEventListener('focusout', function () {
    if (!kbTouch) return; // kbOpen ставится только на тач: десктопный focusout не плодит таймеры
    setTimeout(function () {
      if (!kbEditable(document.activeElement)) document.body.classList.remove('kbOpen');
    }, 60);
  });

  /* ---------- install banner ---------- */
  var banner = document.createElement('div');
  banner.id = 'velvetInstall';
  banner.setAttribute('role', 'dialog');
  banner.setAttribute('aria-label', 'Установить приложение VELVET');banner.setAttribute('aria-hidden','true');banner.inert=true;
  banner.innerHTML =
    '<div class="row"><img src="/icons/icon-192.png" alt="" width="192" height="192" decoding="async" fetchpriority="low" onerror="this.onerror=null;this.src=\'/assets/velvet-emblem-v2.webp\'">' +
    '<div><b>VELVET</b><p>Установите приложение: город, история и уведомления — прямо с домашнего экрана, работает и офлайн.</p></div></div>' +
    '<div class="btns"><button class="primary" id="velvetInstallBtn">Установить приложение</button>' +
    '<button id="velvetNotifyBtn">Включить уведомления</button>' +
    '<button class="ghost" id="velvetLaterBtn">Позже</button></div>';
  document.body.appendChild(banner);

  var iosSheet = document.createElement('div');
  iosSheet.id = 'velvetIos';
  iosSheet.setAttribute('role', 'dialog');
  iosSheet.setAttribute('aria-modal', 'true');
  iosSheet.setAttribute('aria-label', 'Как установить VELVET на iPhone');
  iosSheet.setAttribute('aria-hidden', 'true'); iosSheet.inert = true;
  iosSheet.innerHTML =
    '<div class="sheet"><h3>VELVET НА IPHONE</h3><ol>' +
    '<li>Нажмите кнопку <b>«Поделиться»</b> в браузере (квадрат со стрелкой ↑).</li>' +
    '<li>Прокрутите вниз и выберите <b>«На экран „Домой“»</b>.</li>' +
    '<li>Нажмите <b>«Добавить»</b> — иконка VELVET появится на домашнем экране.</li>' +
    '<li>Откройте VELVET с иконки и включите уведомления колокольчиком вверху.</li></ol>' +
    '<button id="velvetIosClose">Понятно</button></div>';
  document.body.appendChild(iosSheet);

  function dismissedRecently() {
    try {
      var t = +localStorage.getItem(DISMISS_KEY) || 0;
      return t > 0 && t <= Date.now() && Date.now() - t < 7 * 24 * 3600 * 1000; // дата из будущего не прячет баннер навсегда
    } catch (e) { return false; }
  }
  var bannerTries = 0;
  var bannerTimer = 0; // одна цепочка ретраев: beforeinstallprompt+MO+iOS плодили параллельные таймеры
  function showBanner() {
    if (bannerTimer) return;
    if (isStandalone || dismissedRecently()) return;
    if (!deferredPrompt && !isIOSInstallable) return;
    if (!document.body.classList.contains('hasProfile')) {
      if (bannerTries++ < 60) bannerTimer = setTimeout(function () { bannerTimer = 0; showBanner(); }, 5000);
      return;
    }
    bannerTimer = setTimeout(function () { bannerTimer = 0;
      if (updateMode || dismissedRecently() || isStandalone) return;
      // Не поверх модалки/клавиатуры (Tab-порядок).
      if (document.body.classList.contains('hasProfile') &&
          !document.body.classList.contains('velvetModalOpen') &&
          !document.body.classList.contains('kbOpen') &&
          !(window.velvetUpdateBusy && window.velvetUpdateBusy())) (banner.classList.add('show'),banner.removeAttribute('aria-hidden'),banner.inert=false,document.body.classList.add('hasInstall'),document.documentElement.style.setProperty('--installH',banner.offsetHeight+'px'));
      else if (bannerTries++ < 60) bannerTimer = setTimeout(function () { bannerTimer = 0; showBanner(); }, 5000);
    }, 2800);
  }
  var iosReturnFocus = null;
  var syncInstallH = function(){ if(document.body.classList.contains('hasInstall') && banner.classList.contains('show')) document.documentElement.style.setProperty('--installH', banner.offsetHeight + 'px'); };
  window.addEventListener('resize', syncInstallH); window.addEventListener('orientationchange', function(){ setTimeout(syncInstallH, 60); }); // v1.77 тост не перекрывает баннер после поворота
  function showIosSheet() {
    iosReturnFocus = document.activeElement;
    iosSheet.classList.add('show'); iosSheet.removeAttribute('aria-hidden'); iosSheet.inert = false;
    document.querySelectorAll('header,main.wrap,.velvetNav,#velvetToast').forEach(function(el){ if(!iosSheet.contains(el)) el.inert = true; }); // v1.77 SR не уходит под шит
    var c = document.getElementById('velvetIosClose'); if (c) c.focus();
  }
  function hideIosSheet() {
    iosSheet.classList.remove('show'); iosSheet.setAttribute('aria-hidden', 'true'); iosSheet.inert = true;
    document.querySelectorAll('header,main.wrap,.velvetNav,#velvetToast').forEach(function(el){ el.inert = false; });
    if (iosReturnFocus && iosReturnFocus.focus) iosReturnFocus.focus();
    iosReturnFocus = null;
  }
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape') {
      if (iosSheet.classList.contains('show')) hideIosSheet();
      else if (!updateMode && banner.classList.contains('show')) hideBanner(false);
      else if (updateMode && banner.classList.contains('show') && window.velvetSnoozeUpdateBanner) window.velvetSnoozeUpdateBanner();
    }
    // aria-modal: Tab не уводит фокус под шит.
    if (e.key === 'Tab' && iosSheet.classList.contains('show')) {
      var c = document.getElementById('velvetIosClose');
      if (c) { e.preventDefault(); c.focus(); } // v1.65 Shift+Tab с кнопки не уходит под шит
    }
  });
  function resetBannerMode() {
    if (!updateMode) return;
    updateMode = false;
    var p = banner.querySelector('p');
    if (p) p.textContent = 'Установите приложение: город, история и уведомления — прямо с домашнего экрана, работает и офлайн.';
    var btn = document.getElementById('velvetInstallBtn');
    if (btn) { btn.textContent = 'Установить приложение'; btn.onclick = null; }
    var notifyBtn = document.getElementById('velvetNotifyBtn');
    if (notifyBtn) notifyBtn.style.display = '';
    banner.setAttribute('aria-label', 'Установить приложение VELVET'); // v1.69 SR не называет install-баннер обновлением
    banner.removeAttribute('aria-live');
  }
  function hideBanner(remember) { document.body.classList.remove('hasInstall');
    banner.classList.remove('show');banner.setAttribute('aria-hidden','true');banner.inert=true;
    if (remember) { try { localStorage.setItem(DISMISS_KEY, String(Date.now())); } catch (e) {} }
  }

  window.addEventListener('beforeinstallprompt', function (e) {
    e.preventDefault();
    deferredPrompt = e;
    bannerTries = 0; // промпт мог прийти после исчерпания ретраев ожидания профиля
    showBanner();
  });
  window.addEventListener('appinstalled', function () {
    deferredPrompt = null;
    isStandalone = true;
    // Только что установленное приложение: persistent storage сразу,
    // а не со следующего запуска из standalone (кэш оболочки не снесут).
    if (navigator.storage && navigator.storage.persist) {
      try { var _ip = navigator.storage.persist(); if (_ip && _ip.catch) _ip.catch(function () {}); } catch (e) {}
    }
    hideIosSheet();
    hideBanner(true);
    notify('VELVET установлен ✦', 'Город теперь на вашем домашнем экране. История ждёт.');
  });
  if (isIOSInstallable) showBanner();
  if (window.MutationObserver) {
    var profileSeen = false;
    var profileMo = new MutationObserver(function () {
      var cl = document.body.classList;
      if (!profileSeen && !isStandalone && cl.contains('hasProfile')) {
        profileSeen = true; bannerTries = 0; showBanner(); // анкета дольше ретраев
      }
      if (banner.classList.contains('show'))
        banner.inert = cl.contains('velvetModalOpen') || cl.contains('kbOpen');
    });
    profileMo.observe(document.body, { attributes: true, attributeFilter: ['class'] });
  }
  ['standalone', 'fullscreen', 'minimal-ui', 'window-controls-overlay'].forEach(function (mode) {
    var mq = window.matchMedia('(display-mode: ' + mode + ')');
    var onMode = function () { if (mq.matches) { isStandalone = true; if (!updateMode) hideBanner(false); } };
    if (mq.addEventListener) mq.addEventListener('change', onMode);
    else if (mq.addListener) mq.addListener(onMode);
  });

  document.getElementById('velvetLaterBtn').addEventListener('click', function () {
    // В update-режиме «Позже» — не отказ от установки: 7-дневный dismiss-ключ
    // прятал install-баннер и терял само обновление до следующего запуска.
    if (updateMode && window.velvetSnoozeUpdateBanner) window.velvetSnoozeUpdateBanner(); else if (!updateMode) hideBanner(true);
  });
  document.getElementById('velvetIosClose').addEventListener('click', function () {
    hideIosSheet(); hideBanner(true);
  });
  iosSheet.addEventListener('click', function (e) { if (e.target === iosSheet) hideIosSheet(); });

  var updateMode = false; // баннер переиспользован под обновление: install-клик не должен срабатывать вторым
  document.getElementById('velvetInstallBtn').addEventListener('click', function () {
    if (updateMode) return;
    if (deferredPrompt) {
      var p = deferredPrompt; deferredPrompt = null;
      try {
        p.prompt();
        Promise.resolve(p.userChoice).then(function () { hideBanner(true); }).catch(function () { hideBanner(true); });
      } catch (e) { hideBanner(true); }
    } else if (isIOS) {
      showIosSheet();
    }
  });

  /* ---------- notifications ---------- */
  function notify(title, body, tag) {
    if (!('Notification' in window) || Notification.permission !== 'granted') return;
    title = String(title || 'VELVET').slice(0, 80); body = String(body || '').slice(0, 240);
    // Уведомление видно на экране блокировки, а личные данные закрыты
    // до истории+доверия+Mutual Cipher: контакт/ссылка/телефон в тексте
    // заменяем нейтральным, даже если вызывающий код ошибся.
    // Тот же рубеж, что в sw.js push и contactLikeLite: юникод-цифры,
    // иврит-платформы, домен с пробелами и телефон словами не проходят.
    var contactLike = function (v) {
      var s = v.toLowerCase().replace(/ё/g, 'е')
        .replace(/[\u0660-\u0669]/g, function (d) { return String(d.charCodeAt(0) - 0x660); })
        .replace(/[\u06F0-\u06F9]/g, function (d) { return String(d.charCodeAt(0) - 0x6F0); })
        .replace(/[\uFF10-\uFF19]/g, function (d) { return String(d.charCodeAt(0) - 0xFF10); })
        .replace(/[\u0591-\u05C7\u200B-\u200F\u202A-\u202E\u2060\uFEFF\u00AD]/g, '');
      if (/@|https?:|www\./.test(s) || s.replace(/[^0-9]/g, '').length >= 7) return true;
      if (/\b[a-z0-9-]+\s*(\.|dot|точка)\s*(com|net|org|io|me|co|il|ru)\b/.test(s)) return true;
      var digitWords = s.split(/[^a-zа-я\u0590-\u05ff]+/).filter(function (w) {
        return /^(ноль|один|одна|два|две|три|четыре|пять|шесть|семь|восемь|девять|zero|oh|one|two|three|four|five|six|seven|eight|nine|אפס|אחת|אחד|שתיים|שניים|שלוש|שלושה|ארבע|ארבעה|חמש|חמישה|שש|שישה|שבע|שבעה|שמונה|תשע|תשעה|עשר|עשרה)$/.test(w);
      }).length;
      if (digitWords >= 5) return true;
      return /instagram|telegram|whatsapp|facebook|tiktok|discord|gmail|snapchat|viber|skype|телеграм|телеге|инстаграм|инсте|ватсап|вотсап|дискорд|снапчат|вайбер|скайп|фейсбук|тикток|טלגרם|אינסטגרם|וואטסאפ|פייסבוק|טיקטוק|דיסקורד/
        .test(s.replace(/[^a-zа-я0-9\u0590-\u05ff]/g, ''));
    };
    if (contactLike(title)) title = 'VELVET';
    if (contactLike(body)) body = 'В городе VELVET что-то происходит. Загляните ✦';
    // Отдельный tag на тип события: обновление не затирало уведомление о сообщении и наоборот.
    tag = (typeof tag === 'string' && /^[a-z0-9-]{1,32}$/.test(tag)) ? 'velvet-' + tag : 'velvet';
    var opts = { body: body, icon: '/icons/icon-192.png', badge: '/icons/favicon-32.png', tag: tag, renotify: true, vibrate: [80, 40, 80], lang: 'ru', dir: 'ltr' };
    if (registration && registration.showNotification) { var _np = registration.showNotification(title, opts); if (_np && _np.catch) _np.catch(function () {}); }
    else if ('serviceWorker' in navigator && navigator.serviceWorker.ready) {
      // Регистрация ещё не разрешилась: new Notification на Android
      // бросает и уведомление терялось — ждём готовый SW.
      var shown = false;
      navigator.serviceWorker.ready.then(function (reg) {
        shown = true;
        return reg.showNotification(title, opts);
      }).catch(function () {});
      // Регистрация упала: ready не разрешится никогда — десктопный
      // fallback через конструктор через 2с, а не потерянное уведомление.
      setTimeout(function () {
        if (!shown && !registration) { try { new Notification(title, opts); } catch (e) {} }
      }, 2000);
    }
    else { try { new Notification(title, opts); } catch (e) {} }
  }
  window.velvetNotify = notify;

  function urlBase64ToUint8Array(base64) {
    var padding = '='.repeat((4 - base64.length % 4) % 4);
    var raw = atob((base64 + padding).replace(/-/g, '+').replace(/_/g, '/'));
    var out = new Uint8Array(raw.length);
    for (var i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
    return out;
  }
  var pushSubInFlight = false;
  var pushSyncedSig = '';
  var pushSyncTries = 0;
  // Подписка без серверной строки бесполезна: сендеру нужен endpoint+ключи
  // в velvet_push_subs (RLS: только своя строка, anon закрыт). Таблица —
  // заготовка supabase.sql: пока SQL не применён, upsert молча падает и
  // повторится при следующем запуске/ротации, игра не ломается.
  // Ключи в localStorage не кладём (capability URL + ключи шифрования).
  function syncPushSub(sub) {
    try {
      if (!sub || !window.SUPABASE_URL || !window.SUPABASE_ANON_KEY) return;
      // Authorization уходит только на настоящий Supabase-хост: битый/
      // подменённый SUPABASE_URL в config не должен увести токен сессии
      // и endpoint подписки на чужой origin.
      if (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(window.SUPABASE_URL)) return;
      var u = (typeof authUser === 'function') ? authUser() : null;
      if (!u || typeof u.id !== 'string') {
        // Сессия ещё восстанавливается на старте: пара повторов, не вечный таймер.
        if (pushSyncTries++ < 3) setTimeout(function () { syncPushSub(sub); }, 15000);
        return;
      }
      var j = (typeof sub.toJSON === 'function') ? sub.toJSON() : null;
      var keys = (j && j.keys) || {};
      if (!j || typeof j.endpoint !== 'string' || j.endpoint.length > 600 ||
          !/^https:\/\/(fcm\.googleapis\.com|[a-z0-9-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com)\//.test(j.endpoint) ||
          !/^[A-Za-z0-9_-]{80,100}$/.test(keys.p256dh || '') ||
          !/^[A-Za-z0-9_-]{20,32}$/.test(keys.auth || '')) return;
      var sig = u.id + '|' + j.endpoint + '|' + keys.p256dh;
      // БЕЗ дедупа по sig: выход из аккаунта удаляет строку velvet_push_subs
      // на сервере, а повторный вход в той же сессии с тем же endpoint
      // раньше пропускался как «уже синхронизировано» — push умирал молча.
      // Upsert редкий (старт/колокольчик/ротация), не горячий путь.
      var headers = (typeof authHeaders === 'function')
        ? authHeaders({ 'Content-Type': 'application/json', Prefer: 'resolution=merge-duplicates,return=minimal' })
        : null;
      if (!headers) return;
      fetch(window.SUPABASE_URL + '/rest/v1/velvet_push_subs?on_conflict=user_id,endpoint', {
        method: 'POST', headers: headers,
        body: JSON.stringify({ user_id: u.id, endpoint: j.endpoint, p256dh: keys.p256dh, auth: keys.auth })
      }).then(function (r) { if (r && r.ok) pushSyncedSig = sig; }).catch(function () {});
    } catch (e) {}
  }
  function subscribePush() {
    if (pushSubInFlight) return; // bell+permissions.onchange+старт гоняли unsubscribe/subscribe параллельно
    try { localStorage.removeItem('velvet-push-sub'); } catch (e) {}
    if (!registration || !('PushManager' in window) || !window.VAPID_PUBLIC_KEY) return;
    if (typeof window.VAPID_PUBLIC_KEY !== 'string' || !/^[A-Za-z0-9_-]{80,120}$/.test(window.VAPID_PUBLIC_KEY)) return;
    var wantKey; try { wantKey = urlBase64ToUint8Array(window.VAPID_PUBLIC_KEY); } catch (e) { return; } if (!wantKey.length) return;
    pushSyncTries = 0; // явная подписка — свежее окно повторов синка, не исчерпанное на старте
    pushSubInFlight = true;
    registration.pushManager.getSubscription().then(function (sub) {
      if (sub) {
        var cur = sub.options && sub.options.applicationServerKey;
        var curBytes = cur ? new Uint8Array(cur) : null;
        var same = !!curBytes && curBytes.length === wantKey.length &&
          curBytes.every(function (b, i) { return b === wantKey[i]; });
        if (same) return sub;
        return sub.unsubscribe().then(function () {
          return registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: wantKey });
        });
      }
      return registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: wantKey
      });
    }).then(function (sub) { syncPushSub(sub); })
      .catch(function () {}).then(function () { pushSubInFlight = false; });
  }

  function requestNotifications() {
    if (!('Notification' in window)) {
      (window.velvetToast||alert)(isIOS
        ? 'На iPhone уведомления работают в установленном приложении: добавьте VELVET на экран «Домой» и откройте с иконки.'
        : 'Этот браузер не поддерживает уведомления.');
      return;
    }
    if (Notification.permission === 'granted') {
      subscribePush();
      notify('Уведомления VELVET включены ✦', 'Сообщим о новых главах истории, сообщениях и событиях города.');
      return;
    }
    // читается как поломка. Честно ведём в настройки.
    if (Notification.permission === 'denied') {
      (window.velvetToast||alert)(isIOS
        ? 'Уведомления VELVET запрещены. Включите их: Настройки iPhone → Уведомления → VELVET → «Допуск уведомлений».'
        : 'Уведомления VELVET запрещены в настройках браузера. Разрешите уведомления для этого сайта в настройках сайта (значок замка/настроек в адресной строке) и нажмите колокольчик снова.');
      return;
    }
    var doneOnce = false;
    var done = function (perm) {
      if (doneOnce) return; doneOnce = true;
      updateBell();
      if (perm === 'granted') {
        subscribePush();
        notify('Уведомления VELVET включены ✦', 'Сообщим о новых главах истории, сообщениях и событиях города.');
      }
    };
    try {
      var req = Notification.requestPermission(done); // старый Safari: только callback, без промиса
      if (req && req.then) req.then(done).catch(function () { updateBell(); });
    } catch (e) { updateBell(); }
  }
  document.getElementById('velvetNotifyBtn').addEventListener('click', requestNotifications);

  /* Bell in header */
  var bell = document.createElement('button');
  bell.className = 'velvetBell';
  bell.type = 'button';
  bell.setAttribute('aria-label', 'Уведомления VELVET');
  bell.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 16.5v-5a6 6 0 0 1 12 0v5l1.6 3H4.4zM10 21a2.2 2.2 0 0 0 4 0"/></svg>';
  bell.dataset.svg = '1';
  bell.addEventListener('click', requestNotifications);
  function updateBell() {
    var on = 'Notification' in window && Notification.permission === 'granted';
    bell.classList.toggle('on', on);
    bell.removeAttribute('aria-pressed'); bell.setAttribute('aria-label', on ? 'Уведомления VELVET включены' : 'Уведомления VELVET'); // v1.67 колокольчик не тоггл
    var denied = 'Notification' in window && Notification.permission === 'denied';
    bell.title = on ? 'Уведомления включены' : denied ? 'Уведомления запрещены — нажмите, подскажем, как включить' : 'Включить уведомления';
  }
  var header = document.querySelector('header');
  if (header) header.appendChild(bell);
  updateBell();
  // Разрешение поменяли в настройках: bell не врёт.
  if (navigator.permissions && navigator.permissions.query) {
    try {
      navigator.permissions.query({ name: 'notifications' }).then(function (st) {
        st.onchange = function () {
          updateBell();
          if (st.state === 'granted') subscribePush();
        };
      }).catch(function () {});
    } catch (e) { /* Safari: query notifications может бросить синхронно */ }
  }

  /* ---------- service worker + update prompt ---------- */
  if ('serviceWorker' in navigator) {
    var hadController = !!navigator.serviceWorker.controller;
    var sawWaitingWorker = false; // waiting видели: controllerchange = применённое обновление, не первая установка
    var autoReloaded = false;
    var updateReloadTimer = 0;
    function applyUpdateReload() {
      if (autoReloaded) return;
      if (!document.hidden && window.velvetUpdateBusy && window.velvetUpdateBusy()) {
        if (!updateReloadTimer) updateReloadTimer = setInterval(applyUpdateReload, 4000);
        return;
      }
      if (updateReloadTimer) { clearInterval(updateReloadTimer); updateReloadTimer = 0; }
      try {
        var last = +sessionStorage.getItem('velvet-auto-update-reload-at') || 0;
        if (Date.now() - last < 15000) { // защита от лупа: не теряем обновление, повторяем после окна
          if (!updateReloadTimer) updateReloadTimer = setInterval(applyUpdateReload, 4000);
          return;
        }
        sessionStorage.setItem('velvet-auto-update-reload-at', String(Date.now()));
      } catch (e) {}
      autoReloaded = true;
      try { if (window.velvetSaveUpdateRestore) window.velvetSaveUpdateRestore(); } catch (e) {}
      location.reload();
    }
    navigator.serviceWorker.addEventListener('controllerchange', function () {
      // Страница без контроллера (hard-reload bypass) + waiting: применение
      // обновления давало controllerchange, который глотался как первая
      // установка, и игрок оставался на старой версии.
      if (!hadController && sawWaitingWorker) { hadController = true; applyUpdateReload(); return; }
      if (!hadController) { hadController = true; return; }
      if (autoReloaded) return;
      applyUpdateReload();
    });
    document.addEventListener('visibilitychange', function () {
      if (document.hidden && updateReloadTimer) applyUpdateReload();
    });
    navigator.serviceWorker.addEventListener('message', function (e) {
      var d = e.data || {};
      // Push-подписка ротировалась на стороне push-сервиса: новый
      // endpoint должен уехать на сервер, иначе уведомления умрут молча.
      if (d.type === 'VELVET_PUSH_CHANGED') { pushSyncedSig = ''; subscribePush(); return; }
      if ((d.type !== 'VELVET_SW_ACTIVATED' && d.type !== 'VELVET_SW_VERSION') || !d.version || !('caches' in window)) return;
      // обновление до активации (installing ещё не waiting).
      // Регистрация ещё не разрешилась: состояние waiting/installing
      // неизвестно, чистку откладываем — её добьют PURGE_CACHES и
      // GET_VERSION сразу после регистрации, precache обновления цел.
      if (!registration) return;
      if (registration && registration.waiting) return;
      if (registration && registration.installing) return;
      var keep = [d.version + '-shell', d.version + '-runtime', 'velvet-assets-v1']; // v1.65 стабильные картинки не сносим
      // Ответ GET_VERSION мог прийти от старого контроллера уже после
      // установки новой версии: кэши сборки новее названной не трогаем.
      var buildOf = function (name) { var m = /^velvet-v(\d+)(?:-|$)/.exec(name); return m ? +m[1] : null; };
      var ownBuild = buildOf(d.version);
      caches.keys().then(function (keys) {
        return Promise.all(keys.filter(function (k) {
          if (k.indexOf('velvet-') !== 0 || keep.indexOf(k) >= 0) return false;
          var b = buildOf(k);
          return b !== null && ownBuild !== null && b < ownBuild; // неизвестные velvet-* не трогаем
        }).map(function (k) { return caches.delete(k).catch(function () {}); }));
      }).catch(function () {});
    });
    // pwa.js подключён с defer (DOM уже распарсен): регистрируем SW сразу,
    // а не по window load — load ждёт все картинки и откладывал проверку
    // обновления/precache на медленной сети. Регистрация рендер не блокирует.
    // Fallback, если модалки обновления из index.html нет: баннер с кнопкой.
    // В busy-момент не теряем обновление, а повторяем показ позже.
    var updateSnoozeTimer = 0;
    function snoozeUpdateBanner() {
      hideBanner(false); resetBannerMode(); // v1.65 install-баннер не наследует update-текст
      if (updateSnoozeTimer) return;
      updateSnoozeTimer = setTimeout(function () {
        updateSnoozeTimer = 0;
        if (registration && registration.waiting) showUpdateFallback(registration.waiting);
      }, 10 * 60 * 1000);
    }
    window.velvetSnoozeUpdateBanner = snoozeUpdateBanner;
    var updateFallbackRetry = 0; // одна цепочка повторов: busy-клик + snooze + updatefound плодили параллельные таймеры
    function showUpdateFallback(worker) {
      sawWaitingWorker = true;
      if (window.velvetUpdateBusy && window.velvetUpdateBusy()) {
        if (!updateFallbackRetry) updateFallbackRetry = setTimeout(function () {
          updateFallbackRetry = 0;
          if (registration && registration.waiting === worker) showUpdateFallback(worker);
        }, 30000);
        return;
      }
      var p = banner.querySelector('p');
      if (p) p.textContent = 'Вышло обновление VELVET. Нажмите «Обновить VELVET», чтобы обновить город.';
      var btn = document.getElementById('velvetInstallBtn');
      btn.textContent = 'Обновить VELVET';
      var notifyBtn = document.getElementById('velvetNotifyBtn');
      if (notifyBtn) notifyBtn.style.display = 'none'; // в update-баннере уведомления — лишний шум/тап
      // Без мгновенного reload: он гонялся с активацией и мог
      // перезагрузить старую версию. Reload — по controllerchange,
      // таймер только страховка, если событие потерялось.
      updateMode = true; banner.setAttribute('aria-label', 'Обновление VELVET'); banner.setAttribute('aria-live', 'polite'); // v1.67 SR не врёт про установку
      var applying = false;
      btn.onclick = function () {
        if (applying) return; // двойной тап не шлёт SKIP_WAITING/reload дважды
        // Баннер мог висеть, пока игрок зашёл в чат/встречу:
        // обновление не прерывает их (конфликт deferred update).
        if (window.velvetUpdateBusy && window.velvetUpdateBusy()) { hideBanner(false); if (!updateFallbackRetry) updateFallbackRetry = setTimeout(function () { updateFallbackRetry = 0; if (registration && registration.waiting === worker) showUpdateFallback(worker); }, 30000); return; }
        applying = true;
        hideBanner(false);
        try { if (window.velvetSaveUpdateRestore) window.velvetSaveUpdateRestore(); } catch (e) {}
        worker.postMessage({ type: 'SKIP_WAITING' });
        setTimeout(function () {
          if (!(window.velvetUpdateBusy && window.velvetUpdateBusy())) location.reload();
        }, 2500);
      };
      (banner.classList.add('show'),banner.removeAttribute('aria-hidden'),banner.inert=false,document.body.classList.add('hasInstall'),document.documentElement.style.setProperty('--installH',banner.offsetHeight+'px'));
    }
    var announcedWaiting = null; // один waiting-воркер объявляем один раз (updatefound + reg.update гоняются)
    (function () {
      navigator.serviceWorker.register('/sw.js', { scope: '/', updateViaCache: 'none' }).then(function (reg) {
        registration = reg;
        window.velvetSWRegistration = reg;
        // Проверка версии при каждом запуске. Дальше — только когда update
        // осел: чистка старых кэшей при ждущей версии снесла бы её precache,
        // а авто-SKIP_WAITING активировал бы её и чистил кэши посреди
        // чата/встречи, ломая deferred update.
        reg.update().catch(function () {}).then(function () {
          if (reg.waiting) {
            sawWaitingWorker = true;
            window.velvetWaitingWorker = reg.waiting;
            if (announcedWaiting !== reg.waiting) {
              announcedWaiting = reg.waiting;
              if (window.velvetShowUpdate) window.velvetShowUpdate({ ready: true });
              else showUpdateFallback(reg.waiting);
            }
          } else if (navigator.serviceWorker.controller) {
            // Добить старые кэши при каждом запуске (см. PURGE_CACHES в sw.js).
            try { navigator.serviceWorker.controller.postMessage({ type: 'PURGE_CACHES' }); } catch (e) {}
            // Ответ VELVET_SW_VERSION запускает клиентскую чистку старых
            // velvet-* кэшей при каждом запуске, не только после активации.
            try { navigator.serviceWorker.controller.postMessage({ type: 'GET_VERSION' }); } catch (e) {}
          }
        });
        var lastUpdateCheck = Date.now(); var updateBackoffUntil = 0; // v1.71 backoff после failed install
        function checkUpdate(force) {
          // force (online/bfcache) обходит 5-мин троттл, но не чаще раза
          // в 30с: флапающая сеть не дёргает reg.update() по кругу.
          if (document.hidden || Date.now() < updateBackoffUntil || Date.now() - lastUpdateCheck < (force ? 30000 : 5 * 60 * 1000)) return;
          lastUpdateCheck = Date.now();
          reg.update().catch(function () {}).then(function () {
            // Долгая standalone-сессия: авто-чистка старых кэшей не только
            // на запуске. При ждущей/устанавливающейся версии не чистим —
            // её precache для старого SW выглядит чужим (см. sw.js).
            if (!reg.waiting && !reg.installing && navigator.serviceWorker.controller) {
              try { navigator.serviceWorker.controller.postMessage({ type: 'PURGE_CACHES' }); } catch (e) {}
            }
          });
        }
        setInterval(checkUpdate, 5 * 60 * 1000);
        document.addEventListener('visibilitychange', function () { checkUpdate(false); });
        window.addEventListener('focus', function () { checkUpdate(false); });
        // online — форсим: троттл 5 мин пропускал именно момент возврата
        // сети, и обновление ждало следующего интервала/фокуса.
        window.addEventListener('online', function () { checkUpdate(true); });
        // Возврат из bfcache: страница заморожена со старой версией/высотой.
        window.addEventListener('pageshow', function (e) {
          if (e.persisted) { syncViewportHeight(); updateBell(); checkUpdate(true); }
        });
        if ('Notification' in window && Notification.permission === 'granted') subscribePush();
        // Установленное приложение: просим persistent storage, чтобы браузер
        // под давлением места не снёс shell-кэш и данные города (офлайн и
        // быстрый старт живут именно в нём). Отказ/нет API — молча дальше.
        if (isStandalone && navigator.storage && navigator.storage.persist) {
          try { var _pp = navigator.storage.persist(); if (_pp && _pp.catch) _pp.catch(function () {}); } catch (e) {}
        }
        // Hero/salon/splash/texture/модели намеренно вне precache (лёгкая
        // установка и обновление), но после авто-чистки runtime первый
        // офлайн-экран встречал SVG-заглушку, а предпросмотр персонажа
        // мерцал без сети. Догреваем в runtime на idle: не блокирует старт,
        // не жрёт трафик на saveData/2G, SW сам положит в кэш и не дёрнет
        // сеть повторно внутри окна ревалидации.
        (function warmRuntime() {
         var warmTries = 0;
         var startWarm = function () {
          if (!document.body.classList.contains('hasProfile')) { if (++warmTries > 40) return; setTimeout(startWarm, document.hidden ? 60000 : 15000); return; } // v1.77 гостю на экране входа догрев не нужен, ночью таймер не вечный
          var conn = navigator.connection || {};
          if (!navigator.onLine || conn.saveData || /^(slow-)?2g$/.test(conn.effectiveType || '')) return;
          // Порциями по 3 с низким приоритетом: 20 параллельных fetch
          // на idle конкурировали с первым взаимодействием и друг с
          // другом; между порциями снова ждём idle и проверяем сеть/фон.
          var warmQueue = ['/assets/velvet-hero.webp', '/assets/velvet-salon.webp',
             '/assets/velvet-texture.webp',
             '/assets/velvet-boutique.webp', '/assets/velvet-gifts.webp',
             '/assets/velvet-accessories.webp', '/assets/velvet-gt-night.webp']
; // v1.66 догрев только ядра первого экрана: локации/модели кэшируются по первому показу, не ~1МБ всем на idle
          // 3G: только ядро первого экрана.
          if ((conn.effectiveType || '') === '3g') warmQueue = warmQueue.slice(0, 4); // v1.67 3G только ядро
          var warm = function () {
            // Waiting-обновление: догрев снесёт purge.
            if (registration && registration.waiting) { warmQueue.length = 0; return; }
            if (!navigator.onLine || conn.saveData || /^(slow-)?2g$/.test(conn.effectiveType || '')) return;
            // Фон на момент idle: ждём возвращения, догрев не теряется.
            if (document.hidden) { setTimeout(warm, 5000); return; }
            var batch = warmQueue.splice(0, 3);
            if (!batch.length) return;
            Promise.all(batch.map(function (u) {
              return fetch(u, { priority: 'low' }).then(function (r) {
                if (r && r.arrayBuffer) return r.arrayBuffer().catch(function () {}); // v1.71 дочитываем: cancel обрывал SW cache.put
              }).catch(function () {});
            })).then(function () {
              if (!warmQueue.length) return;
              if (window.requestIdleCallback) requestIdleCallback(warm, { timeout: 8000 });
              else setTimeout(warm, 1500);
            });
          };
          if (window.requestIdleCallback) requestIdleCallback(warm, { timeout: 8000 });
          else setTimeout(warm, 4000);
         };
         // Runtime уже догрет: повторный догрев на каждом запуске дёргал
         // сеть (память ревалидации SW сбрасывается при его рестарте).
         // После обновления purge сносит runtime — догрев снова нужен.
         if (!('caches' in window)) { startWarm(); return; }
         caches.keys().then(function (names) {
           var runtimes = names.filter(function (n) { return n === 'velvet-assets-v1' || /^velvet-v\d+.*-runtime$/.test(n); });
           if (!runtimes.length) { startWarm(); return; }
           // Только runtime самой новой сборки: старый ещё не снесён purge-ом
           // на момент проверки, и его записи маскировали пустой новый
           // runtime — после чистки первый офлайн встречал заглушки.
           var newest = runtimes.indexOf('velvet-assets-v1') >= 0 ? 'velvet-assets-v1' : runtimes.reduce(function (best, n) {
             var b = +(/^velvet-v(\d+)/.exec(n) || [])[1] || 0;
             return b > best.b ? { n: n, b: b } : best;
           }, { n: runtimes[0], b: -1 }).n;
           return caches.open(newest).then(function (c) { return c.keys(); })
             .then(function (ks) { var have = {}; ks.forEach(function (r) { try { have[new URL(r.url).pathname] = 1; } catch (e) {} }); var need = ['/assets/velvet-hero.webp','/assets/velvet-salon.webp','/assets/velvet-texture.webp','/assets/velvet-boutique.webp','/assets/velvet-gifts.webp','/assets/velvet-accessories.webp','/assets/velvet-gt-night.webp']; /* v1.71 вся очередь догрева */ if (need.some(function (u) { return !have[u]; })) startWarm(); }) // v1.67 догрев только если ядра реально нет
             .catch(function () { startWarm(); });
         }).catch(function () { startWarm(); });
        })();
        reg.addEventListener('updatefound', function () {
          var worker = reg.installing;
          if (!worker) return;
          worker.addEventListener('statechange', function () { if (worker.state === 'redundant') updateBackoffUntil = Date.now() + 30 * 60 * 1000; // v1.71 не качать precache каждые 5 мин
            if (worker.state === 'installed' && navigator.serviceWorker.controller) {
              sawWaitingWorker = true;
              window.velvetWaitingWorker = worker;
              if (announcedWaiting === worker) return; // уже объявили через reg.update()
              announcedWaiting = worker;
              if (window.velvetShowUpdate) window.velvetShowUpdate({ ready: true });
              else showUpdateFallback(worker);
              if (window.velvetNotify && !(window.velvetUpdateBusy && window.velvetUpdateBusy())) window.velvetNotify('Обновление VELVET ✦', 'Новая версия города готова. Откройте VELVET и нажмите «Обновить сейчас».', 'update');
            }
          });
        });
      }).catch(function () {});
    })();
  }
})();
