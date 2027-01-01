// VELVET economy/state-integrity tests: extract pure logic from index.html
// and exercise it in Node (no DOM). Run: node tests/economy-logic.test.mjs
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sql = fs.readFileSync(new URL('../supabase.sql', import.meta.url), 'utf8');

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
  console,
  state: null,
  migrate() {},                       // normalization tested statically below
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
  extractFn('ledgerSide'), extractFn('mergeLedger'),
].join('\n'), ctx);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };
const fresh = (coins = 600) => { ctx.state = { coins, transactions: [] }; };

t('grant is idempotent by deterministic claim id', () => {
  fresh();
  assert.equal(ctx.grantCoins(120, 'daily', 'daily-2027-01-01-chapter'), 120);
  assert.equal(ctx.grantCoins(120, 'daily', 'daily-2027-01-01-chapter'), 0);
  assert.equal(ctx.state.coins, 720);
});

t('donate test pack: one per day via deterministic id', () => {
  fresh();
  assert.equal(ctx.grantCoins(8000, 'pack', 'donate-test-2027-01-01'), 8000);
  assert.equal(ctx.grantCoins(8000, 'pack', 'donate-test-2027-01-01'), 0);
  assert.equal(ctx.state.coins, 8600);
});

t('spend rejects insufficient funds and never goes negative', () => {
  fresh(100);
  assert.equal(ctx.spendCoins(101, 'x'), false);
  assert.equal(ctx.state.coins, 100);
  assert.equal(ctx.spendCoins(100, 'x'), true);
  assert.equal(ctx.state.coins, 0);
  assert.equal(ctx.spendCoins(1, 'x'), false);
});

t('grant clamps at cap, NaN/negative amounts are inert', () => {
  fresh(999990);
  ctx.ensureLedger();
  assert.equal(ctx.grantCoins(8000, 'pack', 'cap-1'), 9);
  assert.equal(ctx.state.coins, 999999);
  assert.equal(ctx.grantCoins(NaN, 'x', 'nan-1'), 0);
  assert.equal(ctx.grantCoins('abc', 'x', 'nan-2'), 0);
  assert.equal(ctx.spendCoins(-50, 'x'), true); // clamped to 0, no minting
  assert.equal(ctx.state.coins, 999999);
});

t('balance derives from ledger (localStorage coins edit self-heals)', () => {
  fresh();
  ctx.grantCoins(140, 'job', 'job-1');
  ctx.spendCoins(40, 'roses', 'buy-1');
  assert.equal(ctx.ledgerBalance(ctx.state.transactions), 700);
  ctx.state.coins = 999999; // tamper
  assert.equal(ctx.ledgerBalance(ctx.state.transactions), 700);
});

t('merge: spent coins do not resurrect from a stale snapshot', () => {
  fresh();
  ctx.grantCoins(1000, 'pack', 'donate-test-2027-01-01');
  const stale = JSON.parse(JSON.stringify(ctx.state)); // coins 1600
  ctx.spendCoins(900, 'car', 'buy-car');               // coins 700
  const merged = ctx.mergeLedger(ctx.state, stale);
  assert.equal(merged.coins, 700);
  const mergedReverse = ctx.mergeLedger(stale, ctx.state);
  assert.equal(mergedReverse.coins, 700);
});

t('merge: same claim on two devices credits once', () => {
  const a = { coins: 720, transactions: [
    { id: 'opening-v2', amount: 0, at: 0 },
    { id: 'quest-q6', amount: 400, at: 10 },
    { id: 'daily-2027-01-01-chat', amount: 60, at: 11 }] };
  // note: a.coins intentionally inconsistent; ledger is authority (1060)
  const b = JSON.parse(JSON.stringify(a));
  assert.equal(ctx.mergeLedger(a, b).coins, 1060);
});

t('merge: legacy snapshots without ledger keep richer opening', () => {
  const legacyGuest = { coins: 1500, transactions: [] };
  const legacyAccount = { coins: 600, transactions: [] };
  assert.equal(ctx.mergeLedger(legacyAccount, legacyGuest).coins, 1500);
});

