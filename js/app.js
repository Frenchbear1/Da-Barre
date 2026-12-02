// Da Barre — boot + shell wiring
import { modal } from './core.js';
import { app, lib, player, toast, loadSettings, applyTheme, applyAccent, currentColor, setBgArt, coverImg, hydrate, flip, haptic, go, back, fwd, refresh, refreshSoon, markNav, menu, closeLayer, setImg, setLikeBtn, burst, marquee, slider, ico } from './core.js';
import { $, $$, fmtTime, debounce, throttle, clamp, norm, overlayScroll, h, esc } from './util.js';
import { albumKeyOf, primaryArtist } from './library.js';
import { trackMenu, albumKey, treeEl, rerenderTrees, createMenu, importMusic, addFolder, libSortMenu } from './views.js';
import * as NP from './np.js';
import { autoFill } from './spotify.js';
import { practicePanel, practiceKeys } from './practice.js';

const isDesktop = !!window.PULSE_DESKTOP;
const isCompanion = isDesktop && new URLSearchParams(location.search).has('mini');
window.PULSE_COMPANION = isCompanion;
const mq = matchMedia('(max-width: 760px)');

async function boot() {
  app.isDesktop = isDesktop; app.isMobile = mq.matches;
  document.body.classList.add(isDesktop ? 'desktop' : 'web');
  mq.addEventListener('change', () => { app.isMobile = mq.matches; refresh(); });
  app.S = loadSettings();
  if (isCompanion) return bootCompanion();
  // iPhone/iPad Safari gives a page little memory and closes it when it runs out: no on-device AI there
  const iOS = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  app.lowMem = !isDesktop && (iOS || (navigator.deviceMemory || 8) < 4);
  document.body.classList.toggle('lowmem', app.lowMem);
  if (window.__dbRecover) {
    document.body.classList.remove('booting');
    const R = await import('./reset.js');
    const how = await R.recoveryScreen();
    if (how === 'safe') app.safe = true;
    document.body.classList.add('booting');
  }
  // made it this far without the page being killed: once it has run for a bit, it's a good launch
  setTimeout(() => { try { localStorage.setItem('dabarre.boot', '0'); } catch {} }, 15000);
  if (app.lowMem) freeAIModels();
  applyTheme();
  const mod = isDesktop ? await import('./platform-desktop.js') : await import('./platform-web.js');
  const P = app.P = isDesktop ? mod.createDesktopPlatform() : mod.createWebPlatform();
  await P.init();
  if (P.restoredSettings) { app.S = loadSettings(); applyTheme(); }
  if (P.mirrorLocal && !isCompanion) { const save0 = app.saveS; app.saveS = (...a) => { save0(...a); P.mirrorLocal(); }; P.mirrorLocal(); }
  // single instance on Windows: if Da Barre is already open, hand it the shortcut (or just bring it forward) and quit
  if (isDesktop && await forwardToRunning()) return;
  await lib.load(P);
  if (isDesktop) await Promise.all(lib.db.roots.filter((r) => r.path).map((r) => P.mountRoot(r).catch(() => {})));
  player.init(P, app.S);
  wireShell(); NP.initNP();
  $('#btnNotes')?.addEventListener('click', () => notes.open());
  overlayScroll($('#view'), $('#main')); overlayScroll($('#panelBody'), $('#panel')); overlayScroll($('#side .side-scroll'), $('#side .side-lib'));
  rerenderTrees();
  const lv = app.S.lastView; const start = app.isMobile ? { view: 'home', params: {} } : (lv && app.renderers[lv.view] ? lv : { view: 'home', params: {} });
  go(start.view, start.params || {});
  if (!app.safe) player.restore(lib.db.session);
  updateBar(); updateState(); updateModes(); updateVolume();
  if (app.S.panelOpen !== false && !app.isMobile) NP.openPanel(app.S.panel || 'info');
  requestAnimationFrame(() => document.body.classList.remove('booting'));
  import('./shortcuts.js').then((m) => m.handleLaunchShortcut());
  // Account sync (playlists, likes, plays, settings, now playing) when signed in
  if (!isCompanion) import('./cloud.js').then((m) => {
    app.onSyncedSettings = () => { applyTheme(); try { player.applyEQ(); player.applyLeveler(); } catch {} refresh(); window.dispatchEvent(new Event('pulse:settings')); };
    m.initCloud(app);
    // While your controls drive another device: a strip showing what plays there.
    const strip = h('<div id="remoteStrip" hidden></div>'); document.body.appendChild(strip);
    const draw = () => {
      const d = m.remote.target && m.remote.devices.get(m.remote.target);
      strip.hidden = !d; if (!d) return;
      strip.innerHTML = `<span class="rs-ic">${ico('devices')}</span><span class="rs-t"><small>Controlling ${esc(d.deviceName || 'your device')}</small><b>${esc(d.title || 'Nothing playing')}</b></span><button class="ib sm" data-rs="prev">${ico('prev')}</button><button class="ib sm" data-rs="toggle">${ico(d.playing ? 'pause' : 'play')}</button><button class="ib sm" data-rs="next">${ico('next')}</button><button class="pill sm" data-rs="stop">This PC</button>`;
    };
    strip.addEventListener('click', (e) => { const b = e.target.closest('[data-rs]'); if (!b) return; const a = b.dataset.rs; if (a === 'stop') m.controlDevice(null); else m.sendCommand(a); });
    m.onRemote(draw);
  });
  if (lib.readOnly) setTimeout(() => toast("Couldn't read your library, so nothing will be saved this session (your data is untouched). Restart Da Barre to try again.", 9000), 600);

  // desktop: background rescan + folder watching
  if (isDesktop) {
    setTimeout(async () => { if (app.S.rescanOnStart) await lib.rescanAll().catch((e) => console.warn(e)); if (app.S.watch) lib.db.roots.forEach((r) => P.watchRoot(r)); lib.wantCovers(Object.keys(lib.db.tracks), false); setTimeout(checkLikedFolders, 1500); setTimeout(() => lib.upgradeCovers(), 20000); }, 900);
    P.on((type, d) => {
      if (type === 'fschange' && app.S.watch) lib.rescanAll();
      if (type === 'close') { if (app.S.closeToTray) P.win.hide(); else quit(); }
      if (type === 'maxchange') { document.body.classList.toggle('maxed', d); $('#wMax use').setAttribute('href', d ? '#i-collapse' : '#i-wmax'); }
      if (type === 'tray') ({ play: () => player.toggle(), next: () => player.next(), prev: () => player.prev(), show: () => P.win.show(), mini: () => { P.win.show(); NP.enterMini(); }, quit })[d]?.();
    });
    setTray();
    setTimeout(() => import('./core.js').then((c) => c.autoUpdateCheck()), 8000);
    P.win.isMax().then((m) => document.body.classList.toggle('maxed', m)).catch(() => {});
  } else if ('serviceWorker' in navigator && location.protocol !== 'file:') {
    navigator.serviceWorker.register('sw.js').catch(() => {});
  }
}
// The AI model files (~150 MB) are useless where the AI can't run: give that space back
async function freeAIModels() {
  try { for (const k of await caches.keys()) if (/transformers|onnx|huggingface/i.test(k)) await caches.delete(k); } catch {}
}
// The separate mini-player window: no library, no audio — it mirrors the main window (see companion.js)
// ---- Windows single instance + shortcuts: tiny files in PulseData/ipc ----
async function forwardToRunning() {
  const N = window.Neutralino, dir = app.P.dataDir + '/ipc';
  try { await N.filesystem.createDirectory(dir); } catch {}
  let main = null; try { main = JSON.parse(await N.filesystem.readFile(dir + '/main.json')); } catch {}
  if (main && main.pid !== window.NL_PID && Date.now() - main.hb < 6000) {
    const spec = (window.NL_ARGS || []).map((a) => /^--play=(.*)$/.exec(a)?.[1]).find(Boolean) || null;
    await N.filesystem.writeFile(dir + '/remote.json', JSON.stringify({ at: Date.now(), spec: spec && spec.replace(/^"|"$/g, ''), shuffle: (window.NL_ARGS || []).includes('--shuffle') }));
    await N.app.exit(); return true;
  }
  const beat = () => N.filesystem.writeFile(dir + '/main.json', JSON.stringify({ pid: window.NL_PID, hb: Date.now() })).catch(() => {});
  beat(); setInterval(beat, 3000);
  let last = Date.now();
  setInterval(async () => {
    let r = null; try { r = JSON.parse(await N.filesystem.readFile(dir + '/remote.json')); } catch { return; }
    if (!r || r.at <= last) return; last = r.at;
    app.P.win.show();
    if (r.spec) (await import('./shortcuts.js')).runShortcut(r.spec, r.shuffle);
  }, 1200);
  return false;
}
async function bootCompanion() {
  app.companion = true; document.body.classList.add('mini', 'companion');
  applyTheme();
  const mod = await import('./platform-desktop.js'); const P = app.P = mod.createDesktopPlatform(); await P.init();
  NP.initNP(); if (!app.P.nativeFrame) wireGrips();
  (await import('./companion.js')).runCompanion();
  requestAnimationFrame(() => document.body.classList.remove('booting'));
}
async function quit() { saveSession(); await lib.saveNow(); await (await import('./companion.js')).closeCompanion(); app.P.win.exit(); }
function setTray() { if (!isDesktop) return; app.P.win.setTray([{ id: 'show', text: 'Show Da Barre' }, { id: 'mini', text: 'Mini player' }, { id: 'sep1', text: '-' }, { id: 'play', text: player.playing ? 'Pause' : 'Play' }, { id: 'next', text: 'Next' }, { id: 'prev', text: 'Previous' }, { id: 'sep2', text: '-' }, { id: 'quit', text: 'Quit' }]); }
const setTraySoon = debounce(setTray, 400);

