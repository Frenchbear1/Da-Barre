// Now Playing overlay, side panel (queue / lyrics / info), visualizer, sound panel, sleep timer, mini player.
import { app, lib, player, toast, go, menu, modal, closeLayer, swipeDown, coverImg, hydrate, ico, setImg, setLikeBtn, burst, marquee, slider, applyAccent, hexToRgb, flip } from './core.js';
import { $, $$, esc, h, fmtTime, clamp, debounce, throttle } from './util.js';
import { EQ_FREQS, EQ_PRESETS } from './player.js';
import { trackMenu, albumKey, longPress } from './views.js';
import { fetchLyrics, songInfo, artistInfo, fillFromInfo, findCover } from './online.js';
import { companionSend, openCompanion, closeCompanion, pushState, host } from './companion.js';

// ---------------- LRC lyrics ----------------
function parseLRC(text) {
  const lines = []; let offset = 0;
  for (const raw of text.split(/\r?\n/)) {
    const off = /^\[offset:\s*([+-]?\d+)\]/i.exec(raw); if (off) { offset = +off[1] / 1000; continue; }
    const tags = [...raw.matchAll(/\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]/g)]; if (!tags.length) continue;
    const txt = raw.replace(/\[[^\]]*\]/g, '').replace(/<\d+:\d+(?:\.\d+)?>/g, '').trim();
    for (const t of tags) lines.push({ t: +t[1] * 60 + parseFloat(t[2].replace(':', '.')) - offset, txt });
  }
  return lines.sort((a, b) => a.t - b.t);
}
const lyricCache = new Map();
async function getLyrics(t) {
  if (!t) return null; if (lyricCache.has(t.id)) return lyricCache.get(t.id);
  let text = null, src = '';
  if (t.lrc) { try { text = await app.P.readLrc(t); src = 'Synced lyrics (.lrc)'; } catch {} }
  if (!text && lib.db.lyrics[t.id]) { text = lib.db.lyrics[t.id]; src = lib.db.lyricSrc?.[t.id] === 'LRCLIB' ? 'Lyrics from LRCLIB' : lib.db.lyricSrc?.[t.id] === 'ai' ? 'Transcribed on this device (AI)' : lib.db.lyricSrc?.[t.id] === 'synced' ? 'Lyrics synced on this device (AI)' : 'Embedded lyrics'; }
  let netFail = false;
  if (!text && !t.live) { text = await fetchLyrics(t).catch(() => { netFail = true; return null; }); if (text) src = 'Lyrics from LRCLIB'; }
  if (!text) { if (!netFail && navigator.onLine !== false) lyricCache.set(t.id, null); return null; } // offline: try again later
  const synced = /\[\d{1,3}:\d{1,2}/.test(text) ? parseLRC(text) : null;
  const r = { synced: synced && synced.length > 2 ? synced : null, plain: text.replace(/\[[^\]]*\]/g, '').trim(), src };
  lyricCache.set(t.id, r); return r;
}
// ---------------- Automatic lyrics (thinks ahead through the queue) ----------------
// For the playing song and the next two: load synced lyrics; if only the words exist, the on-device AI syncs them
// to the song; if no words exist anywhere, it transcribes. Runs one song at a time in the background.
const autoLyr = new Map(); // id -> { state: 'busy'|'done'|'fail', msg, pct }
const autoOn = () => app.S.online?.autoLyrics !== false && !app.companion;
function lyrStatus(id, msg, pct) { const st = autoLyr.get(id) || {}; st.msg = msg; st.pct = pct; autoLyr.set(id, st); document.dispatchEvent(new CustomEvent('pulse-lyr', { detail: { id, msg, pct } })); }
async function lyricWork(t) {
  try {
    const L = await getLyrics(t);
    if (L?.synced) {
      const how = app.lowMem || app.safe ? null : lyricCheck(t);
      if (how) await fixTiming(t, L, how, (msg, pct) => lyrStatus(t.id, msg, pct));
      autoLyr.set(t.id, { state: 'done' }); document.dispatchEvent(new CustomEvent('pulse-lyr', { detail: { id: t.id, done: true } }));
      return;
    }
    if (app.lowMem || app.safe) { autoLyr.set(t.id, { state: 'fail' }); return; } // no on-device AI here: online lyrics only
    if (!t.duration || t.duration > 15 * 60) { autoLyr.set(t.id, { state: 'fail' }); return; } // skip very long tracks
    const T = await import('./transcribe.js');
    const cb = (msg, pct) => lyrStatus(t.id, msg, pct);
    lyrStatus(t.id, L?.plain ? 'Syncing the words to the song…' : 'Listening for lyrics…', 0);
    const r = L?.plain ? await T.syncLyrics(t, L.plain, cb) : await T.transcribeLyrics(t, cb);
    if (r && t.virtual) lyricCache.set(t.id, { synced: parseLRC(r), plain: L?.plain || '', src: L?.plain ? 'Synced on this device (AI)' : 'Transcribed on this device (AI)' });
    else lyricCache.delete(t.id);
    autoLyr.set(t.id, { state: r ? 'done' : 'fail' });
    document.dispatchEvent(new CustomEvent('pulse-lyr', { detail: { id: t.id, done: true } }));
    if (r && t.id === player.current) { drawPanel(); if (npTab === 'lyrics') { npTab = null; npRight('lyrics'); } }
  } catch (e) { autoLyr.set(t.id, { state: 'fail' }); document.dispatchEvent(new CustomEvent('pulse-lyr', { detail: { id: t.id, done: true } })); }
}
// Should synced lyrics be re-timed against this recording? Online lyrics are timed to the studio version; if this
// file is a different length (video rip, radio edit…) or we don't know, check. Lyrics the AI made before the
// timing fix are redone once.
function lyricCheck(t) {
  if (t.lrc || app.S.online?.checkLyrics === false) return null;
  const src = lib.db.lyricSrc?.[t.id], ver = lib.db.lyricVer?.[t.id] || (t.virtual ? t.lyricVer : 0) || 0;
  if (ver >= 2) return null;
  if (src === 'ai') return 'transcribe';
  if (src === 'synced') return 'resync';
  const ld = lib.db.lyricDur?.[t.id] ?? t.lyricDur;
  if (ld && t.duration && Math.abs(ld - t.duration) <= 1.5) return null; // same length as the timed version: trust it
  return 'verify';
}
async function fixTiming(t, L, how, cb) {
  const T = await import('./transcribe.js');
  let r = null;
  if (how === 'transcribe') r = await T.transcribeLyrics(t, cb);
  else if (how === 'resync') r = await T.syncLyrics(t, L.plain || L.synced.map((l) => l.txt).join('\n'), cb);
  else r = await T.verifyLyrics(t, L.synced, cb);
  if (t.virtual) { t.lyricVer = 2; if (r) lyricCache.set(t.id, { ...L, synced: parseLRC(r), src: L.src + ' · timed to this recording' }); }
  else lyricCache.delete(t.id);
  if (r && t.id === player.current && npTab === 'lyrics') { npTab = null; npRight('lyrics'); }
  if (r && t.id === player.current) drawPanel();
  return r;
}
export const lyricsAhead = debounce(() => {
  if (!autoOn() || !player.current) return;
  const ids = [player.current, ...player.upNext.slice(0, 2), ...player.upcomingContext(3).map((c) => c.id)];
  const uniq = [...new Set(ids)].slice(0, 3);
  for (const id of uniq) { const t = lib.track(id); if (!t || t.live || autoLyr.has(id)) continue; autoLyr.set(id, { state: 'busy' }); lyricWork(t); }
}, 1500);

