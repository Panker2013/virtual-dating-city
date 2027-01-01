// VELVET pass C (логика/экономика/сервер/производительность + v1.23.1):
// награды не сгорают при полном кошельке, exchangedTrust-доказательство,
// скидка не сгорает без оплаты, NaN не отравляет доверие, SQL q7-q11 и
// replay-ключи, лёгкий precache/таймеры, версия синхронна везде.
// Run: node tests/pass-c.test.mjs
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sql = fs.readFileSync(new URL('../supabase.sql', import.meta.url), 'utf8');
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
  const m = html.match(new RegExp(`const ${name}=[^;]+;`));
  assert(m, `const ${name} not found`);
  return m[0];
}

let seq = 0;
const ctx = {
  console, state: null, migrate() {},
  today: () => '2027-01-01',
  txId: (p) => `${p}-test-${++seq}`,
};
vm.createContext(ctx);
vm.runInContext([
  extractFn('clampN'), extractFn('clampInt'),
  extractConst('TRUST_CAPS'),
  extractFn('trustDayOf'), extractFn('trustRoom'), extractFn('addTrust'),
  'const COIN_START=600,COIN_CAP=999999,LEDGER_MAX=300;',
  extractConst('CLAIM_ID_RE'),
  extractFn('ledgerBalance'), extractFn('ensureLedger'),
  extractFn('claimSeen'), extractFn('claimRemember'),
  extractFn('grantCoins'), extractFn('spendCoins'),
].join('\n'), ctx);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };

t('full wallet: claim is not burned, retry after spend credits once', () => {
  ctx.state = { coins: 999999, transactions: [] };
  ctx.ensureLedger();
  assert.equal(ctx.grantCoins(120, 'daily', 'daily-2027-01-01-chapter'), 0);
  assert.equal(ctx.claimSeen('daily-2027-01-01-chapter'), false, 'tombstone must not burn');
  assert.equal(ctx.spendCoins(500, 'roses', 'buy-roses-1'), true);
  assert.equal(ctx.grantCoins(120, 'daily', 'daily-2027-01-01-chapter'), 120);
  assert.equal(ctx.grantCoins(120, 'daily', 'daily-2027-01-01-chapter'), 0);
});

t('addTrust: NaN trust / hostile trustDay do not poison the cap', () => {
  const r = { trust: NaN, trustDay: { date: '2027-01-01', chat: NaN } };
  const got = ctx.addTrust(r, 5, 'chat');
  assert(Number.isFinite(got) && Number.isFinite(r.trust));
  assert.equal(r.trust, 5);
  assert(Number.isFinite(r.trustDay.chat));
  const r2 = { trust: 'abc' };
  assert.equal(ctx.addTrust(r2, 4, 'chat'), 4);
  assert.equal(r2.trust, 4);
});

t('claimDaily/claimQuest/mini guard wallet-full before marking done', () => {
  for (const needle of [
    "if(!got&&!claimSeen(cid))return rpNote('Кошелёк полон",
    "if(!got&&!claimSeen('quest-'+id))return rpNote('Кошелёк полон",
    'if(got||claimSeen(mid)){r.miniRewardDate=today()',
    'if(useDiscount)reg.discountDate=today(); // скидка сгорает только после успешной оплаты',
  ]) assert(html.includes(needle), `missing ${needle}`);
  // discount must not be consumed before the spend check anymore
  assert(!html.includes("reg.discountDate=today();discountNote"), 'discount burns before payment again');
});

t('super-logic: exchangedTrust stamped at ceremony, terminal in migrate/merge', () => {
  assert(html.includes('r.exchanged=true;r.exchangedAt=Date.now();r.exchangedTrust=r.trust;'));
  assert(html.includes('r.exchangedTrust>=60||r.trust>=60||r.exchangedAt>0'));
  assert(html.includes('exchangedTrust:Math.max(clampInt(rr.exchangedTrust,0,100,0)'));
  // ceremony still gated by unlocked() = 3 chapters + trust 60, both confirms
  assert(html.includes('function unlocked(r){return r.chapter>=3&&r.trust>=60}'));
  assert(html.includes("if(!unlocked(r)){note('✦ Церемония остановлена"));
});

