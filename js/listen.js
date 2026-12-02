// Sounds: white/pink/brown noise made live (Web Audio), plus public-domain (CC0) sleep & focus sounds
// from Freesound. Everything plays through the normal player like your own songs; sounds loop.
import { app, lib, player, toast, go, ico, hydrate } from './core.js';
import { trackMenu, longPress } from './views.js';
import { esc, h, fmtTime } from './util.js';
import { SOUNDS, soundTrack } from './ambient.js';
import { CATEGORIES, SEARCH_CAT, catCover, searchSounds, fsTrack, fsKey } from './freesound.js';

export function playSound(id) {
  const ids = SOUNDS.map((s) => lib.addVirtual(soundTrack(s)));
  player.playList(ids, SOUNDS.findIndex((s) => s.id === id), { type: 'sounds', label: 'Noise' }, { shuffle: false });
}
// One sound at a time, on repeat (the ⋯ menu adds or downloads it)
export function playFreesound(x, cat) {
  const id = lib.addVirtual(fsTrack(x, cat));
  player.playList([id], 0, { type: 'sounds', label: cat.name }, { shuffle: false });
}

const noiseCard = (s) => `<div class="card snd" data-snd="${s.id}"><div class="cv"><img src="${soundTrack(s).cover}" alt="" loading="lazy" class="ok"><button class="fab" data-play>${ico('play')}</button></div><b>${esc(s.name)}</b><small>${esc(s.desc)}</small><button class="ib sm card-more" title="More">${ico('more')}</button></div>`;
const catCard = (c) => `<div class="card snd" data-cat="${c.id}"><div class="cv"><img src="${catCover(c)}" alt="" loading="lazy" class="ok"><button class="fab" data-play>${ico('play')}</button></div><b>${esc(c.name)}</b><small>Freesound · public domain</small></div>`;
const soundRow = (x, i) => `<div class="fm-row" data-i="${i}"><span class="fm-n">${i + 1}</span><div class="fm-t"><b>${esc(x.name)}</b><small>${esc([x.user, 'CC0'].filter(Boolean).join(' • '))}</small></div><span class="fm-d">${x.duration ? fmtTime(x.duration) : ''}</span><button class="ib sm fm-more" title="More — add to library or download">${ico('more')}</button></div>`;

function wireNoise(el) {
  el.addEventListener('contextmenu', (e) => { const s = e.target.closest('[data-snd]'); if (!s) return; e.preventDefault(); trackMenu([lib.addVirtual(soundTrack(SOUNDS.find((x) => x.id === s.dataset.snd)))], { x: e.clientX, y: e.clientY }); });
  longPress(el, (e) => { const s = e.target.closest('[data-snd]'); if (s) trackMenu([lib.addVirtual(soundTrack(SOUNDS.find((x) => x.id === s.dataset.snd)))], { x: 0, y: 0 }); });
  el.addEventListener('click', (e) => {
    const m = e.target.closest('.card-more'); const s = e.target.closest('[data-snd]');
    if (m && s) { e.stopPropagation(); trackMenu([lib.addVirtual(soundTrack(SOUNDS.find((x) => x.id === s.dataset.snd)))], { el: m }); return; }
    if (s) playSound(s.dataset.snd);
  });
}

export function homeSoundsRow() {
  const el = h(`<div><div class="sec"><h2>Sleep & focus sounds</h2><a data-go="listen">All sounds</a></div><div class="grid row">${SOUNDS.map(noiseCard).join('')}${CATEGORIES.slice(0, 5).map(catCard).join('')}</div></div>`);
  wireNoise(el);
  el.addEventListener('click', (e) => { const c = e.target.closest('[data-cat]'); if (c) go('listen', { cat: c.dataset.cat }); const a = e.target.closest('a[data-go]'); if (a) go(a.dataset.go); });
  return el;
}