export async function lyricsEl(t) {
  const L = await getLyrics(t);
  if (!t) return h('<div class="empty"><p>Play something to see lyrics.</p></div>');
  const busy = autoOn() && autoLyr.get(t.id)?.state === 'busy';
  const live = (e) => { const st = e.querySelector('.ai-st'); if (!st) return e; const on = (ev) => { if (!e.isConnected) { document.removeEventListener('pulse-lyr', on); return; } if (ev.detail.id === t.id && !ev.detail.done) st.textContent = ev.detail.msg + (ev.detail.pct ? ` ${Math.round(ev.detail.pct)}%` : ''); }; document.addEventListener('pulse-lyr', on); const cur = autoLyr.get(t.id); if (cur?.msg) st.textContent = cur.msg + (cur.pct ? ` ${Math.round(cur.pct)}%` : ''); return e; };
  if (!L && busy) return live(h(`<div class="empty" style="padding:36px 10px"><svg><use href="#i-lyrics"/></svg><h3>Finding the lyrics…</h3><p>Da Barre is listening to the song on your device to write them out, synced.</p><small class="ai-st"></small></div>`));
  if (!L) {
    const e = h(`<div class="empty" style="padding:36px 10px"><svg><use href="#i-lyrics"/></svg><h3>No lyrics found</h3><p>${t.live ? 'This one doesn’t have words.' : 'Nothing online or in the file. Da Barre can listen to the song and write them out with on-device AI (beta) — rough on busy mixes, but synced.'}</p>${t.live ? '' : `<button class="pill solid" data-ai>${ico('spark')}Transcribe lyrics</button><small class="ai-st"></small>`}</div>`);
    e.querySelector('[data-ai]')?.addEventListener('click', async (ev) => {
      const b = ev.currentTarget, st = e.querySelector('.ai-st'); b.disabled = true;
      try {
        const { transcribeLyrics } = await import('./transcribe.js');
        const r = await transcribeLyrics(t, (msg, pct) => { st.textContent = msg + (pct ? ` ${Math.round(pct)}%` : ''); });
        if (!r) { st.textContent = 'Couldn’t make out any words in this song.'; b.disabled = false; return; }
        lyricCache.delete(t.id); toast('Lyrics transcribed'); drawPanel(); if (npTab === 'lyrics') { npTab = null; npRight('lyrics'); }
      } catch (err) { st.textContent = 'Transcription failed: ' + (err.message || err); b.disabled = false; }
    });
    return e;
  }
  if (!L.synced) {
    if (busy) return live(h(`<div class="lyrics plain"><div class="lyr-sync"><span class="spin"></span><small class="ai-st">Syncing the words to the song…</small></div>${L.plain.split(/\n{2,}/).map((p) => `<p>${esc(p)}</p>`).join('')}<div class="lyr-src">${esc(L.src)}</div></div>`));
    const e = h(`<div class="lyrics plain">${t.live ? '' : `<div class="lyr-sync"><button class="pill solid" data-sync>${ico('spark')}Sync to the song</button><small>The AI listens for when each line is sung (on your device)</small></div>`}${L.plain.split(/\n{2,}/).map((p) => `<p>${esc(p)}</p>`).join('')}<div class="lyr-src">${esc(L.src)}</div></div>`);
    e.querySelector('[data-sync]')?.addEventListener('click', async (ev) => {
      const b = ev.currentTarget, st = e.querySelector('.lyr-sync small'); b.disabled = true;
      try {
        const { syncLyrics } = await import('./transcribe.js');
        const r = await syncLyrics(t, L.plain, (msg, pct) => { st.textContent = msg + (pct ? ` ${Math.round(pct)}%` : ''); });
        if (!r) { st.textContent = 'Couldn’t line the words up with this song.'; b.disabled = false; return; }
        if (t.virtual) lyricCache.set(t.id, { ...L, synced: parseLRC(r), src: 'Synced on this device (AI)' }); else lyricCache.delete(t.id);
        toast('Lyrics synced'); drawPanel(); if (npTab === 'lyrics') { npTab = null; npRight('lyrics'); }
      } catch (err) { st.textContent = 'Sync failed: ' + (err.message || err); b.disabled = false; }
    });
    return e;
  }
  const checking = busy && autoLyr.get(t.id)?.msg;
  const el = h(`<div class="lyrics synced">${L.synced.map((l, i) => `<p data-i="${i}" data-t="${l.t}">${esc(l.txt) || '♪'}</p>`).join('')}<div class="lyr-src">${esc(L.src)}${lib.db.lyricVer?.[t.id] >= 2 && lib.db.lyricSrc?.[t.id] === 'LRCLIB' ? ' · timed to your recording' : ''}${t.lrc || t.live ? '' : `<button class="lyr-fix" data-fix title="The AI listens to this recording and re-times every line">${checking ? 'Checking the timing…' : 'Lines early or late? Re-time'}</button>`}</div></div>`);
  el.querySelector('[data-fix]')?.addEventListener('click', async (ev) => {
    ev.stopPropagation(); const b = ev.currentTarget; if (b.disabled) return; b.disabled = true;
    const how = lib.db.lyricSrc?.[t.id] === 'ai' ? 'transcribe' : lib.db.lyricSrc?.[t.id] === 'synced' ? 'resync' : 'verify';
    try { const r = await fixTiming(t, L, how, (msg, pct) => { b.textContent = msg + (pct ? ` ${Math.round(pct)}%` : ''); }); if (!r) { b.textContent = 'Timing already matches'; } else toast('Lyrics re-timed to this recording'); }
    catch (err) { b.textContent = 'Couldn’t re-time: ' + (err.message || err); b.disabled = false; }
  });
  el.addEventListener('click', (e) => { const p = e.target.closest('p[data-t]'); if (p) { player.seek(+p.dataset.t + 0.01); if (!player.playing) player.play(); } });
  let last = -1; let userScroll = 0;
  const sc = () => el.closest('#panelBody, .np-right');
  el.addEventListener('wheel', () => { userScroll = Date.now(); }, { passive: true }); el.addEventListener('touchmove', () => { userScroll = Date.now(); }, { passive: true });
  el.sync = () => {
    const tm = player.time + 0.15; let i = -1;
    for (let k = 0; k < L.synced.length; k++) { if (L.synced[k].t <= tm) i = k; else break; }
    if (i === last) return; last = i;
    const ps = el.children;
    for (let k = 0; k < L.synced.length; k++) { ps[k].classList.toggle('on', k === i); ps[k].classList.toggle('past', k < i); ps[k].classList.toggle('next', k === i + 1); }
    if (i >= 0) { // karaoke fill across the line, timed to how long it's sung
      const p = ps[i], dur = Math.max(0.6, Math.min(12, ((L.synced[i + 1]?.t ?? L.synced[i].t + 4) - L.synced[i].t)));
      p.style.setProperty('--ld', dur + 's'); p.style.animation = 'none'; void p.offsetWidth; p.style.animation = '';
    }
    const s = sc(); if (i >= 0 && s && Date.now() - userScroll > 3000) glide(s, ps[i].offsetTop - s.clientHeight * 0.38);
  };
  el.pause = (v) => el.classList.toggle('paused', v);
  setTimeout(() => el.sync(), 30);
  return el;
}

// eased scroll to the next line (smoother and more consistent than the browser's smooth scroll)
function glide(s, to) {
  to = Math.max(0, Math.min(to, s.scrollHeight - s.clientHeight));
  if (app.S.anim === 'off' || document.hidden) { s.scrollTop = to; return; }
  cancelAnimationFrame(s._glide); const from = s.scrollTop, d = to - from; if (Math.abs(d) < 2) return;
  const dur = Math.min(900, 420 + Math.abs(d) * 0.6), t0 = performance.now();
  const ease = (x) => 1 - Math.pow(1 - x, 4); // fast start, soft landing
  const step = (now) => { const k = Math.min(1, (now - t0) / dur); s.scrollTop = from + d * ease(k); if (k < 1) s._glide = requestAnimationFrame(step); };
  s._glide = requestAnimationFrame(step);
}