t('migrate: exchanged without trust proof resets, legacy pair keeps contacts', () => {
  const ctx2 = {
    console, state: null, today: () => '2027-01-01',
    NPCS: [{ id: 'masha' }, { id: 'noa' }, { id: 'david' }, { id: 'sofia' }],
    LOCATIONS: { 'Кафе': {} },
    COLORS: { skin: ['#f2c9a4'], hairColor: ['#3a2415'], outfit: ['#101827'] },
    BOUTIQUE: [{ id: 'roses', name: 'Букет роз', giftable: true }],
    authUser: () => null,
  };
  vm.createContext(ctx2);
  vm.runInContext([
    extractFn('clampN'), extractFn('clampInt'),
    extractConst('HOME_TIER'), extractConst('CAR_TIER'), extractConst('TRUST_CAPS'),
    extractFn('shopItem'),
    'const COIN_START=600,COIN_CAP=999999,LEDGER_MAX=300;',
    extractConst('CLAIM_ID_RE'),
    extractFn('ledgerBalance'), extractFn('ensureLedger'), extractFn('foundingSerial'),
    extractFn('salonHash'), extractFn('validSalonDate'), extractFn('normPersonName'),
    extractFn('isSelfPlusOne'), extractFn('plusOneCode'), extractFn('morningNoteInfo'),
    extractFn('migrate'),
  ].join('\n'), ctx2);
  ctx2.state = {
    coins: 600, transactions: [], profile: null, inventory: [], bag: {},
    rel: {
      // forged: ciphers+chapter but trust 10, no stamp, no timestamp
      masha: { trust: 10, chapter: 3, exchanged: true, cipherYou: true, cipherPartner: true, chat: [] },
      // legit new: trust dropped after ceremony, stamp proves 72
      noa: { trust: 25, chapter: 3, exchanged: true, cipherYou: true, cipherPartner: true, exchangedTrust: 72, exchangedAt: 1000, chat: [] },
      // legacy legit: no stamp, exchangedAt present, trust dropped
      david: { trust: 20, chapter: 3, exchanged: true, cipherYou: true, cipherPartner: true, exchangedAt: 1000, chat: [] },
      // forged stamp below 60 with low trust and no timestamp
      sofia: { trust: 30, chapter: 3, exchanged: true, cipherYou: true, cipherPartner: true, exchangedTrust: 30, chat: [] },
    },
  };
  ctx2.migrate();
  const rel = ctx2.state.rel;
  assert.equal(rel.masha.exchanged, false, 'no trust proof -> contacts closed');
  assert.equal(rel.noa.exchanged, true, 'terminal: trust drop after ceremony keeps contacts');
  assert.equal(rel.noa.exchangedTrust, 72);
  assert.equal(rel.david.exchanged, true, 'legacy pair keeps contacts');
  assert(rel.david.exchangedTrust >= 60, 'legacy gets stamped');
  assert.equal(rel.sofia.exchanged, false, 'stamp below 60 is not proof');
});

t('sql: quest claims q7-q11 mirror client rewards', () => {
  for (const [q, amt] of [['q7', 250], ['q8', 600], ['q9', 300], ['q10', 350], ['q11', 800]])
    assert(sql.includes(`when p_claim_key = 'quest:${q}' then ${amt}`), `missing quest ${q}`);
  // client QUESTS rewards match
  for (const amt of [250, 600, 300, 350, 800])
    assert(html.includes(`,${amt}]`), `client reward ${amt} not found`);
});

t('sql: replay key mismatch, claim-ledger collision, trust_at_exchange', () => {
  assert(sql.includes('idempotency key reused for another operation'));
  assert(sql.includes("prev.meta->>'item_id' is distinct from p_item_id"));
  assert(sql.includes("prev.meta->>'reason' is distinct from p_reason"));
  assert(sql.includes("idempotency_key = 'claim:' || p_claim_key"));
  assert(sql.includes('trust_at_exchange = r.trust'));
  assert(sql.includes('trust_at_exchange is null or trust_at_exchange >= 60'));
  assert(sql.includes("rel->>'exchangedTrust'"));
  assert(sql.includes('СТАТУС на v1.23.0: клиент на RPC НЕ переключён'));
  assert(sql.includes('ПОРЯДОК ПРИМЕНЕНИЯ'));
});

t('perf: precache light, no hero preload, music timer sleeps off-screen', () => {
  const precache = sw.slice(sw.indexOf('const PRECACHE'), sw.indexOf('];', sw.indexOf('const PRECACHE')));
  assert(!precache.includes('icon-192'), 'icon back in precache');
  assert(!precache.includes('velvet-hero') && !precache.includes('velvet-texture'));
  assert(!html.includes('rel="preload" as="image" href="assets/velvet-hero.webp"'), 'hero preload back');
  assert(html.includes("if(document.hidden||!state.profile)return;if(!musicRuntime.playing&&curSection!=='music')return;"));
  // progress bars animate transform, not width (later CSS wins)
  assert(html.includes('.musicProgress i{width:100%;transform-origin:left center;transition:transform'));
  assert(html.includes('#storyBar{width:100%;transform:scaleX(0);transform-origin:left center;transition:transform'));
});

t('version 1.23.1 / velvet-v27-visibility synced everywhere', () => {
  assert(html.includes("const APP_VERSION='1.23.1';const APP_BUILD='velvet-v27-visibility';"));
  assert(sw.includes("const VERSION = 'velvet-v27-visibility';"));
  assert(html.includes('>VELVET v1.23.1</div>'));                       // splash
  assert(html.includes('aria-label="Версия и обновления VELVET">v1.23.1<')); // header pill
  assert(html.includes('<small id="versionLine">Версия 1.23.1</small>')); // profile
  assert(html.includes('<h2 id="updateTitle">VELVET v1.23.1</h2>'));   // update modal
  assert(html.includes("'✦ VELVET 1.23.1 · порядок на экранах"));
  assert(!html.includes("APP_VERSION='1.22.0'") && !sw.includes('velvet-v25'));
});

console.log(`\nTOTAL ${passed} pass-c tests passed`);
