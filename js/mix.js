// Mix: play a playlist or folder as one continuous DJ-style set, right in its own song list.
// Each song is analyzed once (tempo, beat grid, key, loudness) — in the background after import — the set is
// built for the chosen mode, and every handoff gets a transition (Auto or one you pick and tweak).
import { app, lib, player, toast, modal, closeLayer, coverImg, hydrate, ico, refresh } from './core.js';
import { esc, h, fmtTime } from './util.js';
import { PRESETS, PRESET_ORDER, VOL, EQ, FLT, MODES, keyMatch, camHue, tempoFit, buildSet, lockRate, feltBpm, resolveTransition, timing, curvesAt, autoPreset } from './mixcore.js';

const R = app.renderers;
const T = (id) => lib.track(id);
export const info = (id) => { const a = lib.db.analysis?.[id]; return a && a.v === 1 && a.bpm ? a : null; };
const store = () => (lib.db.djmix ||= {});
export function mixOf(pid) {
  const m = (store()[pid] ||= { mode: 'flow', trans: {} });
  if (!m.mode) m.mode = m.reorder === false ? 'keep' : 'flow';
  m.trans ||= {}; m.bpm ||= 128; if (m.lock == null) m.lock = true;
  return m;
}
const pairKey = (a, b) => a + '>' + b;
export const isMixOn = (pid) => !!store()[pid]?.on;
export function setMixOn(pid, on) { mixOf(pid).on = !!on; lib.save(); }