function wireGrips() {
  const W = app.P.win;
    $$('#grips .g').forEach((g) => g.addEventListener('pointerdown', async (e) => {
      if (W._max) return;
      e.preventDefault(); g.setPointerCapture(e.pointerId);
      const mode = g.dataset.g; const s = await W.getSize(); const pos = await W.getPos(); const sx = e.screenX, sy = e.screenY;
      const mini = document.body.classList.contains('mini'); const minW = mini ? 120 : 720, minH = mini ? 36 : 480;
      const dpr = devicePixelRatio || 1;
      const mv = throttle((ev) => {
        const dx = ev.screenX - sx, dy = ev.screenY - sy;
        let w = s.width, hh = s.height, x = pos.x, y = pos.y;
        if (mode.includes('r')) w = Math.max(minW, s.width + dx);
        if (mode.includes('b')) hh = Math.max(minH, s.height + dy);
        const maxW = (screen.availWidth || 4000) - 20, maxH = (screen.availHeight || 3000) - 20;
        w = Math.min(w, maxW); hh = Math.min(hh, maxH);
        if (mode.includes('l')) { w = Math.min(maxW, Math.max(minW, s.width - dx)); x = pos.x + (s.width - w) * dpr; }
        if (mode.includes('t')) { hh = Math.min(maxH, Math.max(minH, s.height - dy)); y = pos.y + (s.height - hh) * dpr; }
        W.setSize(w, hh); if (x !== pos.x || y !== pos.y) W.move(x, y);
      }, 16);
      const up = () => { g.removeEventListener('pointermove', mv); g.removeEventListener('pointerup', up); if (mini) { document.dispatchEvent(new CustomEvent('miniresized')); NP.keepOnScreen(); } };
      g.addEventListener('pointermove', mv); g.addEventListener('pointerup', up);
    }));
}