t('merge: folded opening does not double-count folded entries', () => {
  const folded = { coins: 0, transactions: [
    { id: 'opening-v2', amount: 400, at: 0, through: 100 },
    { id: 'new-1', amount: 50, at: 200 }] };
  const stale = { coins: 0, transactions: [
    { id: 'opening-v2', amount: 0, at: 0, through: 0 },
    { id: 'old-1', amount: 400, at: 50 },
    { id: 'new-1', amount: 50, at: 200 }] };
  assert.equal(ctx.mergeLedger(folded, stale).coins, 1050);
});

t('trust caps: chat/gift/sealed cannot farm past daily cap', () => {
  const r = { trust: 0 };
  for (let i = 0; i < 20; i++) ctx.addTrust(r, 5, 'chat');
  assert.equal(r.trust, 20); // TRUST_CAPS.chat
  for (let i = 0; i < 5; i++) ctx.addTrust(r, 10, 'gift');
  assert.equal(r.trust, 30); // +10 gift cap
  ctx.addTrust(r, 8, 'sealed'); ctx.addTrust(r, 8, 'sealed');
  assert.equal(r.trust, 38); // sealed capped at 8/day
  assert.equal(ctx.addTrust(r, -100, 'chat'), -100);
  assert.equal(r.trust, 0);
});

t('trust: unknown source is fail-closed, salon sources capped', () => {
  const r = { trust: 0 };
  assert.equal(ctx.addTrust(r, 50, 'made-up-source'), 0);
  assert.equal(ctx.addTrust(r, 3, 'plus-one'), 3);
  assert.equal(ctx.addTrust(r, 3, 'plus-one'), 0);
  assert.equal(ctx.addTrust(r, 2, 'spotlight'), 2);
  assert.equal(ctx.addTrust(r, 9, 'morning-note'), 3);
  assert.equal(r.trust, 8);
});

t('claim tombstone: folded-out claim id cannot be re-claimed', () => {
  fresh();
  assert.equal(ctx.grantCoins(8000, 'pack', 'donate-test-2027-01-01'), 8000);
  // Simulate LEDGER_MAX folding: the tx row leaves the journal entirely.
  ctx.state.transactions = ctx.state.transactions.filter(x => x.id !== 'donate-test-2027-01-01');
  assert.equal(ctx.grantCoins(8000, 'pack', 'donate-test-2027-01-01'), 0);
  assert.equal(ctx.state.coins, 8600);
});

t('merge: claim tombstones union across snapshots', () => {
  const a = { coins: 600, transactions: [], claimIds: ['quest-q6'] };
  const b = { coins: 600, transactions: [
    { id: 'daily-2027-01-01-chat', amount: 60, at: 5 }], claimIds: ['donate-test-2027-01-01'] };
  const m = ctx.mergeLedger(a, b);
  for (const id of ['quest-q6', 'donate-test-2027-01-01', 'daily-2027-01-01-chat'])
    assert(m.claimIds.includes(id), `missing tombstone ${id}`);
});

t('spend replay with same token charges once', () => {
  fresh(1000);
  assert.equal(ctx.spendCoins(250, 'buy', 'buy-token-1'), true);
  assert.equal(ctx.spendCoins(250, 'buy', 'buy-token-1'), false);
  assert.equal(ctx.state.coins, 750);
});

