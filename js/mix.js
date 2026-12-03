// Mix: turn a playlist into a continuous DJ-style set.
// Each song gets analyzed once (tempo, beat grid, key, loudness), the set is ordered so keys and tempos flow,
// and every handoff gets a transition (Auto or one you pick and tweak).
import { app, lib, player, toast, go, modal, closeLayer, coverImg, collectionCover, hydrate, ico, refresh } from './core.js';
import { esc, h, fmtTime, fmtLong } from './util.js';
import { PRESETS, PRESET_ORDER, VOL, EQ, FLT, keyMatch, camHue, tempoFit, orderForMix, resolveTransition, timing, curvesAt, autoPreset } from './mixcore.js';

const R = app.renderers;
const T = (id) => lib.track(id);
export const info = (id) => { const a = lib.db.analysis?.[id]; return a && a.v === 1 && a.bpm ? a : null; };
const store = () => (lib.db.djmix ||= {});
const mixOf = (pid) => (store()[pid] ||= { reorder: true, trans: {} });
const pairKey = (a, b) => a + '>' + b;

// ---------------------------------------------------------------- analysis
let worker = null, wid = 0; const waiting = new Map();
const queue = []; const queued = new Set(); let running = 0; const progressFns = new Set();
function getWorker() {
  if (worker) return worker;
  worker = new Worker(new URL('./mixworker.js', import.meta.url));
  worker.onmessage = (e) => { const w = waiting.get(e.data.id); if (w) { waiting.delete(e.data.id); e.data.error ? w.reject(new Error(e.data.error)) : w.resolve(e.data.result); } };
  return worker;
}
async function analyzeOne(id) {
  const t = T(id); if (!t || t.live || t.ext) return null;
  if (t.duration && t.duration > 1500) return { v: 1, bpm: 0, skip: 'long' };   // DJ sets, podcasts: not worth it
  const url = await app.P.audioURL(t); if (!url) return null;
  const buf = await (await fetch(url)).arrayBuffer();
  const ac = new OfflineAudioContext(1, 1, 22050);
  const ab = await ac.decodeAudioData(buf);
  const n = ab.length, pcm = new Float32Array(n);
  for (let c = 0; c < ab.numberOfChannels; c++) { const d = ab.getChannelData(c); for (let i = 0; i < n; i++) pcm[i] += d[i] / ab.numberOfChannels; }
  return new Promise((resolve, reject) => { const k = ++wid; waiting.set(k, { resolve, reject }); getWorker().postMessage({ id: k, pcm, sr: ab.sampleRate }, [pcm.buffer]); });
}
let saveT = 0;
async function pump() {
  while (running < 2 && queue.length) {
    const id = queue.shift(); running++;
    analyzeOne(id).then((r) => { if (r) (lib.db.analysis ||= {})[id] = r; else (lib.db.analysis ||= {})[id] = { v: 1, bpm: 0, fail: 1 }; })
      .catch((e) => { console.warn('mix analysis failed', T(id)?.title, e); (lib.db.analysis ||= {})[id] = { v: 1, bpm: 0, fail: 1 }; })
      .finally(() => {
        running--; queued.delete(id);
        clearTimeout(saveT); saveT = setTimeout(() => lib.save(), 3000);
        progressFns.forEach((f) => f(id)); pump();
      });
  }
}
/** queue songs that haven't been analyzed yet */
export function analyze(ids) {
  for (const id of ids) if (!lib.db.analysis?.[id] && !queued.has(id) && T(id) && !T(id).live) { queued.add(id); queue.push(id); }
  pump();
}
const pending = (ids) => ids.filter((id) => !lib.db.analysis?.[id]).length;