// ---------------- session ----------------
function saveSession() { if (isCompanion || !lib.db) return; lib.db.session = player.snapshot(); lib.save(); }
const saveSessionSoon = throttle(saveSession, 5000);
addEventListener('pagehide', () => { if (isCompanion) return; saveSession(); lib.saveNow(); });
document.addEventListener('visibilitychange', () => { if (document.hidden && !isCompanion) { saveSession(); lib.saveNow(); } });

// ---------------- bar ----------------
let seekS, volS, npSeekS;
async function updateBar() {
  const t = player.track;
  $('#barTitle').textContent = t ? t.title : 'Nothing playing';
  $('#barArtist').textContent = t ? (t.artist || 'Unknown Artist') : (Object.keys(lib.db.tracks).length ? 'Pick a song to get started' : 'Add your music to get started');
  $('#mbTitle').textContent = t ? t.title : 'Nothing playing'; $('#mbArtist').textContent = t ? t.artist || 'Unknown Artist' : '';
  $('#mbar').classList.toggle('empty', !t);
  setLikeBtn($('#barLike'), t && lib.isLiked(t.id)); setLikeBtn($('#mbLike'), t && lib.isLiked(t.id));
  $('#barLike').style.visibility = t ? '' : 'hidden';
  marquee($('#bar .marq'));
  await Promise.all([setImg($('#barArt img'), t?.cover, true), setImg($('.mb-art img'), t?.cover, true)]);
  applyAccent(currentColor()); setBgArt(t?.cover);
  document.title = t ? `${t.title} • ${t.artist || 'Da Barre'}` : 'Da Barre';
  updateTime();
}
function updateState() {
  const p = player.playing; document.body.classList.toggle('playing', !!p);
  $$('#cPlay, #mbPlay, #npPlay, #mini [data-m=play]').forEach((b) => b.classList.toggle('is-playing', p));
  $('#np').classList.toggle('paused', !p);
  $$('.eq-mini').forEach((e) => e.classList.toggle('paused', !p));
  $('#cPlay').title = p ? 'Pause (Space)' : 'Play (Space)';
}
function updateModes() {
  $('#cShuffle').classList.toggle('on', player.shuffle);
  $('#cRepeat').classList.toggle('on', player.repeat !== 'off');
  $('#cRepeat use').setAttribute('href', player.repeat === 'one' ? '#i-repeat1' : '#i-repeat');
  $('#cRepeat').title = { off: 'Repeat: off', all: 'Repeat: all', one: 'Repeat: one' }[player.repeat];
  NP.updateNP();
}
function updateVolume() {
  const v = app.S.muted ? 0 : app.S.volume; volS?.update(v); $('#volume').style.setProperty('--v', v);
  $('#bMute use').setAttribute('href', v === 0 ? '#i-vol-x' : v < 0.5 ? '#i-vol-low' : '#i-vol');
}
function updateTime() {
  const d = player.duration, c = player.time, f = d ? c / d : 0;
  seekS?.update(f); npSeekS?.update(f);
  const live = player.track?.live;
  flip($('#tCur'), fmtTime(c)); flip($('#tDur'), live ? 'LIVE' : fmtTime(d));
  flip($('#npCur'), fmtTime(c)); flip($('#npDur'), live ? 'LIVE' : d ? '-' + fmtTime(d - c) : '0:00');
  document.body.classList.toggle('is-live', !!live);
  $('.mb-prog div').style.width = f * 100 + '%';
  try { const el = player.el; if (el.buffered.length && d) { const b = el.buffered.end(el.buffered.length - 1) / d; $('#seek').style.setProperty('--b', b); $('#npSeekBar').style.setProperty('--b', b); } } catch {}
  NP.miniTime(); NP.npTick();
}