// ---------------------------------------------------------------- analysis (foreground first, then the whole library quietly)
const SR = 11025;
let worker = null, wid = 0; const waiting = new Map();
const queue = []; const queued = new Set(); let running = 0; const progressFns = new Set();
export const bgOn = () => { try { return localStorage.getItem('pulse.mixBg') !== '0'; } catch { return true; } };
export function setBgOn(v) { try { localStorage.setItem('pulse.mixBg', v ? '1' : '0'); } catch {} if (v) analyzeLibrary(); }
function getWorker() {
  if (worker) return worker;
  worker = new Worker(new URL('./mixworker.js', import.meta.url));
  worker.onmessage = (e) => { const w = waiting.get(e.data.id); if (w) { waiting.delete(e.data.id); e.data.error ? w.reject(new Error(e.data.error)) : w.resolve(e.data.result); } };
  return worker;
}
const decoded = new Map();   // id -> mono Float32 at SR (last few, for waveforms)
async function decode(id, keep = true) {
  if (decoded.has(id)) return decoded.get(id);
  const t = T(id);
  let pcm = null;
  // Windows app: decoded natively, only the small mono result comes into the page
  if (app.P.mixPCM) { try { pcm = await app.P.mixPCM(t, SR); } catch (e) { console.warn('native decode failed, decoding here', e); } }
  if (!pcm) {
    const url = await app.P.audioURL(t); if (!url) return null;
    let buf = await (await fetch(url)).arrayBuffer();
    let ab = await new OfflineAudioContext(1, 1, SR).decodeAudioData(buf); buf = null;
    const n = ab.length; pcm = new Float32Array(n);
    for (let c = 0; c < ab.numberOfChannels; c++) { const d = ab.getChannelData(c); for (let i = 0; i < n; i++) pcm[i] += d[i] / ab.numberOfChannels; }
    ab = null;
  }
  // only songs you're looking at stay around (for their waveforms); the background pass keeps nothing
  if (keep) { decoded.set(id, pcm); if (decoded.size > 3) decoded.delete(decoded.keys().next().value); }
  return pcm;
}
async function analyzeOne(id, fg) {
  const t = T(id); if (!t || t.live || t.ext) return null;
  if (t.duration && t.duration > 1500) return { v: 1, bpm: 0, skip: 'long' };   // DJ sets, podcasts: not worth it
  const pcm0 = await decode(id, fg); if (!pcm0) return null;
  const pcm = fg ? pcm0.slice() : pcm0;   // background: hand the only copy to the worker
  return new Promise((resolve, reject) => { const k = ++wid; waiting.set(k, { resolve, reject }); getWorker().postMessage({ id: k, pcm, sr: SR }, [pcm.buffer]); });
}
let saveT = 0, bgTotal = 0;
function pump() {
  // songs you're looking at get two at a time; the background pass one at a time, and only when idle
  const fg = queue.some((q) => q.fg);
  const limit = fg ? 2 : 1;
  while (running < limit && queue.length) {
    if (!fg && player.loading) break;
    const { id, fg: isFg } = queue.shift(); running++;
    analyzeOne(id, isFg).then((r) => { (lib.db.analysis ||= {})[id] = r || { v: 1, bpm: 0, fail: 1 }; })
      .catch((e) => { console.warn('mix analysis failed', T(id)?.title, e); (lib.db.analysis ||= {})[id] = { v: 1, bpm: 0, fail: 1 }; })
      .finally(() => {
        running--; queued.delete(id);
        // results are small; saving the whole library every few seconds was a lot of churn, so the
        // background pass saves once a minute (and when it finishes)
        if (isFg) { clearTimeout(saveT); saveT = setTimeout(() => { saveT = 0; lib.save(); }, 4000); }
        else if (!saveT) saveT = setTimeout(() => { saveT = 0; lib.save(); }, 60000);
        if (!isFg && !queue.length) { clearTimeout(saveT); saveT = 0; lib.save(); }
        progressFns.forEach((f) => f(id));
        if (queue.some((q) => q.fg)) pump(); else setTimeout(pump, 900);   // background: gentle pace
      });
  }
}
/** analyze these songs next (what's on screen) */
export function analyze(ids) {
  const front = [];
  for (const id of ids) {
    if (lib.db.analysis?.[id] || !T(id) || T(id).live || T(id).ext) continue;
    if (queued.has(id)) { const i = queue.findIndex((q) => q.id === id); if (i >= 0 && !queue[i].fg) { queue.splice(i, 1); front.push({ id, fg: true }); } continue; }
    queued.add(id); front.push({ id, fg: true });
  }
  queue.unshift(...front); pump();
}
/** quietly analyze the whole library (after imports / on startup) */
export function analyzeLibrary() {
  if (!bgOn()) return;
  const all = Object.keys(lib.db.tracks || {}).filter((id) => !lib.db.analysis?.[id] && !queued.has(id) && !T(id)?.live && !T(id)?.ext);
  for (const id of all) { queued.add(id); queue.push({ id, fg: false }); }
  bgTotal = Math.max(bgTotal, queue.length);
  pump();
}
export function analysisStatus() {
  const ids = Object.keys(lib.db.tracks || {}).filter((id) => !T(id)?.live && !T(id)?.ext);
  const done = ids.filter((id) => lib.db.analysis?.[id]).length;
  return { done, total: ids.length, busy: running > 0 || queue.length > 0 };
}
export const onAnalysis = (f) => { progressFns.add(f); return () => progressFns.delete(f); };
const pending = (ids) => ids.filter((id) => !lib.db.analysis?.[id]).length;