// ---------------- Queue ----------------
export function queueEl(dark) {
  const cur = player.track; const el = h('<div class="queue"></div>');
  const row = (id, extra = '', cls = '') => { const t = lib.track(id); if (!t) return ''; return `<div class="qrow ${cls}" data-id="${id}" ${extra}><div class="th">${t.cover ? coverImg(t.cover, true) : ico('note')}</div><div class="tt"><b>${esc(t.title)}</b><small>${esc(t.artist || 'Unknown Artist')}</small></div>${cls.includes('up') || cls.includes('ctx') ? `<button class="ib sm x" title="Remove from queue">${ico('x')}</button><span class="grip" title="Drag to reorder">${ico('grip')}</span>` : ''}</div>`; };
  let html = '';
  if (cur) html += `<div class="q-h">Now playing</div>${row(cur.id, '', 'cur')}`;
  if (player.upNext.length) html += `<div class="q-h">Next in queue <a data-clear>Clear</a></div>` + player.upNext.map((id, i) => row(id, `data-u="${i}"`, 'up')).join('');
  const ctx = player.upcomingContext(100);
  if (ctx.length) html += `<div class="q-h">Next from: ${esc(player.source?.label || 'Library')} <small>${player.shuffle ? 'Shuffled' : ''}</small></div>` + ctx.map((c) => row(c.id, `data-p="${c.p}"`, c.p > player.pos ? 'ctx' : '')).join('');
  if (!cur && !html) html = '<div class="empty"><svg><use href="#i-queue"/></svg><p>Your queue is empty.</p></div>';
  el.innerHTML = html; hydrate(el);
  el.addEventListener('click', (e) => {
    const r = e.target.closest('.qrow'); if (!r) { if (e.target.closest('[data-clear]')) player.clearUpNext(); return; }
    if (e.target.closest('.grip')) return;
    if (e.target.closest('.x')) { r.classList.add('leaving'); setTimeout(() => (r.dataset.u != null ? player.removeUpNext(+r.dataset.u) : player.removeContext(+r.dataset.p)), 180); return; }
    if (r.dataset.u != null) { const [id] = player.upNext.splice(+r.dataset.u, 1); player.load(id, true); player.emit('queue'); }
    else if (r.dataset.p != null) player.jumpTo(+r.dataset.p);
    else if (r.classList.contains('cur')) player.toggle();
  });
  el.addEventListener('contextmenu', (e) => { const r = e.target.closest('.qrow'); if (!r) return; e.preventDefault(); trackMenu([r.dataset.id], { x: e.clientX, y: e.clientY }); });
  // drag the handle to reorder (mouse or touch); a row can only move within its own section
  el.addEventListener('pointerdown', (e) => {
    const g = e.target.closest('.grip'); if (!g) return; const r = g.closest('.qrow'); e.preventDefault();
    const sect = r.dataset.u != null ? 'u' : 'p'; const rows = [...el.querySelectorAll(`.qrow[data-${sect}]`)].filter((x) => sect === 'u' || x.classList.contains('ctx'));
    const y0 = e.clientY, h0 = r.offsetHeight; let target = rows.indexOf(r); const from = target;
    r.classList.add('dragging'); g.setPointerCapture(e.pointerId);
    const mv = (ev) => {
      const dy = ev.clientY - y0; r.style.transform = `translateY(${dy}px)`;
      target = Math.max(0, Math.min(rows.length - 1, from + Math.round(dy / h0)));
      rows.forEach((x, k) => { if (x === r) return; const shift = from < target && k > from && k <= target ? -h0 : from > target && k < from && k >= target ? h0 : 0; x.style.transform = shift ? `translateY(${shift}px)` : ''; });
    };
    const up = () => {
      g.removeEventListener('pointermove', mv); g.removeEventListener('pointerup', up); g.removeEventListener('pointercancel', up);
      rows.forEach((x) => (x.style.transform = '')); r.classList.remove('dragging');
      if (target === from) return;
      if (sect === 'u') player.moveUpNext(from, target);
      else player.moveContext(+rows[from].dataset.p, +rows[target].dataset.p);
      navigator.vibrate?.(6);
    };
    g.addEventListener('pointermove', mv); g.addEventListener('pointerup', up); g.addEventListener('pointercancel', up);
  });
  return el;
}
// Spotify-style "Now playing" view in the side panel (used instead of full screen on wide windows)
function infoEl() {
  const t = player.track; if (!t) return h('<div class="empty"><svg><use href="#i-note"/></svg><p>Nothing playing yet.</p></div>');
  const liked = lib.isLiked(t.id);
  const qual = [t.bitrate && t.bitrate + ' kbps', t.sampleRate && t.sampleRate / 1000 + ' kHz', t.bitDepth && t.bitDepth + '-bit'].filter(Boolean).join(' • ');
  const next = [...player.upNext.map((id) => ({ id })), ...player.upcomingContext(3)].slice(0, 3);
  const el = h(`<div class="npv">
    <div class="npv-art">${t.cover ? coverImg(t.cover, false) : `<div class="npv-ph">${ico('note')}</div>`}</div>
    <div class="npv-head"><div class="npv-meta"><div class="marq"><h2>${esc(t.title)}</h2></div><a data-ar>${esc(t.artist || 'Unknown artist')}</a></div>
      <button class="ib lk ${liked ? 'on' : ''}" data-lk title="Like">${ico(liked ? 'heart-f' : 'heart')}</button><button class="ib" data-mo title="More">${ico('more')}</button></div>
    <div class="npv-card"><div class="npv-ct">About this song</div><dl class="kv">${[['Album', t.album], ['Year', t.year || ''], ['Genre', t.genre], ['Plays', lib.db.plays[t.id] || 0], ['Quality', qual]].filter((x) => x[1] !== '' && x[1] != null).map(([k, v]) => `<dt>${k}</dt><dd>${k === 'Album' ? `<a data-al>${esc(v)}</a>` : esc(String(v))}</dd>`).join('')}</dl></div>
    ${next.length ? `<div class="npv-card"><div class="npv-ct">Next in queue <a data-q>Open queue</a></div>${next.map((x) => { const n = lib.track(x.id); return n ? `<div class="qrow" data-id="${x.id}"><div class="th">${n.cover ? coverImg(n.cover, true) : ico('note')}</div><div class="tt"><b>${esc(n.title)}</b><small>${esc(n.artist)}</small></div></div>` : ''; }).join('')}</div>` : ''}
    <button class="pill npv-full" data-full>${ico('expand')}Full screen</button>
  </div>`);
  hydrate(el);
  const q = (x) => el.querySelector(x);
  q('[data-ar]').onclick = () => go('artist', { key: albumKey(t).split('\u0001')[0] });
  q('[data-al]') && (q('[data-al]').onclick = () => go('album', { key: albumKey(t) }));
  q('[data-lk]').onclick = (e) => { lib.like(t.id); const b = e.currentTarget; setLikeBtn(b, lib.isLiked(t.id)); if (lib.isLiked(t.id)) burst(b); };
  q('[data-mo]').onclick = (e) => trackMenu([t.id], { el: e.currentTarget });
  q('[data-q]') && (q('[data-q]').onclick = () => openPanel('queue'));
  q('[data-full]').onclick = () => openNP(true);
  el.addEventListener('click', (e) => { const r = e.target.closest('.qrow'); if (r) { const i = player.upNext.indexOf(r.dataset.id); if (i >= 0) { player.upNext.splice(i, 1); player.load(r.dataset.id, true); player.emit('queue'); } else { const u = player.upcomingContext(400).find((x) => x.id === r.dataset.id); u ? player.jumpTo(u.p) : player.next(); } } });
  requestAnimationFrame(() => marquee(q('.marq')));
  if (!t.virtual) onlineInfo(t, el);
  return el;
}
async function onlineInfo(t, el) {
  const [si, ai] = await Promise.all([songInfo(t).catch(() => null), artistInfo(t.artist).catch(() => null)]);
  if (!el.isConnected || player.track?.id !== t.id) return;
  const kv = el.querySelector('.npv .kv');
  if (si && kv) {
    const missing = (si.genre && !t.genre) || (si.year && !t.year) || (si.album && (!t.album || t.albumGuess));
    if (missing) { const b = h(`<button class="pill sm-pill">${ico('spark')}Fill in missing info</button>`); b.onclick = () => { if (fillFromInfo(t, si)) { toast('Song info updated'); drawPanel(); } }; kv.after(b); }
    if (si.url) { const a = h(`<a class="npv-link">${ico('ext')}Open in Apple Music</a>`); a.onclick = () => app.P.openURL?.(si.url) ?? window.open(si.url); (el.querySelector('.npv-card') || el).appendChild(a); }
  }
  if (ai?.bio) {
    const card = h(`<div class="npv-card npv-artist">${ai.img ? `<div class="npv-aimg" style="background-image:url('${ai.img.replace(/'/g, '%27')}')"></div>` : ''}<div class="npv-ct">About the artist</div><p>${esc(ai.bio)}</p>${ai.url ? `<a class="npv-link">${ico('ext')}Wikipedia</a>` : ''}</div>`);
    card.querySelector('.npv-link')?.addEventListener('click', () => app.P.openURL?.(ai.url) ?? window.open(ai.url));
    el.querySelector('.npv-full')?.before(card);
  }
}
let coverTry = '';
export function autoCover(t) { if (!t || t.cover || t.virtual || coverTry === t.id) return; coverTry = t.id; setTimeout(() => { if (!t.cover) findCover(t).catch(() => {}); }, 4000); }
// ---------------- Devices (where the sound comes out) ----------------
const devIcon = (l) => /airpods|buds|headphone|headset|earphone|wh-|wf-|beats|bose qc/i.test(l) ? 'headphones' : /hdmi|display|tv|nvidia|monitor|intel\(r\) display|amd high definition/i.test(l) ? 'tv' : /speaker|echo|alexa|soundbar|jbl|sonos|boom|ue /i.test(l) && !/realtek|laptop|internal/i.test(l) ? 'speaker' : 'laptop';
const cleanLabel = (l) => (l || '').replace(/^Default - /, '').replace(/\s*\((?:[0-9a-f]{4}:[0-9a-f]{4}|Bluetooth)\)\s*$/i, '').trim();
/** Your other Da Barre devices (signed in): see what they play, control them, move playback there or here. */
async function myDevicesHTML() {
  let c; try { c = await import('./cloud.js'); } catch { return ''; }
  if (!c.cloud.user || !c.remoteEnabled()) return '';
  const list = [...c.remote.devices.values()];
  const rows = list.map((d) => {
    const on = c.remote.target === d.device;
    const what = d.title ? `${d.playing ? 'Playing' : 'Paused'}: ${esc(d.title)}${d.artist ? ' · ' + esc(d.artist) : ''}` : 'Nothing playing';
    return `<div class="dev-row rd ${on ? 'on' : ''}"><div class="dev-ic">${ico(d.kind === 'windows' ? 'laptop' : 'devices')}</div><div class="dev-t"><b>${esc(d.deviceName || 'Device')}</b><small>${what}</small></div>
      <div class="rd-act">${on ? `<button class="pill sm" data-rd-stop>Stop controlling</button>` : `<button class="pill sm" data-rd-ctl="${esc(d.device)}">Control</button>`}${player.track ? `<button class="pill sm" data-rd-move="${esc(d.device)}" title="Keep listening there from the same spot">Play there</button>` : ''}${d.fp ? `<button class="pill sm" data-rd-here="${esc(d.device)}" title="Carry on here with the same queue">Play here</button>` : ''}</div></div>`;
  }).join('');
  return `<div class="dev-h">Your Da Barre devices${c.remote.connected ? '' : ' <small>(connecting…)</small>'}</div>${rows || '<p class="dev-note">Open Da Barre on your iPhone or iPad (signed in) and it shows up here.</p>'}`;
}

