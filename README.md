# VELVET — виртуальный город знакомств

Элитная версия, синхронизированная с прототипом: название VELVET, лого и сплеш,
цвета бренда — глубокий чёрный графит, бархатный фиолетово-бордовый,
шампань-золото, циановый неон.

Логика: контакты и встреча в настоящей жизни открываются только после
совместной истории (3 главы) + доверия 60+ и взаимного согласия.
Анти-обход в чате блокирует телефон, адрес, email, соцсети и цифры словами
до открытия.

## Деплой
Загрузить в GitHub `Panker2013/virtual-dating-city` (main):
`index.html`, `assets/velvet-logo.webp`, `assets/velvet-city.webp`,
`vercel.json`, `supabase.sql`, `README.md`.
НЕ перезаписывать `config.js` — в репозитории уже лежат рабочие
SUPABASE_URL и anon key. Vercel задеплоит сам по пушу в main.

Проверка: открыть https://virtual-dating-city.vercel.app/ — сплеш VELVET,
создать персонажа, пройти историю, перезагрузить — состояние на месте.

## PWA: установка, иконки, уведомления
- `manifest.webmanifest` — VELVET standalone, portrait, тема #07080d,
  иконки 192/512 + maskable, скриншот, шорткаты.
- `icons/` — icon-192/512, icon-maskable-192/512, apple-touch-icon (180),
  favicon-16/32, screenshot-mobile.jpg.
- `sw.js` — офлайн-оболочка (precache), network-first страницы с
  `offline.html`, stale-while-revalidate статики; `config.js` и Supabase API
  НЕ кэшируются. Push-обработчик и notificationclick уже внутри.
- `pwa.js` — баннер установки: Android/Chrome через `beforeinstallprompt`,
  iPhone Safari — инструкция «Поделиться → На экран „Домой“»; колокольчик
  уведомлений в шапке, локальные уведомления, промпт обновления SW.
- Push с сервера: задать `window.VAPID_PUBLIC_KEY` (можно в config.js) —
  подписка создастся автоматически после разрешения уведомлений и ляжет в
  localStorage `velvet-push-sub`; отправка — любым бесплатным Web Push
  сервером/функцией с VAPID-ключами, payload `{title, body, url, tag}`.
  Без VAPID локальные уведомления работают полностью, серверный push — нет.
- Деплой PWA: загрузить в GitHub main `index.html`, `manifest.webmanifest`,
  `sw.js`, `pwa.js`, `offline.html`, `vercel.json`, всю папку `icons/`
  (и assets как раньше). `config.js` НЕ перезаписывать.


## Аккаунты: логин, регистрация, 1 персонаж на аккаунт
- Supabase Auth email/пароль прямо в приложении: регистрация, вход, выход,
  восстановление пароля по письму, подтверждение email по ссылке.
- Один аккаунт — один персонаж: уникальный индекс
  `profiles_one_character_per_account` в БД + редактирование в интерфейсе,
  второго создать нельзя.
- Гостевой прогресс при регистрации/входе объединяется с аккаунтом
  (трофеи, XP, отношения не теряются); персонаж другого аккаунта
  никогда не подмешивается.
- RLS: authenticated видит только свои строки (`user_id = auth.uid()`),
  anon — только гостевой `app_state` без владельца.
- Настройка бесплатно: выполнить обновлённый `supabase.sql` в SQL Editor;
  Authentication → Providers → Email включить; URL Configuration →
  Site URL и Redirect URLs: `https://virtual-dating-city.vercel.app`.
- Деплой: `index.html`, `sw.js`, `supabase.sql`, `README.md`.
  `config.js` НЕ перезаписывать — ключи в репозитории рабочие.