// ---------------------------------------------------------------- the set (cached, so what you see is exactly what plays)
const setCache = new Map();
export function mixSet(pid) {
  const m = mixOf(pid), ids = lib.nodeTracks(pid).filter(T);
  const sig = [m.mode, m.bpm, ids.length, ids.filter((id) => lib.db.analysis?.[id]).length, ids.join(',')].join('|');
  const c = setCache.get(pid); if (c && c.sig === sig) return c.set;
  const set = buildSet(ids, info, { mode: m.mode, bpm: m.bpm });
  setCache.set(pid, { sig, set }); return set;
}
export const mixOrder = (pid) => mixSet(pid).ids;
const lockFor = (pid) => { const m = mixOf(pid); return m.mode === 'tempo' && m.lock ? m.bpm : 0; };
export function transitionFor(pid, a, b) { return resolveTransition(info(a), info(b), mixOf(pid).trans[pairKey(a, b)], lockFor(pid)); }
function plan(pid, a, b) {
  const tr = transitionFor(pid, a, b);
  const tm = timing(info(a), info(b), tr, T(a)?.duration || player.duration);
  return { ...tm, tr, rate: tr.rate, hold: !!tr.hold };
}
export function playMix(pid, start = 0, startAt = 0) {
  const n = lib.node(pid); if (!n) return;
  const ids = mixOrder(pid); if (!ids.length) { toast(mixOf(pid).mode === 'tempo' ? 'No songs here are near that tempo yet' : 'Nothing to mix yet'); return; }
  player.enableEngine();
  if (!player.engineOn) { toast('Mix needs the audio engine, which isn\'t available here'); return; }
  player.mix = { id: pid, plan: (a, b) => plan(pid, a, b), rateFor: (id) => { const L = lockFor(pid); return L ? lockRate(info(id), L) : 1; } };
  player._mixPlanK = null;
  player.playList(ids, start, { type: 'djmix', id: pid, label: 'Mix · ' + n.name }, { shuffle: false, startAt });
}
/** This mix is playing and its list changed (mode, tempo): carry on, continuing from the new list. */
function followQueue(pid) {
  if (player.source?.type !== 'djmix' || player.source.id !== pid) return;
  player.replaceContext(mixOrder(pid));
  const L = lockFor(pid);
  if (player.current && !player.fading) player.el.playbackRate = (player.settings.speed || 1) * (L ? lockRate(info(player.current), L) : 1);
}
function preview(pid, a) {
  const ids = mixOrder(pid); const i = ids.indexOf(a); if (i < 0) return;
  const nx = ids[i + 1]; if (!nx) return;
  const pl = plan(pid, a, nx);
  playMix(pid, i, Math.max(0, pl.outAt - 6));
}

// ---------------------------------------------------------------- drawing helpers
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