export async function devicesEl() {
  const el = h('<div class="devs"><div class="empty" style="padding:30px 0"><span class="spin"></span></div></div>');
  const mine = h('<div class="devs-mine"></div>');
  const drawMine = async () => { mine.innerHTML = await myDevicesHTML(); };
  import('./cloud.js').then((c) => { const off = c.onRemote(() => { if (!el.isConnected) { off(); return; } drawMine(); }); }).catch(() => {});
  mine.addEventListener('click', async (e) => {
    const c = await import('./cloud.js');
    const b = e.target.closest('button'); if (!b) return;
    if (b.dataset.rdCtl) { c.controlDevice(b.dataset.rdCtl); toast('Your controls now play on ' + (c.remote.devices.get(b.dataset.rdCtl)?.deviceName || 'that device')); }
    else if (b.hasAttribute('data-rd-stop')) { c.controlDevice(null); toast('Controlling this computer again'); }
    else if (b.dataset.rdMove) { c.transferTo(b.dataset.rdMove) ? toast('Moved to ' + (c.remote.devices.get(b.dataset.rdMove)?.deviceName || 'your device')) : toast('Nothing to move'); }
    else if (b.dataset.rdHere) { c.bringHere(b.dataset.rdHere) ? toast('Playing here') : toast('Those songs aren’t in this library'); }
    drawMine();
  });
  const draw0 = async (unlock) => { await draw(unlock); el.prepend(mine); drawMine(); };
  const draw = async (unlock) => {
    const T = app.isDesktop ? 'This computer' : 'This device';
    if (!player.canPickOutput()) {
      const air = !!window.WebKitPlaybackTargetAvailabilityEvent;
      el.innerHTML = `<div class="dev-cur"><div class="dev-ic">${ico(app.isMobile ? 'devices' : 'laptop')}</div><div class="dev-t"><b>${T}</b><small>Playing here</small></div></div>
        ${air ? `<button class="pill accent dev-air" data-air>${ico('airplay')}AirPlay & Bluetooth</button><p class="dev-note">Pick AirPods, a speaker, an Apple TV or your car — the same list as Control Center.</p>` : `<p class="dev-note">This browser doesn’t let apps choose a speaker. Change the output in your system’s sound settings instead.</p>`}`;
      el.querySelector('[data-air]')?.addEventListener('click', () => { player.el.webkitShowPlaybackTargetPicker?.(); });
      return;
    }
    const list = await player.outputs(unlock); const sink = player.sink;
    const def = list.find((d) => d.deviceId === 'default'); const defName = cleanLabel(def?.label) || 'System default';
    const others = list.filter((d) => d.deviceId !== 'default');
    const cur = sink === 'default' ? null : others.find((d) => d.deviceId === sink);
    const curName = cur ? cleanLabel(cur.label) : defName;
    const unnamed = list.length && list.every((d) => !d.label);
    el.innerHTML = `<div class="dev-cur"><div class="dev-ic on">${ico(cur ? devIcon(cur.label) : 'laptop')}</div><div class="dev-t"><b>${esc(curName)}</b><small>${cur ? 'Playing on this device' : `${T} • follows your Windows default`}</small></div><div class="eqbars"><i></i><i></i><i></i></div></div>
      <div class="dev-h">Select a device</div>
      <div class="dev-row ${!cur ? 'on' : ''}" data-dev="default"><div class="dev-ic">${ico('laptop')}</div><div class="dev-t"><b>${T}</b><small>Same as Windows: ${esc(defName)}</small></div>${!cur ? ico('check') : ''}</div>
      ${others.map((d, i) => { const name = cleanLabel(d.label) || `Audio output ${i + 1}`; const on = d.deviceId === sink; const bt = /bluetooth|airpods|buds|hands-free|stereo\)|wh-|wf-/i.test(d.label); return `<div class="dev-row ${on ? 'on' : ''}" data-dev="${esc(d.deviceId)}" data-name="${esc(name)}"><div class="dev-ic">${ico(devIcon(d.label))}</div><div class="dev-t"><b>${esc(name)}</b>${bt ? `<small>${ico('bluetooth')}Bluetooth</small>` : ''}</div>${on ? ico('check') : ''}</div>`; }).join('')}
      ${unnamed ? `<button class="pill dev-unlock" data-unlock>${ico('refresh')}Show device names</button><p class="dev-note">Windows only shares device names after you allow audio access once. Da Barre never records anything — it lets go right away.</p>` : ''}
      <div class="dev-foot">
        <a data-bt>${ico('bluetooth')}<span>Pair a Bluetooth device</span>${ico('ext')}</a>
        <a data-help>${ico('info')}<span>What can I connect to?</span></a>
      </div>`;
  };
  el.addEventListener('click', async (e) => {
    const r = e.target.closest('[data-dev]');
    if (r) { if (r.classList.contains('on')) return; r.classList.add('busy'); try { await player.setOutput(r.dataset.dev, r.dataset.name); app.saveS(); toast(r.dataset.dev === 'default' ? 'Playing on this computer' : `Playing on ${r.dataset.name}`); } catch { toast('Couldn’t switch to that device'); } draw0(); return; }
    if (e.target.closest('[data-unlock]')) { draw0(true); return; }
    if (e.target.closest('[data-bt]')) { app.P.openURL('ms-settings:bluetooth'); return; }
    if (e.target.closest('[data-help]')) modal(`<h2>What can I connect to?</h2><p style="line-height:1.55;color:var(--tx2)">Anything Windows can play sound through: <b>Bluetooth</b> headphones and speakers (including an Echo or Google speaker paired over Bluetooth), your <b>TV or monitor over HDMI</b>, <b>USB</b> headsets and DACs, and your computer’s own speakers.<br><br>Switching here only moves Da Barre — the rest of your PC keeps using the Windows default. Da Barre remembers your choice and goes back to it when the device reconnects.<br><br><b>Google Cast and Wi-Fi Echo streaming</b> aren’t available: the window Da Barre runs in has no casting built in. Pair the speaker over Bluetooth instead and it shows up here.</p><div class="row"><button class="pill solid" id="ok">Got it</button></div>`).querySelector('#ok').onclick = () => closeLayer();
  });
  el.redraw = draw0;
  draw0(false);
  return el;
}
let devWatch = false;
export function watchDevices() {
  if (devWatch || !navigator.mediaDevices?.addEventListener) return; devWatch = true;
  navigator.mediaDevices.addEventListener('devicechange', async () => {
    const sink = player.sink; if (app.S.panel === 'devices') drawPanel();
    if (sink === 'default' && !app.S._lostSink) return;
    const list = await player.outputs(false); const want = app.S._lostSink || sink;
    if (app.S._lostSink && list.some((d) => d.deviceId === want)) { await player.setOutput(want, app.S.sinkLabel).catch(() => {}); app.S._lostSink = null; app.saveS(); toast(`Back on ${app.S.sinkLabel}`); return; }
    if (sink !== 'default' && !list.some((d) => d.deviceId === sink)) { // e.g. Bluetooth headphones turned off
      player.pause?.(); toast(`${app.S.sinkLabel || 'Your device'} disconnected — paused`);
      const label = app.S.sinkLabel; await player.setOutput('default').catch(() => {}); app.S._lostSink = sink; app.S.sinkLabel = label; app.saveS();
    }
  });
  player.restoreOutput?.();
}

// Wide windows get the side-panel view; narrow ones (and the full-screen button) get the full-screen player
export function npUsesPanel() { return !app.isMobile && (app.S.npView || 'panel') !== 'full'; }
export function showNowPlaying() { if (npUsesPanel()) openPanel('info'); else openNP(true); }

// ---------------- Side panel ----------------
let panelLyrics = null;
// Side panel: an embedded card next to the main view. One bar button shows/hides it; tabs switch inside.
export async function openPanel(tab) {
  const S = app.S; tab = tab || S.panel || 'info';
  if (app.isMobile) { openNP(); npRight(tab === 'info' ? 'queue' : tab); return; }
  const same = S.panel === tab && document.body.classList.contains('panel-open');
  S.panel = tab; S.panelOpen = true; app.saveS(); document.body.classList.add('panel-open');
  $$('[data-ptab]').forEach((b) => b.classList.toggle('on', b.dataset.ptab === tab));
  $('#bPanel')?.classList.add('on');
  if (!same) await drawPanel();
}
export function togglePanel() { document.body.classList.contains('panel-open') ? closePanel() : openPanel(); }
export function closePanel() { app.S.panelOpen = false; app.saveS(); document.body.classList.remove('panel-open'); $('#bPanel')?.classList.remove('on'); panelLyrics = null; }
let panelTok = 0, npTok = 0;
export async function drawPanel() {
  const tab = app.S.panel || 'info'; if (!document.body.classList.contains('panel-open')) return;
  const body = $('#panelBody'); const st = body.scrollTop;
  const tok = ++panelTok, cur = player.current;
  const el = tab === 'queue' ? queueEl() : tab === 'lyrics' ? await lyricsEl(player.track) : tab === 'devices' ? await devicesEl() : infoEl();
  if (tok !== panelTok || (app.S.panel || 'info') !== tab || (tab === 'lyrics' && player.current !== cur)) return; // a newer draw (song or tab change) won
  body.innerHTML = ''; body.appendChild(el); panelLyrics = tab === 'lyrics' ? el : null;
  if (tab === 'queue') body.scrollTop = st;
}

