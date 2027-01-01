// VELVET Gemini Neon 7 tests: hardening only — morning note, plus-one, spotlight, keycard flip, performance.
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
function extractConst(name) {
  const start = html.indexOf(`const ${name}=`);
  assert(start >= 0, `const ${name} not found`);
  const end = html.indexOf(';\n', start);
  return html.slice(start, end + 1);
}

const ctx = { console };
vm.createContext(ctx);
vm.runInContext([
  extractFn('salonHash'),
  extractFn('validSalonDate'),
  extractFn('normPersonName'),
  extractFn('isSelfPlusOne'),
  extractFn('morningNoteAuthorIndex'),
  extractFn('salonEarliest'),
  extractFn('plusOneCode'),
  extractConst('CONTACT_RE'),
  extractConst('DIGIT_WORDS'),
  extractConst('DIGIT_WORDS_EN'),
  extractFn('stripBenign'),
  extractFn('looksLikeContact'),
  // intimate moderation block
  html.slice(html.indexOf('// INTIMATE-MODERATION-START'), html.indexOf('// INTIMATE-MODERATION-END')),
].join('\n'), ctx);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };

t('validSalonDate: only real Thursdays', () => {
  assert.equal(ctx.validSalonDate('2027-01-07'), true); // Thursday
  assert.equal(ctx.validSalonDate('2027-01-08'), false); // Friday
  assert.equal(ctx.validSalonDate('2027-02-30'), false);
  assert.equal(ctx.validSalonDate('07.01.2027'), false);
  assert.equal(ctx.validSalonDate(''), false);
  assert.equal(ctx.validSalonDate(null), false);
});

t('plus-one: not to self by id, owner, auth or name', () => {
  const npc = { id: 'masha', name: 'Маша' };
  assert.equal(ctx.isSelfPlusOne(npc, { name: 'Андрей', characterId: 'c1', ownerId: 'u1' }, 'u1'), false);
  assert.equal(ctx.isSelfPlusOne(npc, { name: 'Маша' }, ''), true);
  assert.equal(ctx.isSelfPlusOne(npc, { name: '  маша! ' }, ''), true);
  assert.equal(ctx.isSelfPlusOne({ id: 'c1', name: 'Другой' }, { name: 'Андрей', characterId: 'c1' }, ''), true);
  assert.equal(ctx.isSelfPlusOne({ id: 'u1', name: 'Другой' }, { name: 'Андрей', ownerId: 'u1' }, ''), true);
  assert.equal(ctx.isSelfPlusOne(null, { name: 'Андрей' }, ''), true);
});

t('morning note author: deterministic, never spotlight index', () => {
  for (const date of ['2027-01-07', '2027-01-14', '2027-02-04']) {
    for (let spot = 0; spot < 10; spot++) {
      const idx = ctx.morningNoteAuthorIndex(date, 'VK-2027-ABC123-X', 10, spot);
      assert.ok(idx >= 0 && idx < 10);
      assert.notEqual(idx, spot);
      assert.equal(idx, ctx.morningNoteAuthorIndex(date, 'VK-2027-ABC123-X', 10, spot));
    }
  }
});

t('morning note text passes contact + intimate filters', () => {
  const texts = [
    'Вчера в салоне город говорил тише — и я услышал(а) тебя лучше. Спасибо за вечер. Продолжим историю?',
    'Ты открыл(а) записку. Значит, вчерашний вечер был настоящим. Продолжим историю?',
  ];
  for (const text of texts) {
    assert.equal(ctx.looksLikeContact(text), false, text);
    assert.notEqual(ctx.intimateLevel(text), 'explicit', text);
  }
  // filter itself still bites
  assert.equal(ctx.looksLikeContact('мой телефон 0508593880'), true);
  assert.equal(ctx.intimateLevel('давай секс'), 'explicit');
});