// ---------------------------------------------------------------- in-place list (the playlist / folder page transforms)
const modeLabel = (m) => (m.mode === 'tempo' ? `${MODES.tempo.name} · ${m.bpm} BPM` : MODES[m.mode]?.name || 'Best flow');
/** The mix version of a playlist/folder page: hero stays, actions + list become the mix. */
export function mixBody(id, hero, extraActions = '') {
  const n = lib.node(id), m = mixOf(id);
  const all = lib.nodeTracks(id).filter(T);
  analyze(all);
  const { ids, out } = mixSet(id);
  const isHere = () => player.source?.type === 'djmix' && player.source.id === id;
  const left = pending(all);
  const el = h('<div class="mx"></div>');
  el.appendChild(hero);
  const acts = h(`<div class="actions mx-acts"><button class="bigplay ${isHere() && player.playing ? 'is-playing' : ''}" title="Play mix">${ico('play').replace('<svg>', '<svg class="i-play">')}${ico('pause').replace('<svg>', '<svg class="i-pause">')}</button>
    <button class="pill mx-open on" data-djmix title="Back to the normal list">${ico('djmix')}Mix</button>
    <div class="seg mx-modes">${Object.entries(MODES).map(([k, v]) => `<button data-mode="${k}" class="${m.mode === k ? 'on' : ''}" title="${esc(v.desc)}">${v.name}</button>`).join('')}</div>
    ${m.mode === 'tempo' ? `<div class="mx-tempo"><input type="range" min="60" max="190" step="1" value="${m.bpm}"><b>${m.bpm}</b><small>BPM</small><label class="mx-lock" title="Play every song at exactly this tempo"><input type="checkbox" ${m.lock ? 'checked' : ''}> Lock</label></div>` : ''}
    <span class="grow"></span>${extraActions}</div>`);
  el.appendChild(acts);
  const note = h(`<div class="mx-note"><span class="mx-prog">${left ? `Listening to songs… ${all.length - left} of ${all.length}` : ''}</span><span>${esc(MODES[m.mode].desc)}${out.filter((o) => o.why !== 'pending').length ? ` · ${out.filter((o) => o.why !== 'pending').length} songs left out` : ''}</span><button class="lnk" data-allauto>Set every transition to Auto</button></div>`);
  el.appendChild(note);
  const list = h('<div class="page mx-list"></div>'); el.appendChild(list);
  const rows = [];
  ids.forEach((tid, i) => {
    const t = T(tid), A = info(tid);
    const r = lockFor(id) && A ? lockRate(A, lockFor(id)) : 1;
    rows.push(`<div class="mx-row ${tid === player.current && isHere() ? 'cur' : ''}" data-i="${i}" data-id="${tid}"><span class="n">${i + 1}</span><div class="th">${t.cover ? coverImg(t.cover, true) : ico('note')}</div>
      <div class="tt"><b>${esc(t.title)}</b><small>${esc(t.artist || '')}</small></div>
      <span class="mx-bpm">${A?.bpm ? `${Math.round(A.bpm)}<small>BPM</small>${Math.abs(r - 1) > 0.002 ? `<i>${r > 1 ? '+' : ''}${((r - 1) * 100).toFixed(1)}%</i>` : ''}` : ''}</span>${keyChip(A)}<span class="du">${t.duration ? fmtTime(t.duration) : ''}</span></div>`);
    const nx = ids[i + 1];
    if (nx) {
      const tr = transitionFor(id, tid, nx), B = info(nx);
      rows.push(`<button class="mx-tr ${tr.auto ? 'auto' : ''}" data-a="${tid}" data-b="${nx}"><span class="mx-chip">${presetGlyph(tr)}${tr.auto ? '<em>Auto</em>' : ''}${esc(PRESETS[tr.preset]?.name || 'Fade')}</span><span class="mx-meta">${esc(describe(tr, A, B))}</span>${ico('edit')}</button>`);
    }
  });
  const outRows = out.filter((o) => o.why !== 'pending');
  if (outRows.length) rows.push(`<div class="mx-out"><h3>Left out of this ${m.mode === 'tempo' ? 'tempo' : 'workout'}</h3>${outRows.slice(0, 200).map((o) => { const t = T(o.id), A = info(o.id); return `<div class="mx-row off"><span class="n"></span><div class="th">${t.cover ? coverImg(t.cover, true) : ico('note')}</div><div class="tt"><b>${esc(t.title)}</b><small>${esc(t.artist || '')}</small></div><span class="mx-bpm">${A?.bpm ? `${Math.round(A.bpm)}<small>BPM</small>` : ''}</span>${keyChip(A)}<span class="du"></span></div>`; }).join('')}</div>`);
  list.innerHTML = rows.join('') || `<div class="empty"><p>${m.mode === 'tempo' ? 'No songs here are near that tempo. Slide the tempo or wait for songs to finish analyzing.' : 'Add songs to mix them.'}</p></div>`;
  hydrate(list);

  const play = acts.querySelector('.bigplay');
  play.onclick = () => { if (isHere() && player.current) player.toggle(); else playMix(id); };
  acts.querySelector('[data-djmix]').onclick = () => { setMixOn(id, false); refresh(); };
  acts.querySelector('.mx-modes').onclick = (e) => {
    const b = e.target.closest('[data-mode]'); if (!b) return; m.mode = b.dataset.mode;
    // first time in Steady tempo: start at the tempo most of these songs share
    if (m.mode === 'tempo' && !m.bpmSet) { const t = all.map(info).filter(Boolean).map((A) => feltBpm(A.bpm, 125)).sort((x, y) => x - y); if (t.length) m.bpm = Math.round(t[Math.floor(t.length / 2)]); }
    player._mixPlanK = null; lib.save(); followQueue(id); refresh();
  };
  const rng = acts.querySelector('.mx-tempo input[type=range]');
  if (rng) {
    rng.oninput = () => { acts.querySelector('.mx-tempo b').textContent = rng.value; };
    rng.onchange = () => { m.bpm = +rng.value; m.bpmSet = true; player._mixPlanK = null; lib.save(); followQueue(id); refresh(); };
    acts.querySelector('.mx-lock input').onchange = (e) => { m.lock = e.target.checked; player._mixPlanK = null; lib.save(); followQueue(id); refresh(); };
  }
  note.querySelector('[data-allauto]').onclick = () => { m.trans = {}; player._mixPlanK = null; lib.save(); refresh(); toast('Every transition is back on Auto'); };
  list.addEventListener('click', (e) => {
    const tb = e.target.closest('.mx-tr'); if (tb) { editTransition(id, tb.dataset.a, tb.dataset.b); return; }
    const r = e.target.closest('.mx-row:not(.off)'); if (r) { if (isHere() && r.dataset.id === player.current) player.toggle(); else playMix(id, +r.dataset.i); }
  });
  const onP = (e) => {
    if (e === 'state' || e === 'track') {
      play.classList.toggle('is-playing', isHere() && player.playing);
      list.querySelectorAll('.mx-row').forEach((r) => r.classList.toggle('cur', isHere() && r.dataset.id === player.current));
    }
  };
  player.on(onP);
  const onA = (tid) => {
    const r = list.querySelector(`.mx-row[data-id="${CSS.escape(tid)}"]`), A = info(tid);
    if (r) { r.querySelector('.mx-bpm').innerHTML = A?.bpm ? `${Math.round(A.bpm)}<small>BPM</small>` : ''; r.querySelector('.mx-key').outerHTML = keyChip(A); }
    const l = pending(all); note.querySelector('.mx-prog').textContent = l ? `Listening to songs… ${all.length - l} of ${all.length}` : '';
    if (!l && all.includes(tid) && app.view === 'node' && !document.querySelector('.modal')) setTimeout(refresh, 300);
  };
  progressFns.add(onA);
  const pc = app.cleanup; app.cleanup = () => { pc?.(); player.listeners.delete(onP); progressFns.delete(onA); };
  return el;
}
// old links to the separate page: open the playlist with Mix on
R.djmix = ({ id }) => { setMixOn(id, true); return R.node({ id }); };