// ---------------- Now playing overlay ----------------
let npOpen = false, npTab = null, npLyr = null;
export function isNPOpen() { return npOpen; }
export function openNP(full) {
  if (npOpen) return; npOpen = true; const np = $('#np');
  np.classList.add('open'); np.setAttribute('aria-hidden', 'false'); updateNP(); startViz();
  if (app.isMobile) history.pushState({ np: 1 }, '');
}
export function closeNP() {
  if (!npOpen) return; npOpen = false; const np = $('#np'); np.classList.remove('open'); np.setAttribute('aria-hidden', 'true'); stopViz();
}
export async function npRight(tab) {
  const r = $('#npRight');
  if (npTab === tab || !tab) { npTab = null; r.innerHTML = ''; npLyr = null; $$('[data-np]').forEach((b) => b.classList.remove('on')); return; }
  npTab = tab; $$('[data-np]').forEach((b) => b.classList.toggle('on', b.dataset.np === tab));
  const tok = ++npTok, cur = player.current;
  const el = tab === 'lyrics' ? await lyricsEl(player.track) : tab === 'devices' ? await devicesEl() : queueEl(true);
  if (tok !== npTok || npTab !== tab || (tab === 'lyrics' && player.current !== cur)) return;
  r.innerHTML = ''; if (app.isMobile) r.appendChild(h('<div class="grab np-grab"></div>')); r.appendChild(el); npLyr = tab === 'lyrics' ? el : null;
  if (app.isMobile) swipeDown(r, () => npRight(null));
}
let lastNPTrack = null;
export async function updateNP() {
  const t = player.track; const np = $('#np');
  np.classList.toggle('paused', !player.playing);
  $('#npPlay').classList.toggle('is-playing', player.playing);
  if (!t) return;
  if ($('#npTitle').textContent !== t.title) $('#npTitle').textContent = t.title; $('#npArtist').textContent = t.artist || 'Unknown Artist';
  if (npOpen) marquee($('#npTitleWrap'));
  $('#npSource').textContent = player.source?.label || 'Your library';
  setLikeBtn($('#npLike'), lib.isLiked(t.id));
  $('#npShuffle').classList.toggle('on', player.shuffle); $('#npRepeat').classList.toggle('on', player.repeat !== 'off');
  $('#npRepeat use').setAttribute('href', player.repeat === 'one' ? '#i-repeat1' : '#i-repeat');
  if (lastNPTrack !== t.id && npOpen) {
    lastNPTrack = t.id;
    const inner = $('.np-art-inner'); inner.classList.remove('swap'); void inner.offsetWidth; if (app.S.anim !== 'off') inner.classList.add('swap');
    setImg($('#npArt img'), t.cover, false);
    const u = t.cover ? await app.P.coverURL(t.cover, true) : null;
    for (const b of $$('.np-bg img')) { if (u) b.src = u; b.style.opacity = u ? '' : '0'; }
    const col = lib.db.covers[t.cover]?.color;
    const base = col ? hexToRgb(col) : getComputedStyle(document.documentElement).getPropertyValue('--acc-rgb').split(',').map((v) => +v || 60);
    np.style.setProperty('--np-bg', base.map((v) => Math.round(v * 0.22 + 6)).join(','));
    np.style.setProperty('--np-bg2', base.map((v) => Math.round(v * 0.5 + 10)).join(','));
    if (npTab === 'lyrics') { npTab = null; npRight('lyrics'); } else if (npTab === 'queue') { npTab = null; npRight('queue'); }
  }
}
function wireNP() {
  $('#npClose').onclick = closeNP;
  $('#npPlay').onclick = () => player.toggle(); $('#npNext').onclick = () => player.next(); $('#npPrev').onclick = () => player.prev();
  $('#npShuffle').onclick = () => player.toggleShuffle(); $('#npRepeat').onclick = () => player.cycleRepeat();
  $('#npLike').onclick = (e) => { const t = player.track; if (!t) return; lib.like(t.id); if (lib.isLiked(t.id)) burst(e.currentTarget); };
  $('#npArtist').onclick = () => { const t = player.track; if (t) { closeNP(); go('artist', { key: albumKey(t).split('\u0001')[0] }); } };
  $('#npMore').onclick = (e) => { const t = player.track; if (t) trackMenu([t.id], { el: e.currentTarget, right: true }); };
  $$('[data-np]').forEach((b) => b.addEventListener('click', (e) => {
    const k = b.dataset.np;
    if (k === 'lyrics' || k === 'queue' || k === 'devices') npRight(k);
    else if (k === 'viz') vizMenu(b);
    else if (k === 'sound') soundPanel();
    else if (k === 'sleep') sleepMenu({ el: b, up: true });
  }));
  // 3D tilt on the cover
  const art = $('#npArt'); const inner = $('.np-art-inner');
  art.addEventListener('pointermove', (e) => { if (app.isMobile || app.S.anim === 'off') return; const r = art.getBoundingClientRect(); const x = (e.clientX - r.left) / r.width - 0.5, y = (e.clientY - r.top) / r.height - 0.5; inner.style.transform = `rotateY(${x * 10}deg) rotateX(${-y * 10}deg) scale(1.02)`; inner.style.setProperty('--shine', 1); $('.np-shine').style.backgroundPosition = `${x * 100}% 0`; });
  art.addEventListener('pointerleave', () => { inner.style.transform = ''; inner.style.setProperty('--shine', 0); });
  art.addEventListener('dblclick', () => { if (app.S.gest?.artDouble === false && app.isMobile) return; const t = player.track; if (t) { lib.like(t.id); burst($('#npLike')); } });
  // gestures: swipe down to close, swipe on art to skip
  let sx = 0, sy = 0, st = 0, dragging = false; const np = $('#np');
  np.addEventListener('touchstart', (e) => { if (e.target.closest('.np-right, .slider')) return; sx = e.touches[0].clientX; sy = e.touches[0].clientY; st = Date.now(); dragging = true; }, { passive: true });
  np.addEventListener('touchmove', (e) => { if (!dragging) return; const dy = e.touches[0].clientY - sy, dx = e.touches[0].clientX - sx; if (dy > 0 && Math.abs(dy) > Math.abs(dx) && app.S.gest?.npDown !== false) { np.style.transition = 'none'; np.style.transform = `translateY(${dy}px)`; } else if (Math.abs(dx) > Math.abs(dy) && e.target.closest('#npArt') && app.S.gest?.artSwipe !== false) { inner.style.transform = `translateX(${dx * 0.6}px) rotate(${dx * 0.02}deg)`; } }, { passive: true });
  np.addEventListener('touchend', (e) => {
    if (!dragging) return; dragging = false; const dy = e.changedTouches[0].clientY - sy, dx = e.changedTouches[0].clientX - sx; const v = Math.abs(dy) / (Date.now() - st);
    np.style.transition = ''; np.style.transform = ''; inner.style.transform = '';
    if (app.S.gest?.npDown !== false && (dy > 140 || (dy > 50 && v > 0.6))) { if (history.state?.np) history.back(); else closeNP(); }
    else if (app.S.gest?.artSwipe !== false && e.target.closest('#npArt') && Math.abs(dx) > 70 && Math.abs(dx) > Math.abs(dy)) dx < 0 ? player.next() : player.prev();
  });
  addEventListener('popstate', () => { if (npOpen) closeNP(); });
}

// ---------------- Visualizer ----------------
// One loop draws the chosen style on the full-screen player and, small, inside the cover of the
// playlist that's playing (sidebar / library), so both always match.
export const VIZ = [['bars', 'Bars'], ['mirror', 'Mirror'], ['horizon', 'Horizon'], ['glow', 'Glow'], ['off', 'Off']];
const vizName = (k) => (VIZ.find((v) => v[0] === k) || VIZ[0])[1];
function vizMenu(b) {
  menu([{ header: 'Visualizer' }, ...VIZ.map(([k, l]) => ({ label: l, checked: (app.S.viz || 'bars') === k, action: () => { app.S.viz = k; app.saveS(); if (!player.engineOn && k !== 'off') toast('Turn on the audio engine in Settings for the visualizer'); } }))], { el: b, up: true });
}
let vizRaf = 0;
export function vizMode() {
  const m = app.S.viz || 'bars';
  if (m === 'wave') return 'bars';
  if (m === 'orb' || m === 'embers' || m === 'aurora') return 'glow'; // retired styles
  return m;
}
function startViz() {
  if (vizRaf) return;
  let an = null, buf = null;
  const smooth = new Float32Array(128); let acc = '', fr = 0, idle = false, t = 0, minis = [];
  // loudness of lows / mids / highs, each scaled to the song's own recent peak so quiet and loud songs both move,
  // with a fast attack and slower release, plus a short "kick" flash when the bass jumps
  const E = { bass: 0, mid: 0, high: 0, kick: 0, pk: [0.3, 0.3, 0.3] };
  const bands = () => {
    const avg = (a, b2) => { let s2 = 0; for (let k = a; k < b2; k++) s2 += buf[k]; return s2 / (b2 - a) / 255; };
    const raw = [avg(1, 7), avg(7, 60), avg(60, 300)];
    const n = raw.map((v, i) => { E.pk[i] = Math.max(E.pk[i] * 0.996, v, 0.08); return Math.min(1, v / E.pk[i]); });
    const bass = Math.pow(n[0], 1.7);
    if (bass - E.bass > 0.16 && bass > 0.5) E.kick = 1;
    E.kick *= 0.86;
    const env = (o, v) => o + (v - o) * (v > o ? 0.55 : 0.1);
    E.bass = env(E.bass, bass); E.mid = env(E.mid, n[1]); E.high = env(E.high, n[2]);
  };
  const spectrum = (n) => { // n log-spaced bands, smoothed
    for (let i = 0; i < n; i++) {
      const lo = Math.floor(Math.pow(i / n, 2) * buf.length * 0.7), hi = Math.max(lo + 1, Math.floor(Math.pow((i + 1) / n, 2) * buf.length * 0.7));
      let s2 = 0; for (let k = lo; k < hi; k++) s2 += buf[k]; smooth[i] = smooth[i] * 0.6 + (s2 / (hi - lo) / 255) * 0.4;
    }
  };
  const N = { bars: 64, mirror: 40, horizon: 72 };
  // a small canvas gets fewer, wider bands (averaged from the same spectrum)
  const vals = (n, k) => { if (k >= n) return smooth.subarray(0, n); const o = new Float32Array(k); for (let i = 0; i < k; i++) { const a = Math.floor(i * n / k), b2 = Math.max(a + 1, Math.floor((i + 1) * n / k)); let s2 = 0; for (let j = a; j < b2; j++) s2 += smooth[j]; o[i] = s2 / (b2 - a); } return o; };
  const draw = (c, mode, mini) => {
    const x = c.getContext('2d');
    const dpr = Math.min(devicePixelRatio, 2); const W = Math.round(c.clientWidth * dpr), H = Math.round(c.clientHeight * dpr);
    if (!W || !H) return;
    if (c.width !== W || c.height !== H) { c.width = W; c.height = H; }
    x.clearRect(0, 0, W, H);
    if (mode === 'bars') {
      const v = vals(N.bars, mini ? 9 : N.bars), n = v.length, bw = W / n;
      for (let i = 0; i < n; i++) {
        const bh = Math.max(mini ? 2 * dpr : 0, Math.pow(v[i], 1.4) * H * (mini ? 0.8 : 1));
        const g = x.createLinearGradient(0, H - bh, 0, H); g.addColorStop(0, `rgba(${acc},.95)`); g.addColorStop(1, `rgba(${acc},${mini ? 0.35 : 0})`);
        x.fillStyle = g; const r = Math.min(bw * 0.35, 6); const bx = i * bw + bw * 0.18, bwid = bw * 0.64;
        x.beginPath(); x.roundRect ? x.roundRect(bx, H - bh, bwid, bh, [r, r, 0, 0]) : x.rect(bx, H - bh, bwid, bh); x.fill();
      }
    } else if (mode === 'mirror') {
      // lows in the middle, highs fanning out to both edges
      const v = vals(N.mirror, mini ? 5 : N.mirror), n = v.length, bw = W / (n * 2), cx = W / 2;
      const g = x.createLinearGradient(0, 0, 0, H); g.addColorStop(0, `rgba(${acc},.95)`); g.addColorStop(1, `rgba(${acc},${mini ? 0.3 : 0.05})`); x.fillStyle = g;
      for (let i = 0; i < n; i++) {
        const bh = Math.max(2 * dpr, Math.pow(v[i], 1.3) * H * (mini ? 0.75 : 0.95)), w2 = bw * 0.55, r = Math.min(w2 / 2, 5);
        for (const side of [-1, 1]) {
          const bx = cx + side * (i * bw + bw * 0.22) - (side < 0 ? w2 : 0);
          x.beginPath(); x.roundRect ? x.roundRect(bx, H - bh, w2, bh, [r, r, 0, 0]) : x.rect(bx, H - bh, w2, bh); x.fill();
        }
      }
    } else if (mode === 'horizon') {
      // the spectrum as a soft hill with a bright ridge line
      const v = vals(N.horizon, mini ? 14 : N.horizon), n = v.length;
      const pts = []; for (let i = 0; i < n; i++) pts.push([(i / (n - 1)) * W, H - Math.pow(v[i], 1.25) * H * (mini ? 0.7 : 0.92) - 2 * dpr]);
      const path = () => { x.beginPath(); x.moveTo(0, pts[0][1]); for (let i = 1; i < n; i++) { const [x0, y0] = pts[i - 1], [x1, y1] = pts[i]; x.quadraticCurveTo(x0, y0, (x0 + x1) / 2, (y0 + y1) / 2); } x.lineTo(W, pts[n - 1][1]); };
      path(); x.lineTo(W, H); x.lineTo(0, H); x.closePath();
      const g = x.createLinearGradient(0, H * 0.1, 0, H); g.addColorStop(0, `rgba(${acc},.6)`); g.addColorStop(1, `rgba(${acc},${mini ? 0.2 : 0})`); x.fillStyle = g; x.fill();
      path(); x.lineJoin = 'round'; x.strokeStyle = `rgba(${acc},.35)`; x.lineWidth = (mini ? 3 : 7) * dpr; x.stroke(); x.strokeStyle = `rgba(255,255,255,.85)`; x.lineWidth = (mini ? 1.2 : 1.6) * dpr; x.stroke();
    } else if (mode === 'glow') {
      // a light that breathes with the bass and flashes on the beat; it fades out before the canvas edge
      const cx = W / 2, cy = H * (mini ? 1 : 1.02), lv = E.bass, k = E.kick;
      const R = Math.min(H * 0.98, Math.max(W * 0.5, H * 0.8) * (0.7 + lv * 0.3 + k * 0.08));
      const halo = x.createRadialGradient(cx, cy, 0, cx, cy, R);
      halo.addColorStop(0, `rgba(${acc},${0.3 + lv * 0.32 + k * 0.12})`); halo.addColorStop(0.5, `rgba(${acc},${0.1 + lv * 0.14})`); halo.addColorStop(1, `rgba(${acc},0)`);
      x.fillStyle = halo; x.fillRect(0, 0, W, H);
      const core = x.createRadialGradient(cx, cy, 0, cx, cy, R * 0.6);
      core.addColorStop(0, `rgba(255,255,255,${0.08 + lv * 0.2 + k * 0.22})`); core.addColorStop(0.4, `rgba(${acc},${0.25 + lv * 0.3 + k * 0.15})`); core.addColorStop(1, `rgba(${acc},0)`);
      x.fillStyle = core; x.fillRect(0, 0, W, H);
      // two soft side lobes drifting with the mids keep it alive between beats
      for (const s2 of [-1, 1]) {
        const lx = cx + s2 * W * (0.26 + 0.06 * Math.sin(t * 2 + s2)), lr = R * (0.4 + E.mid * 0.25);
        const lg = x.createRadialGradient(lx, cy, 0, lx, cy, lr); lg.addColorStop(0, `rgba(${acc},${0.1 + E.mid * 0.2})`); lg.addColorStop(1, `rgba(${acc},0)`);
        x.fillStyle = lg; x.fillRect(0, 0, W, H);
      }
    }
  };
  const loop = () => {
    vizRaf = requestAnimationFrame(loop);
    if (document.hidden) return;
    if (++fr % 20 === 0 || fr === 1) minis = [...document.querySelectorAll('canvas.cov-viz')];
    const targets = minis.filter((c) => c.isConnected);
    const big = npOpen ? $('#viz') : null;
    if (big) targets.push(big);
    if (!targets.length) return;
    if (!an) { an = player.analyser(); if (!an) return; buf = new Uint8Array(an.frequencyBinCount); }
    const mode = vizMode();
    for (const c of targets) if (c.dataset.mode !== mode) c.dataset.mode = mode;
    if (mode === 'off' || !player.playing && mode !== 'glow') { if (!idle) { for (const c of targets) c.getContext('2d').clearRect(0, 0, c.width, c.height); idle = true; } return; } // nothing to draw: stay cheap
    idle = false;
    if (!acc || fr % 60 === 0) acc = getComputedStyle(document.documentElement).getPropertyValue('--acc-rgb').trim() || '255,255,255'; // the accent follows the cover; re-read about once a second
    if (player.playing) { an.getByteFrequencyData(buf); bands(); } else { E.bass *= 0.94; E.mid *= 0.94; E.high *= 0.94; E.kick *= 0.86; }
    t += 0.006 + E.bass * 0.018;
    if (N[mode]) spectrum(N[mode]);
    for (const c of targets) draw(c, mode, c !== big);
  };
  loop();
}
function stopViz() { /* the loop idles by itself when nothing is on screen */ }

