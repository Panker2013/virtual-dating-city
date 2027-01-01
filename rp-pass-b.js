/* ===== VELVET RP PASS B: логика до талого, отдельным модулем =====
   Подключается одной строкой в index.html ПОСЛЕ основного скрипта и оборачивает
   существующие глобальные функции (оригиналы не переписываются): церемония
   контактов, анти-фарм, живые NPC, эпилоги, недельные задания, время/погода
   клиента, защита от гостевого режима. config.js не трогается.
   Супер-логика неприкосновенна: контакты только после 3 глав + доверия 60
   (с предупреждением о границах — 70) + взаимного согласия обоих; exchanged
   терминально. Чистые функции экспортируются для тестов (Node), в браузере
   модуль сам вешает обёртки и fail-soft, если ядро изменилось параллельно. */
(function (root) {
'use strict';

/* ---------- чистые помощники ---------- */
const CIPHER_TTL_MS = 72 * 60 * 60 * 1000; // подтверждение церемонии живёт 72 часа
const DATE_CAPS = { total: 5, perPartner: 3 }; // свиданий с наградой в день
const clamp = (v, a, b, d) => { const n = Number(v); return Number.isFinite(n) ? Math.max(a, Math.min(b, n)) : d; };

function trustNeed(r) { return (r && clamp(r.intimateWarnings, 0, 3, 0) > 0) ? 70 : 60; }

/* Состояние церемонии одним взглядом: стадия + человеческие причины отказа. */
function ceremonyState(r, now) {
  now = now || Date.now(); r = r || {};
  const need = trustNeed(r), trust = Math.floor(clamp(r.trust, 0, 100, 0)), chapter = Math.floor(clamp(r.chapter, 0, 3, 0));
  const jealousy = Math.floor(clamp(r.jealousy, 0, 100, 0)), warnings = Math.floor(clamp(r.intimateWarnings, 0, 3, 0));
  const reasons = [];
  if (r.exchanged) return { stage: 'exchanged', need, trust, chapter, reasons };
  if (r.intimateBlocked || warnings >= 3) reasons.push('партнёр заблокировал отношения (предупреждения 3/3)');
  if (chapter < 3) reasons.push('совместная история: глава ' + Math.min(chapter + 1, 3) + ' из 3');
  if (trust < need) reasons.push('доверие ' + trust + '/' + need);
  if (jealousy >= 45) reasons.push('ревность ' + jealousy + ' — партнёру нужно спокойствие (ниже 45)');
  const stage = reasons.length ? 'locked'
    : (r.cipherYou && r.cipherPartner) ? 'both'
    : r.cipherYou ? 'you' : r.cipherPartner ? 'partner' : 'ready';
  // Штамп из будущего не рисует истечение через годы: как в
  // applyCeremonyExpiry, согласие живёт максимум 72ч от сейчас.
  const stamp = v => (Number.isFinite(v) && v > 0 ? Math.min(v, now) : 0);
  const expiresAt = Math.min(
    r.cipherYou && stamp(r.cipherYouAt) ? stamp(r.cipherYouAt) + CIPHER_TTL_MS : Infinity,
    r.cipherPartner && stamp(r.cipherPartnerAt) ? stamp(r.cipherPartnerAt) + CIPHER_TTL_MS : Infinity);
  return { stage, need, trust, chapter, jealousy, warnings, reasons,
    expiresAt: Number.isFinite(expiresAt) ? expiresAt : 0 };
}

/* Истечение подтверждений + надгробие отзыва. Legacy-подтверждения без штампа
   получают штамп «сейчас» (льготный срок), а не сгорают при обновлении. */
function applyCeremonyExpiry(r, now) {
  now = now || Date.now();
  const out = { expiredYou: false, expiredPartner: false, legacyStamped: false, withdrawn: false, withdrawnPartner: false };
  if (!r || r.exchanged) return out;
  // Нечисловой/битый штамп (hostile снимок до migrate) не делает согласие
  // вечным: NaN-сравнения ниже иначе никогда не истекали бы. Битый штамп
  // = legacy без штампа: льготные 72ч от сейчас, как у старых подтверждений.
  for (const k of ['cipherYouAt', 'cipherPartnerAt', 'cipherWithdrawnAt', 'cipherPartnerWithdrawnAt'])
    if (!Number.isFinite(r[k]) || r[k] < 0) r[k] = 0;
  if (r.cipherYou && !r.cipherYouAt) { r.cipherYouAt = now; out.legacyStamped = true; }
  if (r.cipherPartner && !r.cipherPartnerAt) { r.cipherPartnerAt = now; out.legacyStamped = true; }
  // Штамп из будущего (быстрые часы второго устройства, merge берёт max)
  // не продлевает согласие за пределы 72ч от сейчас.
  if (r.cipherYou && r.cipherYouAt > now) r.cipherYouAt = now;
  if (r.cipherPartner && r.cipherPartnerAt > now) r.cipherPartnerAt = now;
  if (r.cipherYou && r.cipherWithdrawnAt && r.cipherWithdrawnAt >= (r.cipherYouAt || 0)) {
    r.cipherYou = false; r.cipherYouAt = 0; out.withdrawn = true;
  }
  if (r.cipherYou && now - r.cipherYouAt > CIPHER_TTL_MS) { r.cipherYou = false; r.cipherYouAt = 0; out.expiredYou = true; }
  if (r.cipherPartner && r.cipherPartnerWithdrawnAt && r.cipherPartnerWithdrawnAt >= (r.cipherPartnerAt || 0)) {
    r.cipherPartner = false; r.cipherPartnerAt = 0; out.withdrawnPartner = true;
  }
  if (r.cipherPartner && now - r.cipherPartnerAt > CIPHER_TTL_MS) { r.cipherPartner = false; r.cipherPartnerAt = 0; out.expiredPartner = true; }
  return out;
}

/* Ревность остывает со временем: −6 за каждый пропущенный игровой день,
   иначе порог 45 мог закрыть церемонию навсегда без пути назад. */
function jealousyDecay(r, todayStr) {
  if (!r || !todayStr) return 0;
  if (!r.jealousyDecayDate) { r.jealousyDecayDate = todayStr; return 0; }
  const days = Math.round((Date.parse(todayStr + 'T12:00:00Z') - Date.parse(r.jealousyDecayDate + 'T12:00:00Z')) / 86400000);
  // Дата из будущего (merge берёт max) иначе заморозила бы распад навсегда
  // и ревность >=45 закрыла церемонию без пути назад.
  if (!Number.isFinite(days) || days < 0) { r.jealousyDecayDate = todayStr; return 0; }
  if (days === 0) return 0;
  r.jealousyDecayDate = todayStr;
  const before = clamp(r.jealousy, 0, 100, 0);
  r.jealousy = Math.max(0, before - 6 * days);
  return before - r.jealousy;
}

/* Шабат по игровому (иерусалимскому) времени, приблизительно без захода солнца:
   пятница с 17:00 и суббота до 20:00 город живёт другим ритмом. */
function shabbatState(dateStr, hour) {
  const dow = new Date(String(dateStr) + 'T12:00:00Z').getUTCDay();
  if (dow === 5 && hour >= 17) return 'eve';
  if (dow === 6 && hour < 20) return 'day';
  return null;
}

/* Окно события: утренние события утром, закатные на закате, шук — в пятницу.
   Вне окна событие доступно, но без бонуса идеального времени. */
const EVENT_WINDOWS = [
  { from: 17, to: 24, label: 'вечер у фонтана' }, { from: 16, to: 24, label: 'вечерний киноклуб' },
  { from: 17, to: 24, label: 'гастро-вечер' }, { from: 17, to: 24, label: 'закат на крыше' },
  { from: 16, to: 21, label: 'золотой час в Яффо' }, { from: 5, to: 10, label: 'рассвет у моря' },
  { from: 17, to: 24, label: 'вечер настолок' }, { from: 4, to: 9, label: 'рассвет с удочкой' },
  { from: 8, to: 14, dow: 5, label: 'пятничный шук перед шабатом' },
  { from: 16, to: 21, label: 'вечерний баухаус' }, { from: 4, to: 9, label: 'море на рассвете' },
  { from: 17, to: 24, label: 'сладкий вечер в Яффо' }];
function eventWindow(idx, ctx) {
  const w = EVENT_WINDOWS[idx]; if (!w || !ctx) return { ideal: false, label: '' };
  const hour = clamp(ctx.hour, 0, 23, 12);
  const inTime = hour >= w.from && hour < w.to && (w.dow === undefined || ctx.dow === w.dow);
  const rainy = ctx.weatherName === 'Лёгкий дождь';
  const indoor = [1, 2, 6, 11].includes(idx);
  return { ideal: inTime, label: w.label, rainyBonus: rainy && indoor };
}

/* ISO-неделя игрового дня и ротация недельных заданий (3 из пула 8). */
function weekKey(dateStr) {
  const d = new Date(String(dateStr) + 'T12:00:00Z');
  if (!Number.isFinite(d.getTime())) return '';
  const day = (d.getUTCDay() + 6) % 7; d.setUTCDate(d.getUTCDate() - day + 3);
  const first = new Date(Date.UTC(d.getUTCFullYear(), 0, 4));
  const fday = (first.getUTCDay() + 6) % 7; first.setUTCDate(first.getUTCDate() - fday + 3);
  const week = 1 + Math.round((d - first) / (7 * 86400000));
  return d.getUTCFullYear() + '-W' + String(week).padStart(2, '0');
}
const WEEKLY_POOL = [
  ['w-chat', 'Голос города', 'Напишите 15 сообщений жителям VELVET', 'chats', 15, 180],
  ['w-dates', 'Три вечера', 'Сходите на 3 свидания', 'dates', 3, 220],
  ['w-events', 'Душа города', 'Посетите 4 события города', 'events', 4, 200],
  ['w-gifts', 'Тёплые жесты', 'Сделайте 3 подарка', 'gifts', 3, 200],
  ['w-jobs', 'Дело недели', 'Выполните 5 дел или работ', 'jobs', 5, 180],
  ['w-chapters', 'Истории недели', 'Пройдите 3 главы совместных историй', 'chapters', 3, 300],
  ['w-buys', 'Бутик недели', 'Сделайте 2 покупки в бутике VELVET', 'buys', 2, 160],
  ['w-marathon', 'Марафон дел', 'Выполните 10 дел или работ за неделю', 'jobs', 10, 260]];
const WEEKLY_COMBOS = (() => { // все сочетания 3 из пула — один раз, не на каждый рендер
  const combos = [], n = WEEKLY_POOL.length;
  for (let a = 0; a < n; a++) for (let b = a + 1; b < n; b++)
    for (let c = b + 1; c < n; c++) combos.push([a, b, c]);
  return combos;
})();
function weeklyQuests(wk) {
  // Шаг по абсолютной неделе гарантирует, что соседние недели не повторяют
  // набор. Прежняя формула (n, n+2, n+4) давала только 2 набора по чётности
  // и повторяла набор на стыке W53->W01.
  const m = /^(\d{4})-W(\d{2})$/.exec(String(wk));
  const abs = m ? Number(m[1]) * 53 + Number(m[2]) : 0;
  const pick = WEEKLY_COMBOS[(abs * 7 + Math.floor(abs / 20) * 3) % WEEKLY_COMBOS.length];
  return pick.map(i => WEEKLY_POOL[i]);
}

/* Реальная погода клиента -> игровая запись. Устаревшая (>90 мин) не врёт:
   возвращаем null, и город честно переходит на игровую погоду. Имя записи
   сохраняем базовое — на нём завязаны правила скидок/энергии в ядре. */
function weatherEntryFor(client, at, now, weathers, hour) {
  // Штамп из будущего не считается вечно свежим; битые temp/code — не погода.
  if (!client || !at || at > now + 5 * 60 * 1000 || now - at > 90 * 60 * 1000) return null;
  if (!Number.isFinite(client.temp) || client.temp < -60 || client.temp > 60
      || !Number.isInteger(client.code) || client.code < 0 || client.code > 99) return null;
  const pick = (name, text) => { const w = (weathers || []).find(x => x.name === name);
    return w ? Object.assign({}, w, { temp: Math.round(client.temp), text: text || w.text }) : null; };
  const code = client.code;
  if (code >= 95) return pick('Лёгкий дождь', 'Гроза над морем: гром, молнии и уютные места внутри. Набережная подождёт до утра.');
  if ((code >= 71 && code <= 77) || code === 85 || code === 86)
    return pick('Туман с моря', 'Холодный ветер и редкий для Израиля снег в воздухе. Тёплые улочки Яффо и горячий чай — лучший план.');
  if ((code >= 51 && code <= 67) || (code >= 80 && code <= 82)) return pick('Лёгкий дождь');
  if (code === 45 || code === 48) return pick('Туман с моря');
  if (client.temp >= 32) return pick('Хамсин');
  const isDay = typeof client.isDay === 'boolean' ? client.isDay : (hour >= 6 && hour < 20);
  if (!isDay) return pick('Ясная ночь');
  if (hour >= 17 && hour < 20) return pick('Золотой закат');
  if (code === 3) return pick('Морской бриз', 'Пасмурно над городом, но море рядом и воздух мягкий. Хороший день для прогулки без жары.');
  if (hour >= 5 && hour < 9) return pick('Морской бриз', 'Ясное израильское утро: кофе, море и город, который только просыпается.');
  return pick('Морской бриз');
}

function dateCapCheck(dayLimits, partnerId) {
  const d = (dayLimits && dayLimits.dates) || { total: 0, by: {} };
  // Отрицательные/битые счётчики враждебного снимка не дают запас свиданий.
  const total = Math.max(0, clamp(d.total, 0, 999, 0));
  const mine = Math.max(0, clamp((d.by || {})[partnerId], 0, 999, 0));
  if (total >= DATE_CAPS.total)
    return { ok: false, reason: 'Дневной лимит свиданий: ' + DATE_CAPS.total + ' в день. Город ценит качество, а не спам. Завтра — новые вечера.' };
  if (mine >= DATE_CAPS.perPartner)
    return { ok: false, reason: 'С этим человеком сегодня уже было ' + DATE_CAPS.perPartner + ' свидания. Дайте истории подышать — напишите сообщение или приходите завтра.' };
  return { ok: true, reason: '' };
}
/* Мини-игра: раунд, уже оплаченный сегодня, второй раз XP/доверие не даёт
   (закрывает фарм «выбрал — сбросил — выбрал снова»). */
function miniSuppress(mini, rewardedRounds, rewardedDate, todayStr) {
  return rewardedDate === todayStr && !!mini && Number.isFinite(mini.round)
    && mini.round < clamp(rewardedRounds, 0, 99, 0);
}

/* Эпилог: что было дальше, по финалу и пути пары. */
const EPILOGUES = {
  tender: 'Неделю спустя вы всё ещё гуляете тем же маршрутом у фонтана. В Израиле все куда-то бегут — Аялон, шук, дела, — а у вас свой темп: неспешный и настоящий.',
  bold: 'Неделю спустя город уже знает вас как пару: столик у окна, пятничный шук и планы, которые не откладывают. Смелость с первой минуты задала тон всему.',
  spark: 'Неделю спустя прохожие у фонарей всё ещё улыбаются, вспоминая ваш танец. Искра не погасла — она стала светом набережной после заката.',
  mixed: 'Неделю спустя ваш вечер — как настоящий израильский: шук утром, море вечером и разговор до полуночи. Тепло, смелость и искра — всё на месте.' };
function epilogueText(endingKey, name, branchCount, exchanged) {
  let t = (EPILOGUES[endingKey] || EPILOGUES.mixed) + ' ' + name + ' помнит каждый ваш выбор.';
  if (branchCount >= 2) t += ' Вы дважды возвращались к своим выборам и доводили их до последствий — именно это партнёр ценит больше слов.';
  t += exchanged
    ? ' Контакты открыты по взаимному согласию: первая настоящая встреча — в публичном месте, и близкие знают, куда вы идёте.'
    : ' Впереди церемония Mutual Cipher: история и доверие на месте, осталось свободное согласие обоих.';
  return t;
}

/* Живые реплики по темам: свой голос у каждого жителя, реалии Израиля. */
const TOPIC_LINES = {
  masha: { coffee: 'Кофе — да, но у фонтана, с эскизником. На Дизенгоф вечером город сам рисует себя.',
    sea: 'Море на закате — моя палитра. Пойдём по набережной, пока небо золотое?',
    work: 'Дедлайны и правки… А потом велосипед вместо пробок на Аялоне — и я снова человек.' },
  noa: { coffee: 'Тихий кофе после смены — лучшее лекарство, как тишина шабата у родителей. Только без суеты, договорились?',
    sea: 'Море в Холоне на рассвете лечит лучше любых слов. Проверено после ночных смен.',
    work: 'В больнице все спешат. Здесь, с тобой, я учусь замедляться.' },
  david: { coffee: 'Кофе крепкий, планы точные. Но с тобой готов и без плана — редкость, цени.',
    sea: 'Набережная вечером, машина припаркована чудом в центре — вот она, победа дня.',
    work: 'Сделки подождут. Телефон в кармане, вечер твой — я держу слово.' },
  sofia: { coffee: 'Кафе с большими окнами, пожалуйста. Я коллекционирую свет, а ты в кадре смотришься отлично.',
    sea: 'Медузы у берега — значит, закат снимаем с набережной. Герцлия на закате — мой кинотеатр.',
    work: 'Съёмки, обработка, хамсин за окном и мазган дома. А вечером хочу просто быть рядом.' },
  itay: { coffee: 'Кофе? Лучше шакшука как дома и кнафе после. Я знаю место, доверься шефу.',
    sea: 'Море, арбуз и тишина после обеда — израильское счастье. Пикник устроим?',
    work: 'Шук в пятницу утром — моя война за клубнику. Побеждаю и готовлю для своих.' },
  lena: { coffee: 'Кафе в старом доме баухауса: стены там помнят разговоры. Наш тоже запомнят.',
    sea: 'Из Ришона к морю — как на свидание с городом. Балконы, свет и ты рядом.',
    work: 'Чертежи и сроки… Дом строится годами. Отношения — тоже, и я не спешу.' },
  yael: { coffee: 'Тихий кофе после школьного шума — ты попал точно в моё состояние.',
    sea: 'Море в Бат-Яме утром перед школой — моя терапия. Когда-нибудь покажу своё место.',
    work: 'Дети учат честности быстрее книг. А вечером хочу книгу, вино и тишину рядом с тобой.' },
  alex: { coffee: 'Кофе, код, море — порядок можно менять. В Ашдоде закаты не хуже, проверено.',
    sea: 'Набережная, настолка в рюкзаке и ты. Лучший билд вечера, честно.',
    work: 'Ульпан, армия, стартап — маршрут пройден. Теперь делаю игры и учусь не шутить, когда волнуюсь.' },
  omar: { coffee: 'Кофе с кардамоном, как варил мой дед, — в Яффо я знаю, где настоящий.',
    sea: 'Закат с крыши над старым портом лечит лучше отпуска. Коты старого города подтвердят.',
    work: 'Экскурсии, арки и истории. Арабский, иврит, английский — в Яффо все языки дома.' },
  boris: { coffee: 'Кофе крепкий, разговоры честные. В Холоне так принято, и мне это нравится.',
    sea: 'Рассвет, удочка, кофе из термоса. Тишина у воды — лучший отдых, покажу тебе.',
    work: 'Машину чиню сам, слово держу сам. Старая школа — зато надёжно.' },
  tali: { coffee: 'Кофе у нас дома — церемония: зёрна жарят при гостях, и никто не спешит. У фонтана тоже не спеши, ладно?',
    sea: 'Пробежка вдоль моря в Нетании на рассвете — и смена уже не страшна. Хочешь, однажды побежим рядом?',
    work: 'В больнице я учусь главному: забота — это действие. После смены волонтёрю по пятницам — добро возвращается.' },
  camille: { coffee: 'Эспрессо, как во Франции, и вид на море, как в Хайфе. Ты умеешь выбирать места с вкусом.',
    sea: 'Хайфа на закате — мой театр под открытым небом. Бокал вина, набережная и ты: сцена готова.',
    work: 'Винодельни Галилеи, дегустации, театр вечером. Франция дала вкус, Израиль — сердце.' },
  ron: { coffee: 'Тихое кафе и чай. В Иерусалиме разговоры не торопят — старые камни учат терпению.',
    sea: 'Море — это хорошо, но звёзды над пустыней Мицпе-Рамон лучше любого кино. Покажу однажды.',
    work: 'Ученики спрашивают про любовь в истории. Я улыбаюсь: всё настоящее строится медленно.' },
  nadia: { coffee: 'Кнафе ещё тёплый, кофе с кардамоном — в старом Акко так встречают своих. Ты уже почти свой.',
    sea: 'Море в Акко утром, стены старого города и тишина. Тепло здесь передаётся по наследству.',
    work: 'Готовлю с утра для людей, вечером — театр и музыка. Искренность важнее красивых слов.' } };
/* v1.48: темы питомцев и семьи — свой голос у каждого, в согласии с анкетой
   (pets в NPCS): у кого кот — про кота, у кого нет — честно про это. */
const TOPIC_EXTRA = {
  masha: { pets: 'Мой кот считает эскизы своими подушками. Животные дома — это тепло, которое не надо рисовать.',
    family: 'Семья у меня шумная и тёплая: пятничный ужин, споры о кино и мама, которая всегда права про еду.' },
  noa: { pets: 'Питомца пока нет — смены в больнице не оставляют времени. Но чужих собак на набережной глажу с разрешения хозяев.',
    family: 'Родители в Холоне, шабат у них — мой якорь. Семья здесь держит крепче любых планов.' },
  david: { pets: 'Животных дома нет: график не позволяет. Но у сестры пёс, и он считает меня своим человеком.',
    family: 'Семья — мой совет директоров и мой дом одновременно. Пятница у родителей не обсуждается.' },
  sofia: { pets: 'Моя кошка позирует лучше моделей и портит кадры с достоинством. Дома без неё было бы пусто.',
    family: 'Мама в Герцлии кормит весь дом и половину улицы. Я от неё — и про свет, и про тепло.' },
  itay: { pets: 'Мой пёс ждёт у двери кухни и знает расписание ужинов лучше меня. Лучший дегустатор, честно.',
    family: 'Семейная пятница у нас — святое: мама командует, я готовлю, все спорят и смеются.' },
  lena: { pets: 'Кот спит на чертежах именно там, где важный узел. Архитектор в доме он, а не я.',
    family: 'Родители научили: дом — это люди внутри. Поэтому я так люблю старые дома с историей.' },
  yael: { pets: 'Дома кот и собака — маленький парламент. Утром море, вечером они делят диван и меня.',
    family: 'Семья в Бат-Яме рядом: мама, брат и обеды, где все всё про всех знают и всё равно любят.' },
  alex: { pets: 'Кот лежит на клавиатуре и «помогает» писать код. Баг или фича — решаем вместе.',
    family: 'Родители приехали со мной подростком и построили здесь дом с нуля. Горжусь ими каждый день.' },
  omar: { pets: 'Своего питомца пока нет, но коты старого Яффо знают меня по имени. Однажды заведу своего — с характером.',
    family: 'Семья в Яффо большая: дед, кофе с кардамоном и истории, которые я теперь рассказываю гостям.' },
  boris: { pets: 'Собака встаёт со мной на рассвете и едет на рыбалку. Надёжнее многих людей, честно.',
    family: 'Семья для меня — слово и дело: пятница дома, шашлык, свои рядом. Так и живу.' },
  tali: { pets: 'Питомца пока нет — смены и волонтёрство. Но у родителей дома всегда кто-то мурлычет у двери.',
    family: 'Семья у нас большая и тёплая: кофе жарят при гостях, и никто не уходит голодным или чужим.' },
  camille: { pets: 'Животных в Хайфе пока нет: я между винодельнями. Но соседский кот уже считает мой балкон своим.',
    family: 'Семья во Франции, и я скучаю. Израиль стал домом, а звонки маме в пятницу — моим ритуалом.' },
  ron: { pets: 'Питомца нет, но в школе есть аквариум, за который я отвечаю. Тишина и порядок — как я люблю.',
    family: 'Родители в Иерусалиме, ужин в пятницу и разговоры до ночи. Старые камни и свои люди.' },
  nadia: { pets: 'Моя кошка спит у тёплой печи и проверяет кнафе взглядом. Дома пахнет кардамоном и уютом.',
    family: 'Семья в Акко — это большой стол, тёплый кнафе и мама, которая учила: корми от сердца.' } };
Object.keys(TOPIC_EXTRA).forEach(id => { if (TOPIC_LINES[id]) Object.assign(TOPIC_LINES[id], TOPIC_EXTRA[id]); });
/* v1.49: глубокие темы — мечты, музыка и детство. Свой голос у каждого,
   реалии Израиля, без контактов: это разговор о человеке, а не анкета. */
const TOPIC_DEEP = {
  masha: { dream: 'Мечтаю о своей маленькой галерее у моря в Тель-Авиве: мои картины, кофе и люди, которые смотрят медленно.',
    music: 'Рисую под инди и старый винил. Музыка у меня — как свет: меняет весь кадр.',
    childhood: 'В детстве рисовала на всех полях тетрадей. Учителя ругали, мама собирала рисунки в папку. Мама была права.' },
  noa: { dream: 'Мечтаю о тихом доме недалеко от моря в Холоне и о работе, где хватает времени на каждого пациента.',
    music: 'После смены включаю тихий джаз. Музыка должна лечить, а не шуметь.',
    childhood: 'Росла в Холоне: море, велосипед и шабат у родителей. Спокойное детство — мой фундамент.' },
  david: { dream: 'Мечтаю построить компанию, которой гордится семья, и при этом не пропустить жизнь. Баланс — мой главный проект.',
    music: 'В машине — рок и израильские хиты погромче. Музыка для скорости, тишина — для своих.',
    childhood: 'В детстве продавал лимонад соседям и вёл учёт в тетрадке. Предприниматель родился рано, честно.' },
  sofia: { dream: 'Мечтаю о выставке своих закатов Герцлии и Яффо. И чтобы рядом был человек, который понимает этот свет.',
    music: 'Снимаю под джаз и французский шансон. Кадр и мелодия у меня всегда в паре.',
    childhood: 'Первую камеру мне подарил дед. Я фотографировала кошек двора и считала себя репортёром.' },
  itay: { dream: 'Мечтаю о маленьком ресторане у рынка: шук утром, мои блюда вечером и стол для своих в углу.',
    music: 'Готовлю под латино и израильскую попсу. Кухня без музыки — как хумус без тахини.',
    childhood: 'Стоял на табуретке у мамы на кухне и помешивал суп. Так и началась моя профессия.' },
  lena: { dream: 'Мечтаю спроектировать дом, где свет ходит по комнатам, как гость. И жить в таком доме со своим человеком.',
    music: 'Черчу под классику и тихий джаз. Архитектура и музыка — обе про ритм и пропорции.',
    childhood: 'Строила города из кубиков и рисовала планы квартир для кукол. Родители поняли всё раньше меня.' },
  yael: { dream: 'Мечтаю, чтобы у каждого ребёнка был взрослый, который слушает. И о своём тихом счастье у моря в Бат-Яме.',
    music: 'Вечером — книга и тихая израильская лирика. После школьного шума музыка должна обнимать.',
    childhood: 'В детстве мирила всех во дворе и слушала чужие секреты. Психологом я стала задолго до диплома.' },
  alex: { dream: 'Мечтаю сделать игру, в которую влюбятся, как я когда-то. И чтобы настолки с друзьями не заканчивались никогда.',
    music: 'Кодю под электронную музыку и саундтреки игр. Плейлист у меня — часть рабочего места.',
    childhood: 'Приехал подростком, учил иврит в ульпане и играл во дворе до темноты. Израиль стал домом быстро.' },
  omar: { dream: 'Мечтаю написать книгу историй старого Яффо, пока старожилы ещё рассказывают их за кофе с кардамоном.',
    music: 'В Яффо музыка из каждого окна своя: арабская классика, иврит, джаз. Город звучит, как оркестр.',
    childhood: 'Бегал по улочкам старого порта за дедом и знал каждый камень. Теперь вожу здесь гостей.' },
  boris: { dream: 'Мечтаю о доме, где в субботу пахнет шашлыком, а рядом свои. Простая мечта, зато настоящая.',
    music: 'Люблю старый рок и песни, которые поют хором. Музыка должна быть честной, как люди.',
    childhood: 'Чинил велосипеды всему двору в Холоне. Руки у меня с детства умнее головы — в хорошем смысле.' },
  tali: { dream: 'Мечтаю о клинике, где забота — не лозунг, а расписание. И о пробежках у моря в Нетании до самой старости.',
    music: 'Дома эфиопская музыка и кофе церемонией, на пробежке — ритм погорячее. Два моих мира.',
    childhood: 'Росла в большой семье: кофе жарят при гостях, и ребёнок учится гостеприимству раньше арифметики.' },
  camille: { dream: 'Мечтаю о винодельне в Галилее с видом на закат. Франция дала вкус, Израиль даст дом этому вину.',
    music: 'Джаз, шансон и бокал чего-нибудь галилейского. Музыка и вино — мои две родины в одном вечере.',
    childhood: 'Во Франции дед учил меня различать запахи в саду. Сомелье начинается с детского любопытства.' },
  ron: { dream: 'Мечтаю написать учебник, который дети читают, как роман. История должна жить, а не пылиться.',
    music: 'Слушаю классику и тихий фолк. В Иерусалиме даже тишина звучит, как музыка.',
    childhood: 'В детстве забирался на смотровые площадки Иерусалима и придумывал истории про старые камни.' },
  nadia: { dream: 'Мечтаю, чтобы моя кондитерская в Акко стала местом, куда приходят за теплом, а не только за кнафе.',
    music: 'Готовлю под арабскую классику и израильские песни. Тесто любит музыку, проверено.',
    childhood: 'Мама ставила меня рядом с печью и учила: корми от сердца. Этот урок важнее всех рецептов.' } };
Object.keys(TOPIC_DEEP).forEach(id => { if (TOPIC_LINES[id]) Object.assign(TOPIC_LINES[id], TOPIC_DEEP[id]); });
/* v1.50: страхи и радости — уязвимость и тепло своим голосом у каждого.
   Это разговор о человеке до церемонии: без адресов и контактов. */
const TOPIC_V150 = {
  masha: { fear: 'Боюсь, что мои картины никому не нужны. А потом рисую ещё одну — страх проходит, когда работаешь.',
    joy: 'Радует золотой свет на Дизенгоф и человек, который смотрит на город медленно, как я.' },
  noa: { fear: 'Боюсь не успеть помочь, когда это важно. Поэтому ценю спокойствие и людей, на которых можно положиться.',
    joy: 'Радует море в Холоне на рассвете и тишина после смены. И разговоры, где не надо спешить.' },
  david: { fear: 'Боюсь пропустить жизнь за сделками. Поэтому телефон в кармане, а вечер — для своих. Это мой способ борьбы.',
    joy: 'Радует, когда план сходится, а рядом свои люди. Победа без своих — просто цифра.' },
  sofia: { fear: 'Боюсь снимать красиво, но пусто. Хочу, чтобы в кадре всегда была настоящая жизнь, а не только свет.',
    joy: 'Радует золотой час на набережной Герцлии и человек в кадре, который не позирует, а живёт.' },
  itay: { fear: 'Боюсь готовить для людей, которым всё равно. Еда — это забота, её должны чувствовать.',
    joy: 'Радует стол, за которым смеются свои, и клубника с пятничного шука. Счастье пахнет специями.' },
  lena: { fear: 'Боюсь домов без души и разговоров без фундамента. Строить надо медленно и честно — и дома, и отношения.',
    joy: 'Радует свет в старых домах баухауса и человек, с которым думается глубже, чем в одиночку.' },
  yael: { fear: 'Боюсь, что ребёнок останется без взрослого, который слушает. Поэтому слушаю внимательно — и детей, и тебя.',
    joy: 'Радует море в Бат-Яме утром, книга вечером и человек без масок рядом. Простое счастье, настоящее.' },
  alex: { fear: 'Боюсь шутить, когда волнуюсь, и прятать за шутками настоящее. Учусь говорить прямо — вот, уже получается.',
    joy: 'Радует настолка с друзьями в пятницу и код, который заработал с первого раза. И ты в команде.' },
  omar: { fear: 'Боюсь, что истории старого Яффо уйдут со старожилами. Поэтому записываю их за кофе с кардамоном.',
    joy: 'Радует закат над старым портом и коты Яффо, которые знают меня по имени. Город отвечает любовью.' },
  boris: { fear: 'Боюсь подвести своих. Слово дал — держи. Поэтому обещаю редко, а делаю всегда.',
    joy: 'Радует рассвет с удочкой, кофе из термоса и субботний шашлык со своими. Надёжное счастье.' },
  tali: { fear: 'Боюсь выгореть, заботясь обо всех, кроме себя. Учусь отдыхать — пробежка у моря в Нетании помогает.',
    joy: 'Радует эфиопский кофе дома, где зёрна жарят при гостях, и никто не уходит чужим.' },
  camille: { fear: 'Боюсь скуки и людей без вкуса к жизни. Поэтому выбираю вино, театр и тех, с кем не скучно молчать.',
    joy: 'Радует Хайфа на закате, бокал галилейского и разговор, который хочется продолжать завтра.' },
  ron: { fear: 'Боюсь, что история станет скучным учебником. Дети должны читать её, как роман, — тогда она живая.',
    joy: 'Радует звёздное небо над пустыней и ученик, который вдруг понял. И чай в тишине Иерусалима.' },
  nadia: { fear: 'Боюсь, что тепло уйдёт из дома. Поэтому кормлю от сердца — так мама учила, так и живу.',
    joy: 'Радует тёплый кнафе, большой семейный стол в Акко и люди, которые приходят за теплом.' } };
Object.keys(TOPIC_V150).forEach(id => { if (TOPIC_LINES[id]) Object.assign(TOPIC_LINES[id], TOPIC_V150[id]); });
/* Память пары: партнёр называет ваш выбор из истории своим голосом.
   Ярлык выбора приходит из rpPath/memory ядра и режется по длине. */
const MEMORY_LINES = {
  masha: 'Помню, конечно. Я даже зарисовала это: ',
  noa: 'Помню. Такие моменты я храню бережно: ',
  david: 'Помню. Я вообще ничего важного не забываю: ',
  sofia: 'Помню, как кадр: ',
  itay: 'Помню! Такое не забывается, как вкус: ',
  lena: 'Помню. Это часть фундамента нашей истории: ',
  yael: 'Помню. Я слушаю внимательно, ты же знаешь: ',
  alex: 'Помню, сохранилось в памяти пары: ',
  omar: 'Помню. В Яффо истории не теряются: ',
  boris: 'Помню. Слово и выбор — это святое: ',
  tali: 'Помню, с заботой: ',
  camille: 'Помню, как хороший винтаж: ',
  ron: 'Помню. История пишется такими выборами: ',
  nadia: 'Помню, от сердца: ' };
function memoryRecallLine(id, label) {
  const clean = String(label || '').trim().slice(0, 140);
  if (!clean) return null;
  return (MEMORY_LINES[id] || 'Помню: ') + '«' + clean.toLowerCase() +
    '». Такие моменты я не забываю — они и делают нас парой, а не случайными людьми.'; }
const EXCHANGED_LINES = {
  masha: 'Теперь по-настоящему: фонтан, эскизник и ты в кадре. Публичное место, закат — я уже рисую этот вечер.',
  noa: 'Спокойно и по-настоящему: прогулка у моря в Холоне, кофе после. Расскажи близким, куда идёшь, — я сделаю так же.',
  david: 'План простой и по-взрослому: набережная, ужин, никаких телефонов. Я бронирую столик.',
  sofia: 'Первая настоящая встреча — золотой час на набережной. Камера со мной, но главный кадр — мы.',
  itay: 'Готовь аппетит: шук утром, а вечером я кормлю тебя как следует. Место публичное и вкусное.',
  lena: 'Покажу тебе свой любимый дом баухауса, а потом кофе в старом кафе. Настоящая жизнь начинается красиво.',
  yael: 'Море в Бат-Яме утром — моё место. Теперь покажу его тебе. Без масок, по-настоящему.',
  alex: 'Настолки в пятницу с друзьями — святое, и ты теперь в команде. Сначала кофе и набережная, договорились?',
  omar: 'Покажу Яффо на рассвете, такого ты не видел. Кнафе после — за мой счёт, свой человек.',
  boris: 'Рыбалка на рассвете или шашлык в субботу с друзьями — выбирай. Слово даю: будет надёжно и тепло.',
  tali: 'По-настоящему и с заботой: море в Нетании на рассвете, потом эфиопский кофе у нас дома. Расскажи близким, куда идёшь, — я сделаю так же.',
  camille: 'Santé за настоящую встречу: Хайфа, закат у моря и бутылка, которую я берегла для особого вечера. Место публичное, вкус — безупречный.',
  ron: 'Настоящая встреча — как хорошая история: смотровая площадка в Иерусалиме, чай и звёзды. Я вожу туда только своих. Ты теперь свой.',
  nadia: 'От сердца: старый Акко, тёплый кнафе и прогулка у моря. Рецепт, который даю только семье, теперь и твой.' };
const JEALOUSY_LINES = [
  'Мне нужно немного спокойствия. Город большой, а я хочу верить, что наш вечер — настоящий. Дай мне время, и ревность остынет.',
  'Честно: мне тревожно, когда ты пропадаешь среди всех этих людей. Один тёплый разговор сейчас важнее десяти свиданий.',
  'Я не играю в ревность ради игр. Просто покажи, что наша история для тебя не одна из многих.'];

const api = { CIPHER_TTL_MS, DATE_CAPS, trustNeed, ceremonyState, applyCeremonyExpiry,
  jealousyDecay, shabbatState, eventWindow, weekKey, weeklyQuests, weatherEntryFor,
  dateCapCheck, miniSuppress, epilogueText, TOPIC_LINES, TOPIC_EXTRA, TOPIC_DEEP,
  MEMORY_LINES, memoryRecallLine, EXCHANGED_LINES, TOPIC_V150 };
if (typeof module !== 'undefined' && module.exports) module.exports = api;
root.VELVET_RP_B = api;
if (typeof document === 'undefined') return;

/* ---------- браузерная проводка (обёртки поверх ядра) ---------- */
function wrap(name, fn) {
  const orig = root[name];
  if (typeof orig !== 'function' || orig._rpB) return null;
  const w = function () { return fn(orig, this, Array.prototype.slice.call(arguments)); };
  w._rpB = true; root[name] = w; return w;
}
const el = id => document.getElementById(id);
/* Ядро рендерит quests/achieve/events/weather через setHtmlIfChanged:
   одинаковый HTML не пересобирается. Наивный innerHTML += поверх такого
   блока дублировал недельные задания/достижения/погоду на каждый
   save()->renderRP(), раздувал DOM и перепарсивал весь блок. appendOnce:
   маркер+сигнатура — повтор с той же сигнатурой no-op, изменилась —
   заменяется один узел, парсится только новый фрагмент. */
function sigOf(str) {
  let h = 5381; const t = String(str);
  for (let i = 0; i < t.length; i++) h = ((h << 5) + h + t.charCodeAt(i)) >>> 0;
  return h.toString(36) + '.' + t.length;
}
function appendOnce(box, key, html) {
  // Ключ попадает в querySelector и атрибут: только внутренний whitelist,
  // враждебный ключ не ломает селектор и не выходит в разметку.
  if (!box || !/^[a-z0-9-]{1,40}$/.test(key || '')) return;
  const sig = sigOf(html);
  const old = box.querySelector ? box.querySelector('[data-rpb="' + key + '"]') : null;
  // Точное сравнение с прошлым фрагментом: 32-битная подпись могла совпасть
  // у изменившегося блока той же длины, и UI молча оставался устаревшим.
  if (old && old._rpbHtml === html) return;
  if (old && old._rpbHtml === undefined && old.getAttribute('data-sig') === sig) return;
  if (old && old.remove) old.remove();
  if (!html) return;
  const frag = '<span data-rpb="' + key + '" data-sig="' + sig + '" style="display:contents">' + html + '</span>';
  if (box.insertAdjacentHTML) box.insertAdjacentHTML('beforeend', frag);
  else box.innerHTML += frag;
  const node = box.querySelector ? box.querySelector('[data-rpb="' + key + '"]') : null;
  if (node) node._rpbHtml = html;
}
function ownProfile() { try { return ensureProfile(); } catch (e) { return false; } }
function curRel() { return current ? boundaryOf(rel(current.id)) : null; }

/* Без гостевого режима, второй рубеж: каждое действие города требует
   аккаунт + своего персонажа, даже если вызвано не из видимого UI. */
['openPerson', 'choose', 'sendMsg', 'dateAct', 'doJob', 'doEvent', 'claimDaily',
 'claimQuest', 'locAct', 'exchange', 'confirmCipher', 'gift', 'aiReport',
 'miniPick', 'openSealed', 'awardTrophy', 'askBuy', 'askDonate', 'askGift',
 'confirmShopAction',
 // v1.37: награды/состояние без guard-а при истёкшей сессии (XP, доверие,
 // ритуал, visited-локации, код plus-one) — тот же второй рубеж.
 'openMorningNote', 'arriveMeeting', 'cancelMeeting', 'rebookCold',
 'acceptRendezvous', 'resetMini', 'copyPlusOne', 'askSkipMusic',
 'downloadMeetingICS', 'setLoc', 'toggleMusic',
 'downloadSalonICS', 'quickMeeting', 'followLead',
 // v1.47: площадки/салон/код церемонии — ядро их тоже гардит, второй рубеж
 // на случай вызова не из UI при истёкшей сессии.
 'goVenue', 'venueMeet', 'venueOrder', 'planMeeting', 'invitePlusOne',
 'joinSalon', 'rsvpSalon', 'orderTrack', 'spotlightBeat',
 'copyCipher', 'copySerial'].forEach(name => {
  const orig = root[name];
  if (typeof orig !== 'function' || orig._rpB) return;
  const guarded = function () {
    if (!ownProfile()) return;
    return orig.apply(this, arguments);
  };
  guarded._rpB = true; guarded._rpBOrig = orig; root[name] = guarded;
});
/* Быстрый «гостевой» персонаж закрыт: с аккаунтом — анкета, без — вход. */
wrap('quickEnter', (orig, self, args) => {
  const u = typeof authUser === 'function' ? authUser() : null;
  if (u && state.profile && state.profile.ownerId === u.id) return orig.apply(self, args);
  return ownProfile();
});

/* --- церемония: сроки, отзыв согласия, партнёр тоже может передумать --- */
function ceremonyPrep(announce) {
  const r = curRel(); if (!r) return null;
  jealousyDecay(r, today());
  const ex = applyCeremonyExpiry(r, Date.now());
  if (announce && (ex.expiredYou || ex.expiredPartner)) {
    r.chat.push('✦ Mutual Cipher: подтверждение истекло (72 часа). Согласие должно быть свежим и свободным — подтвердите заново, когда будете готовы.');
    save();
  }
  if (announce && r.cipherPartner && !r.exchanged) {
    const st = ceremonyState(r, Date.now());
    if (st.reasons.length) {
      r.cipherPartner = false; r.cipherPartnerAt = 0; r.cipherPartnerWithdrawnAt = Date.now();
      r.chat.push(current.name + ': Я отзываю своё подтверждение церемонии: ' + st.reasons.join('; ') + '. Без спешки и давления — вернёмся к этому, когда всё будет на месте.');
      save();
    }
  }
  return r;
}
root.velvetWithdrawCipher = function () {
  if (typeof current === 'undefined' || !current || !ownProfile()) return;
  const r = curRel(); if (!r || r.exchanged) return;
  r.cipherYou = false; r.cipherYouAt = 0; r.cipherWithdrawnAt = Date.now();
  r.chat.push('✦ Вы отозвали своё подтверждение Mutual Cipher. Согласие должно быть свободным — церемония подождёт, контакты остаются закрыты.');
  save(); renderChat(); if (typeof exchange === 'function') exchange();
};
const exchangeGuarded = root.exchange;
root.exchange = function () {
  if (typeof exchangeGuarded !== 'function' || !ownProfile()) return;
  if (!current) return exchangeGuarded.apply(this, arguments);
  const r = ceremonyPrep(true);
  const out = exchangeGuarded.apply(this, arguments);
  const box = el('cipherBox');
  if (box && r && !r.exchanged && (r.cipherYou || r.cipherPartner)) {
    const st = ceremonyState(r, Date.now());
    const left = st.expiresAt ? Math.max(1, Math.round((st.expiresAt - Date.now()) / 3600000)) : 0;
    appendOnce(box, 'cipher-ttl', '<div class="lock" style="margin-top:10px"><small>Подтверждение действует 72 часа' +
      (left ? ' (осталось ~' + left + ' ч)' : '') + '. Передумать можно в любой момент до завершения церемонии.</small>' +
      (r.cipherYou ? '<div class="row" style="margin-top:8px"><button class="act" onclick="velvetWithdrawCipher()">Отозвать моё подтверждение</button></div>' : '') + '</div>');
  }
  return out;
};
root.exchange._rpB = true;
const confirmGuarded = root.confirmCipher;
root.confirmCipher = function (who) {
  if (typeof confirmGuarded !== 'function' || !ownProfile()) return;
  const r = current ? ceremonyPrep(true) : null;
  const prevYouAt = r ? (r.cipherYouAt || 0) : 0;
  const prevPartnerAt = r ? (r.cipherPartnerAt || 0) : 0;
  const prevWithdrawnAt = r ? (r.cipherWithdrawnAt || 0) : 0;
  const prevPartnerWithdrawnAt = r ? (r.cipherPartnerWithdrawnAt || 0) : 0;
  if (r && !r.exchanged) { // штамп свежести ставим до ядра: оно может завершить церемонию
    if (who === 'you' && !r.cipherYou) { r.cipherYouAt = Date.now(); r.cipherWithdrawnAt = 0; }
    if (who === 'partner' && !r.cipherPartner) { r.cipherPartnerAt = Date.now(); r.cipherPartnerWithdrawnAt = 0; }
  }
  const out = confirmGuarded.apply(this, arguments);
  // Ядро отказало (нет доверия/ревность/не unlocked): штамп не продлевает
  // чужое или несостоявшееся согласие — возвращаем прежние сроки.
  if (r && !r.exchanged) {
    if (who === 'you' && !r.cipherYou) { r.cipherYouAt = prevYouAt; r.cipherWithdrawnAt = prevWithdrawnAt; }
    if (who === 'partner' && !r.cipherPartner) { r.cipherPartnerAt = prevPartnerAt; r.cipherPartnerWithdrawnAt = prevPartnerWithdrawnAt; }
  }
  return out;
};
root.confirmCipher._rpB = true;

/* --- история: эпилог, статус церемонии, память пары с датами --- */
const renderStoryGuarded = root.renderStory;
root.renderStory = function () {
  // Ядро не загрузилось (SyntaxError/частичный деплой): no-op, а не второй
  // ReferenceError поверх пустого контента.
  if (typeof renderStoryGuarded !== 'function' || typeof current === 'undefined') return;
  if (current) ceremonyPrep(false);
  const out = renderStoryGuarded.apply(this, arguments);
  const box = el('story'); if (!box || !current) return out;
  const r = curRel(); if (!r) return out;
  if (r.chapter >= 3) {
    const end = rpEnding(r);
    const st = ceremonyState(r, Date.now());
    const status = r.exchanged ? 'Контакты открыты по взаимному согласию — навсегда.'
      : st.stage === 'ready' ? 'Церемония готова: нужны только два свободных подтверждения.'
      : st.stage === 'you' ? 'Вы подтвердили. Слово за партнёром — без давления и спешки.'
      : st.stage === 'partner' ? current.name + ' подтвердил(а). Ваше слово — свободно и без спешки.'
      : 'До церемонии осталось: ' + st.reasons.join('; ') + '.';
    appendOnce(box, 'story-extra', '<p><small>✦ <b>Эпилог.</b> ' + esc(epilogueText(end.key, current.name, end.branchCount, r.exchanged)) +
      '<br><b>Церемония:</b> ' + esc(status) + '</small></p>');
  } else {
    const path = rpPath(r);
    if (path.length) {
      const fmt = at => at ? new Date(at).toLocaleDateString('ru-RU') : '';
      appendOnce(box, 'story-extra', '<p><small>✦ Память пары: ' + path.map(p =>
        'глава ' + (p.ch + 1) + (fmt(p.at) ? ' · ' + fmt(p.at) : '')).join(' → ') +
        '. Партнёр помнит каждый выбор — следующая сцена зависит от него.</small></p>');
    }
  }
  return out;
};
root.renderStory._rpB = true;

/* --- анти-фарм: свидания, мини-игра, отдых, повторы в чате --- */
const dateActGuarded = root.dateAct;
root.dateAct = function (kind) {
  if (typeof dateActGuarded !== 'function' || !ownProfile()) return;
  if (kind === 'Комплимент') return dateActGuarded.apply(this, arguments); // комплимент — не свидание, кап не тратит
  if (!current) return dateActGuarded.apply(this, arguments);
  migrate();
  const cap = dateCapCheck(state.rp.dayLimits, current.id);
  if (!cap.ok) return note('✦ ' + cap.reason);
  const before = state.rp.stats.dates;
  const out = dateActGuarded.apply(this, arguments);
  if (state.rp.stats.dates > before) {
    const dl = state.rp.dayLimits;
    dl.dates = dl.dates || { total: 0, by: {} };
    dl.dates.total = (dl.dates.total || 0) + 1;
    dl.dates.by[current.id] = (dl.dates.by[current.id] || 0) + 1;
    save();
  }
  return out;
};
root.dateAct._rpB = true;

const miniPickGuarded = root.miniPick;
root.miniPick = function () {
  if (typeof miniPickGuarded !== 'function' || !ownProfile()) return;
  if (!current) return miniPickGuarded.apply(this, arguments);
  const r = rel(current.id);
  const ms = (typeof miniState === 'function') ? miniState() : r.mini;
  const suppress = miniSuppress(ms, r.miniRewardedRounds, r.miniRewardedDate, today());
  const prevPlayed = r.miniPlayedDate;
  if (suppress) r.miniPlayedDate = today(); // ядро не начислит XP/доверие повторно
  const out = miniPickGuarded.apply(this, arguments);
  if (suppress) {
    if (!ms || ms.round < 3) r.miniPlayedDate = prevPlayed;
  } else if (ms) {
    r.miniRewardedRounds = Math.max(r.miniRewardedRounds || 0, ms.round);
    r.miniRewardedDate = today();
  }
  save();
  return out;
};
root.miniPick._rpB = true;

const doJobGuarded = root.doJob;
root.doJob = function (i) {
  if (typeof doJobGuarded !== 'function' || !ownProfile()) return;
  const j = (typeof JOBS !== 'undefined') ? JOBS[i] : null;
  if (!j || j[1] >= 0) return doJobGuarded.apply(this, arguments);
  migrate();
  const jobsBefore = state.rp.stats.jobs, progBefore = state.rp.daily.prog.job || 0;
  const out = doJobGuarded.apply(this, arguments);
  state.rp.stats.jobs = jobsBefore; // отдых дома — не работа и не задание дня
  state.rp.daily.prog.job = progBefore;
  save();
  return out;
};
root.doJob._rpB = true;

const sendMsgGuarded = root.sendMsg;
root.sendMsg = function () {
  if (typeof sendMsgGuarded !== 'function' || !ownProfile()) return;
  const input = el('msg');
  if (input && current) {
    const t = input.value.trim();
    if (t.length >= 4) {
      // Последние две свои реплики — обратным сканом без аллокаций массива
      // на каждое сообщение (чат до 200 строк, sendMsg — горячий путь).
      const chat = rel(current.id).chat || [];
      let found = 0, same = true;
      for (let i = chat.length - 1; i >= 0 && found < 2; i--) {
        const m = chat[i];
        if (typeof m === 'string' && m.startsWith('Вы: ')) { found++; if (m.slice(4) !== t) same = false; }
      }
      if (found === 2 && same)
        return note('✦ ' + current.name + ' уже слышал(а) это дважды. Скажите что-то настоящее — доверие растёт от живых слов, а не повторов.');
    }
  }
  return sendMsgGuarded.apply(this, arguments);
};
root.sendMsg._rpB = true;

/* --- события: бонус идеального времени и погоды --- */
const doEventGuarded = root.doEvent;
root.doEvent = function (i) {
  if (typeof doEventGuarded !== 'function' || !ownProfile()) return;
  migrate();
  const before = state.rp.stats.events;
  const out = doEventGuarded.apply(this, arguments);
  if (state.rp.stats.events > before) {
    const dow = new Date().getDay(); // окно события — по локальному времени клиента
    const w = eventWindow(i, { hour: new Date().getHours(), dow, weatherName: weatherNow().name });
    if (w.ideal || w.rainyBonus) {
      xp(10); state.rp.rep = Math.min(999, (state.rp.rep || 0) + 1);
      const n = el('rpNote');
      if (n) n.textContent += ' ✦ Идеальное время (' + (w.rainyBonus && !w.ideal ? 'дождь и уют внутри' : w.label) + '): +10XP, репутация +1.';
      save();
    }
  }
  return out;
};
root.doEvent._rpB = true;

/* --- живые NPC: тема, стадия отношений, ревность, шабат, погода --- */
const npcReplyOrig = root.npcReply;
if (typeof npcReplyOrig === 'function' && !npcReplyOrig._rpB) {
  root.npcReply = function (n, t) {
    const low = String(t || '').toLowerCase();
    const r = rel(n.id);
    jealousyDecay(r, today());
    let turn = 0;
    for (const m of r.chat || []) if (typeof m === 'string' && m.startsWith('Вы: ')) turn++;
    let line = null;
    if (typeof subtleHint === 'function' && subtleHint(t)) line = null; // тонкие намёки — ядру
    else if (/помнишь|вспомни|не забыл|не забыла/.test(low) && r.memory && r.memory.lastChoice)
      line = memoryRecallLine(n.id, r.memory.lastChoice);
    else if (r.exchanged && turn % 2 === 1) line = EXCHANGED_LINES[n.id] || null;
    else if ((r.jealousy || 0) >= 45 && turn % 3 === 0) line = JEALOUSY_LINES[turn % JEALOUSY_LINES.length];
    else {
      const topics = TOPIC_LINES[n.id] || {};
      if (/боишься|чего боишься|страх|тревожит|волнуешься|уязвимость/.test(low)) line = topics.fear;
      else if (/что тебя радует|радует больше|счастье|счастлив|от чего тепло/.test(low)) line = topics.joy;
      else if (/кофе|кафе|есть|голод|вкусн|хумус|шакшук|кнафе/.test(low)) line = topics.coffee;
      else if (/море|набережн|закат|пляж|медуз/.test(low)) line = topics.sea;
      else if (/работ|бизнес|деньги|устал|смен|дедлайн/.test(low)) line = topics.work;
      else if (/кот(?:а|у|ом|е|ы|ов)?(?![а-яё])|кошк|собак|животн|питом|пёс|пес(?![а-яё])/.test(low)) line = topics.pets;
      else if (/семь|родител|мам[аеуы]|пап[аеуы]|брат|сестр/.test(low)) line = topics.family;
      else if (/мечта|мечты|цель в жизни|планы на будущее|кем хочешь стать/.test(low)) line = topics.dream;
      else if (/музык|песн|концерт|винил|джаз|плейлист|(^|[^а-яё])рок(?![а-яё])/.test(low)) line = topics.music;
      else if (/детств|когда ты был|когда ты была|школьн|вырос|выросла/.test(low)) line = topics.childhood;
      else if (/погод|жар|холодно|дожд|хамсин|мазган/.test(low)) {
        const w = weatherNow();
        line = 'У нас сейчас: ' + w.name.toLowerCase() + ', ' + w.temp + '°. ' +
          (w.name === 'Хамсин' ? 'Мазган, холодный сок и тень — израильский план выживания. Вечером станет легче.'
          : w.name === 'Лёгкий дождь' ? 'Дождь стучит по улочкам — самое время для уютного кафе и долгого разговора.'
          : w.name === 'Золотой закат' ? 'Небо над морем горит золотом. Такое нельзя пропускать вдвоём.'
          : 'Город сегодня добрый к прогулкам. Куда пойдём?');
      } else if (/шабат|пятниц|суббот|выходн/.test(low)) {
        const j = jerusalemParts();
        line = shabbatState(j.date, j.hour)
          ? 'Шабат шалом. Город выдыхает: семья, тишина и никаких дел. А наш разговор — как раз по-шабатнему тёплый.'
          : 'Пятница в Израиле — особый ритм: шук утром, семья вечером, город выдыхает перед шабатом. А твоя пятница какая?';
      } else if (r.chapter >= 3 && !r.exchanged && turn % 4 === 1) {
        const st = ceremonyState(r, Date.now());
        line = st.reasons.length
          ? 'Наша история завершена, и я это чувствую. До церемонии осталось: ' + st.reasons.join('; ') + '. Без спешки — мы дойдём.'
          : 'История и доверие на месте. Церемония — это про свободное согласие обоих. Я за церемонию, когда и ты будешь за неё. Без давления.';
      }
    }
    if (!line) line = npcReplyOrig(n, t);
    let lastPartner = null;
    for (let i = (r.chat || []).length - 1; i >= 0; i--) {
      const m = r.chat[i];
      if (typeof m === 'string' && m.startsWith(n.name + ': ')) { lastPartner = m; break; }
    }
    if (lastPartner && lastPartner.slice(n.name.length + 2) === line) {
      const lines = (typeof PERSONA !== 'undefined' && PERSONA[n.id] && PERSONA[n.id].lines) || [];
      const alt = lines.find(x => x !== line);
      if (alt) line = alt;
    }
    return line;
  };
  root.npcReply._rpB = true;
}
const npcMoodOrig = root.npcMood;
if (typeof npcMoodOrig === 'function' && !npcMoodOrig._rpB) {
  root.npcMood = function (n) {
    let s = npcMoodOrig(n);
    const r = state.rel[n.id];
    if (r) {
      jealousyDecay(r, today());
      s += r.exchanged ? ' · контакты открыты, вы пара города'
        : r.chapter >= 3 ? ' · история завершена, впереди церемония'
        : r.chapter > 0 ? ' · глава ' + (r.chapter + 1) + ' из 3 вашей истории' : '';
      if ((r.jealousy || 0) >= 45) s += ' · тревожно, нужна забота';
    }
    const j = jerusalemParts();
    if (shabbatState(j.date, j.hour)) s += ' · шабатний ритм города';
    return s;
  };
  root.npcMood._rpB = true;
}

/* --- время/погода клиента: свежесть и честное отображение --- */
const weatherNowOrig = root.weatherNow;
if (typeof weatherNowOrig === 'function' && !weatherNowOrig._rpB) {
  root.weatherNow = function () {
    try {
      const fresh = weatherEntryFor(
        (typeof clientWeather !== 'undefined') ? clientWeather : null,
        (typeof clientWeatherAt !== 'undefined') ? clientWeatherAt : 0,
        Date.now(), WEATHERS, new Date().getHours());
      if (fresh) return fresh;
      if (typeof clientWeather !== 'undefined' && clientWeather) {
        const d = new Date(); // устаревшая реальная погода не врёт: игровая по локальному времени клиента
        return WEATHERS[(d.getDate() * 3 + Math.floor(d.getHours() / 4)) % WEATHERS.length];
      }
    } catch (e) { /* ядро ниже */ }
    return weatherNowOrig();
  };
  root.weatherNow._rpB = true;
}
const renderWeatherOrig = root.renderWeather;
if (typeof renderWeatherOrig === 'function' && !renderWeatherOrig._rpB) {
  root.renderWeather = function () {
    const out = renderWeatherOrig.apply(this, arguments);
    const box = el('weatherBox'); if (!box) return out;
    const j = jerusalemParts();
    const sh = shabbatState(j.date, j.hour);
    const stale = (typeof clientWeather !== 'undefined' && clientWeather &&
      Date.now() - ((typeof clientWeatherAt !== 'undefined') ? clientWeatherAt : 0) > 90 * 60 * 1000);
    appendOnce(box, 'weather-extra', sh
      ? '<small>✦ Шабат шалом: город в тихом ритме, игровой день VELVET считается по Иерусалиму.</small>'
      : stale ? '<small>Погода давно не обновлялась — город временно живёт по игровой погоде. Нажмите «Моя погода» для синхронизации.</small>' : '');
    return out;
  };
  root.renderWeather._rpB = true;
}

/* --- merge: анти-фарм счётчики и надгробия не откатываются старым снимком --- */
const mergeOrig = root.mergeStates;
if (typeof mergeOrig === 'function' && !mergeOrig._rpB) {
  root.mergeStates = function (local, remote) {
    const out = mergeOrig(local, remote);
    try {
      const sides = [local || {}, remote || {}];
      Object.entries(out.rel || {}).forEach(([id, r]) => {
        const a = (sides[0].rel || {})[id] || {}, b = (sides[1].rel || {})[id] || {};
        if (r.trustDay && a.trustDay && b.trustDay && a.trustDay.date === b.trustDay.date) {
          r.trustDay._total = Object.keys(TRUST_CAPS).reduce((s, k) => s + (r.trustDay[k] || 0), 0);
        }
        r.lastChapterDate = [a.lastChapterDate, b.lastChapterDate].filter(Boolean).sort().pop() || r.lastChapterDate;
        r.jealousy = Math.max(a.jealousy || 0, b.jealousy || 0, r.jealousy || 0);
        r.cipherYouAt = Math.max(a.cipherYouAt || 0, b.cipherYouAt || 0);
        r.cipherPartnerAt = Math.max(a.cipherPartnerAt || 0, b.cipherPartnerAt || 0);
        r.cipherWithdrawnAt = Math.max(a.cipherWithdrawnAt || 0, b.cipherWithdrawnAt || 0);
        r.cipherPartnerWithdrawnAt = Math.max(a.cipherPartnerWithdrawnAt || 0, b.cipherPartnerWithdrawnAt || 0);
        if (!r.exchanged) applyCeremonyExpiry(r, Date.now());
        if (a.miniRewardedDate && a.miniRewardedDate === b.miniRewardedDate) {
          r.miniRewardedDate = a.miniRewardedDate;
          r.miniRewardedRounds = Math.max(a.miniRewardedRounds || 0, b.miniRewardedRounds || 0);
        }
      });
      const dlA = (sides[0].rp || {}).dayLimits || {}, dlB = (sides[1].rp || {}).dayLimits || {};
      if (out.rp && dlA.date && dlA.date === dlB.date) {
        out.rp.dayLimits = out.rp.dayLimits || { date: dlA.date };
        out.rp.dayLimits.events = [...new Set([...(dlA.events || []), ...(dlB.events || [])])].slice(0, 3);
        const by = {};
        [dlA.dates, dlB.dates].forEach(d => Object.entries((d && d.by) || {})
          .forEach(([k, v]) => { by[k] = Math.max(by[k] || 0, v || 0); }));
        out.rp.dayLimits.dates = { by, total: Math.max((dlA.dates || {}).total || 0, (dlB.dates || {}).total || 0, Object.values(by).reduce((s, v) => s + v, 0)) };
      }
      const wA = (sides[0].rp || {}).weekly, wB = (sides[1].rp || {}).weekly;
      if (out.rp && (wA || wB)) {
        if (wA && wB && wA.week === wB.week) {
          const done = {}; [wA.done, wB.done].forEach(d => Object.entries(d || {}).forEach(([k, v]) => { if (v) done[k] = true; })); // true побеждает: false не воскрешает награду
          const base = {};
          ['chats', 'gifts', 'dates', 'chapters', 'jobs', 'events', 'buys'].forEach(k => {
            base[k] = Math.min((wA.base || {})[k] || 0, (wB.base || {})[k] || 0);
          });
          out.rp.weekly = Object.assign({}, wA, { done, base,
            totalDone: Math.max(wA.totalDone || 0, wB.totalDone || 0) });
        } else out.rp.weekly = ((wB && wB.week) || '') > ((wA && wA.week) || '') ? wB : wA;
      }
    } catch (e) { /* merge ядра уже состоялся */ }
    return out;
  };
  root.mergeStates._rpB = true;
}

/* --- недельные задания и дополнительные достижения --- */
function ensureWeekly() {
  migrate();
  const wk = weekKey(today());
  const stats = state.rp.stats;
  if (!state.rp.weekly || state.rp.weekly.week !== wk) {
    const prevTotal = (state.rp.weekly && state.rp.weekly.totalDone) || 0;
    state.rp.weekly = { week: wk, base: Object.assign({}, stats), done: {}, totalDone: prevTotal };
  }
  return state.rp.weekly;
}
root.velvetClaimWeekly = function (id) {
  if (!ownProfile()) return;
  const w = ensureWeekly();
  const q = weeklyQuests(w.week).find(x => x[0] === id);
  if (!q || (w.done[id] && claimSeen('quest-weekly-' + w.week + '-' + id))) return;
  const prog = (state.rp.stats[q[3]] || 0) - (w.base[q[3]] || 0);
  if (prog < q[4]) return rpNote('Недельное задание ещё не выполнено: ' + Math.max(0, prog) + '/' + q[4] + '.');
  const cid = 'quest-weekly-' + w.week + '-' + id;
  const got = grantCoins(q[5], 'Недельное задание: ' + q[1], cid);
  if (!got && !claimSeen(cid)) return rpNote('Кошелёк полон (999999◆): награда не сгорела, заберёте после траты.');
  if (!w.done[id]) w.totalDone = (w.totalDone || 0) + 1;
  w.done[id] = true;
  if (got) xp(30);
  rpNote(got ? 'Недельное задание выполнено: +' + q[5] + '◆' : 'Награда недельного задания уже получена ранее.');
  save(); renderRP();
};
function renderWeeklyAndAchievements() {
  if (!state.profile) return;
  // Скрытый профиль не пересобираем на каждый save() в чате/городе:
  // при входе в профиль renderRP ядра + эта обёртка дадут свежий блок.
  const rpBox = el('rpBox');
  if (rpBox && rpBox.classList && rpBox.classList.contains('sectionOff')) return;
  const w = ensureWeekly();
  const qBox = el('quests');
  if (qBox) {
    appendOnce(qBox, 'weekly', '<p><small>✦ <b>Неделя ' + esc(w.week) + '</b> · задания обновляются каждый понедельник по игровому дню Иерусалима.</small></p>' +
      weeklyQuests(w.week).map(q => {
        const prog = Math.min(q[4], Math.max(0, (state.rp.stats[q[3]] || 0) - (w.base[q[3]] || 0)));
        const done = w.done[q[0]] && claimSeen('quest-weekly-' + w.week + '-' + q[0]); // done без надгробия (полный кошелёк): кнопка живая
        return '<div class="quest"><span><b>' + esc(q[1]) + '</b><br><small>' + esc(q[2]) + ' · ' +
          prog + '/' + q[4] + ' · награда ' + q[5] + '◆</small></span>' +
          '<button class="act" ' + (done || prog < q[4] ? 'disabled' : '') +
          ' onclick="velvetClaimWeekly(\'' + q[0] + '\')">' + (done ? 'Получено' : 'Забрать') + '</button></div>';
      }).join(''));
  }
  const aBox = el('achieve');
  if (aBox) {
    const rels = Object.values(state.rel || {});
    const extra = [
      ['Золотой финал церемонии', rels.some(r => r.exchanged && (r.exchangedTrust || 0) >= 85)],
      ['Ветка доведена до конца', rels.some(r => rpPath(r).filter(p => p.i === 3).length >= 2)],
      ['Три финала историй', rels.filter(r => r.chapter >= 3).length >= 3],
      ['Весь город · 8 локаций', Object.keys(state.rp.visited || {}).length >= 8],
      ['Неделя в городе · 3 задания', (w.totalDone || 0) >= 3],
      ['Три церемонии города', rels.filter(r => r.exchanged).length >= 3],
      ['Городской романтик · 10 свиданий', ((state.rp.stats || {}).dates || 0) >= 10],
      ['Доверие 85 · золотая высота', rels.some(r => (r.trust || 0) >= 85)],
      ['Пять финалов историй', rels.filter(r => r.chapter >= 3).length >= 5],
      ['Доверие 100 · абсолют', rels.some(r => (r.trust || 0) >= 100)],
      ['Неделя за неделей · 9 заданий', (w.totalDone || 0) >= 9],
      ['Щедрое сердце · 10 подарков', ((state.rp.stats || {}).gifts || 0) >= 10],
      ['Голос города · 100 сообщений', ((state.rp.stats || {}).chats || 0) >= 100],
      ['Семь финалов историй', rels.filter(r => r.chapter >= 3).length >= 7],
      ['Голос города · 250 сообщений', ((state.rp.stats || {}).chats || 0) >= 250],
      ['Щедрое сердце · 25 подарков', ((state.rp.stats || {}).gifts || 0) >= 25]];
    appendOnce(aBox, 'achieve-extra', extra.filter(a => a[1]).map(a =>
      '<span class="chip on" style="display:inline-block;margin:4px">' + ICON('trophy', 'icSm') + ' ' + esc(a[0]) + '</span>').join(''));
  }
  const evBox = el('events');
  if (evBox && evBox.children) {
    const dow = new Date().getDay();
    Array.prototype.forEach.call(evBox.children, (btn, i) => {
      const wnd = eventWindow(i, { hour: new Date().getHours(), dow, weatherName: weatherNow().name });
      appendOnce(btn, 'ideal', wnd.ideal
        ? '<br><small>✦ сейчас идеальное время: ' + esc(wnd.label) + ' · бонус +10XP</small>' : '');
    });
  }
}
const renderRPOrig = root.renderRP;
if (typeof renderRPOrig === 'function' && !renderRPOrig._rpB) {
  root.renderRP = function () {
    const out = renderRPOrig.apply(this, arguments);
    try { renderWeeklyAndAchievements(); } catch (e) { /* профиль ещё не создан */ }
    return out;
  };
  root.renderRP._rpB = true;
}

/* Первичный рендер с новыми блоками, если персонаж уже есть. */
try { if (state.profile) renderRP(); } catch (e) { /* следующий рендер ядра подхватит */ }
})(typeof window !== 'undefined' ? window : globalThis);