// ---------------------------------------------------------------- transition editor
function editTransition(pid, a, b) {
  const m = mixOf(pid); const key = pairKey(a, b);
  const A = info(a), B = info(b), tA = T(a), tB = T(b);
  let saved = { ...(m.trans[key] || {}) };
  // short chip labels so each lane fits on one line; the full name is the tooltip
  const SHORT = { smooth: 'Smooth', overlap: 'Overlap', fadecut: 'Fade in · cut', center: 'Center cut', dip: 'Dip', 'eq:center': 'Swap mid', 'eq:end': 'Swap at end', bands: '3-band', 'eq:none': 'None',
    hphalf: 'High-pass out', lplp: 'Low-pass in & out', hphp: 'High-pass in & out', lphp: 'Low in · high out', 'flt:none': 'None' };
  const segs = (lane, opts) => `<div class="seg mx-seg" data-lane="${lane}">${Object.entries(opts).map(([k, l]) => `<button data-v="${k}" title="${esc(l)}">${esc(SHORT[lane + ':' + k] || SHORT[k] || l)}</button>`).join('')}</div>`;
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
  const cur = () => resolveTransition(A, B, saved, lockFor(pid));
  let pcmA = null, pcmB = null;
  Promise.all([decode(a).catch(() => null), decode(b).catch(() => null)]).then(([x, y]) => { pcmA = x; pcmB = y; if (md.isConnected) draw(); });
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
    let waves = null;
    if (pcmA && pcmB && tr.preset !== 'none') {
      const tm = timing(A, B, tr, tA.duration || 0), cols = 220;
      waves = { out: peaks(pcmA, tm.outAt, tm.D, cols), in: peaks(pcmB, tm.inAt, tm.D * (tr.beatmatch ? tr.rate : 1), cols) };
    }
    drawViz(cv, tr, A, waves);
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
  const onClose = new MutationObserver(() => { if (!md.isConnected) { onClose.disconnect(); if (app.view === 'node') refresh(); } });
  onClose.observe(document.querySelector('#layer'), { childList: true, subtree: true });
  draw();
}