t('merge earliest wins: one-time plus-one / one spotlight gesture', () => {
  const first = { date: '2027-01-07', personId: 'noa', at: 100 };
  const later = { date: '2027-01-07', personId: 'masha', at: 200 };
  assert.equal(ctx.salonEarliest(first, later), first);
  assert.equal(ctx.salonEarliest(later, first), first);
  const nextWeek = { date: '2027-01-14', personId: 'masha', at: 50 };
  assert.equal(ctx.salonEarliest(first, nextWeek), nextWeek);
  assert.equal(ctx.salonEarliest(null, first), first);
  assert.equal(ctx.salonEarliest(first, null), first);
});

t('version 1.22.0 changelog and build are wired', () => {
  assert(html.includes("const APP_VERSION='1.22.0'"));
  assert(html.includes("const APP_BUILD='velvet-v25-max'"));
  assert(sw.includes("const VERSION = 'velvet-v25-max'"));
  for (const needle of ['VELVET 1.20.1 · hardening без новых фич',
    'Morning Note без спойлера до открытия', 'Plus-One одноразовый и не самому себе',
    'Spotlight — строго один жест', 'Keycard flip плавный на iOS'])
    assert(html.includes(needle), `missing changelog ${needle}`);
});

t('morning note: sealed state stores no author, no spoiler in UI', () => {
  assert(html.includes("state.morningNote={date:info.date,personId:'',openedAt:0}"));
  assert(!html.includes("personId:salonSpotlightPerson(info.date).id"));
  // sealed branch must not reference author name/text
  const sealed = html.slice(html.indexOf("else noteHtml=`<div class=\"noteCard\">"),
    html.indexOf("const passUsed="));
  assert(!sealed.includes('author'), 'sealed note leaks author');
  assert(!sealed.includes('Вчера в салоне'), 'sealed note leaks text');
  // tampered early/future opening re-seals in migrate
  assert(html.includes('state.morningNote.openedAt<unlockUtc'));
  assert(html.includes('morningNoteBusy'));
});

t('plus-one: one-time, no change, consumed on entry, copy guards', () => {
  for (const needle of ['plusOneBusy', 'usedAt', 'гостя сменить нельзя',
    'Себя plus-one пригласить нельзя', 'Пропуск уже использован',
    'state.salonPlusOne.usedAt=Date.now()', "plus.date!==info.date"])
    assert(html.includes(needle), `missing ${needle}`);
  assert(!html.includes('Сменить гостя'), 'guest change must be gone');
  assert(!html.includes('trustAwarded:!!(prev&&prev.trustAwarded)'), 'change-guest trust path must be gone');
});

t('spotlight: exactly one gesture, joined-only, valid choice', () => {
  for (const needle of ['spotlightBusy', "state.salonJoinedDate!==info.date",
    'Number.isInteger(choice)', "document.querySelectorAll('.spotBtn')",
    'if(!open.length)return null'])
    assert(html.includes(needle), `missing ${needle}`);
});

t('keycard flip: iOS grid faces, webkit 3d, aria, no rebuild on save', () => {
  for (const needle of ['-webkit-transform-style:preserve-3d', '-webkit-perspective:1200px',
    'display:grid', 'grid-area:1/1', 'touch-action:manipulation',
    'foundingSig', "e.classList.add('flipping')", 'aria-hidden'])
    assert(html.includes(needle), `missing ${needle}`);
  assert(!html.includes('.keyBack{position:absolute'), 'absolute back face must be gone');
});

t('performance: salon render cache, countdown only on meetings', () => {
  for (const needle of ['salonSig', 'updateSalonCountdown(info)',
    "curSection!=='meetings'", 'jerusalemFmt', 'clockFmt'])
    assert(html.includes(needle), `missing ${needle}`);
});

