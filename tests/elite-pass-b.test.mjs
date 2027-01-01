// VELVET pass B tests: elite panels/icons/layouts/graphics guards.
// Brand: graphite + velvet purple-burgundy + champagne gold, cyan accent only.
// No version bump, config.js untouched, animations transform/opacity only.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sw = fs.readFileSync(new URL('../sw.js', import.meta.url), 'utf8');

let passed = 0;
const t = (name, fn) => { fn(); passed++; console.log('ok -', name); };

t('version not bumped, sw precache stays light (salon is runtime-cached)', () => {
  assert(html.includes("APP_VERSION='1.23.1'"));
  assert(sw.includes("VERSION = 'velvet-v27-visibility'"));
  assert(!sw.includes('velvet-salon'), 'salon bg must not bloat precache');
  assert(sw.includes("url.pathname.startsWith('/assets/')"), 'assets cache-first runtime');
});

t('salon graphic generated, optimized and wired under dark glass', () => {
  const asset = new URL('../assets/velvet-salon.webp', import.meta.url);
  const bytes = fs.statSync(asset).size;
  assert(bytes > 5000 && bytes < 45000, `salon webp light: ${bytes}B`);
  for (const sel of ['.salonCard{', '.keycard{', '.musicNow{', '.shopHero{']) {
    const i = html.lastIndexOf(sel);
    assert(i > 0 && html.slice(i, i + 600).includes('velvet-salon.webp'), sel + ' uses salon bg');
  }
});

t('new SVG symbols exist in one thin-stroke style', () => {
  for (const id of ['i-ban', 'i-archive', 'i-candle', 'i-wine', 'i-toast', 'i-star', 'i-ticket', 'i-flower', 'i-shell']) {
    assert(html.includes(`<symbol id="${id}" viewBox="0 0 24 24">`), id);
  }
  assert(html.includes('.ic{width:22px;height:22px;flex:none;fill:none;stroke:currentColor;stroke-width:1.5'));
});

t('no colored emoji left in UI strings (only stored trophy data)', () => {
  const colored = html.match(/[\u{1F000}-\u{1FAFF}⛔⚡✅]/gu) || [];
  // TROPHY_BY_LOC icons + migrate default stay in stored state, never rendered.
  assert(colored.length <= 8, `colored emoji left: ${colored.join(' ')}`);
  assert(!html.includes('👏') && !html.includes('🥂') && !html.includes('🔒'));
  assert(html.includes("ICON('ban','icSm')") && html.includes("ICON('archive','icSm')"));
  assert(html.includes("ICON('toast','icSm')") && html.includes("ICON('lock','icSm')"));
});

t('trophies render per-location SVG, stored icon field untouched', () => {
  assert(html.includes('const TROPHY_ICON='));
  assert(html.includes("ICON(TROPHY_ICON[curLoc]||'trophy','icTrophy')"));
  assert(html.includes("ICON(TROPHY_ICON[t.loc]||'trophy','icShelf')"));
});

t('chat renders velvet bubbles with escaping and typing dots', () => {
  const start = html.indexOf('function renderChat(');
  assert(start > 0);
  const fn = html.slice(start, html.indexOf('const CONTACT_RE', start));
  const box = { scrollHeight: 1000, scrollTop: 950, clientHeight: 400, innerHTML: '' };
  const ctx = {
    console,
    current: { id: 'masha', name: 'Маша' },
    typingFor: { partnerId: 'masha' },
    document: { getElementById: () => box },
    rel: () => ({ chat: ['✦ Глава 1 из 3.', 'Маша: Привет <b>x</b>', 'Вы: Привет!', '♥ Встреча назначена'] }),
    esc: v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])),
  };
  vm.createContext(ctx);
  vm.runInContext(fn + '\nrenderChat();', ctx);
  assert(box.innerHTML.includes('msg mine') && box.innerHTML.includes('msg partner'));
  assert(box.innerHTML.includes('msg system') && box.innerHTML.includes('typingDots'));
  assert(!box.innerHTML.includes('<b>x</b>'), 'chat text escaped');
  assert(box.scrollTop === 1000, 'chat pinned to bottom on new message');
});

t('story progress animates transform, not width', () => {
  assert(html.includes("#storyBar{width:100%;transform:scaleX(0)"));
  assert(html.includes("style.transform='scaleX('"));
  assert(!html.includes("storyBar').style.width"));
});

t('elite layout guards: equal heights, tap targets, 360px clamps', () => {
  for (const needle of [
    '.venueCard{height:100%}',
    '.trophyShelf{display:grid',
    '.sw{width:48px;height:48px}',
    '.heroNav button{min-height:48px}',
    '.keySerial{font-size:clamp(16px,5.4vw,22px)}',
    '.shopTabs,.musicTabs{display:grid',
    '.msg{max-width:86%',
    'input:-webkit-autofill',
    'text-wrap:balance',
  ]) assert(html.includes(needle), needle);
});

t('typography: Manrope 900 loaded (no synthetic bold), display=swap', () => {
  assert(html.includes('family=Manrope:wght@400;700;800;900&display=swap'));
  assert(!html.includes('display=swap;900'));
});

console.log(`\nTOTAL ${passed} elite-pass-b tests passed`);