/** loudest sample per column for `len` seconds of a song starting at `from` */
function peaks(pcm, from, len, cols) {
  const out = new Float32Array(cols), a = Math.floor(from * SR), n = Math.max(1, Math.floor(len * SR / cols));
  for (let c = 0; c < cols; c++) { let m = 0; const s0 = a + c * n; for (let i = s0, e = Math.min(pcm.length, s0 + n); i < e; i++) { const v = pcm[i] < 0 ? -pcm[i] : pcm[i]; if (v > m) m = v; } out[c] = m; }
  return out;
}
/** The real waveforms of both songs across the handoff (shaped by the volume moves), plus bass and filter lanes */
function drawViz(cv, tr, A, waves) {
  const g = cv.getContext('2d'), W = cv.width, H = cv.height;
  const cs = getComputedStyle(document.body);
  const acc = cs.getPropertyValue('--acc-rgb').trim() || '236,72,153', acc2 = cs.getPropertyValue('--acc2-rgb').trim() || '99,102,241';
  const ink = document.body.classList.contains('light') ? '0,0,0' : '255,255,255';
  g.clearRect(0, 0, W, H);
  const L = 120, R = W - 16, X = (t) => L + (R - L) * t;
  const lanes = { vol: [8, 204], bass: [216, 264], flt: [276, 352] };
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
  if (waves) {
    // two stacked waveforms: faint = the song as it is, solid = what you hear through the handoff
    const top = lanes.vol[0] + 6, mid = (lanes.vol[0] + lanes.vol[1]) / 2, bot = lanes.vol[1] - 6;
    let mx = 0.01; for (const w of [waves.out, waves.in]) for (const v of w) if (v > mx) mx = v;
    const row = (w, side, rgb, y0, y1) => {
      const cy = (y0 + y1) / 2, hh = (y1 - y0) / 2, cw = (R - L) / w.length;
      for (let i = 0; i < w.length; i++) {
        const t = i / (w.length - 1), c = curvesAt(tr, t)[side], amp = (w[i] / mx) * hh;
        const bass = 1 - Math.min(1, -c.low / 26) * 0.3, hpCut = c.hp > 40 ? 0.55 + 0.45 * (1 - Math.min(1, Math.log10(c.hp / 10) / 2.2)) : 1, lpCut = c.lp < 18000 ? 0.5 + 0.5 * Math.min(1, Math.log10(c.lp / 300) / 1.9) : 1;
        const heard = amp * c.g * bass * hpCut * lpCut;
        g.fillStyle = `rgba(${rgb},.16)`; g.fillRect(L + i * cw, cy - amp, Math.max(1, cw - 1), amp * 2);
        g.fillStyle = `rgba(${rgb},.9)`; g.fillRect(L + i * cw, cy - heard, Math.max(1, cw - 1), heard * 2);
      }
    };
    row(waves.out, 'out', acc, top, mid - 3); row(waves.in, 'in', acc2, mid + 3, bot);
  } else {
    area('out', acc, lanes.vol[0] + 8, lanes.vol[1] - 4, (c) => c.g);
    area('in', acc2, lanes.vol[0] + 8, lanes.vol[1] - 4, (c) => c.g);
  }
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