export function renderListen({ cat } = {}) {
  const el = h(`<div class="page listen">
    <div class="page-h"><h1>Sounds</h1></div>
    <div class="sec"><h2>Noise</h2><small class="sec-note">Made live on your device — no internet needed, never repeats</small></div>
    <div class="grid snd-grid">${SOUNDS.map(noiseCard).join('')}</div>
    <div class="sec"><h2>Sleep & focus sounds</h2><small class="sec-note">From Freesound.org — public domain (CC0) only. Use ⋯ to download one.</small></div>
    <div class="fs-key"></div>
    <div class="radio-bar"><label class="tb-search radio-q">${ico('search')}<input placeholder="Search Freesound…" spellcheck="false"></label></div>
    <div class="chips radio-tags">${CATEGORIES.map((c) => `<a class="chip" data-tag="${c.id}">${esc(c.name)}</a>`).join('')}</div>
    <div class="fm-songs"></div>
    <div class="grid snd-grid fs-cats">${CATEGORIES.map(catCard).join('')}</div>
  </div>`);
  wireNoise(el);
  const list = el.querySelector('.fm-songs'), keyBox = el.querySelector('.fs-key');
  let sounds = [], current = SEARCH_CAT;
  const spin = '<div class="tree-empty"><span class="spin"></span> Finding sounds…</div>';
  // Step-by-step Freesound key setup, with links and a Copy button for each form field.
  const FS_FIELDS = [['Name', 'Da Barre'], ['URL', 'https://frenchbear1.github.io/Da-Barre/get/'],
    ['Description', 'Personal use in the Da Barre music player: I search Freesound for Creative Commons 0 (public domain) sleep and focus sounds like rain, ocean waves and campfires, and stream or save them for my own listening. Search only, no uploads.']];
  const showKeyForm = (bad) => {
    const link = (url, label) => `<a class="fs-link" data-url="${url}">${label}</a>`;
    keyBox.innerHTML = `<div class="set-group fs-guide" style="padding:16px">
      <b style="font-size:16px">${bad ? 'Freesound didn’t accept that key — check it and paste again' : 'Set up Sounds (free, about 5 minutes)'}</b>
      <p class="set-note">Sounds come from Freesound.org, which gives each listener their own free key.</p>
      <ol class="fs-steps">
        <li><b>Make a free account</b> — ${link('https://freesound.org/home/register/', 'Sign up')} or ${link('https://freesound.org/home/login/', 'sign in')}, then click the link in Freesound’s email.</li>
        <li><b>Open</b> ${link('https://freesound.org/apiv2/apply/', 'freesound.org/apiv2/apply')} and scroll to <i>Create new API credentials</i>.</li>
        <li><b>Fill in the form:</b>${FS_FIELDS.map(([k, v], i) => `<div class="fs-field"><small>${k}</small><div><code>${esc(v)}</code><button class="pill sm" data-fscopy="${i}">${ico('copy')}Copy</button></div></div>`).join('')}<div class="fs-field"><small>Callback URL</small><div>Leave it empty.</div></div></li>
        <li><b>Tick</b> “accept the terms of use of the Freesound API” and press <b>Request new access credentials</b>.</li>
        <li><b>Copy</b> the long code under <b>Client secret/Api key</b> in the table at the top (not the Client id).</li>
        <li><b>Paste it here:</b><div style="display:flex;gap:8px;margin-top:6px"><input class="inp" type="password" placeholder="Paste your key" style="flex:1;height:36px"><button class="pill solid" data-fssave>Save</button></div></li>
      </ol>
      ${app.isDesktop ? '<p class="set-note">Or set the FREESOUND_API_KEY environment variable.</p>' : ''}
    </div>`;
  };
  keyBox.addEventListener('click', (e) => {
    const l = e.target.closest('[data-url]'); if (l) { e.preventDefault(); app.P.openURL(l.dataset.url); return; }
    const c = e.target.closest('[data-fscopy]'); if (c) { navigator.clipboard?.writeText(FS_FIELDS[+c.dataset.fscopy][1]).catch(() => {}); c.innerHTML = `${ico('copy')}Copied`; return; }
    if (e.target.closest('[data-fssave]')) { const v = keyBox.querySelector('input').value.trim(); if (v.length < 10) return; app.S.freesoundKey = v; app.saveS(); keyBox.innerHTML = ''; toast('Freesound connected'); if (current !== SEARCH_CAT) load(current); }
  });
  const load = async (c, q) => {
    current = c; list.innerHTML = spin;
    el.querySelectorAll('.radio-tags .chip').forEach((x) => x.classList.toggle('on', x.dataset.tag === c.id));
    try {
      sounds = await searchSounds(q || c.q, { sort: q ? 'score' : 'downloads_desc', min: q ? 5 : 30 });
      keyBox.innerHTML = '';
      list.innerHTML = sounds.length ? `<div class="sec"><h2>${esc(q ? `“${q}”` : c.name)}</h2></div>` + sounds.map(soundRow).join('') : `<div class="tree-empty">Nothing found${navigator.onLine ? '' : ' — you look offline'}.</div>`;
    } catch (e) {
      list.innerHTML = '';
      if (e.code === 'nokey' || e.code === 'badkey') showKeyForm(e.code === 'badkey');
      else list.innerHTML = '<div class="tree-empty">Couldn’t reach Freesound — check your connection.</div>';
    }
  };
  fsKey().then((k) => { if (!k) showKeyForm(false); else if (cat) { const c = CATEGORIES.find((x) => x.id === cat); if (c) load(c); } });
  el.querySelector('.radio-tags').addEventListener('click', (e) => { const c = e.target.closest('[data-tag]'); if (!c) return; el.querySelector('.radio-q input').value = ''; load(CATEGORIES.find((x) => x.id === c.dataset.tag)); });
  el.querySelector('.radio-q input').addEventListener('keydown', (e) => { if (e.key !== 'Enter') return; const v = e.target.value.trim(); if (v.length > 1) load(SEARCH_CAT, v); });
  el.addEventListener('click', async (e) => {
    const card = e.target.closest('[data-cat]');
    if (card) {
      const c = CATEGORIES.find((x) => x.id === card.dataset.cat);
      if (e.target.closest('[data-play]')) { try { const s = await searchSounds(c.q, { sort: 'downloads_desc', min: 30 }); if (s.length) playFreesound(s[0], c); else toast('Nothing found'); } catch (err) { load(c); } return; }
      load(c); list.scrollIntoView({ behavior: 'smooth', block: 'start' }); return;
    }
    const more = e.target.closest('.fm-more'), r = e.target.closest('.fm-row'); if (!r) return;
    const x = sounds[+r.dataset.i];
    if (more) { e.stopPropagation(); trackMenu([lib.addVirtual(fsTrack(x, current))], { el: more }); return; }
    playFreesound(x, current);
  });
  el.addEventListener('contextmenu', (e) => { const r = e.target.closest('.fm-row'); if (!r) return; e.preventDefault(); trackMenu([lib.addVirtual(fsTrack(sounds[+r.dataset.i], current))], { x: e.clientX, y: e.clientY }); });
  hydrate(el);
  return el;
}