function wireShell() {
  // navigation
  document.addEventListener('click', (e) => {
    const a = e.target.closest('[data-go]'); if (!a || e.target.closest('[data-play]')) return;
    if (a.closest('.card, .tile') && a.closest('.card, .tile') !== a) return;
    e.preventDefault(); const v = a.dataset.go;
    if (v === 'search' && !app.isMobile) { $('#searchInput').focus(); go('search', { q: $('#searchInput').value }); return; }
    go(v);
  });
  $('#navBack').onclick = back; $('#navFwd').onclick = fwd;
  const closeDrawer = () => { document.body.classList.remove('side-drawer'); applyTheme(); };
  $('#sideScrim').onclick = closeDrawer;
  $('#side').addEventListener('click', (e) => { if (false) setTimeout(closeDrawer, 60); });
  addEventListener('resize', debounce(() => applyTheme(), 120));
  $('#btnSide').onclick = () => {
    const b = document.body; if (b.classList.contains('side-anim')) return;
    if (b.classList.contains('side-narrow')) {
      b.classList.add('side-anim');
      setTimeout(() => { b.classList.toggle('side-drawer'); applyTheme(); rerenderTrees(); }, 140);
      setTimeout(() => b.classList.remove('side-anim'), 440); return;
    }
    b.classList.add('side-anim');
    setTimeout(() => { app.S.sideMini = !app.S.sideMini; app.saveS(); applyTheme(); rerenderTrees(); }, 140);
    setTimeout(() => b.classList.remove('side-anim'), 140 + 300);
  };
  $('#btnSettings').onclick = () => go('settings');
  $('#sideNew').onclick = (e) => createMenu({ el: e.currentTarget });
  const si = $('#searchInput');
  si.addEventListener('input', debounce(() => { if (app.view === 'search') { app.params.q = si.value; app.S.lastView = { view: 'search', params: { q: si.value } }; refresh(); } else go('search', { q: si.value }); }, 120));
  si.addEventListener('focus', () => { if (app.view !== 'search') go('search', { q: si.value }); });
  si.addEventListener('keydown', (e) => { if (e.key === 'Escape') { si.value = ''; si.blur(); back(); } if (e.key === 'Enter') { const first = lib.search(si.value, 1)[0]; if (first) player.playList(lib.search(si.value, 300), 0, { type: 'search', id: si.value, label: 'Search: ' + si.value }); } });
  // player bar
  $('#cPlay').onclick = () => player.toggle(); $('#mbPlay').onclick = (e) => { e.stopPropagation(); player.toggle(); };
  $('#cNext').onclick = () => player.next(); $('#cPrev').onclick = () => player.prev();
  $('#cShuffle').onclick = () => player.toggleShuffle(); $('#cRepeat').onclick = () => player.cycleRepeat();
  const like = (btn) => { const t = player.track; if (!t) return; lib.like(t.id); if (lib.isLiked(t.id)) burst(btn); };
  $('#barLike').onclick = (e) => like(e.currentTarget); $('#mbLike').onclick = (e) => { e.stopPropagation(); like(e.currentTarget); };
  $('#barArt').onclick = () => NP.showNowPlaying(); $('#bFull').onclick = () => NP.openNP(true);
  $('#mbar').onclick = (e) => { if (e.target.closest('#mbDev')) { e.stopPropagation(); NP.openNP(); NP.npRight('devices'); return; } NP.openNP(); };
  // mini bar: swipe left/right to skip, swipe up to open Now Playing
  { const mb = $('#mbar'); let sx = 0, sy = 0, lock = null, dx = 0; const meta = () => mb.querySelector('.mb-meta'), art = () => mb.querySelector('.mb-art');
    mb.addEventListener('touchstart', (e) => { sx = e.touches[0].clientX; sy = e.touches[0].clientY; lock = null; dx = 0; }, { passive: true });
    mb.addEventListener('touchmove', (e) => {
      const x = e.touches[0].clientX - sx, y = e.touches[0].clientY - sy;
      if (!lock) { if (Math.abs(x) < 8 && Math.abs(y) < 8) return; lock = Math.abs(x) > Math.abs(y) ? 'h' : 'v'; }
      if (lock === 'h' && app.S.gest.miniSwipe) { e.preventDefault(); dx = x; for (const el of [meta(), art()]) { el.style.transition = 'none'; el.style.transform = `translateX(${x * 0.6}px)`; el.style.opacity = String(Math.max(0.2, 1 - Math.abs(x) / 220)); } }
      if (lock === 'v' && app.S.gest.miniUp && y < 0) { e.preventDefault(); mb.style.transform = `translateY(${Math.max(-40, y * 0.4)}px)`; }
    }, { passive: false });
    mb.addEventListener('touchend', (e) => {
      const y = e.changedTouches[0].clientY - sy;
      for (const el of [meta(), art()]) { el.style.transition = 'transform .35s cubic-bezier(.2,.9,.3,1), opacity .3s'; el.style.transform = ''; el.style.opacity = ''; }
      mb.style.transform = '';
      if (lock === 'h' && app.S.gest.miniSwipe && Math.abs(dx) > 70) { mb.addEventListener('click', (ev) => { ev.stopPropagation(); }, { capture: true, once: true }); haptic(10); dx < 0 ? player.next() : player.prev(); }
      else if (lock === 'v' && app.S.gest.miniUp && y < -40) { mb.addEventListener('click', (ev) => { ev.stopPropagation(); }, { capture: true, once: true }); NP.openNP(); }
    });
  }
  $('#barTitle').onclick = () => { const t = player.track; if (t) go('album', { key: albumKey(t) }); };
  $('#barArtist').onclick = () => { const t = player.track; if (t) go('artist', { key: albumKey(t).split('\u0001')[0] }); };
  $('#bar .bar-left').addEventListener('contextmenu', (e) => { const t = player.track; if (t) { e.preventDefault(); trackMenu([t.id], { x: e.clientX, y: e.clientY }); } });
  $('#bPanel').onclick = () => NP.togglePanel(); NP.watchDevices();
  $('#bMore').onclick = (e) => menu([
    { label: 'Equalizer & sound', icon: 'eq', action: NP.soundPanel },
    { label: 'Sleep timer', icon: 'moon', action: () => NP.sleepMenu({ el: $('#bMore'), up: true, right: true }) },
    { label: player.loop ? 'Practice (looping)' : 'Practice: loop & slow down', icon: 'loop', action: practicePanel },
    { label: `Speed: ${app.S.speed.toFixed(2)}×`, icon: 'speed', sub: () => [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2].map((s) => ({ label: s + '×', checked: app.S.speed === s, action: () => { app.S.speed = s; player.applySpeed(); app.saveS(); } })) },
    { label: `Crossfade: ${app.S.crossfade ? app.S.crossfade + 's' : 'Off'}`, icon: 'wave', sub: () => [0, 2, 4, 6, 8, 12].map((s) => ({ label: s ? s + ' seconds' : 'Off', checked: app.S.crossfade === s, action: () => { app.S.crossfade = s; app.saveS(); if (s && !player.engineOn) toast('Crossfade needs the audio engine (Settings)'); } })) },
    '-', { label: 'Song info', icon: 'info', action: () => NP.openPanel('info') }
  ], { el: e.currentTarget, up: true, right: true });
  $('#bMute').onclick = () => player.toggleMute();
  $('#bMini').onclick = () => NP.enterMini();
  $$('[data-ptab]').forEach((b) => (b.onclick = () => NP.openPanel(b.dataset.ptab)));

  const seekCfg = (el) => slider(el, { get: () => (player.duration ? player.time / player.duration : 0), set: (v) => player.seek(v * player.duration), preview: (v, hover) => { el.querySelector('.tip') && (el.querySelector('.tip').textContent = fmtTime(v * player.duration)); if (!hover && el.id === 'seek') flip($('#tCur'), fmtTime(v * player.duration)); } });
  seekS = seekCfg($('#seek')); npSeekS = seekCfg($('#npSeekBar'));
  volS = slider($('#volume'), { get: () => app.S.volume, set: (v) => player.setVolume(v), preview: (v, hover) => { if (!hover) player.setVolume(v); } });

  // keep a separate mini-player window in sync
  import('./companion.js').then((C) => { player.on((e) => { if (e !== 'time' && C.host.alive) C.pushState(); }); lib.on((e) => { if (e === 'liked' && C.host.alive) C.pushState(); }); });
  // player events
  player.on((e) => {
    if (e === 'time') updateTime();
    else if (e === 'track') { $('#seek').classList.remove('has-loop'); prioritizeCovers(); updateBar(); NP.onTrackChange(); rerenderTreesSoon(); saveSessionSoon(); setTraySoon(); }
    else if (e === 'state') { updateState(); NP.updateNP(); NP.updateMini(); setTraySoon(); if (!player.playing) saveSession(); }
    else if (e === 'mode') updateModes();
    else if (e === 'volume') updateVolume();
    else if (e === 'queue') { NP.onQueueChange(); saveSessionSoon(); prioritizeCovers(); }
    else if (e === 'settings') app.saveS();
    else if (e === 'played') { const src = player.source; if (src?.type === 'node') { for (const n of lib.nodePath(src.id)) { n.lastPlayed = Date.now(); n.plays = (n.plays || 0) + 1; } lib.save(); } }
    else if (e === 'error') toast("Couldn't play that file — skipping");
    else if (e === 'errorstop') toast("Several songs in a row couldn't be played, so Da Barre stopped. Their files may have moved — try Settings → Rescan.", 6000);
    else if (e === 'loop') { const L = player.loop; const sk = $('#seek'); sk.classList.toggle('has-loop', !!L); if (L && player.duration) { sk.style.setProperty('--la', L.a / player.duration); sk.style.setProperty('--lb', L.b / player.duration); } }
    else if (e === 'sleepDone') toast('Sleep timer: paused playback');
  });
  const rerenderTreesSoon = debounce(rerenderTrees, 300);
  lib.on((e, d) => {
    if (e === 'liked') { const t = player.track; if (t && t.id === d) { setLikeBtn($('#barLike'), lib.isLiked(d)); setLikeBtn($('#mbLike'), lib.isLiked(d)); NP.updateNP(); NP.updateMini(); } rerenderTreesSoon(); }
    if (e === 'nodes') rerenderTreesSoon();
    if (e === 'scan') { if (d) pill.progress(d.label, d.done, d.total); else { pill.finish(); setTimeout(checkLikedFolders, 1200); } }
    // Library changes land in the background: never re-render mid-scan, refresh once quietly at the end
    if (e === 'cover') { patchCover(d); return; }
    if (e === 'index' && d?.quiet) return;
    // never redraw what you're looking at because of background work; an empty page is the one exception
    if (e === 'index' && !player.track) updateBar();
    if (e === 'index') { if (!lib.scanning) autoFill(); if (['home', 'songs', 'albums', 'artists', 'folders', 'library', 'search', 'genre', 'liked'].includes(app.view)) { if (emptyBefore() && !lib.scanning) quietRefresh(); else pendingRefresh = true; } }
  });

  // window controls (desktop)
  if (isDesktop) {
    const W = app.P.win;
    document.body.classList.toggle('native-frame', !!app.P.nativeFrame);
    if (app.P.nativeFrame) { wireGrips(); /* Windows frames the main window; the frameless mini player resizes with our edge grips */ } else {
    $('#wMin').onclick = W.minimize; $('#wMax').onclick = () => W.toggleMax(); $('#wClose').onclick = W.close;
    const dragAreas = ['#dragZone', '.tb-drag', '#titlebar', '.np-top'];
    document.addEventListener('pointerdown', async (e) => {
      if (e.button !== 0) return; const z = e.target.closest(dragAreas.join(',')); if (!z || e.target.closest('button, input, a, label, .np-src')) return;
      if (W._max) return; // maximized stays put — use the button or double-click the bar to restore
      W.dragFrom(e);
    });
    $('#titlebar').addEventListener('dblclick', (e) => { if (!e.target.closest('button, input, a, label')) $('#wMax').click(); });
    wireGrips();
    }
  }

  // keyboard
  document.addEventListener('keydown', (e) => {
    const typing = e.target.matches('input, textarea, select, [contenteditable]');
    const k = e.key, ctrl = e.ctrlKey || e.metaKey;
    if (k === 'Escape') { if ($('#layer').children.length) { closeLayer(); return; } if (NP.isNPOpen()) { NP.closeNP(); return; } if (document.body.classList.contains('mini')) { NP.exitMini(); return; } if (typing) e.target.blur(); return; }
    if (ctrl && (k === 'k' || k === 'f')) { e.preventDefault(); if (app.isMobile) go('search'); else { $('#searchInput').focus(); $('#searchInput').select(); } return; }
    if (k === 'F11' && app.isDesktop) { e.preventDefault(); app.P.win.toggleMax(); return; }
    if (ctrl && k === ',') { e.preventDefault(); go('settings'); return; }
    if (ctrl && k === 'm') { e.preventDefault(); document.body.classList.contains('mini') ? NP.exitMini() : NP.enterMini(); return; }
    if (ctrl && k === 'b') { e.preventDefault(); $('#btnSide').click(); return; }
    if (e.altKey && k === 'ArrowLeft') { back(); return; } if (e.altKey && k === 'ArrowRight') { fwd(); return; }
    if (typing || ctrl || e.altKey) return;
    if (practiceKeys(e)) { e.preventDefault(); return; }
    switch (k) {
      case ' ': e.preventDefault(); player.toggle(); break;
      case 'ArrowRight': e.preventDefault(); e.shiftKey ? player.next() : player.seekBy(5); break;
      case 'ArrowLeft': e.preventDefault(); e.shiftKey ? player.prev() : player.seekBy(-5); break;
      case 'ArrowUp': e.preventDefault(); player.setVolume(app.S.volume + 0.05); toast(`Volume ${Math.round(app.S.volume * 100)}%`, 700); break;
      case 'ArrowDown': e.preventDefault(); player.setVolume(app.S.volume - 0.05); toast(`Volume ${Math.round(app.S.volume * 100)}%`, 700); break;
      case 'm': case 'M': player.toggleMute(); break;
      case 's': case 'S': player.toggleShuffle(); toast(player.shuffle ? 'Shuffle on' : 'Shuffle off', 900); break;
      case 'r': case 'R': player.cycleRepeat(); toast({ off: 'Repeat off', all: 'Repeat all', one: 'Repeat one' }[player.repeat], 900); break;
      case 'l': case 'L': like($('#barLike')); break;
      case 'q': case 'Q': NP.openPanel('queue'); break;
      case 'y': case 'Y': NP.openPanel('lyrics'); break;
      case 'p': case 'P': NP.togglePanel(); break;
      case 'f': case 'F': NP.isNPOpen() ? NP.closeNP() : NP.openNP(); break;
      case '/': e.preventDefault(); $('#searchInput').focus(); break;
      // with a song loaded the media keys arrive through Media Session; handling them here too would toggle twice
      case 'MediaPlayPause': if (!msActive()) player.toggle(); break; case 'MediaTrackNext': if (!msActive()) player.next(); break; case 'MediaTrackPrevious': if (!msActive()) player.prev(); break;
    }
  });
  // mouse back/forward buttons
  document.addEventListener('mouseup', (e) => { if (e.button === 3) back(); if (e.button === 4) fwd(); });
  document.addEventListener('contextmenu', (e) => { if (!e.target.closest('input, textarea')) e.preventDefault(); });

  // drag & drop audio files onto the window (web) to import
  if (!isDesktop) {
    let dz = null;
    document.addEventListener('dragover', (e) => { if (!e.dataTransfer.types.includes('Files')) return; e.preventDefault(); if (!dz) { dz = document.createElement('div'); dz.className = 'dropzone'; dz.textContent = 'Drop songs to import'; document.body.appendChild(dz); } });
    document.addEventListener('dragleave', (e) => { if (dz && !e.relatedTarget) { dz.remove(); dz = null; } });
    document.addEventListener('drop', async (e) => { if (!e.dataTransfer.files.length) return; e.preventDefault(); dz?.remove(); dz = null; const n = await lib.importFiles([...e.dataTransfer.files]); toast(n ? `Imported ${n} songs` : 'Nothing new to import'); refresh(); });
  }
  // sidebar drop zone for "Your library" header (create playlist from dragged songs)
  const sh = $('.side-head');
  sh.addEventListener('dragover', (e) => { if (e.dataTransfer.types.includes('application/x-pulse-tracks')) { e.preventDefault(); sh.style.outline = '2px solid var(--acc)'; } });
  sh.addEventListener('dragleave', () => (sh.style.outline = ''));
  sh.addEventListener('drop', (e) => { sh.style.outline = ''; const d = e.dataTransfer.getData('application/x-pulse-tracks'); if (!d) return; const ids = JSON.parse(d); const t = lib.track(ids[0]); const n = lib.createNode('playlist', ids.length === 1 ? t.title : (t.album || 'New playlist'), null, { tracks: ids }); toast(`Created "${n.name}"`); });
  // drop on main area root nodes (move to top level)
  $('#tree').addEventListener('dragover', (e) => { if (e.dataTransfer.types.includes('application/x-pulse-node') && e.target === $('#tree')) e.preventDefault(); });
}

