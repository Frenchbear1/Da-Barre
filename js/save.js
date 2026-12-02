// Free music & sounds → your library. Free songs can be kept as streaming entries or downloaded as files
// (Settings → Online → "Download free music when added"). Sounds are recorded as seamless 10-minute loops.
// Once in the library they're normal songs: playlists, likes, queue, search.
import { app, lib, toast } from './core.js';
import { hashStr } from './util.js';

const N = () => window.Neutralino;
const safe = (s) => (s || '').replace(/[<>:"/\\|?*\x00-\x1f]/g, '').replace(/\s+/g, ' ').trim().slice(0, 80) || 'Untitled';
export const autoDownload = () => app.S.online?.autoDownload !== false;
const notes = () => window.__pulseNotes;

async function coverKey(url) {
  if (!url) return null;
  try {
    let blob;
    if (url.startsWith('data:image/svg')) { // sound artwork: rasterise the SVG
      const img = new Image(); img.src = url; await img.decode();
      const c = document.createElement('canvas'); c.width = c.height = 600; c.getContext('2d').drawImage(img, 0, 0, 600, 600);
      blob = await new Promise((r) => c.toBlob(r, 'image/jpeg', 0.9));
    } else { const r = await fetch(url, { mode: 'cors' }); if (!r.ok) return null; blob = await r.blob(); if (!/^image\//.test(blob.type)) return null; }
    return await lib.ensureCover(hashStr('free|' + url), async () => ({ data: new Uint8Array(await blob.arrayBuffer()), mime: blob.type }));
  } catch { return null; }
}

// A library entry that streams from the web (no file)
export async function addStream(v) {
  const id = 'ext:' + hashStr(v.url);
  if (!lib.db.tracks[id]) {
    if (!lib.db.roots.some((r) => r.id === 'free')) lib.db.roots.push({ id: 'free', name: 'Free music (streaming)' });
    lib.db.tracks[id] = { id, root: 'free', rel: v.title, name: v.title, dirs: [], title: v.title, artist: v.artist || '', album: v.album || 'Free music', duration: v.duration || 0, url: v.url, ext: true, added: Date.now(), license: v.license || '', link: v.link || '' };
    const key = await coverKey(v.cover); if (key) lib.db.tracks[id].cover = key;
    lib.reindex(); lib.save();
  }
  return id;
}

// Move likes, plays and playlist spots from one track id to another (stream entry → downloaded file)
function migrate(from, to) {
  if (!from || from === to || !lib.db.tracks[to]) return;
  for (const n of Object.values(lib.db.nodes)) if (n.tracks) n.tracks = n.tracks.map((x) => (x === from ? to : x));
  if (lib.db.liked[from]) { lib.db.liked[to] = lib.db.liked[from]; delete lib.db.liked[from]; }
  if (lib.db.plays?.[from]) { lib.db.plays[to] = (lib.db.plays[to] || 0) + lib.db.plays[from]; delete lib.db.plays[from]; }
  if (lib.db.tracks[from]?.ext) lib.removeTracks([from]);
}
function fillMeta(id, v, extra = {}) {
  const t = lib.db.tracks[id]; if (!t) return;
  const fromName = !t.artist || /^unknown/i.test(t.artist) || t.title === t.name?.replace(/\.[^.]+$/, '');
  if (fromName) { t.title = v.title; t.artist = v.artist || t.artist; }
  if (!t.album || t.albumGuess) { t.album = v.album || t.album; t.albumGuess = false; }
  Object.assign(t, extra);
}

// Save bytes or a URL as a file in the library; returns the new track id
async function saveFile(name, sub, { blob, url }) {
  if (app.isDesktop) {
    // an existing downloads folder (from before the rename) keeps being used
    let root = lib.db.roots.find((r) => r.id === 'pulse-dl');
    const base = root?.path || (await N().os.getPath('music')).replace(/\\/g, '/') + '/Da Barre Downloads';
    const dir = sub ? base + '/' + sub : base;
    for (const d of [base, dir]) { try { await N().filesystem.createDirectory(d); } catch {} }
    if (!root) { root = { id: 'pulse-dl', path: base, name: 'Da Barre Downloads' }; lib.db.roots.push(root); }
    const rel = (sub ? sub + '/' : '') + name, path = base + '/' + rel;
    if (blob) await N().filesystem.writeBinaryFile(path, await blob.arrayBuffer());
    else {
      // Windows' built-in curl: follows redirects, no browser CORS limits
      const r = await N().os.execCommand(`curl -L --fail -s -S -A "Da Barre" -o "${path.replace(/\//g, '\\')}" "${url}"`);
      if (r.exitCode !== 0) throw new Error((r.stdErr || 'download failed').trim().slice(0, 120));
    }
    const id = hashStr('pulse-dl|' + rel);
    const keep = lib.STABLE_MS; lib.STABLE_MS = 0;
    try { await app.P.mountRoot?.(root); await lib.rescan(root); } finally { lib.STABLE_MS = keep; }
    return lib.db.tracks[id] ? id : null;
  }
  // web / iPhone: store the file in the app (same as importing)
  if (!blob) { const r = await fetch(url, { mode: 'cors' }); if (!r.ok) throw new Error('HTTP ' + r.status); blob = await r.blob(); }
  const f = new File([blob], name, { type: blob.type || 'audio/mpeg', lastModified: Date.now() });
  const id = hashStr(f.name + '|' + f.size + '|' + f.lastModified);
  await lib.importFiles([f]);
  return lib.db.tracks[id] ? id : null;
}

// Download a free song (virtual or a streaming library entry) as a file
export async function downloadFree(v) {
  const key = 'dl:' + v.url; const n = notes();
  n?.task(key, `Downloading “${v.title}”`, 0, 1);
  try {
    const ext = (v.url.match(/\.(mp3|ogg|m4a|flac|wav|opus)(?:$|\?)/i)?.[1] || 'mp3').toLowerCase();
    const id = await saveFile(`${safe(v.artist)} - ${safe(v.title)}.${ext}`, String(v.id).startsWith('v:fs:') ? 'Sounds' : 'Free music', { url: v.url });
    if (!id) throw new Error('file not found after download');
    fillMeta(id, v, { license: v.license, link: v.link });
    if (!lib.db.tracks[id].cover && v.cover) { const k = await coverKey(v.cover); if (k) lib.db.tracks[id].cover = k; }
    migrate('ext:' + hashStr(v.url), id); lib.reindex(); lib.save(); lib.emit('nodes');
    n?.finish(key, `Downloaded “${v.title}”`);
    return id;
  } catch (e) {
    n?.finish(key, `Couldn’t download “${v.title}”${app.isDesktop ? '' : ' (this source blocks browser downloads — the Windows app can)'}`);
    return null;
  }
}

// Add free songs to the library (downloading if that setting is on); returns library ids
export async function addFreeToLibrary(list) {
  const ids = [];
  for (const v of list) {
    let id = autoDownload() ? await downloadFree(v) : null;
    if (!id) id = await addStream(v);
    ids.push(id);
  }
  lib.emit('nodes');
  toast(list.length === 1 ? `Added “${list[0].title}” to your library` : `Added ${list.length} songs to your library`);
  return ids;
}

// Record a sound as a seamless loop and add it to the library
export async function saveSound(s, minutes = 10) {
  const key = 'snd:' + s.id; const n = notes();
  n?.task(key, `Recording “${s.name}” (${minutes} min)`, 0, 100);
  try {
    const { renderSound, soundCoverOf } = await import('./ambient.js');
    const blob = await renderSound(s, minutes * 60, (p) => n?.task(key, `Recording “${s.name}” (${minutes} min)`, p, 100));
    const id = await saveFile(`${safe(s.name)}.wav`, 'Sounds', { blob });
    if (!id) throw new Error('not added');
    const t = lib.db.tracks[id]; t.title = s.name; t.artist = 'Da Barre Sounds'; t.album = 'Da Barre Sounds'; t.albumGuess = false; t.genre = 'Ambient'; t.loop = true;
    const k = await coverKey(soundCoverOf(s)); if (k) t.cover = k;
    lib.reindex(); lib.save(); lib.emit('nodes');
    n?.finish(key, `“${s.name}” is in your library`);
    return id;
  } catch (e) { n?.finish(key, `Couldn’t save “${s.name}”: ${e.message || e}`); return null; }
}