// ---------------- Sound panel ----------------
export function soundPanel() {
  const S = app.S;
  const m = modal(`<h2>Sound <button class="ib sm" data-close>${ico('x')}</button></h2>
    ${!player.engineOn ? `<div class="opt"><div class="l"><b>Audio engine is off</b><small>EQ, crossfade, leveler and visualizer need it.${app.isDesktop ? '' : ' On iPhone it may pause audio when the screen locks.'}</small></div><div class="r"><button class="pill solid" data-eng>Turn on</button></div></div>` : ''}
    <div class="opt"><div class="l"><b>Equalizer</b></div><div class="r"><select class="inp" id="preset" style="width:160px;height:34px">${Object.keys(EQ_PRESETS).map((p) => `<option ${S.eqPreset === p ? 'selected' : ''}>${p}</option>`).join('')}<option ${!EQ_PRESETS[S.eqPreset] ? 'selected' : ''}>Custom</option></select><div class="tog ${S.eqOn ? 'on' : ''}" id="eqOn"></div></div></div>
    <div class="eq">${EQ_FREQS.map((f, i) => `<div class="band"><b>${(S.eq[i] > 0 ? '+' : '') + S.eq[i]}</b><input type="range" min="-12" max="12" step="1" value="${S.eq[i]}" data-band="${i}"><span>${f >= 1000 ? f / 1000 + 'k' : f}</span></div>`).join('')}</div>
    <div class="opt"><div class="l"><b>Preamp</b></div><div class="r"><input type="range" min="-12" max="6" step="0.5" value="${S.preamp}" id="pre"><span class="val" id="preV">${S.preamp} dB</span></div></div>
    <div class="opt"><div class="l"><b>Playback speed</b><small>Applies to all songs</small></div><div class="r"><input type="range" min="0.5" max="2" step="0.05" value="${S.speed}" id="spd"><span class="val" id="spdV">${S.speed.toFixed(2)}×</span></div></div>
    <div class="opt"><div class="l"><b>Keep pitch when changing speed</b></div><div class="r"><div class="tog ${S.keepPitch ? 'on' : ''}" id="pitch"></div></div></div>
    <div class="opt"><div class="l"><b>Crossfade</b></div><div class="r"><input type="range" min="0" max="12" step="1" value="${S.crossfade}" id="xf"><span class="val" id="xfV">${S.crossfade ? S.crossfade + 's' : 'Off'}</span></div></div>
    <div class="opt"><div class="l"><b>Volume leveler</b><small>Evens out loudness between songs</small></div><div class="r"><div class="tog ${S.leveler ? 'on' : ''}" id="lev"></div></div></div>
    <div class="opt"><div class="l"><b>Sleep timer</b><small id="slpV">${sleepLabel()}</small></div><div class="r"><button class="pill" id="slp">${ico('moon')}Set</button></div></div>
    <div class="opt"><div class="l"><b>Practice</b><small>Loop a part, slow it down, speed trainer</small></div><div class="r"><button class="pill" id="prac">${ico('loop')}Open</button></div></div>`);
  m.querySelector('#prac').onclick = () => { closeLayer(); import('./practice.js').then((x) => x.practicePanel()); };
  const save = () => { app.saveS(); };
  m.querySelector('[data-eng]')?.addEventListener('click', () => { S.engine = 'on'; player.enableEngine(); save(); closeLayer(); soundPanel(); });
  const eqOn = m.querySelector('#eqOn'); eqOn.onclick = () => { S.eqOn = !S.eqOn; eqOn.classList.toggle('on', S.eqOn); player.applyEQ(); save(); };
  const sel = m.querySelector('#preset');
  sel.onchange = () => { const p = EQ_PRESETS[sel.value]; if (!p) return; S.eq = [...p]; S.eqPreset = sel.value; S.eqOn = true; eqOn.classList.add('on'); $$('[data-band]', m).forEach((r, i) => { r.value = S.eq[i]; r.previousElementSibling.textContent = (S.eq[i] > 0 ? '+' : '') + S.eq[i]; }); player.applyEQ(); save(); };
  m.addEventListener('input', (e) => {
    const b = e.target.closest('[data-band]');
    if (b) { const i = +b.dataset.band; S.eq[i] = +b.value; b.previousElementSibling.textContent = (S.eq[i] > 0 ? '+' : '') + S.eq[i]; S.eqPreset = 'Custom'; sel.value = 'Custom'; if (!S.eqOn) { S.eqOn = true; eqOn.classList.add('on'); } player.applyEQ(); save(); }
    if (e.target.id === 'pre') { S.preamp = +e.target.value; m.querySelector('#preV').textContent = S.preamp + ' dB'; player.applyEQ(); save(); }
    if (e.target.id === 'spd') { S.speed = +e.target.value; m.querySelector('#spdV').textContent = S.speed.toFixed(2) + '×'; player.applySpeed(); save(); }
    if (e.target.id === 'xf') { S.crossfade = +e.target.value; m.querySelector('#xfV').textContent = S.crossfade ? S.crossfade + 's' : 'Off'; save(); }
  });
  m.querySelector('#spd').ondblclick = () => { S.speed = 1; m.querySelector('#spd').value = 1; m.querySelector('#spdV').textContent = '1.00×'; player.applySpeed(); save(); };
  const pitch = m.querySelector('#pitch'); pitch.onclick = () => { S.keepPitch = !S.keepPitch; pitch.classList.toggle('on', S.keepPitch); player.applySpeed(); save(); };
  const lev = m.querySelector('#lev'); lev.onclick = () => { S.leveler = !S.leveler; lev.classList.toggle('on', S.leveler); player.applyLeveler(); save(); };
  m.querySelector('#slp').onclick = (e) => sleepMenu({ el: e.currentTarget, right: true });
}
function sleepLabel() { const s = player.sleep; if (!s) return 'Off'; if (s.mode === 'track') return 'Stops at end of this song'; const l = Math.max(0, s.end - Date.now()); return `Stops in ${Math.ceil(l / 60000)} min`; }
export function sleepMenu(at) {
  menu([{ header: 'Sleep timer — ' + sleepLabel() }, ...[5, 10, 15, 30, 45, 60, 90].map((m) => ({ label: `${m} minutes`, icon: 'moon', action: () => { player.setSleep(m); toast(`Sleep timer set for ${m} min`); } })), { label: 'End of this song', icon: 'note', action: () => { player.setSleep('track'); toast('Stopping after this song'); } }, player.sleep && '-', player.sleep && { label: 'Turn off timer', icon: 'x', action: () => { player.setSleep(null); toast('Sleep timer off'); } }], at);
}

