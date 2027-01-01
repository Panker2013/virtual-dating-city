// VELVET Gemini Neon 6 tests: salon countdown/RSVP, spotlight, morning note, plus-one, flip keycard.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sw = fs.readFileSync(new URL('../sw.js', import.meta.url), 'utf8');

function extractFn(name) {
  const start = html.indexOf(`function ${name}(`);
  assert(start >= 0, `function ${name} not found`);
  let i = html.indexOf('{', start), depth = 0;
  for (let j = i; j < html.length; j++) {
    if (html[j] === '{') depth++;
    else if (html[j] === '}' && --depth === 0) return html.slice(start, j + 1);
  }
  throw new Error(`unbalanced ${name}`);
}

const ctx = { console };
vm.createContext(ctx);
vm.runInContext([
  extractFn('salonNextDate'),
  extractFn('salonHash'),
  extractFn('salonCountdown'),
  extractFn('salonGuestNames'),
  extractFn('spotlightIndex'),
  extractFn('morningNoteInfo'),
  extractFn('plusOneCode'),
].join('\n'), ctx);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };

t('salon countdown to Thursday 21:00 Jerusalem', () => {
  // 2027-01-01 Friday 20:00 -> Thu 2027-01-07 21:00 = 6d 1h
  const c = ctx.salonCountdown('2027-01-01', 20, 0, 0);
  assert.equal(c.date, '2027-01-07'); assert.equal(c.live, false);
  assert.equal(c.days, 6); assert.equal(c.hours, 1); assert.equal(c.minutes, 0);
  const soon = ctx.salonCountdown('2027-01-07', 20, 59, 30);
  assert.equal(soon.totalSeconds, 30);
  const live = ctx.salonCountdown('2027-01-07', 21, 30, 0);
  assert.equal(live.live, true); assert.equal(live.hours, 1); assert.equal(live.minutes, 30);
  const after = ctx.salonCountdown('2027-01-07', 23, 0, 0);
  assert.equal(after.date, '2027-01-14'); assert.equal(after.live, false);
});

t('RSVP guest list deterministic, 6 unique residents', () => {
  const names = ['Маша','Ноа','Давид','София','Итай','Лена','Яэль','Алекс','Омар','Борис'];
  const a = ctx.salonGuestNames('2027-01-07', names);
  assert.deepEqual(a, ctx.salonGuestNames('2027-01-07', names));
  assert.equal(a.length, 6); assert.equal(new Set(a).size, 6);
  assert.notDeepEqual(a, ctx.salonGuestNames('2027-01-14', names));
});

t('spotlight person deterministic per salon date', () => {
  assert.equal(ctx.spotlightIndex('2027-01-07', 10), ctx.spotlightIndex('2027-01-07', 10));
  assert.ok(ctx.spotlightIndex('2027-01-07', 10) >= 0 && ctx.spotlightIndex('2027-01-07', 10) < 10);
  assert.equal(ctx.spotlightIndex('2027-01-07', 0), 0);
});

t('morning-after note unlocks Friday 10:00, not before', () => {
  // salon Thu 2027-01-07 -> Friday 2027-01-08 10:00
  assert.deepEqual({ ...ctx.morningNoteInfo('2027-01-07', '2027-01-07', 22) },
    { unlockDate: '2027-01-08', unlockTime: '10:00', available: false });
  assert.equal(ctx.morningNoteInfo('2027-01-07', '2027-01-08', 9).available, false);
  assert.equal(ctx.morningNoteInfo('2027-01-07', '2027-01-08', 10).available, true);
  assert.equal(ctx.morningNoteInfo('2027-01-07', '2027-01-09', 0).available, true);
});

t('plus-one pass code deterministic and person-specific', () => {
  const a = ctx.plusOneCode('2027-01-07', 'noa', 'VK-2027-ABC123-X');
  assert.equal(a, ctx.plusOneCode('2027-01-07', 'noa', 'VK-2027-ABC123-X'));
  assert.match(a, /^VP-0107-[A-Z0-9]{5}$/);
  assert.notEqual(a, ctx.plusOneCode('2027-01-07', 'masha', 'VK-2027-ABC123-X'));
});

t('version 1.22.0 changelog and build are wired', () => {
  assert(html.includes("const APP_VERSION='1.22.0'"));
  assert(html.includes("const APP_BUILD='velvet-v25-max'"));
  assert(sw.includes("const VERSION = 'velvet-v25-max'"));
  for (const needle of ['Salon обратный отсчёт', 'Spotlight Beats', 'Morning-After Sealed Note',
    'Plus-One Velvet Pass', 'Keycard переворачивается'])
    assert(html.includes(needle), `missing changelog ${needle}`);
});

t('salon UI: countdown, RSVP list, spotlight, note, plus-one wired', () => {
  for (const needle of ['id="salonCountdown"', 'Список гостей · RSVP', 'function invitePlusOne(btn)',
    'function copyPlusOne()', 'function spotlightBeat(', 'function openMorningNote(btn)',
    'state.salonPlusOne', 'state.salonSpotlight', 'state.morningNote',
    'trustAwarded', 'запечатана до пятницы 10:00'])
    assert(html.includes(needle), `missing ${needle}`);
  // spotlight/note rewards are once-per-salon guarded
  assert(html.includes("state.salonSpotlight.date===info.date"));
  assert(html.includes('state.morningNote.openedAt'));
});

t('keycard flips with back side, keyboard accessible', () => {
  for (const needle of ['function flipKeycard()', 'keyFlipInner', 'keyBack', 'aria-pressed',
    'Обратная сторона ключа', 'карта перевернётся', 'prefers-reduced-motion'])
    assert(html.includes(needle), `missing ${needle}`);
});

console.log(`\nTOTAL ${passed} gemini-neon-6 tests passed`);