// ---- static integrity checks on the shipped files ----
t('no direct coin mutation outside ledger/migrate/merge', () => {
  assert(!/state\.coins\s*\+=/.test(html), 'state.coins += found');
  assert(!/state\.coins\s*-=/.test(html), 'state.coins -= found');
});
t('exchanged invariant enforced in migrate and merge', () => {
  assert(html.includes('r.exchanged=!!r.exchanged&&r.cipherYou&&r.cipherPartner&&r.chapter>=3'));
  assert(html.includes('if(r.exchanged&&!(r.cipherYou&&r.cipherPartner&&r.chapter>=3))r.exchanged=false'));
});
t('inventory whitelist and rel NPC whitelist in migrate', () => {
  assert(html.includes('invWhitelist'));
  assert(html.includes('if(!npcIds.has(k)'));
});
t('deterministic claim ids wired at call sites', () => {
  for (const id of ["'daily-'+today()+'-'+k", "'quest-'+id", "'trophy-'+id",
                    "'ritual-'+today()", "'donate-test-'+today()",
                    "'mini-'+current.id+'-'+today()"])
    assert(html.includes(id), `missing ${id}`);
});
t('supabase: RPCs, RLS, revokes, guards present', () => {
  for (const needle of ['velvet_spend', 'velvet_grant', 'velvet_claim',
    'velvet_exchange_contacts', 'velvet_guard_app_state',
    'relationships_exchange_invariant', 'enable row level security',
    'revoke insert, update, delete on public.velvet_wallets',
    'unique (user_id, idempotency_key)', 'security definer'])
    assert(sql.includes(needle), `missing ${needle}`);
});
t('supabase: catalog prices mirror client boutique', () => {
  for (const [id, price] of [['coffee',25],['roses',40],['villa',6500],['vip30',1500],['limo',5200]])
    assert(sql.includes(`when '${id}' then ${price}`), `price mismatch ${id}`);
});
t('supabase: full boutique catalog mirrored, no client-set prices', () => {
  const items = [...html.matchAll(/\{id:'([a-zA-Z0-9]+)',cat:'[a-z]+',icon:'[a-z-]+',name:'[^']+',price:(\d+)/g)];
  assert(items.length >= 20, `boutique parse found ${items.length}`);
  for (const [, id, price] of items)
    assert(sql.includes(`when '${id}' then ${price}`), `catalog mismatch ${id}=${price}`);
  // venueOrder/buy must ignore caller-supplied price, catalog is authority.
  assert(html.includes('let catalogPrice=menuItem[1]'));
  assert(html.includes("function buy(item,price){const found=BOUTIQUE.find(i=>i.name===item);if(found)askBuy(found.id)}"));
});
t('supabase: npc whitelist mirrors client NPCS exactly', () => {
  const npcBlock = html.slice(html.indexOf('const NPCS=['), html.indexOf('const CHAPTERS='));
  const ids = [...npcBlock.matchAll(/\{id:'([a-z]+)'/g)].map(m => m[1]);
  assert(ids.length >= 8, `npc parse found ${ids.length}`);
  const fn = sql.slice(sql.indexOf('velvet_npc_exists'), sql.indexOf('velvet_npc_exists') + 400);
  for (const id of ids) assert(fn.includes(`'${id}'`), `npc ${id} missing in sql whitelist`);
});
t('supabase: hardened guards, bag, gift/chapter/cipher RPCs', () => {
  for (const needle of ['velvet_bag', 'velvet_trust_caps', 'velvet_gift',
    'velvet_chapter_complete', 'velvet_cipher_confirm', 'velvet_rel_ensure',
    'velvet_guard_profile', 'coins do not match ledger', 'wallet full',
    'already owned', 'tier not higher than owned', 'relationship must start from zero',
    "x-velvet-device", 'revoke insert, update, delete on public.relationships',
    "parts[1] in ('Набережная'", 'ПОРЯДОК ПРИМЕНЕНИЯ'])
    assert(sql.includes(needle), `missing ${needle}`);
  // Trophy claim must not accept arbitrary loc/kind/npc via regex anymore.
  assert(!sql.includes("'^trophy:[^|]"), 'trophy regex farm hole is back');
});
t('sw.js: light precache, no audio cache, bounded runtime', () => {
  const sw = fs.readFileSync(new URL('../sw.js', import.meta.url), 'utf8');
  const precache = sw.slice(sw.indexOf('const PRECACHE'), sw.indexOf('];', sw.indexOf('const PRECACHE')));
  assert(!precache.includes('velvet-hero') && !precache.includes('velvet-texture'),
    'heavy images back in precache');
  assert(sw.includes("endsWith('.mp3')") && sw.includes('RUNTIME_MAX'));
});
t('sync is debounced, local save stays instant', () => {
  assert(html.includes('function scheduleSync()'));
  assert(html.includes('scheduleSync()}'));
  assert(html.includes("window.addEventListener('pagehide',flushSync)"));
});

console.log(`\n${passed}/${passed} economy tests passed`);

// ---- migrate() against a tampered state ----
{
  const ctx2 = {
    console, state: null,
    today: () => '2027-01-01',
    NPCS: [{ id: 'masha' }, { id: 'noa' }],
    LOCATIONS: { 'Кафе': {}, 'Парк': {} },
    COLORS: { skin: ['#f2c9a4'], hairColor: ['#3a2415'], outfit: ['#101827'] },
    BOUTIQUE: [
      { id: 'roses', name: 'Букет роз', giftable: true },
      { id: 'villa', name: 'Вилла Velvet', giftable: false }],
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
    'const authUser=()=>null;', extractFn('migrate'),
  ].join('\n'), ctx2);

  ctx2.state = {
    coins: 999999,                       // tampered balance, no ledger entries
    inventory: ['Вилла Velvet', 'HACKED-ITEM', 42],
    bag: { roses: 5000, evil: 99 },
    transactions: [{ id: 'buy-1', type: 'spend', title: 'x', amount: -40, at: 5, balance: 560 }],
    profile: { name: 'Тест', age: 12, skin: 'red;}</style><script>', hairColor: '#3a2415', outfit: '#101827' },
    rel: {
      masha: { trust: 500, chapter: 9, exchanged: true, cipherYou: false, cipherPartner: false, chat: [],
               trustDay: { date: '2027-01-01', chat: 999, evil: 50, '__proto__': 1 } },
      noa: { trust: 80, chapter: 3, exchanged: true, cipherYou: true, cipherPartner: true, chat: [] },
      '__proto__': { trust: 100, chapter: 3, exchanged: true },
      hacker: { trust: 100, chapter: 3, exchanged: true },
    },
    meetings: [
      { id: 'm1', personId: 'masha', status: 'назначена' },
      { id: 'm2', personId: 'hacker', status: 'назначена' },
      'garbage', null],
    music: { volume: 5, zones: { bar: { current: null, queue: [], history: [] },
             evil: { current: null, queue: [{ id: 'x' }], history: [] } } },
    claimIds: ['quest-q6', 'evil-id', 42, 'daily-2027-01-01-chat'],
    rp: { vipUntil: 9e15, daily: { date: '2027-01-01', done: { chat: true, evil: true }, prog: { chat: 3, event: 1, evil: 9 } },
          questsDone: { q0: true, q99: true }, visited: { 'Кафе': true, 'Narnia': true } },
  };
  ctx2.migrate();
  const st = ctx2.state;
  assert.equal(st.rel.masha.exchanged, false, 'exchanged without cipher must reset');
  assert.equal(st.rel.masha.trust, 100); assert.equal(st.rel.masha.chapter, 3);
  assert.equal(st.rel.noa.exchanged, true, 'legit exchanged is terminal');
  assert(!('hacker' in st.rel) && !Object.prototype.hasOwnProperty.call(st.rel, '__proto__'));
  assert.deepEqual([...st.inventory], ['Вилла Velvet']);
  assert.equal(st.bag.roses, 999); assert(!('evil' in st.bag));
  assert.equal(st.profile.age, 18); assert.equal(st.profile.skin, '#f2c9a4');
  assert(st.rp.vipUntil <= Date.now() + 366 * 864e5 + 1000, 'vipUntil clamped');
  assert(!('evil' in st.rp.daily.done) && !('q99' in st.rp.questsDone) && !('Narnia' in st.rp.visited));
  assert.equal(st.rp.daily.prog.event, 1, 'daily event progress survives migrate');
  assert.equal(st.meetings.length, 1); assert.equal(st.meetings[0].personId, 'masha');
  assert(!('evil' in st.music.zones)); assert.equal(st.music.volume, 1);
  assert(!('evil' in st.rel.masha.trustDay)); assert.equal(st.rel.masha.trustDay.chat, 999);
  assert.deepEqual([...st.claimIds].sort(), ['daily-2027-01-01-chat', 'quest-q6']);
  // Non-object rel entry for a real NPC is dropped, not left to crash rel().
  st.rel.noa = 'garbage'; ctx2.migrate();
  assert(!('noa' in st.rel));
  // Ledger opening absorbs legacy balance exactly once; second migrate is stable.
  const coinsAfterFirst = st.coins;
  ctx2.migrate();
  assert.equal(st.coins, coinsAfterFirst, 'migrate must be idempotent for balance');
  st.coins = 123456; ctx2.migrate();
  assert.equal(st.coins, coinsAfterFirst, 'tampered coins heal from ledger');
  passed++; console.log('ok - migrate() sanitizes tampered state, balance idempotent');
  console.log(`\nTOTAL ${passed} economy tests passed`);
}