// ---------------- Mini player (desktop) ----------------
export function miniSize(M, layout) {
  const [dw, dh] = MINI_SIZES[layout] || MINI_SIZES.bar;
  let w = M.w?.[layout] || dw, h = M.h?.[layout] || dh;
  // sizes saved by older versions could be inflated by the display scale — fall back to defaults if they don't fit
  if (w > screen.availWidth * 0.8 || h > screen.availHeight * 0.85) { w = dw; h = dh; if (M.w) delete M.w[layout]; if (M.h) delete M.h[layout]; }
  return [w, h];
}
export const MINI_SIZES = { auto: [420, 104], bar: [420, 104], card: [300, 440], square: [270, 270], strip: [440, 46], art: [220, 220] };
export const MINI_MIN = [120, 36];
// "Auto": drag the mini player to any size and shape and the layout follows it
export function autoLayout(w, h) {
  if (h <= 72) return 'strip';
  const r = w / Math.max(1, h);
  return r >= 1.3 ? 'bar' : r > 0.8 ? 'square' : 'card';
}
export function miniLayout(M = app.S.mini, w, h) {
  if (M.layout !== 'auto') return M.layout;
  if (w == null) { if (document.body.classList.contains('mini')) { w = innerWidth; h = innerHeight; } else [w, h] = miniSize(M, 'auto'); }
  return autoLayout(w, h);
}
// once: everyone moves to Auto (fixed layouts are still in the menu)
function miniMigrate(M) { if (!M.autoV) { M.autoV = 1; M.layout = 'auto'; app.saveS(); } }
let saved = null;
// Keep the mini player fully on the screen it's on (after dragging, resizing or switching layouts)
export async function keepOnScreen() {
  if (!app.isDesktop) return; const W = app.P.win; const dpr = devicePixelRatio || 1;
  try {
    const p = await W.getPos(); const sc = screen; const w = innerWidth * dpr, h = innerHeight * dpr;
    const L = (sc.availLeft || 0) * dpr, T = (sc.availTop || 0) * dpr, R = L + sc.availWidth * dpr, B = T + sc.availHeight * dpr;
    const x = Math.round(Math.min(Math.max(p.x, L), R - w)), y = Math.round(Math.min(Math.max(p.y, T), B - h));
    if (x !== p.x || y !== p.y) await W.move(x, y);
    return { x, y };
  } catch { return null; }
}
// beginDrag hands the move to Windows, so watch the position until it settles, then pull it back on screen
async function afterDrag() {
  const pos = await keepOnScreen(); if (!pos) return;
  if (app.companion) companionSend('geom', pos); else { app.S.mini.x = pos.x; app.S.mini.y = pos.y; app.saveS(); }
}
export async function enterMini() {
  if (!app.isDesktop || document.body.classList.contains('mini')) return;
  app.S.mini.separate = false; miniMigrate(app.S.mini);
  const W = app.P.win; closeNP(); closeLayer();
  try { saved = { size: await W.getSize(), pos: await W.getPos(), max: await W.isMax() }; if (saved.max) await W.unmax(); } catch {}
  W._min = MINI_MIN; // let Windows shrink the window to any size (the main window keeps its 720×480 minimum)
  const [w, h] = miniSize(app.S.mini, app.S.mini.layout);
  document.body.classList.add('mini'); applyMini(w, h); updateMini(true);
  if (app.P.nativeFrame) await W.setFrame?.(false);   // no title bar on the mini player; drag it anywhere, resize at the edges
  await W.setSize(w, h);
  if (app.S.mini.x != null) await W.move(app.S.mini.x, app.S.mini.y);
  W.onTop(app.S.mini.onTop); keepOnScreen();
  if (app.S.mini.desktopBlur) app.P.fixFrame?.(true);
}
export async function exitMini() {
  if (app.companion) { companionSend('exit'); setTimeout(() => window.Neutralino.app.exit(), 200); return; }
  if (!document.body.classList.contains('mini')) return; const W = app.P.win;
  if (app.S.mini.desktopBlur) app.P.fixFrame?.(false);
  try { const p = await W.getPos(); app.S.mini.x = p.x; app.S.mini.y = p.y; const s = await W.getSize(); (app.S.mini.w ||= {})[app.S.mini.layout] = s.width; (app.S.mini.h ||= {})[app.S.mini.layout] = s.height; app.saveS(); } catch {}
  document.body.classList.remove('mini'); W.onTop(false); W._min = null;
  if (app.P.nativeFrame) await W.setFrame?.(true);
  if (saved) { await W.setSize(saved.size.width, saved.size.height); W.move(saved.pos.x, saved.pos.y); if (saved.max) W.toggleMax(); }
}
export function applyMini(w, h) {
  const M = app.S.mini, mini = $('#mini');
  const lay = miniLayout(M, w, h); mini.dataset.lay = lay;
  mini.className = 'miniplayer l-' + lay + (M.layout === 'auto' ? ' auto' : '') + (player.playing ? '' : ' paused');
  const st = mini.style; st.setProperty('--mini-a', M.opacity); st.setProperty('--mini-blur', M.blur + 'px'); st.setProperty('--mini-r', M.radius + 'px'); st.setProperty('--mini-art', M.art ? 0.9 : 0);
  document.body.classList.toggle('mini-noart', !M.art); document.body.classList.toggle('mini-noprog', !M.progress); document.body.classList.toggle('mini-notimes', !M.times);
  $('#mini [data-m=pin]').classList.toggle('on', M.onTop);
  miniModes();
}
export function miniModes() {
  const m = $('#mini'); if (!m) return;
  m.querySelector('[data-m=shuffle]').classList.toggle('on', player.shuffle);
  m.querySelector('[data-m=repeat]').classList.toggle('on', player.repeat !== 'off');
  m.querySelector('[data-m=repeat] use').setAttribute('href', player.repeat === 'one' ? '#i-repeat1' : '#i-repeat');
  const v = app.S.muted ? 0 : app.S.volume;
  m.querySelector('[data-m=mute] use').setAttribute('href', v === 0 ? '#i-vol-x' : v < 0.5 ? '#i-vol-low' : '#i-vol');
  miniVol?.update(v); m.querySelector('#miniVol').style.setProperty('--v', v);
}
let lastMini = null;
export async function updateMini(force) {
  if (!document.body.classList.contains('mini') && !force) return;
  const t = player.track; const mini = $('#mini');
  mini.classList.toggle('paused', !player.playing);
  $('#mini [data-m=play]').classList.toggle('is-playing', player.playing);
  if (!t) return;
  setLikeBtn($('#mini [data-m=like]'), lib.isLiked(t.id));
  if (lastMini !== t.id || force) {
    lastMini = t.id; $('#miniTitle').textContent = t.title; $('#miniArtist').textContent = t.artist || 'Unknown Artist';
    setImg($('.mini-art img'), t.cover, false); // full-size cover: the mini can be resized to anything, so never upscale a thumbnail
    const u = t.cover ? await app.P.coverURL(t.cover, true) : null; const bg = $('.mini-bg img'); if (u) bg.src = u; else bg.removeAttribute('src');
    marquee($('#mini .marq'));
  }
}
export function miniTime() {
  const d = player.duration, c = player.time;
  miniSeek?.update(d ? c / d : 0);
  flip($('#miniCur'), fmtTime(c)); flip($('#miniDur'), fmtTime(d));
}
let miniSeek, miniVol;
function wireMini() {
  const mini = $('#mini');
  // Auto layout follows the window's shape live while you resize it
  let lastLay = null;
  addEventListener('resize', throttle(() => {
    if (!document.body.classList.contains('mini') || app.S.mini.layout !== 'auto') return;
    const lay = autoLayout(innerWidth, innerHeight); if (lay === lastLay) return; lastLay = lay; applyMini();
  }, 60));
  document.addEventListener('miniresized', () => { const M = app.S.mini; (M.w ||= {})[M.layout] = innerWidth; (M.h ||= {})[M.layout] = innerHeight; app.saveS(); });
  mini.addEventListener('click', async (e) => {
    if (e.target.closest('.mini-hover .trig')) { e.target.closest('.mini-hover').classList.toggle('open'); return; }
    const b = e.target.closest('[data-m]'); if (!b) return; const k = b.dataset.m; const M = app.S.mini;
    if (k === 'play') player.toggle(); else if (k === 'next') player.next(); else if (k === 'prev') player.prev();
    else if (k === 'shuffle') { player.toggleShuffle(); miniModes(); }
    else if (k === 'repeat') { player.cycleRepeat(); miniModes(); }
    else if (k === 'mute') { player.toggleMute(); miniModes(); }
    else if (k === 'like') { const t = player.track; if (t) { lib.like(t.id); updateMini(); } }
    else if (k === 'exit') exitMini();
    else if (k === 'pin') { M.onTop = !M.onTop; app.P.win.onTop(M.onTop); applyMini(); app.saveS(); toast(M.onTop ? 'Always on top' : 'Not on top'); }
    else if (k === 'layout') {
      const order = ['auto', 'bar', 'card', 'square', 'strip', 'art']; const W = app.P.win;
      try { const s = await W.getSize(); (M.w ||= {})[M.layout] = s.width; (M.h ||= {})[M.layout] = s.height; } catch {}
      M.layout = order[(order.indexOf(M.layout) + 1) % order.length]; app.saveS(); applyMini(); updateMini(true);
      const [w, h] = miniSize(M, M.layout); await W.setSize(w, h); keepOnScreen();
    } else if (k === 'custom') { if (app.companion) companionSend('custom'); else await exitMiniForCustom(); }
  });
  // drag window from anywhere that's not a control
  // every layout drags from anywhere that isn't a control (images can't start an HTML drag and steal it)
  mini.addEventListener('dragstart', (e) => e.preventDefault());
  mini.addEventListener('pointerdown', (e) => { if (e.button !== 0 || e.target.closest('button, .slider, .mini-hover.open')) return; e.preventDefault(); app.P.win.dragFrom(e, (moved) => moved && afterDrag()); });
  mini.addEventListener('dblclick', (e) => { if (!e.target.closest('button, .slider')) exitMini(); });
  mini.addEventListener('wheel', (e) => { player.setVolume(app.S.volume - Math.sign(e.deltaY) * 0.05); toast(`Volume ${Math.round(app.S.volume * 100)}%`, 700); }, { passive: true });
  mini.addEventListener('contextmenu', (e) => { e.preventDefault(); miniMenu({ x: e.clientX, y: e.clientY }); });
  miniSeek = slider($('#miniSeek'), { get: () => player.duration ? player.time / player.duration : 0, set: (v) => player.seek(v * player.duration) });
  miniVol = slider($('#miniVol'), { get: () => app.S.volume, set: (v) => { player.setVolume(v); miniModes(); }, preview: (v, hover) => { if (!hover) player.setVolume(v); } });
  player.on((e) => { if (e === 'mode' || e === 'volume') miniModes(); if (e === 'queue') lyricsAhead(); if (e === 'state') document.body.classList.toggle('playing', !!player.playing); });
}
function miniMenu(at) {
  const M = app.S.mini;
  menu([{ header: 'Layout' }, ...[['auto', 'Auto — follows the size'], ['bar', 'Bar'], ['card', 'Card'], ['square', 'Square cover'], ['strip', 'Slim strip'], ['art', 'Cover only']].map(([k, l]) => ({ label: l, checked: M.layout === k, action: async () => { M.layout = k; app.saveS(); applyMini(); updateMini(true); const [w, h] = miniSize(M, k); await app.P.win.setSize(w, h); keepOnScreen(); } })), '-', { label: 'Customize…', icon: 'palette', action: () => (app.companion ? companionSend('custom') : exitMiniForCustom()) }, { label: M.onTop ? 'Unpin from top' : 'Always on top', icon: 'pin', action: () => { M.onTop = !M.onTop; app.P.win.onTop(M.onTop); applyMini(); app.saveS(); } }, { label: 'Back to full player', icon: 'expand', action: exitMini }], at);
}
async function exitMiniForCustom() { await exitMini(); miniCustomize(); }
export function miniCustomize() {
  const M = app.S.mini; M.separate = false; miniMigrate(M); // back to the in-dialog 1:1 preview; the mini replaces the main window
  const seg = (k, opts) => `<div class="seg" data-mseg="${k}">${opts.map(([v, l]) => `<button data-v="${v}" class="${M[k] === v ? 'on' : ''}">${l}</button>`).join('')}</div>`;
  const tg = (k) => `<div class="tog ${M[k] ? 'on' : ''}" data-mtog="${k}"></div>`;
  const m = modal(`<h2>Mini player <button class="ib sm" data-close>${ico('x')}</button></h2>
    <div class="mini-stage" id="miniStage"><small></small></div>
    <div class="opt"><div class="l"><b>Layout</b><small>Auto changes with the shape you drag it to</small></div><div class="r">${seg('layout', [['auto', 'Auto'], ['bar', 'Bar'], ['card', 'Card'], ['square', 'Square'], ['strip', 'Strip'], ['art', 'Cover']])}</div></div>
    <div class="opt"><div class="l"><b>Background opacity</b><small>Lower = see-through to your desktop</small></div><div class="r"><input type="range" min="0" max="1" step="0.01" value="${M.opacity}" data-mr="opacity"><span class="val">${Math.round(M.opacity * 100)}%</span></div></div>
    <div class="opt"><div class="l"><b>Album-art glow</b><small>Blurred cover behind the controls</small></div><div class="r">${tg('art')}</div></div>
    <div class="opt"><div class="l"><b>Blur strength</b></div><div class="r"><input type="range" min="0" max="90" step="1" value="${M.blur}" data-mr="blur"><span class="val">${M.blur}px</span></div></div>
    <div class="opt"><div class="l"><b>Corner roundness</b></div><div class="r"><input type="range" min="0" max="32" step="1" value="${M.radius}" data-mr="radius"><span class="val">${M.radius}px</span></div></div>
    <div class="opt"><div class="l"><b>Progress bar</b></div><div class="r">${tg('progress')}</div></div>
    <div class="opt"><div class="l"><b>Show times</b></div><div class="r">${tg('times')}</div></div>
    <div class="opt"><div class="l"><b>Always on top</b></div><div class="r">${tg('onTop')}</div></div>
    <p style="opacity:.6;font-size:12.5px;margin:12px 0 0">Tips: drag anywhere to move it, resize from the edges, scroll to change volume, right-click for layouts, double-click to go back.</p>
    <div class="row"><button class="pill" data-close>Done</button><button class="pill solid" data-open>${ico('mini')}Open mini player</button></div>`);
  m.classList.add('wide'); m.style.width = 'min(640px, calc(100vw - 28px))';
  const stage = m.querySelector('#miniStage');
  const drawPreview = async () => {
    applyMini(); await updateMini(true);
    stage.querySelector('.miniplayer')?.remove();
    const [w, hh] = miniSize(M, M.layout); applyMini(w, hh);
    const c = $('#mini').cloneNode(true); c.id = 'miniPreview'; c.classList.add('preview');
    c.querySelectorAll('[id]').forEach((x) => x.removeAttribute('id'));
    c.style.width = w + 'px'; c.style.height = hh + 'px';
    const sc = Math.min(1, (stage.clientWidth - 30) / w, (stage.clientHeight - 30) / hh);
    stage.style.height = Math.max(150, Math.min(340, hh * sc + 60)) + 'px';
    const sc2 = Math.min(1, (stage.clientWidth - 30) / w, (Math.min(340, hh + 60) - 30) / hh);
    c.style.transform = sc2 < 1 ? `scale(${sc2})` : ''; c.style.transformOrigin = 'center';
    stage.appendChild(c);
    stage.querySelector(':scope > small').textContent = `${w} × ${hh}${sc2 < 1 ? ` • shown at ${Math.round(sc2 * 100)}%` : ' • actual size'}`;
  };
  requestAnimationFrame(drawPreview);
  m.addEventListener('click', (e) => {
    const s = e.target.closest('[data-mseg] button'); if (s) { M[s.parentElement.dataset.mseg] = s.dataset.v; $$('button', s.parentElement).forEach((b) => b.classList.toggle('on', b === s)); app.saveS(); drawPreview(); }
    const t = e.target.closest('[data-mtog]'); if (t) { const k = t.dataset.mtog; M[k] = !M[k]; t.classList.toggle('on', M[k]); app.saveS(); drawPreview(); }
    if (e.target.closest('[data-open]')) { closeLayer(); enterMini(); }
  });
  m.addEventListener('input', (e) => { const r = e.target.closest('[data-mr]'); if (!r) return; const k = r.dataset.mr; M[k] = +r.value; r.nextElementSibling.textContent = k === 'opacity' ? Math.round(M[k] * 100) + '%' : M[k] + 'px'; app.saveS(); applyMini(); const pv = stage.querySelector('.miniplayer'); if (pv) { for (const v of ['--mini-a', '--mini-blur', '--mini-r', '--mini-art']) pv.style.setProperty(v, $('#mini').style.getPropertyValue(v)); } });
}


