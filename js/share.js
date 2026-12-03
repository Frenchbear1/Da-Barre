// Share playlists between devices: one .zip holding a manifest (playlists, folders, likes, lyrics, song info)
// plus the song files. Import it on any Da Barre (iPhone, iPad, another PC); songs you already have are matched, not
// duplicated. On Windows, "Send to phone" serves the file on your Wi-Fi behind a one-time link + QR code.
import { app, lib, toast, modal, closeLayer, ico, collectionCover, hydrate } from './core.js';
import * as usb from './usbphone.js';
import { cloud } from './cloud.js';
import { esc, h, hashStr, norm } from './util.js';

const N = () => window.Neutralino;
const enc = new TextEncoder();
const safe = (s) => (s || '').replace(/[<>:"/\\|?*\x00-\x1f]/g, '').replace(/\s+/g, ' ').trim().slice(0, 70) || 'Untitled';

// ---------- tiny ZIP (stored, no compression — audio is already compressed) ----------
const CRC = (() => { const t = new Uint32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; } return t; })();
function crc32(u8, c = 0xffffffff) { for (let i = 0; i < u8.length; i++) c = CRC[(c ^ u8[i]) & 0xff] ^ (c >>> 8); return c; }
class ZipWriter {
  constructor(sink) { this.sink = sink; this.off = 0; this.dir = []; }
  async add(name, data) {
    const nm = enc.encode(name), u8 = data instanceof Uint8Array ? data : new Uint8Array(data);
    const crc = (crc32(u8) ^ 0xffffffff) >>> 0, head = new DataView(new ArrayBuffer(30));
    head.setUint32(0, 0x04034b50, true); head.setUint16(4, 20, true); head.setUint16(6, 0x0800, true); head.setUint32(14, crc, true); head.setUint32(18, u8.length, true); head.setUint32(22, u8.length, true); head.setUint16(26, nm.length, true);
    this.dir.push({ nm, crc, size: u8.length, off: this.off });
    await this.sink.write(new Uint8Array(head.buffer)); await this.sink.write(nm); await this.sink.write(u8);
    this.off += 30 + nm.length + u8.length;
    if (this.off > 4.2e9) throw new Error('This share is over 4 GB — pick fewer playlists or leave out the song files');
  }
  async finish() {
    const start = this.off; let size = 0;
    for (const e of this.dir) {
      const c = new DataView(new ArrayBuffer(46)); c.setUint32(0, 0x02014b50, true); c.setUint16(4, 20, true); c.setUint16(6, 20, true); c.setUint16(8, 0x0800, true);
      c.setUint32(16, e.crc, true); c.setUint32(20, e.size, true); c.setUint32(24, e.size, true); c.setUint16(28, e.nm.length, true); c.setUint32(42, e.off, true);
      await this.sink.write(new Uint8Array(c.buffer)); await this.sink.write(e.nm); size += 46 + e.nm.length;
    }
    const end = new DataView(new ArrayBuffer(22)); end.setUint32(0, 0x06054b50, true); end.setUint16(8, this.dir.length, true); end.setUint16(10, this.dir.length, true); end.setUint32(12, size, true); end.setUint32(16, start, true);
    await this.sink.write(new Uint8Array(end.buffer)); await this.sink.close?.();
  }
}
async function readZip(file) {
  const tailLen = Math.min(file.size, 70000), tail = new DataView(await file.slice(file.size - tailLen).arrayBuffer());
  let p = tailLen - 22; while (p >= 0 && tail.getUint32(p, true) !== 0x06054b50) p--; if (p < 0) throw new Error('Not a Da Barre share file');
  const count = tail.getUint16(p + 10, true), dsize = tail.getUint32(p + 12, true), doff = tail.getUint32(p + 16, true);
  const d = new DataView(await file.slice(doff, doff + dsize).arrayBuffer()); const out = new Map(); let q = 0; const dec = new TextDecoder();
  for (let i = 0; i < count; i++) {
    const size = d.getUint32(q + 20, true), nl = d.getUint16(q + 28, true), xl = d.getUint16(q + 30, true), cl = d.getUint16(q + 32, true), lho = d.getUint32(q + 42, true);
    const name = dec.decode(new Uint8Array(d.buffer, q + 46, nl)); q += 46 + nl + xl + cl;
    out.set(name, { lho, size });
  }
  const blob = async (name) => { const e = out.get(name); if (!e) return null; const lh = new DataView(await file.slice(e.lho, e.lho + 30).arrayBuffer()); const at = e.lho + 30 + lh.getUint16(26, true) + lh.getUint16(28, true); return file.slice(at, at + e.size); };
  return { names: [...out.keys()], blob };
}

// ---------- export ----------
function pathOf(id) { const out = []; let n = lib.node(id); while (n?.parent) { n = lib.node(n.parent); if (n) out.unshift(n.name); } return out; }
function collect(nodeIds) {
  const pls = new Map();
  const add = (id) => { const n = lib.node(id); if (!n) return; if (n.type === 'folder') n.children.forEach(add); else pls.set(n.id, n); };
  nodeIds.forEach(add); return [...pls.values()];
}
export async function buildShare(nodeIds, opt, sink, onProgress) {
  const pls = collect(nodeIds); const keys = new Map(); const tracks = {};
  for (const pl of pls) for (const id of pl.tracks) if (lib.track(id) && !keys.has(id)) keys.set(id, 't' + keys.size);
  const z = new ZipWriter(sink); let i = 0;
  for (const [id, key] of keys) {
    const t = lib.track(id); onProgress?.(i++, keys.size, t.title);
    const meta = { title: t.title, artist: t.artist, album: t.album, year: t.year, genre: t.genre, duration: t.duration, track: t.track, disc: t.disc };
    if (opt.likes && lib.isLiked(id)) meta.liked = lib.db.liked[id];
    if (opt.lyrics && lib.db.lyrics[id]) meta.lyrics = lib.db.lyrics[id];
    if (t.ext) meta.url = t.url;
    else if (opt.audio && !opt.skip?.(t)) {
      try {
        const url = await app.P.audioURL(t); const buf = new Uint8Array(await (await fetch(url)).arrayBuffer());
        const ext = (t.rel || t.name || '').match(/\.([a-z0-9]{2,5})$/i)?.[1]?.toLowerCase() || 'mp3';
        meta.file = `audio/${key}.${ext}`; await z.add(meta.file, buf);
      } catch (e) { console.warn('skip', t.title, e); }
    }
    tracks[key] = meta;
  }
  const manifest = { pulse: 1, created: Date.now(), from: app.isDesktop ? 'Windows' : navigator.platform, playlists: pls.map((p) => ({ name: p.name, desc: p.desc || '', path: opt.folders ? pathOf(p.id) : [], cover: p.cover && /^data:/.test(p.cover) ? p.cover : null, tracks: p.tracks.map((id) => keys.get(id)).filter(Boolean) })), tracks };
  await z.add('manifest.json', enc.encode(JSON.stringify(manifest)));
  await z.finish(); onProgress?.(keys.size, keys.size);
  return { playlists: pls.length, songs: keys.size, ids: [...keys.keys()] };
}
/** Sound settings that mean the same on the iPhone (no keys or anything personal). */
function soundSettings() {
  const S = app.S;
  return { speed: S.speed, keepPitch: S.keepPitch, crossfade: S.crossfade, fadePause: S.fadePause, leveler: S.leveler, eqOn: S.eqOn, eq: S.eq, preamp: S.preamp, eqPreset: S.eqPreset };
}

/** Every folder a share needs (the picked folders and the folders above each playlist), outermost first. */
function foldersOf(nodeIds, pls) {
  const out = new Map();
  const up = (id) => { let n = lib.node(id); const chain = []; while (n?.parent) { n = lib.node(n.parent); if (n) chain.unshift(n); } return chain; };
  const addTree = (id) => { const n = lib.node(id); if (!n || n.type !== 'folder') return; for (const f of up(id)) out.set(f.id, f); out.set(n.id, n); n.children.forEach(addTree); };
  nodeIds.forEach(addTree);
  for (const p of pls) for (const f of up(p.id)) out.set(f.id, f);
  return [...out.values()];
}

/** The manifest plus where each file is on this PC: nothing is read or copied yet.
 *  Everything goes: songs, playlist and folder covers, song covers, likes, lyrics, plays, sound settings. */
export function planShare(nodeIds, opt) {
  const pls = collect(nodeIds); const keys = new Map(); const tracks = {}; const files = []; const covers = new Map();
  const cover = (key) => { if (!key) return null; if (!covers.has(key)) covers.set(key, `covers/${String(key).replace(/[^\w-]/g, '').slice(0, 60) || 'c' + covers.size}.jpg`); return covers.get(key); };
  for (const pl of pls) for (const id of pl.tracks) if (lib.track(id) && !keys.has(id)) keys.set(id, 't' + keys.size);
  for (const [id, key] of keys) {
    const t = lib.track(id);
    const meta = { title: t.title, artist: t.artist, album: t.album, year: t.year, genre: t.genre, duration: t.duration, track: t.track, disc: t.disc };
    if (opt.likes && lib.isLiked(id)) meta.liked = lib.db.liked[id];
    if (opt.lyrics && lib.db.lyrics[id]) meta.lyrics = lib.db.lyrics[id];
    if (lib.db.plays[id]) meta.plays = lib.db.plays[id];
    if (lib.db.last[id]) meta.last = lib.db.last[id];
    if (t.cover) meta.cover = cover(t.cover);
    if (t.ext) meta.url = t.url;
    else if (opt.audio && !opt.skip?.(t)) {
      const root = app.P.roots?.get(t.root);
      if (root) {
        const ext = (t.rel || t.name || '').match(/\.([a-z0-9]{2,5})$/i)?.[1]?.toLowerCase() || 'mp3';
        meta.file = `songs/${key}.${ext}`; files.push({ rel: meta.file, src: (root.path + '/' + t.rel).replace(/\\/g, '/'), id });
      }
    }
    tracks[key] = meta;
  }
  const lists = opt.lists !== false;
  const folders = lists && opt.folders ? foldersOf(nodeIds, pls).map((f) => ({ name: f.name, path: pathOf(f.id), cover: cover(f.cover), desc: f.desc || '' })) : [];
  const manifest = {
    pulse: 2, created: Date.now(), from: 'Windows',
    folders,
    // Signed in on both ends: the account already carries playlists, likes and settings, so only songs (and covers) travel.
    playlists: lists ? pls.map((p) => ({ name: p.name, desc: p.desc || '', path: opt.folders ? pathOf(p.id) : [], cover: cover(p.cover), tracks: p.tracks.map((id) => keys.get(id)).filter(Boolean) })) : [],
    tracks,
    settings: lists && opt.settings ? soundSettings() : undefined
  };
  return { manifest, files, covers, pls, ids: [...keys.keys()] };
}

/** Writes the covers the share uses into `dir` (as JPEG files) and adds them to the plan's files. */
async function gatherCovers(plan, dir, only) {
  try { await N().filesystem.createDirectory(dir); } catch {}
  for (const [key, rel] of plan.covers) {
    if (only && !only.has(rel)) continue;
    const dest = dir + '/' + rel.split('/').pop();
    try {
      const u = await app.P.coverURL(key, false); if (!u) continue;
      const buf = await (await fetch(u)).arrayBuffer(); if (!buf.byteLength) continue;
      await N().filesystem.writeBinaryFile(dest, buf);
      plan.files.push({ rel, src: dest });
    } catch (e) { console.warn('cover skipped', key, e); }
  }
}

/** Writes the share as a plain folder: manifest.json first (so the iPhone knows what's coming), then covers and songs. */
async function saveFolder(plan, dest, onProgress, part) {
  try { await N().filesystem.createDirectory(dest); } catch {}
  // A part carries the whole list (so playlists fill in as each part arrives) but only its own song files.
  let manifest = plan.manifest, songs = plan.files.filter((f) => f.rel.startsWith('songs/')), coverSet = null;
  if (part) {
    // Each part: only its own songs and their covers. The other songs stay listed by name only (no file, no
    // cover) so playlists keep their order as the parts arrive. Playlist and folder covers ride in part 1.
    const mine = new Set(part.files.map((f) => f.rel));
    coverSet = new Set();
    const tracks = Object.fromEntries(Object.entries(plan.manifest.tracks).map(([k, t]) => {
      if (t.file && mine.has(t.file)) { if (t.cover && !String(t.cover).startsWith('data:')) coverSet.add(t.cover); return [k, t]; }
      const { file, cover, ...rest } = t; return [k, rest];
    }));
    const first = part.n === 1;
    const strip = (x) => { if (first) { if (x.cover && !String(x.cover).startsWith('data:')) coverSet.add(x.cover); return x; } const { cover, ...rest } = x; return rest; };
    manifest = { ...plan.manifest, part: { n: part.n, of: part.of }, tracks, playlists: (plan.manifest.playlists || []).map(strip), folders: (plan.manifest.folders || []).map(strip) };
    songs = part.files;
  }
  await N().filesystem.writeFile(dest + '/manifest.json', JSON.stringify(manifest));
  await gatherCovers(plan, dest + '/covers', coverSet);
  try { await N().filesystem.createDirectory(dest + '/songs'); } catch {}
  let i = 0;
  for (const f of songs) {
    onProgress?.(++i, songs.length);
    try { await N().filesystem.copy(f.src, dest + '/' + f.rel, { overwrite: true }); }
    catch { try { await N().filesystem.writeBinaryFile(dest + '/' + f.rel, await N().filesystem.readBinaryFile(f.src)); } catch (e) { console.warn('skip', f.src, e); } }
  }
}

const memSink = () => { const parts = []; return { parts, write: (u8) => { parts.push(u8); } }; };
async function fileSink(path) {
  let first = true, buf = [], n = 0;
  const flush = async () => { if (!buf.length) return; const all = new Uint8Array(n); let o = 0; for (const b of buf) { all.set(b, o); o += b.length; } await app.P.writeChunk(path, all.buffer, !first); first = false; buf = []; n = 0; };
  return { write: async (u8) => { buf.push(u8.slice()); n += u8.length; if (n > 8e6) await flush(); }, close: flush };
}
const shareName = (pls) => `Da Barre - ${pls.length === 1 ? safe(pls[0].name) : pls.length + ' playlists'}.zip`;

// ---------- import ----------
function findExisting(m) {
  const k = norm((m.title || '') + '|' + (m.artist || ''));
  return Object.values(lib.db.tracks).find((t) => !t.ext && norm((t.title || '') + '|' + (t.artist || '')) === k && (!m.duration || !t.duration || Math.abs(t.duration - m.duration) < 3))?.id;
}
export async function importShare(file, onProgress) {
  const z = await readZip(file);
  const man = JSON.parse(await (await z.blob('manifest.json')).text()); if (!man?.pulse) throw new Error('Not a Da Barre share file');
  const map = {}, toImport = [];
  for (const [key, m] of Object.entries(man.tracks)) {
    const have = findExisting(m); if (have) { map[key] = have; continue; }
    if (m.file) toImport.push([key, m]);
    else if (m.url) map[key] = await (await import('./save.js')).addStream({ ...m, cover: '' });
  }
  // copy the new song files in
  let i = 0;
  if (app.isDesktop && toImport.length) {
    let root = lib.db.roots.find((r) => r.id === 'pulse-in');
    const base = root?.path || (await N().os.getPath('music')).replace(/\\/g, '/') + '/Da Barre Imports';
    try { await N().filesystem.createDirectory(base); } catch {}
    if (!root) { root = { id: 'pulse-in', path: base, name: 'Da Barre Imports' }; lib.db.roots.push(root); }
    for (const [key, m] of toImport) {
      onProgress?.(i++, toImport.length, m.title);
      const rel = `${safe(m.artist)} - ${safe(m.title)}.${m.file.split('.').pop()}`;
      await N().filesystem.writeBinaryFile(base + '/' + rel, await (await z.blob(m.file)).arrayBuffer());
      map[key] = hashStr('pulse-in|' + rel);
    }
    const keep = lib.STABLE_MS; lib.STABLE_MS = 0; try { await lib.rescan(root); } finally { lib.STABLE_MS = keep; }
  } else if (toImport.length) {
    const files = [];
    for (const [key, m] of toImport) {
      onProgress?.(i++, toImport.length, m.title);
      const b = await z.blob(m.file); const f = new File([b], `${safe(m.artist)} - ${safe(m.title)}.${m.file.split('.').pop()}`, { type: b.type || 'audio/mpeg', lastModified: man.created });
      map[key] = hashStr(f.name + '|' + f.size + '|' + f.lastModified); files.push(f);
    }
    await lib.importFiles(files);
  }
  // song info the files may lack, likes, lyrics
  for (const [key, m] of Object.entries(man.tracks)) {
    const t = lib.db.tracks[map[key]]; if (!t) continue;
    for (const f of ['title', 'artist', 'album', 'year', 'genre']) if (m[f] && (!t[f] || (f === 'album' && t.albumGuess))) t[f] = m[f];
    if (m.liked && !lib.db.liked[t.id]) lib.db.liked[t.id] = m.liked;
    if (m.lyrics && !lib.db.lyrics[t.id]) { lib.db.lyrics[t.id] = m.lyrics; t.hasLyrics = true; }
  }
  // playlists (and their folders)
  let made = 0;
  for (const p of man.playlists) {
    let parent = null;
    for (const fname of p.path || []) { const ex = Object.values(lib.db.nodes).find((x) => x.type === 'folder' && x.name === fname && (x.parent || null) === parent); parent = (ex || lib.createNode('folder', fname, parent)).id; }
    const ids = p.tracks.map((k) => map[k]).filter((id) => lib.track(id));
    let n = Object.values(lib.db.nodes).find((x) => x.type === 'playlist' && x.name === p.name && (x.parent || null) === parent);
    if (!n) { n = lib.createNode('playlist', p.name, parent, { desc: p.desc }); made++; }
    if (p.cover && !n.cover) n.cover = p.cover;
    n.tracks = [...new Set([...n.tracks, ...ids])];
  }
  lib.reindex(); lib.save(); lib.emit('nodes'); lib.emit('liked');
  return { playlists: man.playlists.length, made, songs: Object.keys(man.tracks).length, copied: toImport.length };
}

// ---------- Send to phone over Wi-Fi (Windows) ----------
let server = null;
/** Shares on your Wi-Fi right away: the phone reads manifest.json, then fetches only the songs it doesn't have,
 *  each straight from where it is on this PC (nothing is packed first). */
async function serveLive(plan, onEvent) {
  const token = Math.random().toString(36).slice(2, 10);
  const dir = app.P.dataDir + '/share'; try { await N().filesystem.createDirectory(dir); } catch {}
  const manPath = dir + '/live-manifest.json', mapPath = dir + '/live-map.json';
  try { await N().filesystem.remove(dir + '/live-covers'); } catch {}
  await gatherCovers(plan, dir + '/live-covers');
  await N().filesystem.writeFile(manPath, JSON.stringify(plan.manifest));
  await N().filesystem.writeFile(mapPath, JSON.stringify(Object.fromEntries(plan.files.map((f) => [f.rel, f.src.replace(/\//g, '\\')]))));
  const q = (p) => p.replace(/\//g, '\\').replace(/'/g, "''");
  const ps = `$ErrorActionPreference='Continue'
$man='${q(manPath)}'; $tok='${token}'
$map=@{}; (Get-Content -Raw -LiteralPath '${q(mapPath)}' | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $map[$_.Name]=$_.Value }
$ip=(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.PrefixOrigin -ne 'WellKnown' } | Sort-Object InterfaceMetric | Select-Object -First 1).IPAddress
$l=[System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, 0); $l.Start(); $port=$l.LocalEndpoint.Port
[Console]::Out.WriteLine("READY $ip $port $tok"); [Console]::Out.Flush()
$deadline=(Get-Date).AddMinutes(30); $served=0
function Send($s, $code, $type, $bytes) { $hdr="HTTP/1.1 $code\`r\`nContent-Type: $type\`r\`nContent-Length: $($bytes.Length)\`r\`nConnection: close\`r\`n\`r\`n"; $b=[Text.Encoding]::ASCII.GetBytes($hdr); $s.Write($b,0,$b.Length); if ($bytes.Length) { $s.Write($bytes,0,$bytes.Length) } }
while ((Get-Date) -lt $deadline) {
  if (-not $l.Pending()) { Start-Sleep -Milliseconds 100; continue }
  $c=$l.AcceptTcpClient()
  try {
    $s=$c.GetStream(); $r=New-Object System.IO.StreamReader($s); $line=$r.ReadLine()
    while (($x=$r.ReadLine()) -ne '' -and $x -ne $null) {}
    $path = if ($line -match '^GET (\S+) ') { [Uri]::UnescapeDataString($matches[1]) } else { '' }
    if ($path -eq "/$tok" -or $path -eq "/$tok/") {
      $base="http://$($ip):$($port)/$tok/"; $open="pulse://receive?url="+[Uri]::EscapeDataString($base)
      $html="<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'><title>Da Barre</title><body style='font-family:-apple-system,Segoe UI,sans-serif;background:#111;color:#eee;padding:32px 24px;text-align:center'><h2 style='margin:0 0 6px'>Da Barre</h2><p style='opacity:.7;margin:0 0 28px'>Playlists from your PC</p><a href='$open' style='display:block;background:#a78bfa;color:#000;padding:18px;border-radius:16px;font-weight:700;font-size:18px;text-decoration:none'>Open in Da Barre</a></body>"
      Send $s '200 OK' 'text/html; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($html))
      [Console]::Out.WriteLine("OPENED"); [Console]::Out.Flush()
    } elseif ($path -eq "/$tok/manifest.json") {
      Send $s '200 OK' 'application/json' ([IO.File]::ReadAllBytes($man))
      [Console]::Out.WriteLine("MANIFEST"); [Console]::Out.Flush()
    } elseif ($path.StartsWith("/$tok/") -and $map.ContainsKey($path.Substring($tok.Length + 2))) {
      $file=$map[$path.Substring($tok.Length + 2)]; $len=(Get-Item -LiteralPath $file).Length
      $hdr="HTTP/1.1 200 OK\`r\`nContent-Type: application/octet-stream\`r\`nContent-Length: $len\`r\`nConnection: close\`r\`n\`r\`n"
      $b=[Text.Encoding]::ASCII.GetBytes($hdr); $s.Write($b,0,$b.Length)
      $fs=[IO.File]::OpenRead($file); $fs.CopyTo($s); $fs.Close(); $served++
      [Console]::Out.WriteLine("FILE $served"); [Console]::Out.Flush()
    } else { Send $s '404 Not Found' 'text/plain' (New-Object byte[] 0) }
  } catch { } finally { $c.Close() }
}
$l.Stop()`;
  const b64 = btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((c) => c.charCodeAt(0))).buffer)));
  await stopServer();
  server = await N().os.spawnProcess(`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${b64}`);
  const id = server.id;
  N().events.on('spawnedProcess', (e) => {
    if (e.detail.id !== id) return; const d = String(e.detail.data || '');
    if (e.detail.action === 'stdOut') for (const line of d.split(/\r?\n/)) {
      const m = /^READY (\S+) (\d+) (\S+)/.exec(line); if (m) onEvent({ type: 'ready', url: `http://${m[1]}:${m[2]}/${m[3]}/` });
      if (line === 'MANIFEST') onEvent({ type: 'connected' });
      const f = /^FILE (\d+)/.exec(line); if (f) onEvent({ type: 'file', n: +f[1] });
    }
    if (e.detail.action === 'stdErr' && d.trim()) onEvent({ type: 'error', msg: d.slice(0, 200) });
    if (e.detail.action === 'exit') { if (server?.id === id) server = null; }
  });
}
export async function stopServer() { if (server) { try { await N().os.updateSpawnedProcess(server.id, 'exit'); } catch {} server = null; } }

// ---------- UI ----------
export function shareDialog(preselect = []) {
  const sel = new Set(preselect);
  // Opened from one playlist or folder: just that one (and what's inside a folder).
  const only = preselect.length ? preselect.filter((id) => lib.node(id)) : null;
  const rows = []; const walk = (ids, d) => { for (const id of ids) { const n = lib.node(id); if (!n) continue; rows.push(`<label class="sh-row" style="padding-left:${10 + d * 20}px"><input type="checkbox" data-n="${n.id}" ${sel.has(n.id) ? 'checked' : ''}><span class="sh-cv">${collectionCover(n, lib.nodeTracks(n.id))}</span><span class="sh-tx"><b>${esc(n.name)}</b><small>${n.type === 'folder' ? 'Folder · ' + lib.nodeTracks(n.id).length + ' songs' : n.tracks.length + ' songs'}</small></span><span class="sh-badge" data-badge="${n.id}"></span></label>`); if (n.type === 'folder') walk(n.children, d + 1); } };
  walk(only || lib.db.rootNodes, 0);
  const title = only && only.length === 1 ? 'Share “' + esc(lib.node(only[0]).name) + '”' : 'Share playlists';
  const m = modal(`<h2>${title} <button class="ib sm" data-close>${ico('x')}</button></h2>
    <p class="set-note" style="margin-top:0">Pick playlists, then send them to your iPhone: over Wi-Fi (live, only the songs it doesn’t have), as a folder you drag into Apple Devices, or by cable. Songs it already has are matched instead of copied.</p>
    <div class="sh-list">${rows.join('') || '<div class="tree-empty">Make a playlist first.</div>'}</div>
    <div class="sh-opts">
      <label><input type="checkbox" data-o="audio" checked> Include the song files</label>
      <label><input type="checkbox" data-o="lyrics" checked> Lyrics</label>
      <label><input type="checkbox" data-o="likes" checked> Liked songs</label>
      <label><input type="checkbox" data-o="folders" checked> Keep folders</label>
      <label title="Equalizer, crossfade, speed, volume leveler"><input type="checkbox" data-o="settings" checked> Sound settings</label>
      <label title="Untick to send every song again, e.g. if you deleted some on your phone"><input type="checkbox" data-o="skip" checked> Skip songs already on my iPhone</label>
      ${app.isDesktop ? `<label title="Big libraries can be too much for Apple Devices in one go: save several smaller folders and drag them in one at a time">Save folder: <select data-split><option value="0">all in one</option><option value="300">in parts of 300 songs</option><option value="500" ${lib.allTracks.length > 1500 ? 'selected' : ''}>in parts of 500 songs</option><option value="1000">in parts of 1,000 songs</option><option value="2000">in parts of 2,000 songs</option></select></label>` : ''}
    </div>
    <div class="sh-phone"></div>
    <div class="sh-status"></div>
    <div class="row">${app.isDesktop ? `<button class="pill" data-cable title="Straight into On My iPhone › Da Barre">${ico('laptop')}Send by cable</button><button class="pill" data-wifi>${ico('devices')}Wi-Fi</button>` : ''}<button class="pill solid" data-save>${ico('download')}${app.isDesktop ? 'Save folder' : 'Share file'}</button></div>${app.isDesktop ? '<p class="sh-alt"><a data-zip>Or save it as one file (.zip)</a></p>' : ''}`);
  m.classList.add('share-modal');
  hydrate(m);
  // What's already on the iPhone: read over the cable when it's plugged in, otherwise what was sent before.
  const SENT = 'pulse.sentToPhone';
  const sent = () => { try { return JSON.parse(localStorage.getItem(SENT) || '{}'); } catch { return {}; } };
  let have = null; const phoneLine = m.querySelector('.sh-phone');
  const known = (t) => (have ? onPhone(have, t) : !!sent()[songKey(t.title, t.artist)]);
  const badges = () => {
    for (const b of m.querySelectorAll('[data-badge]')) {
      const ids = lib.nodeTracks(b.dataset.badge).map((i) => lib.track(i)).filter((t) => t && !t.ext);
      if (!ids.length) { b.textContent = ''; continue; }
      const nNew = ids.filter((t) => !known(t)).length;
      b.textContent = nNew === 0 ? 'On iPhone ✓' : nNew === ids.length ? '' : `${nNew} new`;
      b.className = 'sh-badge' + (nNew === 0 ? ' all' : nNew < ids.length ? ' some' : '');
    }
  };
  const { onPhone, songKey, phoneSongs } = usb;
  const refreshPhone = async (asked) => {
    if (!app.isDesktop) { badges(); return; }
    phoneLine.innerHTML = '<span class="spin"></span> Checking what’s on your iPhone…';
    let why = '';
    if (asked) { const r = await usb.phoneStatus().catch((e) => ({ reason: e.message })); have = r.have || null; why = r.reason || ''; }
    else have = localStorage.getItem('pulse.cableReady') ? await phoneSongs() : null;
    phoneLine.innerHTML = have ? `Checked ${esc(have.device || 'your iPhone')} over the cable: badges show what it already has. <a data-recheck>Check again</a>`
      : why ? `${esc(why)} <a data-recheck>Check again</a>`
      : `Plug in your iPhone to check what it already has (or it goes by what you've sent before). <a data-recheck>Check now</a>`;
    badges();
  };
  phoneLine.addEventListener('click', (e) => { if (e.target.closest('[data-recheck]')) refreshPhone(true); });
  refreshPhone();
  const st = m.querySelector('.sh-status');
  const chosen = () => [...m.querySelectorAll('[data-n]:checked')].map((x) => x.dataset.n);
  const opts = () => Object.fromEntries([...m.querySelectorAll('[data-o]')].map((x) => [x.dataset.o, x.checked]));
  const prog = (i, n, title) => { st.textContent = n ? `Packing ${i} of ${n}${title ? ` — ${title}` : ''}…` : ''; };
  const busy = (on) => m.querySelectorAll('.row button').forEach((b) => (b.disabled = on));
  const remember = (ids) => { const s0 = sent(); for (const id of ids) { const t = lib.track(id); if (t) s0[songKey(t.title, t.artist)] = Date.now(); } localStorage.setItem(SENT, JSON.stringify(s0)); };
  const skipFn = (o) => (o.skip ? (t) => known(t) : undefined);
  // mode: 'folder' | 'zip' | 'wifi' | 'cable'
  const run = async (mode) => {
    const ids = chosen(); if (!ids.length) { toast('Pick at least one playlist'); return; }
    busy(true);
    try {
      if (!app.isDesktop) {
        const sink = memSink(); const r = await buildShare(ids, opts(), sink, prog); const name = shareName(collect(ids));
        const file = new File([new Blob(sink.parts, { type: 'application/zip' })], name, { type: 'application/zip' });
        if (navigator.canShare?.({ files: [file] })) { await navigator.share({ files: [file], title: name }).catch(() => {}); st.textContent = `Ready: ${r.playlists} playlists, ${r.songs} songs.`; }
        else { const a = document.createElement('a'); a.href = URL.createObjectURL(file); a.download = name; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 60000); st.textContent = `Downloaded ${name}.`; }
        return;
      }
      const o = opts();
      if (mode === 'wifi') {
        // The phone picks what it's missing itself, so every song is offered; nothing is packed first.
        const plan = planShare(ids, { ...o, skip: undefined });
        st.innerHTML = '<span class="spin"></span> Starting the share on your Wi-Fi…';
        let total = 0;
        await serveLive(plan, async (ev) => {
          if (ev.type === 'ready') {
            const { default: qrcode } = await import('./vendor/qrcode.js'); const q = qrcode(0, 'M'); q.addData(ev.url); q.make();
            st.innerHTML = `<div class="sh-qr">${q.createSvgTag({ cellSize: 5, margin: 2, scalable: true })}<div><b data-live>Scan with your iPhone’s camera</b><p>Same Wi-Fi needed. Tap <b>Open in Da Barre</b>: your iPhone gets the playlists and only the songs it doesn’t have yet, one by one. (Or in Da Barre on the phone: Settings → <b>Get playlists from your PC</b> → Scan.)</p><code>${esc(ev.url)}</code><small>The link works for 30 minutes. If Windows asks about PowerShell and private networks, allow it.</small></div></div>`;
          } else if (ev.type === 'connected') { const b = st.querySelector('[data-live]'); if (b) b.textContent = 'Your iPhone is connected: getting the songs it needs…'; }
          else if (ev.type === 'file') { total = ev.n; const b = st.querySelector('[data-live]'); if (b) b.textContent = `Sent ${total} song${total === 1 ? '' : 's'} so far…`; }
          else if (ev.type === 'error') st.insertAdjacentHTML('beforeend', `<p class="cs-note">${esc(ev.msg)}</p>`);
        });
        remember(plan.ids); busy(false);
        return;
      }
      if (mode === 'folder') {
        const plan = planShare(ids, { ...o, skip: skipFn(o) });
        const folderName = shareName(plan.pls).replace(/\.zip$/, '');
        const downloads = (await N().os.getPath('downloads')).replace(/\\/g, '/');
        const free = async (name) => { let d = downloads + '/' + name, k = 2; while (true) { try { await N().filesystem.getStats(d); d = `${downloads}/${name} (${k++})`; } catch { return d; } } };
        const size = +(m.querySelector('[data-split]')?.value || 0);
        const songFiles = plan.files.filter((f) => f.rel.startsWith('songs/'));
        if (size && songFiles.length > size) {
          const of = Math.ceil(songFiles.length / size), made = [];
          for (let n = 1; n <= of; n++) {
            const files = songFiles.slice((n - 1) * size, n * size);
            const dest = await free(`${folderName} - part ${n} of ${of}`);
            await saveFolder({ ...plan, files: [...plan.files.filter((f) => !f.rel.startsWith('songs/'))] }, dest, (i, t) => { st.textContent = `Part ${n} of ${of}: copying songs ${i} of ${t}…`; }, { n, of, files });
            made.push(dest);
          }
          remember(plan.ids);
          st.innerHTML = `<b>Saved ${of} folders in Downloads ✓</b> ${songFiles.length} songs, about ${size.toLocaleString()} per folder.
            <ol class="sh-steps"><li>Open <b>Apple Devices</b>, click your iPhone, then <b>Files</b>.</li><li>Drag <b>part 1</b> onto <b>Da Barre</b> and wait for it to finish copying.</li><li>Then the next part, and so on. Da Barre adds each part as it arrives; the playlists fill in as the songs land.</li></ol>
            <button class="pill sm" data-show>${ico('folder')}Show folders</button>`;
          st.querySelector('[data-show]').onclick = () => N().os.execCommand(`explorer "${downloads.replace(/\//g, '\\')}"`, { background: true });
          N().os.execCommand(`explorer /select,"${made[0].replace(/\//g, '\\')}"`, { background: true }).catch(() => {});
          return;
        }
        const dest = await free(folderName);
        await saveFolder(plan, dest, (i, n) => { st.textContent = `Copying songs ${i} of ${n}…`; });
        remember(plan.ids);
        st.innerHTML = `<b>Saved “${esc(dest.split('/').pop())}” in Downloads ✓</b> ${plan.pls.length} playlist${plan.pls.length === 1 ? '' : 's'}, ${plan.files.length} song file${plan.files.length === 1 ? '' : 's'}.
          <ol class="sh-steps"><li>Open <b>Apple Devices</b>, click your iPhone, then <b>Files</b>.</li><li>Drag the folder onto <b>Da Barre</b>.</li><li>Open Da Barre on the iPhone: it adds everything by itself.</li></ol>
          <button class="pill sm" data-show>${ico('folder')}Show folder</button>`;
        st.querySelector('[data-show]').onclick = () => N().os.execCommand(`explorer "${dest.replace(/\//g, '\\')}"`, { background: true });
        N().os.execCommand(`explorer "${dest.replace(/\//g, '\\')}"`, { background: true }).catch(() => {});
        return;
      }
      if (mode === 'cable') {
        let ready = null; m.classList.add('cabling');
        try { ready = await usb.cableReady(st, () => !m.isConnected); }
        catch (e) { st.innerHTML = `<b>Couldn’t set up the cable.</b> ${esc(e.message || String(e))} You can use <b>Save folder</b> and drag it into Apple Devices instead.`; return; }
        finally { m.classList.remove('cabling'); }
        if (!ready) return;
        refreshPhone();
      }
      // zip (Save as one file) and cable both make one file
      const pls = collect(ids); const name = shareName(pls);
      let path;
      if (mode === 'cable') { try { await N().filesystem.createDirectory(app.P.dataDir + '/share'); } catch {} path = app.P.dataDir + '/share/' + name; }
      else { path = await N().os.showSaveDialog('Save Da Barre share', { defaultPath: name, filters: [{ name: 'Da Barre share', extensions: ['zip'] }] }); if (!path) return; path = path.replace(/\\/g, '/'); if (!/\.zip$/i.test(path)) path += '.zip'; }
      const oo = { ...o }; if (oo.skip) oo.skip = (t) => known(t); else delete oo.skip;
      const r = await buildShare(ids, oo, await fileSink(path), prog);
      if (mode === 'cable') {
        try {
          const mb = (b) => (b / 1048576).toFixed(b < 1e8 ? 1 : 0) + ' MB';
          const d = await usb.sendByCable(path, name, (t) => { st.innerHTML = `<span class="spin"></span> ${esc(t)}`; },
            (done, total) => { st.innerHTML = `<div class="cable-prog"><b>Copying over the cable… ${Math.round(done * 100 / Math.max(1, total))}%</b><div class="bar"><i style="width:${(done * 100 / Math.max(1, total)).toFixed(1)}%"></i></div><small>${mb(done)} of ${mb(total)}</small></div>`; });
          st.innerHTML = `<b>Sent to ${esc(d.name)} ✓</b> Open Da Barre on the iPhone and it adds ${r.playlists} playlist${r.playlists === 1 ? '' : 's'} (${r.songs} songs) by itself.`;
          toast('Sent over the cable'); remember(r.ids); setTimeout(refreshPhone, 8000);
        } catch (e) { st.innerHTML = `<b>Couldn’t send by cable.</b> ${esc(e.message || String(e))}`; }
        finally { N().filesystem.remove(path).catch(() => {}); }
        return;
      }
      st.textContent = `Saved ${r.playlists} playlist${r.playlists === 1 ? '' : 's'} (${r.songs} songs) as one file. Drag it onto Da Barre in Apple Devices › your iPhone › Files, or open it from Da Barre on your phone.`;
    } catch (e) { st.textContent = 'Couldn’t make the share: ' + (e.message || e); }
    finally { if (mode !== 'wifi') busy(false); }
  };
  m.querySelector('[data-save]').onclick = () => run(app.isDesktop ? 'folder' : 'zip');
  m.querySelector('[data-zip]')?.addEventListener('click', () => run('zip'));
  m.querySelector('[data-wifi]')?.addEventListener('click', () => run('wifi'));
  m.querySelector('[data-cable]')?.addEventListener('click', () => run('cable'));
  m.addEventListener('change', (e) => { const c = e.target.closest('[data-n]'); if (!c) return; const n = lib.node(c.dataset.n); if (n?.type === 'folder') { const all = []; const w = (x) => { all.push(x.id); x.children?.forEach((k) => w(lib.node(k))); }; w(n); all.forEach((id) => { const b = m.querySelector(`[data-n="${id}"]`); if (b) b.checked = c.checked; }); } });
}
export function importDialog() {
  const inp = document.createElement('input'); inp.type = 'file'; inp.accept = '.zip,application/zip';
  inp.onchange = async () => {
    const f = inp.files[0]; if (!f) return; const n = window.__pulseNotes; const key = 'imp:' + Date.now();
    n?.task(key, `Importing ${f.name}`, 0, 1);
    try {
      const r = await importShare(f, (i, tot, title) => n?.task(key, `Importing ${title || f.name}`, i, tot));
      n?.finish(key, `Imported ${r.playlists} playlist${r.playlists === 1 ? '' : 's'} — ${r.copied} new song${r.copied === 1 ? '' : 's'}, ${r.songs - r.copied} already here`);
      toast(`Imported ${r.playlists} playlist${r.playlists === 1 ? '' : 's'}`);
    } catch (e) { n?.finish(key, 'Import failed: ' + (e.message || e)); toast('Import failed: ' + (e.message || e)); }
  };
  inp.click();
}