// ---------- background helpers ----------
let pendingRefresh = false, repairing = false;
const quietRefresh = debounce(() => { if ($('#layer').children.length || $('.trow.sel')) { pendingRefresh = true; return; } const v = $('#view'); v.classList.add('quiet'); refresh(); setTimeout(() => v.classList.remove('quiet'), 600); }, 400);
// Covers: the song you're on and what's queued next always go first
function prioritizeCovers() {
  const ids = [player.current, ...player.upNext.slice(0, 30), ...player.upcomingContext(30).map((x) => x.id)].filter(Boolean);
  if (ids.length) lib.wantCovers(ids, true);
}
// Fill a newly found cover into whatever is on screen — no page redraw
function patchCover({ id, key }) {
  const t = lib.track(id); if (!t) return;
  const esc = (v) => (window.CSS?.escape ? CSS.escape(v) : v.replace(/"/g, '\\"'));
  if (id === player.current) { updateBar(); NP.refreshArt(); }
  for (const th of document.querySelectorAll(`.trow[data-id="${esc(id)}"] .th, .qrow[data-id="${esc(id)}"] .th`)) { if (!th.querySelector('img')) { th.innerHTML = coverImg(key, true); hydrate(th); } }
  const ak = albumKeyOf(t), ar = norm(primaryArtist(t.artist) || '');
  for (const cv of document.querySelectorAll(`[data-album="${esc(ak)}"] .cv, [data-album="${esc(ak)}"] .sw, [data-artist="${esc(ar)}"] .cv`)) {
    if (cv.querySelector('img')) continue; cv.querySelector(':scope > svg')?.remove(); cv.insertAdjacentHTML('afterbegin', coverImg(key, false)); hydrate(cv);
  }
  if (app.view === 'album' && app.params?.key === ak) { const ha = document.querySelector('.hero-art'); if (ha && !ha.querySelector('img')) { ha.querySelector(':scope > svg')?.remove(); ha.insertAdjacentHTML('afterbegin', coverImg(key, false)); hydrate(ha); } }
}
export async function autoRepairCovers() {
  repairing = true;
  const res = await lib.repairCovers((d, t) => pill.progress('Finding covers', d, t)).catch((e) => { console.warn(e); return null; });
  repairing = false; pill.finish(res?.fixed ? `Found ${res.fixed.toLocaleString()} cover${res.fixed === 1 ? '' : 's'}` : 'Covers checked');
  if (res?.fixed) updateBar();
  return res;
}
// The status pill: stays up long enough to read, counter never shifts the text, fades out gently
// ---------------- Activity (bell): imports, covers, online lookups ----------------
// One fixed-size bell in the title bar: a ring shows progress, a dot means something finished.
// Click it for the list. Nothing in the title bar moves or reflows while work is happening.
const notes = window.__pulseNotes = {
  items: [], seen: true, pop: null, _ft: 0,
  bell() { return $('#btnNotes'); },
  find(key) { return this.items.find((x) => x.key === key && !x.fin); },
  task(key, label, done, total) {
    let it = this.find(key);
    if (!it) { it = { key, label, done: 0, total: 0, at: Date.now() }; this.items.unshift(it); this.items = this.items.slice(0, 12); }
    it.label = label; it.done = done; it.total = total;
    if (Date.now() - this._ft > 250 || done >= total) { this._ft = Date.now(); this.paint(); }
  },
  finish(key, msg, action) {
    const it = key ? this.find(key) : this.items.find((x) => !x.fin); if (!it) { if (msg) this.note(msg, action); return; }
    it.fin = true; it.msg = msg || it.label + ' — done'; it.action = action; it.at = Date.now(); this.seen = false; this.paint();
  },
  note(msg, action) { this.items.unshift({ key: 'n' + Date.now(), fin: true, msg, action, at: Date.now() }); this.items = this.items.slice(0, 12); this.seen = false; this.paint(); },
  active() { return this.items.filter((x) => !x.fin); },
  paint() {
    const b = this.bell(); if (!b) return;
    const act = this.active(); const tot = act.reduce((a, x) => a + (x.total || 0), 0), dn = act.reduce((a, x) => a + (x.done || 0), 0);
    b.classList.toggle('busy', act.length > 0); b.classList.toggle('unseen', !this.seen && !act.length);
    b.style.setProperty('--p', tot ? Math.min(1, dn / tot) : 0);
    b.title = act.length ? `${act[0].label} — ${dn.toLocaleString()} of ${tot.toLocaleString()}` : 'Activity';
    if (this.pop?.isConnected) this.render();
  },
  render() {
    const P = this.pop; const list = P.querySelector('.np-list');
    if (!this.items.length) { list.innerHTML = '<div class="np-empty">Nothing going on right now.</div>'; return; }
    // update rows in place so counts morph instead of re-rendering
    const keep = new Set();
    for (const it of this.items) {
      keep.add(it.key); let row = list.querySelector(`[data-k="${it.key}"]`);
      if (!row) { row = document.createElement('div'); row.className = 'np-it'; row.dataset.k = it.key; row.innerHTML = '<span class="np-ic"></span><div class="np-tx"><b></b><small></small><div class="np-bar"><i></i></div></div><button class="pill np-act"></button>'; list.appendChild(row); }
      row.classList.toggle('done', !!it.fin);
      // touch only what changed: replacing the spinner or moving rows restarts their animations (the flicker)
      if (row._fin !== !!it.fin) { row._fin = !!it.fin; row.querySelector('.np-ic').innerHTML = it.fin ? ico('check') : '<span class="spin"></span>'; }
      const tx = it.fin ? it.msg : it.label, bb = row.querySelector('b'); if (bb.textContent !== tx) bb.textContent = tx;
      const sm = row.querySelector('small');
      if (it.fin) { if (sm._cells || sm.classList.contains('flipnum')) { sm._flip = null; sm._cells = null; sm.classList.remove('flipnum'); } const a = ago(it.at); if (sm.textContent !== a) sm.textContent = a; }
      else { const tl = (it.total || 0).toLocaleString(); flip(sm, `${(it.done || 0).toLocaleString().padStart(tl.length, ' ')} / ${tl}`); }
      const bar = row.querySelector('.np-bar'), bd = it.fin ? 'none' : ''; if (bar.style.display !== bd) bar.style.display = bd;
      bar.firstChild.style.transform = `scaleX(${it.total ? Math.min(1, it.done / it.total) : 0})`;
      const btn = row.querySelector('.np-act'), sd = it.fin && it.action ? '' : 'none'; if (btn.style.display !== sd) btn.style.display = sd;
      if (it.action && btn.textContent !== it.action.label) btn.textContent = it.action.label;
      btn.onclick = () => { it.action?.run(); it.action = null; this.render(); };
    }
    list.querySelectorAll('.np-it').forEach((r) => { if (!keep.has(r.dataset.k)) r.remove(); });
    // keep list order = items order (only move rows when it actually changed)
    const order = this.items.map((it) => it.key).join('|');
    if ([...list.children].map((r) => r.dataset.k).join('|') !== order) this.items.forEach((it) => list.appendChild(list.querySelector(`[data-k="${it.key}"]`)));
  },
  open() {
    if (this.pop?.isConnected) { closeLayer(); return; }
    const r = this.bell().getBoundingClientRect();
    const m = menu([{ el: h('<div class="np-pop"><div class="np-head"><b>Activity</b><a class="np-clear">Clear</a></div><div class="np-list"></div></div>') }], { x: r.right - 320, y: r.bottom + 8 });
    m.classList.add('notes-menu'); this.pop = m; this.seen = true; this.paint(); this.render();
    m.querySelector('.np-clear').onclick = (e) => { e.stopPropagation(); this.items = this.items.filter((x) => !x.fin); this.render(); this.paint(); };
  }
};
const ago = (t) => { const s = (Date.now() - t) / 1000; return s < 50 ? 'just now' : s < 3600 ? `${Math.round(s / 60)} min ago` : `${Math.round(s / 3600)} h ago`; };
// the old pill API (used by scans, cover repair, online lookups) now feeds the bell
const pill = window.__pulsePill = {
  key: null, added: 0,
  progress(label, done, total) { this.key = label; this.added = total; notes.task(label, label, done, total); },
  finish(msg) {
    const action = pendingRefresh && !emptyBefore() ? { label: 'Show', run: () => { pendingRefresh = false; quietRefresh(); } } : null;
    if (pendingRefresh && emptyBefore()) { pendingRefresh = false; quietRefresh(); }
    notes.finish(this.key, msg || (action ? `${this.added.toLocaleString()} song${this.added === 1 ? '' : 's'} added` : 'Library up to date'), action);
  },
  hide() {}
};
// A folder called "Liked Songs" (or Liked / Favorites)? Offer to heart everything in it, optionally kept in sync.
const LIKED_RE = /^(liked|liked songs|my liked songs|favou?rites|loved|loved tracks)$/i;
const msActive = () => 'mediaSession' in navigator && !!navigator.mediaSession.metadata;
let likedAsking = false;
async function checkLikedFolders() {
  if (likedAsking || !lib.idx.folders) return;
  const S = app.S; S.likedFolders ||= {};
  const found = []; const walk = (n) => { for (const c of n.children.values()) { if (LIKED_RE.test(c.name.trim())) found.push(c); walk(c); } }; walk(lib.idx.folders);
  let changed = 0;
  for (const f of found) {
    const ids = lib.folderAllTracks(f); const st = S.likedFolders[f.key];
    if (st === 'sync') { for (const id of ids) if (!lib.db.liked[id]) { const t = lib.track(id); lib.db.liked[id] = t?.mtime || t?.added || Date.now(); changed++; } continue; }
    if (st || !ids.length || $('#layer').children.length) continue;
    likedAsking = true;
    const choice = await new Promise((res) => {
      const m = modal(`<h2>Make these your Liked Songs?</h2>
        <p style="margin:0 0 14px;opacity:.78;line-height:1.5">Da Barre found a folder named <b>“${f.name.replace(/</g, '&lt;')}”</b> with <b>${ids.length.toLocaleString()} song${ids.length === 1 ? '' : 's'}</b>. Want to heart all of them so they show up in your Liked Songs?</p>
        <div class="opt"><div class="l"><b>Keep in sync</b><small>Songs added to this folder later get liked automatically</small></div><div class="r"><div class="tog on" id="lkSync"></div></div></div>
        <div class="row"><button class="pill" id="lkNo">Not now</button><button class="pill solid" id="lkYes">${ico('heart-f')}Like ${ids.length.toLocaleString()} songs</button></div>`);
      const tg = m.querySelector('#lkSync'); tg.onclick = () => tg.classList.toggle('on');
      m._onClose = () => res(null); // dismissed: ask again another time
      m.querySelector('#lkNo').onclick = () => { res('no'); closeLayer(); };
      m.querySelector('#lkYes').onclick = () => { const sync = tg.classList.contains('on'); res(sync ? 'sync' : 'once'); closeLayer(); };
    });
    likedAsking = false; if (!choice) break; S.likedFolders[f.key] = choice; app.saveS();
    if (choice !== 'no') { let c = 0; for (const id of ids) if (!lib.db.liked[id]) { const t = lib.track(id); lib.db.liked[id] = t?.mtime || t?.added || Date.now(); c++; } changed += c; toast(`Added ${c.toLocaleString()} songs to Liked Songs`); }
    break; // one question at a time
  }
  if (changed) { lib.save(); lib.emit('liked'); }
}
const emptyBefore = () => !document.querySelector('#view .trow, #view .card, #view .tile');
window.__pulseRepair = autoRepairCovers;

boot().catch((e) => { console.error(e); document.body.classList.remove('booting'); document.getElementById('view').innerHTML = `<div class="page"><div class="empty"><h3>Da Barre failed to start</h3><p>${String(e.message || e)}</p></div></div>`; });
