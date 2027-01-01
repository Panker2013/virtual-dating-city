// VELVET RP branching tests: consequence choices, choice memory, endings by trust.
// Extracts the real CHAPTERS / CHAPTER_VOICE / RP DEEP block from index.html and runs it.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');

const chaptersBlock = html.slice(html.indexOf('const CHAPTERS=['), html.indexOf('function chapterVoice'));
const rpBlock = html.slice(html.indexOf('const RP_TAGS='), html.indexOf('function compatBreakdown'));
assert.ok(chaptersBlock.length > 1000 && rpBlock.length > 1000, 'blocks extracted');

const ctx = { console, PERSONA: {}, esc: x => String(x), state: { rel: {} } };
vm.createContext(ctx);
vm.runInContext(chaptersBlock + '\n' + rpBlock +
  '\n;Object.assign(globalThis,{CHAPTERS,CHAPTER_VOICE,RP_TAGS,RP_TAG_LABEL,RP_TAG_STYLE,RP_BRANCH,' +
  'RP_BRANCH_SIGNATURE,RP_ECHO,RP_SCENE_SHIFT,rpPath,rpChoicesFor,rpRecordChoice,rpEcho,rpSceneShift,rpEnding,rpRecap});', ctx);
const { CHAPTERS, CHAPTER_VOICE, RP_TAGS, RP_TAG_LABEL, RP_TAG_STYLE, RP_BRANCH,
  RP_BRANCH_SIGNATURE, RP_ECHO, RP_SCENE_SHIFT, rpPath, rpChoicesFor, rpRecordChoice,
  rpEcho, rpSceneShift, rpEnding, rpRecap } = ctx;

const npcIds = [...html.slice(html.indexOf('const NPCS=['), html.indexOf('const CHAPTERS='))
  .matchAll(/\{id:'(\w+)'/g)].map(m => m[1]);

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };
const fresh = () => ({ trust: 0, chapter: 0, jealousy: 0, intimateWarnings: 0, memory: {} });
const play = (picks) => { // picks: choice index per chapter, branch = 3
  const r = fresh();
  for (const i of picks) {
    const c = rpChoicesFor(r).find(x => x.i === i);
    assert.ok(c, `choice ${i} available in chapter ${r.chapter} after ${JSON.stringify(rpPath(r).map(p => p.tag))}`);
    r.trust = Math.min(100, r.trust + c.trust);
    r.jealousy = Math.min(100, r.jealousy + c.jealousy);
    rpRecordChoice(r, r.chapter, c);
    r.chapter++;
  }
  return r;
};

t('10 residents, each with 3 chapter scenes x 4 lines and branch signature', () => {
  assert.equal(npcIds.length, 10);
  for (const id of npcIds) {
    assert.equal(CHAPTER_VOICE[id].length, 3, id);
    CHAPTER_VOICE[id].forEach(ch => assert.equal(ch.length, 4, id));
    assert.ok(RP_BRANCH_SIGNATURE[id] && RP_BRANCH_SIGNATURE[id].length > 20, id);
    for (const tag of ['walk', 'bold', 'heart', 'stay', 'cozy', 'spark'])
      assert.ok(RP_ECHO[id][tag], `${id} echo ${tag}`);
  }
});

t('chapter 1 has no branch; chapters 2-3 branch depends on previous choice', () => {
  assert.equal(rpChoicesFor(fresh()).length, 3);
  const branches2 = [0, 1, 2].map(i => rpChoicesFor(play([i])).find(c => c.branch).tag);
  assert.deepEqual(branches2, ['return', 'plan', 'dream']);
  // every chapter-2 outcome (base + branch) opens its own chapter-3 branch
  const branches3 = new Set();
  for (const a of [0, 1, 2]) for (const b of [0, 1, 2, 3]) {
    const ch3 = rpChoicesFor(play([a, b]));
    assert.equal(ch3.length, 4);
    branches3.add(ch3.find(c => c.branch).tag);
  }
  assert.deepEqual([...branches3].sort(), ['afterdream', 'circle', 'dance', 'light', 'place', 'together']);
});

t('branch choices stay inside base trust/jealousy economy (no shortcut to 60)', () => {
  for (const ch of [1, 2]) for (const b of Object.values(RP_BRANCH[ch])) {
    assert.ok(b.trust >= 18 && b.trust <= 25, b.tag + ' trust ' + b.trust);
    assert.ok(b.jealousy >= 2 && b.jealousy <= 8, b.tag + ' jealousy');
    assert.ok(RP_TAG_LABEL[b.tag] && RP_TAG_STYLE[b.tag], b.tag + ' labelled/styled');
    assert.ok(b.label.length > 25 && b.reaction.length > 40, b.tag + ' alive text');
  }
  // even the richest branch path still needs the full story: max chapter trust < 85 gold alone is fine,
  // but no single chapter can reach the 60 gate
  for (let ch = 0; ch < 3; ch++) {
    const r = play([2, 3, 3].slice(0, ch)); r.chapter = ch;
    assert.ok(Math.max(...rpChoicesFor(r).map(c => c.trust)) <= 25);
  }
});

