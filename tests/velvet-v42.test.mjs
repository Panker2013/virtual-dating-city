// VELVET Love Role Play v4.2.0 — Comprehensive Integrity, Asset, CSS, Version & Logic Suite
// Run: node --test tests/velvet-v42.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(new URL('..', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
const read = (f) => fs.readFileSync(path.join(root, f), 'utf8');

const html = read('index.html');
const css = read('styles.css');
const sw = read('sw.js');
const pwa = read('pwa.js');
const city = read('city-data.js');
const rpb = read('rp-pass-b.js');
const manifest = JSON.parse(read('manifest.webmanifest'));
const versionJson = JSON.parse(read('version.json'));

test('version synchronization across index.html, sw.js, and version.json', () => {
  const htmlVer = html.match(/const APP_VERSION='([^']+)'/)?.[1];
  const htmlBuild = html.match(/const APP_BUILD='([^']+)'/)?.[1];
  const swVer = sw.match(/const VERSION = '([^']+)'/)?.[1];
  const swCss = sw.match(/styles\.css\?v=([^']+)/)?.[1];
  const htmlCss = html.match(/href="styles\.css\?v=([^"]+)"/)?.[1];
  assert.equal(htmlVer, versionJson.version);
  assert.equal(htmlBuild, versionJson.build);
  assert.equal(swVer, versionJson.build);
  assert.equal(swCss, versionJson.version);
  assert.equal(htmlCss, versionJson.version);
  assert.ok(html.includes(`city-data.js?v=${versionJson.build}`));
  assert.ok(html.includes(`rp-pass-b.js?v=${versionJson.build}`));
});

test('all JS files and inline scripts have valid syntax', () => {
  for (const f of ['city-data.js', 'rp-pass-b.js', 'pwa.js', 'sw.js', 'config.js']) {
    assert.doesNotThrow(() => new vm.Script(read(f), { filename: f }), f);
  }
  const scriptRe = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let m, i = 0;
  while ((m = scriptRe.exec(html))) {
    i++;
    if (m[1].includes('src=') || !m[2].trim()) continue;
    assert.doesNotThrow(() => new vm.Script(m[2], { filename: `index.html#script-${i}` }));
  }
});