// ---------------------------------------------------------------- the set
export function mixOrder(pid) {
  const ids = lib.nodeTracks(pid).filter(T);
  return mixOf(pid).reorder ? orderForMix(ids, info) : ids;
}
export function transitionFor(pid, a, b) { return resolveTransition(info(a), info(b), mixOf(pid).trans[pairKey(a, b)]); }
function plan(pid, a, b) {
  const tr = transitionFor(pid, a, b);
  const tm = timing(info(a), info(b), tr, T(a)?.duration || player.duration);
  return { ...tm, tr, rate: tr.rate };
}
export function playMix(pid, start = 0, startAt = 0) {
  const n = lib.node(pid); if (!n) return;
  const ids = mixOrder(pid); if (!ids.length) return;
  player.enableEngine();
  if (!player.engineOn) { toast('Mix needs the audio engine, which isn\'t available here'); return; }
  player.mix = { id: pid, plan: (a, b) => plan(pid, a, b) };
  player.playList(ids, start, { type: 'djmix', id: pid, label: 'Mix · ' + n.name }, { shuffle: false, startAt });
}
function preview(pid, a) {
  const ids = mixOrder(pid); const i = ids.indexOf(a); if (i < 0) return;
  const nx = ids[i + 1]; if (!nx) return;
  const pl = plan(pid, a, nx);
  playMix(pid, i, Math.max(0, pl.outAt - 6));
}

// ---------------------------------------------------------------- drawing helpers
const tempoLabel = (A) => (A?.bpm ? Math.round(A.bpm) : '');
const keyChip = (A) => (A?.key ? `<span class="mx-key" style="--h:${camHue(A.key)}" title="${esc(A.kn || '')}">${A.key}</span>` : '<span class="mx-key off">–</span>');
/** tiny drawing of a preset's volume curves */
function presetGlyph(tr, w = 34, hh = 16) {
  const pts = (side) => { let d = ''; for (let i = 0; i <= 24; i++) { const t = i / 24; const c = curvesAt(tr, t)[side]; const low = 1 - Math.min(1, -c.low / 26) * 0.35; const y = hh - 1 - (hh - 2) * c.g * low; d += (i ? 'L' : 'M') + (t * w).toFixed(1) + ' ' + y.toFixed(1); } return d; };
  return `<svg class="mx-glyph" viewBox="0 0 ${w} ${hh}" width="${w}" height="${hh}"><path d="${pts('out')}" class="o"/><path d="${pts('in')}" class="i"/></svg>`;
}
const presetTr = (k) => (k === 'auto' ? { vol: 'overlap', eq: 'center', flt: 'none' } : PRESETS[k]);
function describe(tr, A, B) {
  const bits = [];
  if (tr.preset !== 'none') bits.push(`${tr.beats} beats`);
  if (tr.beatmatch) bits.push('beat-matched');
  const km = A?.key && B?.key ? keyMatch(A.key, B.key) : null;
  if (km === 'good') bits.push('keys flow'); else if (km === 'clash') bits.push('key change');
  if (A?.bpm && B?.bpm) { const f = tempoFit(A.bpm, B.bpm); if (f.r !== 1) bits.push(f.r === 2 ? 'double time' : 'half time'); }
  return bits.join(' · ');
}

