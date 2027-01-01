// VELVET Gemini Neon 5 tests: safe updates, Founding Keycard, salon, archive.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sw = fs.readFileSync(new URL('../sw.js', import.meta.url), 'utf8');
const pwa = fs.readFileSync(new URL('../pwa.js', import.meta.url), 'utf8');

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
  extractFn('foundingSerial'),
  extractFn('salonNextDate'),
  extractFn('coldArchiveDue'),
].join('\n'), ctx);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };

t('founding serial is deterministic, formatted, seed-sensitive', () => {
  const a = ctx.foundingSerial('user-1', Date.UTC(2027, 0, 1));
  assert.equal(a, ctx.foundingSerial('user-1', Date.UTC(2027, 0, 1)));
  assert.match(a, /^VK-2027-[A-Z0-9]{6}-[A-Z0-9]$/);
  assert.notEqual(a, ctx.foundingSerial('user-2', Date.UTC(2027, 0, 1)));
});

t('salon is Thursday 21:00 Jerusalem, live 21:00-23:00', () => {
  // 2027-01-01 is Friday; next Thursday is 2027-01-07.
  assert.deepEqual({ ...ctx.salonNextDate('2027-01-01', 20) }, { date: '2027-01-07', live: false });
  assert.deepEqual({ ...ctx.salonNextDate('2027-01-07', 20) }, { date: '2027-01-07', live: false });
  assert.deepEqual({ ...ctx.salonNextDate('2027-01-07', 21) }, { date: '2027-01-07', live: true });
  assert.deepEqual({ ...ctx.salonNextDate('2027-01-07', 22) }, { date: '2027-01-07', live: true });
  assert.deepEqual({ ...ctx.salonNextDate('2027-01-07', 23) }, { date: '2027-01-14', live: false });
});

t('cold table archives after rebook or 7 days, not before', () => {
  assert.equal(ctx.coldArchiveDue({ status: 'cold', dueDate: '2027-01-01' }, '2027-01-07'), false);
  assert.equal(ctx.coldArchiveDue({ status: 'cold', dueDate: '2027-01-01' }, '2027-01-08'), true);
  assert.equal(ctx.coldArchiveDue({ status: 'cold', dueDate: '2027-01-07', rebookedTo: 'x' }, '2027-01-07'), true);
  assert.equal(ctx.coldArchiveDue({ status: 'назначена', dueDate: '2026-12-01' }, '2027-01-08'), false);
});

t('version 1.22.0 changelog and build are wired', () => {
  assert(html.includes("const APP_VERSION='1.22.0'"));
  assert(html.includes("const APP_BUILD='velvet-v25-max'"));
  assert(sw.includes("const VERSION = 'velvet-v25-max'"));
  for (const needle of ['Безопасные обновления', 'Founding Keycard', 'Velvet Prime Salon', 'Членство вместо сухого доната', 'Cold Table авто-архив'])
    assert(html.includes(needle), `missing changelog ${needle}`);
});

t('safe update: SW waits, modal defers in chat/meeting, draft restored', () => {
  assert(!sw.includes('.then(() => self.skipWaiting())'), 'SW must not skipWaiting on install');
  assert(sw.includes("event.data.type === 'SKIP_WAITING'"));
  for (const needle of ['function velvetUpdateBusy()', "curSection==='chat'", "['soon','late'].includes(meetingPhase(m))",
    'function velvetDeferUpdate', 'function velvetMaybeShowPendingUpdate', 'velvet-update-restore', 'velvetSaveUpdateRestore'])
    assert(html.includes(needle), `missing ${needle}`);
  assert(pwa.includes('window.velvetUpdateBusy && window.velvetUpdateBusy()'));
});

t('founding keycard is status only, membership is not pay-to-win', () => {
  assert(html.includes('+0 к доверию, совместимости, главам и контактам'));
  assert(html.includes('Членство не покупает доверие, главы истории, контакты или согласие'));
  assert(html.includes("['coins','crown','Членство']"));
  assert(html.includes('Velvet Member') && html.includes('Velvet Elite Patron'));
  // Donate/membership anti-farm deterministic id preserved.
  assert(html.includes("'donate-test-'+today()"));
});

t('purchases are noticed once by hosts/NPCs', () => {
  assert(html.includes('function purchaseNotice(kind,item,partner)'));
  assert(html.includes("purchaseNotice('buy',item)"));
  assert(html.includes("purchaseNotice('membership',pack)"));
  assert(html.includes("purchaseNotice('gifted',item,partner)"));
  assert(html.includes('state.purchaseNoticed[key]'));
});

t('salon RSVP/join/ICS and archive UI are wired', () => {
  for (const needle of ['id="salonBox"', 'function renderSalon()', 'function rsvpSalon()', 'function joinSalon()',
    'function downloadSalonICS()', 'function archiveColdTables()', 'Архив Cold Table'])
    assert(html.includes(needle), `missing ${needle}`);
});

console.log(`\nTOTAL ${passed} gemini-neon-5 tests passed`);