t('migrate hardens tampered salon state', () => {
  const ctx2 = {
    console, state: null,
    today: () => '2027-01-01',
    authUser: () => null,
    NPCS: [{ id: 'masha', name: 'Маша' }, { id: 'noa', name: 'Ноа' }],
    LOCATIONS: { 'Кафе': {}, 'Парк': {} },
    COLORS: { skin: ['#f2c9a4'], hairColor: ['#3a2415'], outfit: ['#101827'] },
    BOUTIQUE: [{ id: 'roses', name: 'Букет роз', giftable: true }],
  };
  vm.createContext(ctx2);
  vm.runInContext([
    extractFn('clampN'), extractFn('clampInt'),
    extractConst('HOME_TIER'), extractConst('CAR_TIER'), extractConst('TRUST_CAPS'),
    extractFn('shopItem'),
    'const COIN_START=600,COIN_CAP=999999,LEDGER_MAX=300;',
    extractFn('ledgerBalance'), extractFn('ensureLedger'), extractFn('foundingSerial'),
    extractFn('salonHash'), extractFn('validSalonDate'), extractFn('normPersonName'),
    extractFn('isSelfPlusOne'), extractFn('plusOneCode'), extractFn('morningNoteInfo'),
    extractFn('migrate'),
  ].join('\n'), ctx2);
  const base = () => ({
    coins: 600, inventory: [], bag: {}, transactions: [],
    profile: { name: 'Андрей', age: 30, skin: '#f2c9a4', hairColor: '#3a2415', outfit: '#101827' },
    rel: {}, rp: {},
  });
  // tampered code is recomputed, usedAt survives
  ctx2.state = { ...base(), salonPlusOne: { date: '2027-01-07', personId: 'noa', code: 'VP-HACKED', at: Date.now() - 1000, trustAwarded: true, usedAt: Date.now() } };
  ctx2.migrate();
  assert.notEqual(ctx2.state.salonPlusOne.code, 'VP-HACKED');
  assert.equal(ctx2.state.salonPlusOne.code,
    ctx2.plusOneCode('2027-01-07', 'noa', ctx2.state.founding.serial));
  assert.ok(ctx2.state.salonPlusOne.usedAt > 0);
  // inviting yourself (same name) is dropped
  ctx2.state = { ...base(), profile: { name: 'Маша', age: 27, skin: '#f2c9a4', hairColor: '#3a2415', outfit: '#101827' },
    salonPlusOne: { date: '2027-01-07', personId: 'masha', code: 'VP-X', at: Date.now(), trustAwarded: false, usedAt: 0 } };
  ctx2.migrate();
  assert.equal(ctx2.state.salonPlusOne, null);
  // spotlight gesture before the salon / invalid choice is dropped
  ctx2.state = { ...base(), salonSpotlight: { date: '2027-01-07', personId: 'noa', choice: 'аплодисменты', at: Date.parse('2027-01-07T10:00:00Z') } };
  ctx2.migrate();
  assert.equal(ctx2.state.salonSpotlight, null);
  ctx2.state = { ...base(), salonSpotlight: { date: '2027-01-07', personId: 'noa', choice: 'взлом', at: Date.now() } };
  ctx2.migrate();
  assert.equal(ctx2.state.salonSpotlight, null);
  // morning note opened before Friday 10:00 re-seals without author
  ctx2.state = { ...base(), morningNote: { date: '2027-01-07', personId: 'noa', openedAt: Date.parse('2027-01-07T22:00:00Z') } };
  ctx2.migrate();
  assert.equal(ctx2.state.morningNote.openedAt, 0);
  assert.equal(ctx2.state.morningNote.personId, '');
  // legitimately opened note keeps author
  ctx2.state = { ...base(), morningNote: { date: '2026-12-31', personId: 'noa', openedAt: Date.parse('2027-01-01T08:00:00Z') } };
  ctx2.migrate();
  assert.equal(ctx2.state.morningNote.personId, 'noa');
  assert.ok(ctx2.state.morningNote.openedAt > 0);
});

console.log(`\nTOTAL ${passed} gemini-neon-7 tests passed`);