// ---------------------------------------------------------------- page
R.djmix = ({ id }) => {
  const n = lib.node(id); if (!n) return h('<div class="page"><div class="empty"><h3>This playlist was deleted</h3></div></div>');
  const all = lib.nodeTracks(id).filter(T); const m = mixOf(id);
  analyze(all);
  const el = h('<div class="mx"></div>');
  const ids = mixOrder(id);
  const src = { type: 'djmix', id };
  const isHere = () => player.source?.type === 'djmix' && player.source.id === id;
  const left = pending(all);
  el.innerHTML = `<div class="hero mx-hero"><div class="hero-art">${collectionCover(n, all)}<span class="mx-badge">${ico('djmix')}</span></div>
    <div class="hero-info"><div class="kind">Mix</div><h1>${esc(n.name)}</h1>
    <div class="desc">One continuous set: songs ordered so tempo and key flow, with a DJ-style transition at every handoff.</div>
    <div class="stats">${all.length} songs • ${fmtLong(all.reduce((a, i) => a + (T(i).duration || 0), 0))}<span class="mx-prog">${left ? ` • listening to songs… ${all.length - left} of ${all.length}` : ''}</span></div></div></div>
    <div class="actions mx-acts"><button class="bigplay ${isHere() && player.playing ? 'is-playing' : ''}" title="Play mix">${ico('play').replace('<svg>', '<svg class="i-play">')}${ico('pause').replace('<svg>', '<svg class="i-pause">')}</button>
      <div class="seg"><button data-ord="1" class="${m.reorder ? 'on' : ''}">Best flow</button><button data-ord="0" class="${m.reorder ? '' : 'on'}">Playlist order</button></div>
      <button class="pill" data-allauto title="Set every transition back to Auto">${ico('spark')}All Auto</button>
      <span class="grow"></span><button class="pill" data-back>${ico('back')}Playlist</button></div>
    <div class="page mx-list"></div>`;
  const list = el.querySelector('.mx-list');
  const rows = [];
  ids.forEach((tid, i) => {
    const t = T(tid), A = info(tid);
    rows.push(`<div class="mx-row ${tid === player.current && isHere() ? 'cur' : ''}" data-i="${i}" data-id="${tid}"><span class="n">${i + 1}</span><div class="th">${t.cover ? coverImg(t.cover, true) : ico('note')}</div>
      <div class="tt"><b>${esc(t.title)}</b><small>${esc(t.artist || '')}</small></div>
      <span class="mx-bpm">${tempoLabel(A)}${A?.bpm ? '<small>BPM</small>' : ''}</span>${keyChip(A)}<span class="du">${t.duration ? fmtTime(t.duration) : ''}</span></div>`);
    const nx = ids[i + 1];
    if (nx) {
      const tr = transitionFor(id, tid, nx), B = info(nx);
      const nm = PRESETS[tr.preset]?.name || 'Fade';
      rows.push(`<button class="mx-tr ${tr.auto ? 'auto' : ''}" data-a="${tid}" data-b="${nx}"><span class="mx-chip">${presetGlyph(tr)}${tr.auto ? `<em>Auto</em>` : ''}${esc(nm)}</span><span class="mx-meta">${esc(describe(tr, A, B))}</span>${ico('edit')}</button>`);
    }
  });
  list.innerHTML = rows.join('') || '<div class="empty"><p>Add songs to this playlist to mix them.</p></div>';
  hydrate(list);
  const play = el.querySelector('.bigplay');
  play.onclick = () => { if (isHere() && player.current) player.toggle(); else playMix(id); };
  el.querySelector('.seg').onclick = (e) => { const b = e.target.closest('[data-ord]'); if (!b) return; m.reorder = b.dataset.ord === '1'; lib.save(); refresh(); };
  el.querySelector('[data-allauto]').onclick = () => { m.trans = {}; player._mixPlanK = null; lib.save(); refresh(); toast('Every transition is back on Auto'); };
  el.querySelector('[data-back]').onclick = () => go('node', { id });
  list.addEventListener('click', (e) => {
    const tb = e.target.closest('.mx-tr'); if (tb) { editTransition(id, tb.dataset.a, tb.dataset.b); return; }
    const r = e.target.closest('.mx-row'); if (r) { if (isHere() && r.dataset.id === player.current) player.toggle(); else playMix(id, +r.dataset.i); }
  });
  const onP = (e) => {
    if (e === 'state' || e === 'track') {
      play.classList.toggle('is-playing', isHere() && player.playing);
      list.querySelectorAll('.mx-row').forEach((r) => r.classList.toggle('cur', isHere() && r.dataset.id === player.current));
    }
  };
  player.on(onP);
  // results arriving: update the rows in place, then re-order once everything is in
  const onA = (tid) => {
    const r = list.querySelector(`.mx-row[data-id="${CSS.escape(tid)}"]`), A = info(tid);
    if (r) { r.querySelector('.mx-bpm').innerHTML = A?.bpm ? `${Math.round(A.bpm)}<small>BPM</small>` : ''; r.querySelector('.mx-key').outerHTML = keyChip(A); }
    const l = pending(all); el.querySelector('.mx-prog').textContent = l ? ` • listening to songs… ${all.length - l} of ${all.length}` : '';
    if (!l && !queue.length && app.view === 'djmix' && !document.querySelector('.modal')) setTimeout(refresh, 300);
  };
  progressFns.add(onA);
  const pc = app.cleanup; app.cleanup = () => { pc?.(); player.listeners.delete(onP); progressFns.delete(onA); };
  return el;
};