t('choice memory: path, flags, style, recap remember branch choices', () => {
  const r = play([0, 3, 3]); // walk -> return -> circle
  assert.deepEqual(rpPath(r).map(p => p.tag), ['walk', 'return', 'circle']);
  assert.equal(r.memory.flags.circle, true);
  assert.equal(r.memory.style.tender, 3);
  assert.ok(rpRecap(r).includes('замкнуть круг'));
  // legacy saves (labels only) still reconstruct, including branch labels
  const legacy = { chapter: 3, memory: { choices: [CHAPTERS[0].choices[1][0], RP_BRANCH[1].bold.label] } };
  assert.deepEqual(rpPath(legacy).map(p => p.tag), ['bold', 'plan']);
  // tampered path entries are dropped, not turned into endings
  const forged = { chapter: 3, trust: 100, memory: { path: [
    { ch: 0, i: 3, tag: 'circle', label: 'x' }, { ch: 1, i: 0, tag: 'honest', label: 'y' },
    { ch: 9, i: 0, tag: 'walk', label: 'z' }, null, 'junk'] } };
  assert.equal(rpPath(forged).length, 0);
});

t('echo + scene shift carry the previous choice into the next chapter', () => {
  const afterWalk = play([0]);
  assert.ok(rpEcho({ id: 'masha' }, afterWalk).includes('эскиз'));
  assert.ok(rpSceneShift(afterWalk).includes('фонтана'));
  const afterReturn = play([0, 3]); // chapter 3: generic branch echo + chapter-1 callback
  const echo = rpEcho({ id: 'boris' }, afterReturn);
  assert.ok(echo.includes('скамейка'), echo);
  assert.ok(echo.includes('первая прогулка'), echo); // callback to chapter 1
  assert.ok(rpSceneShift(afterReturn).length > 30);
  for (const tag of ['walk', 'bold', 'heart', 'stay', 'cozy', 'spark', 'return', 'plan', 'dream'])
    assert.ok(RP_SCENE_SHIFT[tag], 'scene shift ' + tag);
});

t('all 4 endings attainable; ending tier follows trust, jealousy, warnings, branches', () => {
  const keys = new Set();
  for (const a of [0, 1, 2]) for (const b of [0, 1, 2, 3]) for (const c of [0, 1, 2, 3])
    keys.add(rpEnding(play([a, b, c])).key);
  assert.deepEqual([...keys].sort(), ['bold', 'mixed', 'spark', 'tender']);

  const low = play([1, 1, 1]); // bold path, trust 12+18+18=48 < 60
  assert.equal(low.trust, 48);
  assert.equal(rpEnding(low).tier, 'waiting');
  assert.ok(rpEnding(low).desc.includes('48/60'));
  assert.ok(rpEnding(low).desc.includes('Контакты до этого закрыты'));

  const gold = play([0, 3, 3]); gold.trust = 90;
  assert.equal(rpEnding(gold).key, 'tender');
  assert.equal(rpEnding(gold).tier, 'gold');
  assert.equal(rpEnding(gold).branchCount, 2);
  assert.ok(rpEnding(gold).desc.includes('возвращались к своим выборам'));

  const tense = play([2, 2, 2]); tense.trust = 70; tense.jealousy = 60; tense.intimateWarnings = 2;
  assert.equal(rpEnding(tense).tier, 'open');
  assert.ok(rpEnding(tense).desc.includes('Ревность 60'));
  assert.ok(rpEnding(tense).desc.includes('предупреждения о границах (2/3)'));
});

t('super-logic untouched: contacts only after 3 chapters + trust 60 + both confirmations', () => {
  assert.ok(html.includes('function unlocked(r){return r.chapter>=3&&r.trust>=60}'));
  assert.ok(html.includes('r.exchanged=!!r.exchanged&&r.cipherYou&&r.cipherPartner&&r.chapter>=3'));
  assert.ok(html.includes("if(r.cipherYou&&r.cipherPartner){r.exchanged=true"));
  assert.ok(html.includes('rpChoicesFor(r).map(c=>')); // story UI renders branch choices
  assert.ok(html.includes("onclick=\"choose(${c.i})\""));
});

t('static version placeholders synced to v1.23', () => {
  assert.ok(html.includes("const APP_VERSION='1.23.1'"));
  assert.ok(html.includes('>VELVET v1.23.1</div>'));
  assert.ok(html.includes('aria-label="Версия и обновления VELVET">v1.23.1<'));
  assert.ok(!html.includes('VELVET v1.21'));
  assert.ok(!html.includes('Версия 1.20.1'));
});

console.log(`\nTOTAL ${passed} rp-branching tests passed`);