function wireMiniHandle() {
  const mini = $('#mini');
  // reveal the options handle only when the pointer comes close to it
  const hov = mini.querySelector('.mini-hover');
  mini.addEventListener('pointermove', (e) => {
    const r = mini.getBoundingClientRect(); const cx = r.left + r.width / 2, cy = r.top + 10;
    const near = Math.abs(e.clientX - cx) < 70 && e.clientY - r.top < 34;
    mini.classList.toggle('near', near || hov.matches(':hover'));
  });
  mini.addEventListener('pointerleave', () => { mini.classList.remove('near'); hov.classList.remove('open'); });
}
export function initNP() { wireNP(); wireMiniHandle(); if (app.isDesktop) wireMini(); startViz(); }
export function npTick() {
  if (npLyr?.sync) npLyr.sync(); if (panelLyrics?.sync) panelLyrics.sync();
}
export function refreshArt() { lastNPTrack = null; lastMini = null; updateNP(); updateMini(); drawPanel(); }
export function onTrackChange() {
  lyricsAhead();
  autoCover(player.track);
  if (app.S.panel === 'lyrics' || app.S.panel === 'info' || app.S.panel === 'queue') drawPanel();
  updateNP(); updateMini();
}
export function onQueueChange() { if (app.S.panel === 'queue') drawPanel(); if (npTab === 'queue') { npTab = null; npRight('queue'); } }