// ---------------------------------------------------------------- transition editor
function editTransition(pid, a, b) {
  const m = mixOf(pid); const key = pairKey(a, b);
  const A = info(a), B = info(b), tA = T(a), tB = T(b);
  let saved = { ...(m.trans[key] || {}) };
  const segs = (lane, opts) => `<div class="seg" data-lane="${lane}">${Object.entries(opts).map(([k, l]) => `<button data-v="${k}">${esc(l)}</button>`).join('')}</div>`;
  const side = (t, X) => `<div class="mx-side"><div class="th">${t.cover ? coverImg(t.cover, true) : ico('note')}</div><div class="tt"><b>${esc(t.title)}</b><small>${esc(t.artist || '')}</small><span>${X?.bpm ? `${Math.round(X.bpm)} BPM` : 'Not analyzed yet'} ${X?.key ? keyChip(X) : ''}</span></div></div>`;
  const md = modal(`<h2>Transition <button class="ib sm" data-close>${ico('x')}</button></h2>
    <div class="mx-pair">${side(tA, A)}<span class="mx-arrow">${ico('fwd')}</span>${side(tB, B)}</div>
    <div class="mx-presets">${PRESET_ORDER.map((k) => `<button data-p="${k}"><span class="g">${presetGlyph(presetTr(k), 46, 22)}</span><b>${k === 'auto' ? 'Auto' : PRESETS[k].name}</b></button>`).join('')}</div>
    <p class="mx-pdesc"></p>
    <canvas class="mx-viz" width="1120" height="360"></canvas>
    <div class="mx-legend"><span class="o">This song</span><span class="i">Next song</span><span class="sp"></span><span class="mx-len"></span></div>
    <div class="mx-lanes">
      <label>Volume</label>${segs('vol', VOL)}
      <label>Bass</label>${segs('eq', EQ)}
      <label>Filter</label>${segs('flt', FLT)}
      <label>Length</label><div class="mx-beats"><input type="range" min="1" max="64" step="1"><span></span></div>
      <label>Beat-match</label><div class="mx-bm"><button class="tog"></button><small></small></div>
    </div>
    <div class="row"><button class="pill" data-prev>${ico('play')}Preview</button><button class="pill" data-every>Use for every transition</button><span class="grow"></span><button class="pill solid" data-close>Done</button></div>`, hydrate);
  md.classList.add('mx-modal');
  const cv = md.querySelector('canvas'), rng = md.querySelector('input[type=range]');
  const cur = () => resolveTransition(A, B, saved);
  const persist = () => { if (Object.keys(saved).length) m.trans[key] = saved; else delete m.trans[key]; player._mixPlanK = null; lib.save(); };
  const draw = () => {
    const tr = cur();
    md.querySelectorAll('[data-p]').forEach((x) => x.classList.toggle('on', x.dataset.p === (saved.p || 'auto')));
    const edited = saved.vol || saved.eq || saved.flt || saved.beats != null;
    md.querySelector('.mx-pdesc').textContent = (saved.p && saved.p !== 'auto' ? PRESETS[saved.p].desc : `Auto picked ${PRESETS[autoPreset(A, B)].name}: ${PRESETS[autoPreset(A, B)].desc.toLowerCase()}`) + (edited ? ' (tweaked)' : '');
    for (const lane of ['vol', 'eq', 'flt']) md.querySelectorAll(`[data-lane=${lane}] button`).forEach((x) => x.classList.toggle('on', x.dataset.v === tr[lane]));
    const none = tr.preset === 'none';
    rng.disabled = none; rng.value = tr.beats || 1;
    const secs = (tr.beats * 60) / (A?.bpm || 120);
    md.querySelector('.mx-beats span').textContent = none ? 'Back to back' : `${tr.beats} beats · ${secs.toFixed(1)} s`;
    md.querySelector('.mx-len').textContent = none ? '' : `${secs.toFixed(1)} s`;
    const bm = md.querySelector('.mx-bm .tog'); bm.classList.toggle('on', tr.beatmatch); bm.disabled = !tr.canMatch;
    md.querySelector('.mx-bm small').textContent = !A?.bpm || !B?.bpm ? 'Needs both songs analyzed' : !tr.canMatch ? `Tempos are too far apart (${Math.round(A.bpm)} → ${Math.round(B.bpm)})` : tr.beatmatch ? `Next song plays at ${(tr.rate * 100).toFixed(1)}% speed through the handoff, then eases back` : 'Off';
    drawViz(cv, tr, A);
  };
  md.querySelector('.mx-presets').onclick = (e) => { const x = e.target.closest('[data-p]'); if (!x) return; saved = x.dataset.p === 'auto' ? {} : { p: x.dataset.p, ...(saved.bm != null ? { bm: saved.bm } : {}) }; persist(); draw(); };
  md.querySelector('.mx-lanes').addEventListener('click', (e) => {
    const x = e.target.closest('[data-lane] button'); if (x) { const lane = x.closest('[data-lane]').dataset.lane; saved.p ||= cur().preset; saved[lane] = x.dataset.v; persist(); draw(); return; }
    const t = e.target.closest('.mx-bm .tog'); if (t && !t.disabled) { saved.bm = !cur().beatmatch; persist(); draw(); }
  });
  rng.oninput = () => { saved.p ||= cur().preset; saved.beats = +rng.value; persist(); draw(); };
  md.querySelector('[data-prev]').onclick = () => { closeLayer(); preview(pid, a); };
  md.querySelector('[data-every]').onclick = () => {
    const ids = mixOrder(pid); const s = { ...saved };
    for (let i = 0; i < ids.length - 1; i++) { if (Object.keys(s).length) m.trans[pairKey(ids[i], ids[i + 1])] = { ...s }; else delete m.trans[pairKey(ids[i], ids[i + 1])]; }
    player._mixPlanK = null; lib.save(); toast('Applied to every transition in this mix');
  };
  const onClose = new MutationObserver(() => { if (!md.isConnected) { onClose.disconnect(); if (app.view === 'djmix') refresh(); } });
  onClose.observe(document.querySelector('#layer'), { childList: true, subtree: true });
  draw();
}

