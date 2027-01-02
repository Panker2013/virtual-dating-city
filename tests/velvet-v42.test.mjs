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

test('v5.0.0 zero leaked JS comments inside template literals', () => {
  const leaks = [];
  for (const f of ['index.html', 'city-data.js', 'rp-pass-b.js', 'pwa.js']) {
    const src = read(f);
    // Scan template literals roughly while checking specifically for // v1..v9 comments rendered in HTML output
    const re = />\s*\/\/\s*v\d+\.\d+/g;
    let m;
    while ((m = re.exec(src))) {
      leaks.push(`${f}:${src.slice(0, m.index).split('\n').length} -> ${m[0].trim()}`);
    }
    if (src.includes('// v1.76 выбранный человек один раз')) {
      leaks.push(`${f} still contains leaked livePlaceHtml comment`);
    }
  }
  assert.deepEqual(leaks, []);
});

test('v5.0.0 features present in HTML and CSS', () => {
  for (const needle of [
    'hairVisualGrid',
    'wardrobeVisualGrid',
    'charArchetypeCard',
    'relJourneyBox',
    'chatSmartReplies',
    'velvetTriggerArrival',
    'velvetLiveBubble',
    'velvetMapEmote',
    'liveQuickDockHtml',
    'renderRelJourney',
    'velvetSmartRepliesFor',
    'velvetTravelAndMeet',
    'data-walk-target',
    'data-player-bubble'
  ]) {
    assert.ok(html.includes(needle), `index.html missing ${needle}`);
  }
  for (const needle of [
    'VELVET v5.0.0',
    '.visualLookGrid',
    '.charArchetypeCard',
    '.cityArrivalBanner',
    '.liveQuickDock',
    '.relJourneyCard',
    '.chatSmartReplies',
    '.storyChoice .choiceMeta',
    '#trophyModal .trophyIcon svg'
  ]) {
    assert.ok(css.includes(needle), `styles.css missing ${needle}`);
  }
});

test('v5.0.0 liveCharBase stays strictly below .liveZoneTitle (y >= 68)', () => {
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
  const ctx = {
    liveSlotKey: () => '2027-01-02-16',
    liveHash: (s) => { let h = 2166136261; for (const c of s) { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619); } return (h >>> 0) / 4294967296; }
  };
  vm.createContext(ctx);
  vm.runInContext(extractFn(html, 'liveCharBase'), ctx);
  for (let i = 0; i < 8; i++) {
    for (let k = 0; k < 20; k++) {
      const p = ctx.liveCharBase('npc-' + k, { key: 'loc:Набережная' }, i);
      assert.ok(p.y >= 68 && p.y <= 91, `npc-${k} slot ${i} y=${p.y} out of floor bounds`);
      assert.ok(p.x >= 15 && p.x <= 85, `npc-${k} slot ${i} x=${p.x} out of bounds`);
    }
  }
});

test('v5.0.0 smart quick replies pass Charter of the Veil for all NPCs', () => {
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
  const cityCtx = { window: {}, console };
  vm.createContext(cityCtx);
  vm.runInContext(city + '\n;globalThis.__NPCS=NPCS;', cityCtx);

  const contactReLine = html.match(/const CONTACT_RE=\([\s\S]*?\);/);
  const dwLine = html.match(/const DIGIT_WORDS=.*?;/);
  const dweLine = html.match(/const DIGIT_WORDS_EN=.*?;/);
  const intStart = html.indexOf('const SUBTLE_HINT_RE=');
  const intEnd = html.indexOf('function intimateLevel(');
  assert.ok(contactReLine && dwLine && dweLine && intStart >= 0 && intEnd > intStart, 'Veil constants found');
  const ctx = {
    curLoc: 'Набережная',
    __velvetSmartSeed: 0
  };
  vm.createContext(ctx);
  vm.runInContext(
    contactReLine[0] + '\n' +
    dwLine[0] + '\n' +
    dweLine[0] + '\n' +
    html.slice(intStart, intEnd) + '\n' +
    extractFn(html, 'stripBenign') + '\n' +
    extractFn(html, 'looksLikeContact') + '\n' +
    extractFn(html, 'intimateLevel') + '\n' +
    extractFn(html, 'velvetSmartRepliesFor'),
    ctx
  );
  for (const npc of cityCtx.__NPCS) {
    for (const r of [{ chapter: 0, trust: 0 }, { chapter: 2, trust: 40 }, { chapter: 3, trust: 75, exchanged: true }]) {
      for (const seed of [0, 3, 6, 9]) {
        ctx.__velvetSmartSeed = seed;
        const chips = ctx.velvetSmartRepliesFor(npc, r);
        assert.equal(chips.length, 4, `${npc.id} should get 4 smart replies`);
        for (const ch of chips) {
          assert.equal(ctx.looksLikeContact(ch), false, `Veil violation in smart reply for ${npc.id}: ${ch}`);
          assert.notEqual(ctx.intimateLevel(ch), 'explicit', `Explicit violation in smart reply for ${npc.id}: ${ch}`);
        }
      }
    }
  }
});
