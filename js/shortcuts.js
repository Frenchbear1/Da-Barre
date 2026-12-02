// Shortcut links: start playing anything from a link — iPhone Shortcuts ("Open URLs"), a bookmark, Siri, or on Windows
// a desktop shortcut / Win+R:  Da Barre.exe --play="playlist:Worship"
//   ?play=playlist:<name>  folder:<name>  album:<name>  artist:<name>  sound:<id>  genre:<name>  free:<sound category, e.g. rain>  liked  all  recent
//   &shuffle=1 to shuffle
import { app, lib, player, toast, copyText } from './core.js';
import { norm, h } from './util.js';

export const WEB_URL = 'https://frenchbear1.github.io/Pulse/';
export function shortcutLink(spec, shuffle) {
  const base = app.isDesktop ? WEB_URL : location.origin + location.pathname;
  return `${base}?play=${encodeURIComponent(spec)}${shuffle ? '&shuffle=1' : ''}`;
}
export function copyShortcut(spec, label) {
  copyText(shortcutLink(spec));
  toast(`Link copied — in the Shortcuts app use “Open URLs” with it${label ? ` to play ${label}` : ''}`, 4200);
}

// resolve "type:value" to { ids, source, label } (or a sound / free-music action)
async function resolve(spec) {
  const i = spec.indexOf(':'); const type = (i < 0 ? spec : spec.slice(0, i)).toLowerCase(); const v = i < 0 ? '' : spec.slice(i + 1); const nv = norm(v);
  const byName = (map) => { for (const [k, x] of map) if (norm(x.name || '') === nv || k === nv) return [k, x]; for (const [k, x] of map) if (norm(x.name || '').includes(nv)) return [k, x]; return null; };
  if (type === 'liked') { const ids = Object.keys(lib.db.liked).filter((x) => lib.track(x)); return { ids, source: { type: 'liked', label: 'Liked Songs' }, label: 'Liked Songs' }; }
  if (type === 'all') { const ids = Object.keys(lib.db.tracks); return { ids, source: { type: 'all', label: 'All songs' }, label: 'all your music', shuffle: true }; }
  if (type === 'recent') { const ids = [...new Set((lib.db.history || []).map((x) => x.id || x))].filter((x) => lib.track(x)); return { ids, source: { type: 'recent', label: 'Recently Played' }, label: 'Recently Played' }; }
  if (type === 'playlist' || type === 'folder') {
    const nodes = Object.values(lib.db.nodes).filter((n) => (type === 'folder' ? n.type === 'folder' : true));
    const n = nodes.find((x) => norm(x.name) === nv) || nodes.find((x) => norm(x.name).includes(nv)); if (!n) return null;
    return { ids: lib.nodeTracks(n.id), source: { type: 'node', id: n.id, label: n.name }, label: n.name };
  }
  if (type === 'album') { const r = byName(lib.idx.albums); return r && { ids: r[1].tracks, source: { type: 'album', id: r[0], label: r[1].name }, label: r[1].name }; }
  if (type === 'artist') { const r = byName(lib.idx.artists); return r && { ids: [...r[1].tracks], source: { type: 'artist', id: r[0], label: r[1].name }, label: r[1].name, shuffle: true }; }
  if (type === 'genre') { const r = byName(lib.idx.genres); return r && { ids: r[1].tracks, source: { type: 'genre', id: r[0], label: r[1].name }, label: r[1].name, shuffle: true }; }
  if (type === 'sound') { const { SOUNDS } = await import('./ambient.js'); const s = SOUNDS.find((x) => x.id === nv || norm(x.name) === nv || norm(x.name).includes(nv)); if (!s) return null; return { run: async () => (await import('./listen.js')).playSound(s.id), label: s.name }; }
  if (type === 'free') { const { CATEGORIES, searchSounds } = await import('./freesound.js'); const c = CATEGORIES.find((x) => x.id === nv || norm(x.name).includes(nv)) || CATEGORIES[0]; return { run: async () => { const list = await searchSounds(c.q, { sort: 'downloads_desc', min: 30 }).catch(() => []); if (list.length) (await import('./listen.js')).playFreesound(list[0], c); }, label: c.name }; }
  return null;
}

export async function runShortcut(spec, shuffle) {
  if (!spec) return false;
  const r = await resolve(spec).catch(() => null);
  if (!r) { toast(`Couldn’t find “${spec}”`); return false; }
  const start = async () => {
    if (r.run) await r.run();
    else { if (!r.ids.length) { toast(`${r.label} is empty`); return; } const sh = shuffle || r.shuffle; player.playList(r.ids, sh ? Math.floor(Math.random() * r.ids.length) : 0, r.source, { shuffle: !!sh, randomStart: !!sh }); }
  };
  await start();
  // iPhone won't start sound without a tap: offer one big button
  setTimeout(() => {
    if (player.playing) return;
    const b = h(`<button class="tap-play"><span>▶</span><b>Tap to play</b><small>${r.label.replace(/</g, '')}</small></button>`);
    b.onclick = () => { b.remove(); player.play(); };
    document.body.appendChild(b); setTimeout(() => b.remove(), 30000);
  }, 1200);
  return true;
}

// read ?play= (web) or --play= (Windows) once the library is loaded
export function handleLaunchShortcut() {
  let spec = null, shuffle = false;
  const q = new URLSearchParams(location.search);
  if (q.get('play')) { spec = q.get('play'); shuffle = q.get('shuffle') === '1'; history.replaceState(null, '', location.pathname); }
  for (const a of window.NL_ARGS || []) { const m = /^--play=(.*)$/.exec(a); if (m) spec = m[1].replace(/^"|"$/g, ''); if (a === '--shuffle') shuffle = true; }
  if (spec) setTimeout(() => runShortcut(spec, shuffle), 600);
}
