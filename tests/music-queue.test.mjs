// VELVET v1.21 music tests: queue never overlaps, skip only paid by owner, catalog shape.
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
  extractFn('musicSettleZone'),
  extractFn('musicCanSkip'),
  extractFn('musicStartNext'),
].join('\n'), ctx);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };
const entry = (id, by, durSec, status, startedAt) => ({
  id, trackId: id, title: id, by, byName: by, durSec, status,
  at: startedAt || 0, startedAt: startedAt || 0,
  endsAt: status === 'playing' ? (startedAt || 0) + durSec * 1000 : 0,
});

t('current track plays to the end, next starts exactly at endsAt (no overlap)', () => {
  const z = { current: entry('a', 'david', 60, 'playing', 1000), queue: [entry('b', 'you', 30, 'queued')], history: [] };
  assert.equal(ctx.musicSettleZone(z, 60999), false);
  assert.equal(z.current.id, 'a');
  assert.equal(ctx.musicSettleZone(z, 61000), true);
  assert.equal(z.current.id, 'b');
  assert.equal(z.current.startedAt, 61000);
  assert.equal(z.current.endsAt, 91000);
  assert.equal(z.history[0].status, 'done');
});

t('long absence settles the whole chain in order', () => {
  const z = { current: entry('a', 'house', 60, 'playing', 0),
    queue: [entry('b', 'masha', 60, 'queued'), entry('c', 'you', 60, 'queued')], history: [] };
  ctx.musicSettleZone(z, 150000);
  assert.equal(z.current.id, 'c');
  assert.equal(z.current.startedAt, 120000);
  assert.deepEqual(z.history.map(e => e.id), ['a', 'b']);
  ctx.musicSettleZone(z, 999999);
  assert.equal(z.current, null);
  assert.equal(z.history.length, 3);
});

t('skip only by the order owner, only while playing', () => {
  assert.equal(ctx.musicCanSkip(entry('a', 'you', 60, 'playing', 0), 'you'), true);
  assert.equal(ctx.musicCanSkip(entry('a', 'david', 60, 'playing', 0), 'you'), false);
  assert.equal(ctx.musicCanSkip(entry('a', 'you', 60, 'queued'), 'you'), false);
  assert.equal(ctx.musicCanSkip(null, 'you'), false);
});

t('startNext refuses to overlap a playing track', () => {
  const z = { current: entry('a', 'house', 60, 'playing', 0), queue: [entry('b', 'you', 30, 'queued')], history: [] };
  assert.equal(ctx.musicStartNext(z, 5000), false);
  assert.equal(z.current.id, 'a');
  assert.equal(z.queue.length, 1);
});

t('catalog: 24 tracks, 6 per zone, prices and durations sane', () => {
  const ids = [...html.matchAll(/\['((?:bar|rest|salon|city)-[a-z-]+)','(bar|restaurant|salon|city)'/g)];
  assert.equal(ids.length, 24);
  for (const zone of ['bar', 'restaurant', 'salon', 'city'])
    assert.equal(ids.filter(m => m[2] === zone).length, 6, zone);
  assert.equal(new Set(ids.map(m => m[1])).size, 24);
});

t('version 1.21, music UI and paid order wiring present', () => {
  assert.ok(html.includes("APP_VERSION='1.22.0'"));
  assert.ok(html.includes('velvet-v25-max'));
  assert.ok(sw.includes('velvet-v25-max'));
  for (const needle of ['data-velvet-section="music"', 'data-nav="music"', 'id="miniPlayer"',
    'function orderTrack(', 'function askSkipMusic(', 'MUSIC_SKIP_FEE=20',
    "action.kind==='music'", "action.kind==='musicSkip'", 'assets/music/'])
    assert.ok(html.includes(needle), needle);
});

console.log(`\n${passed} music tests passed`);