/** Volume, bass and filter lanes for both songs across the handoff */
function drawViz(cv, tr, A) {
  const g = cv.getContext('2d'), W = cv.width, H = cv.height;
  const cs = getComputedStyle(document.body);
  const acc = cs.getPropertyValue('--acc-rgb').trim() || '236,72,153', acc2 = cs.getPropertyValue('--acc2-rgb').trim() || '99,102,241';
  const ink = document.body.classList.contains('light') ? '0,0,0' : '255,255,255';
  g.clearRect(0, 0, W, H);
  const L = 120, R = W - 16, X = (t) => L + (R - L) * t;
  const lanes = { vol: [10, 170], bass: [186, 250], flt: [266, 350] };
  g.font = '600 22px system-ui, sans-serif'; g.fillStyle = `rgba(${ink},.55)`; g.textBaseline = 'middle';
  g.fillText('Volume', 8, (lanes.vol[0] + lanes.vol[1]) / 2); g.fillText('Bass', 8, (lanes.bass[0] + lanes.bass[1]) / 2); g.fillText('Filter', 8, (lanes.flt[0] + lanes.flt[1]) / 2);
  for (const [y0, y1] of Object.values(lanes)) { g.fillStyle = `rgba(${ink},.05)`; g.beginPath(); g.roundRect(L, y0, R - L, y1 - y0, 12); g.fill(); }
  if (tr.preset === 'none') { g.fillStyle = `rgba(${ink},.6)`; g.textAlign = 'center'; g.fillText('No transition — the next song starts right as this one ends', (L + R) / 2, H / 2); g.textAlign = 'left'; return; }
  // beat ticks (bars stronger)
  const beats = Math.max(1, tr.beats);
  if (beats <= 64) for (let b = 0; b <= beats; b++) { g.strokeStyle = `rgba(${ink},${b % 4 ? 0.07 : 0.16})`; g.lineWidth = 2; g.beginPath(); g.moveTo(X(b / beats), lanes.vol[0]); g.lineTo(X(b / beats), lanes.flt[1]); g.stroke(); }
  const N = 160, samp = []; for (let i = 0; i <= N; i++) samp.push(curvesAt(tr, i / N));
  const area = (side, rgb, y0, y1, val) => {
    g.beginPath(); g.moveTo(X(0), y1);
    samp.forEach((c, i) => g.lineTo(X(i / N), y1 - (y1 - y0) * val(c[side])));
    g.lineTo(X(1), y1); g.closePath(); g.fillStyle = `rgba(${rgb},.28)`; g.fill();
    g.beginPath(); samp.forEach((c, i) => { const y = y1 - (y1 - y0) * val(c[side]); i ? g.lineTo(X(i / N), y) : g.moveTo(X(0), y); }); g.strokeStyle = `rgba(${rgb},.95)`; g.lineWidth = 4; g.stroke();
  };
  area('out', acc, lanes.vol[0] + 8, lanes.vol[1] - 4, (c) => c.g);
  area('in', acc2, lanes.vol[0] + 8, lanes.vol[1] - 4, (c) => c.g);
  // bass: which song holds the low end (two rows)
  const bassRow = (side, rgb, y0, y1) => { for (let i = 0; i < N; i++) { const c = samp[i][side]; const on = 1 - Math.min(1, -c.low / 26); const vol = c.g; g.fillStyle = `rgba(${rgb},${(0.08 + 0.8 * on * Math.min(1, vol * 1.4)).toFixed(3)})`; g.fillRect(X(i / N), y0, (R - L) / N + 1, y1 - y0); } };
  bassRow('out', acc, lanes.bass[0] + 6, (lanes.bass[0] + lanes.bass[1]) / 2 - 2); bassRow('in', acc2, (lanes.bass[0] + lanes.bass[1]) / 2 + 2, lanes.bass[1] - 6);
  // filter: the band of frequencies let through (log scale), per song
  const fy = (f, y0, y1) => y1 - (y1 - y0) * (Math.log10(Math.max(20, Math.min(20000, f))) - Math.log10(20)) / 3;
  const band = (side, rgb, y0, y1) => {
    g.beginPath(); samp.forEach((c, i) => { const y = fy(c[side].lp, y0, y1); i ? g.lineTo(X(i / N), y) : g.moveTo(X(0), y); });
    for (let i = N; i >= 0; i--) g.lineTo(X(i / N), fy(samp[i][side].hp, y0, y1));
    g.closePath(); g.fillStyle = `rgba(${rgb},.35)`; g.fill();
  };
  band('out', acc, lanes.flt[0] + 4, (lanes.flt[0] + lanes.flt[1]) / 2 - 1); band('in', acc2, (lanes.flt[0] + lanes.flt[1]) / 2 + 1, lanes.flt[1] - 4);
}

// open from a playlist
export const openMix = (pid) => go('djmix', { id: pid });