test('zero missing referenced assets or PWA icons across entire project', () => {
  const files = ['index.html', 'styles.css', 'city-data.js', 'rp-pass-b.js', 'pwa.js', 'sw.js', 'manifest.webmanifest', 'offline.html'];
  const refRe = /(?:['"`(\s])(\/?(?:assets|icons)\/[a-zA-Z0-9_\-./]+?\.(?:webp|png|jpe?g|svg|ico|mp3|mp4|webm|woff2?))/g;
  const missing = [];
  for (const f of files) {
    const txt = read(f);
    let m;
    while ((m = refRe.exec(txt))) {
      const rel = m[1].replace(/^\//, '');
      if (!fs.existsSync(path.join(root, rel))) missing.push(`${f} -> /${rel}`);
    }
  }
  assert.deepEqual(missing, []);
  for (const icon of manifest.icons) {
    assert.ok(fs.existsSync(path.join(root, icon.src.replace(/^\//, ''))), `manifest icon ${icon.src}`);
  }
  for (const shot of manifest.screenshots) {
    assert.ok(fs.existsSync(path.join(root, shot.src.replace(/^\//, ''))), `manifest screenshot ${shot.src}`);
  }
});

test('styles.css has balanced braces and v4.2.0 universal responsive overrides', () => {
  let depth = 0, inC = false, inS = null;
  for (let i = 0; i < css.length; i++) {
    const c = css[i], n = css[i + 1];
    if (inC) { if (c === '*' && n === '/') { inC = false; i++; } continue; }
    if (inS) { if (c === '\\') { i++; continue; } if (c === inS) inS = null; continue; }
    if (c === '/' && n === '*') { inC = true; i++; continue; }
    if (c === '"' || c === "'") { inS = c; continue; }
    if (c === '{') depth++;
    else if (c === '}') depth--;
    assert.ok(depth >= 0, `CSS brace underflow at ${i}`);
  }
  assert.equal(depth, 0, 'CSS braces must be balanced');
  for (const needle of [
    'VELVET LOVE ROLE PLAY v4.2.0',
    '#velvetToast:empty',
    '#velvetNav',
    '#locTabs .locTab',
    '.card.routeCard',
    '.chatRow',
    '.lookPresets',
    '#velvetScrollTop'
  ]) {
    assert.ok(css.includes(needle), `styles.css missing ${needle}`);
  }
});

test('HTML uses single profilePortrait city join without stray leading dot and includes v4.3.0 Character Studio', () => {
  assert.ok(html.includes("[state.profile.profession||state.profile.job,state.profile.city].filter(Boolean).join(' · ')"));
  assert.ok(!html.includes('apple-splash-1290x2796.png'), 'dead apple-splash links should be removed');
  for (const id of ['charStudioTabs', 'studioViewToggle', 'charLivePills', 'charProgressFill', 'charCompatPreview', 'genderPills', 'sceneCards', 'charVeilStatus']) {
    assert.ok(html.includes(id), `Character Studio missing ${id}`);
  }
  assert.ok(css.includes('VELVET CHARACTER STUDIO v4.3.0'));
});

test('music queue engine prevents overlap and enforces owner-only skip', () => {
  function extractFn(src, name) {
    const start = src.indexOf(`function ${name}(`);
    assert.ok(start >= 0, `missing ${name}`);
    let i = src.indexOf('{', start), depth = 0;
    for (let j = i; j < src.length; j++) {
      if (src[j] === '{') depth++;
      else if (src[j] === '}' && --depth === 0) return src.slice(start, j + 1);
    }
    throw new Error(`unbalanced ${name}`);
  }
  const ctx = { console };
  vm.createContext(ctx);
  vm.runInContext([
    extractFn(html, 'musicSettleZone'),
    extractFn(html, 'musicCanSkip'),
    extractFn(html, 'musicStartNext')
  ].join('\n'), ctx);
  const now = 1_000_000;
  const z = {
    current: { id: 't1', by: 'u1', durSec: 60, status: 'playing', at: now, startedAt: now, endsAt: now + 60_000 },
    queue: [{ id: 't2', by: 'u2', durSec: 90, status: 'queued', at: now + 1000, startedAt: 0, endsAt: 0 }],
    history: []
  };
  assert.equal(ctx.musicCanSkip(z.current, 'u1'), true);
  assert.equal(ctx.musicCanSkip(z.current, 'u2'), false);
  ctx.musicSettleZone(z, now + 30_000);
  assert.equal(z.current.id, 't1');
  assert.equal(z.queue.length, 1);
  ctx.musicSettleZone(z, now + 65_000);
  assert.equal(z.history[0].id, 't1');
  assert.equal(z.history[0].status, 'done');
  assert.equal(z.current.id, 't2');
  assert.equal(z.current.status, 'playing');
  assert.equal(z.current.startedAt, now + 60_000);
});

test('city-data.js defines rich NPCs, venues, locations, and boutique catalog', () => {
  const ctx = { window: {}, console };
  vm.createContext(ctx);
  vm.runInContext(city + '\n;globalThis.__data={NPCS,VENUES,LOCATIONS,BOUTIQUE,CHAPTERS};', ctx);
  assert.ok(ctx.__data.NPCS.length >= 14, 'at least 14 NPCs');
  assert.ok(ctx.__data.VENUES.length >= 10, 'at least 10 venues');
  assert.equal(Object.keys(ctx.__data.LOCATIONS).length, 8, '8 city locations');
  assert.ok(ctx.__data.BOUTIQUE.length >= 40, 'rich boutique catalog');
  assert.ok(ctx.__data.CHAPTERS.length >= 3, '3 story chapters');
});
