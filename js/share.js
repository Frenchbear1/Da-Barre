// Share playlists between devices: one .zip holding a manifest (playlists, folders, likes, lyrics, song info)
// plus the song files. Import it on any Da Barre (iPhone, iPad, another PC); songs you already have are matched, not
// duplicated. On Windows, "Send to phone" serves the file on your Wi-Fi behind a one-time link + QR code.
import { app, lib, toast, modal, closeLayer, ico, collectionCover, hydrate } from './core.js';
import * as usb from './usbphone.js';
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
async function serveOnWifi(path, name, onEvent) {
  const token = Math.random().toString(36).slice(2, 10);
  const ps = `$ErrorActionPreference='Stop'
$file='${path.replace(/\//g, '\\').replace(/'/g, "''")}'; $name='${name.replace(/'/g, "''")}'; $tok='${token}'
$ip=(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.PrefixOrigin -ne 'WellKnown' } | Sort-Object InterfaceMetric | Select-Object -First 1).IPAddress
$l=[System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, 0); $l.Start(); $port=$l.LocalEndpoint.Port
[Console]::Out.WriteLine("READY $ip $port $tok"); [Console]::Out.Flush()
$deadline=(Get-Date).AddMinutes(20)
while ((Get-Date) -lt $deadline) {
  if (-not $l.Pending()) { Start-Sleep -Milliseconds 200; continue }
  $c=$l.AcceptTcpClient(); $s=$c.GetStream(); $r=New-Object System.IO.StreamReader($s); $line=$r.ReadLine()
  while (($x=$r.ReadLine()) -ne '' -and $x -ne $null) {}
  if ($line -match "^GET /$tok/? ") {
    $zip="http://$($ip):$($port)/$tok/share.zip"; $open="pulse://receive?url="+[Uri]::EscapeDataString($zip)
    $html="<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'><title>Da Barre</title><body style='font-family:-apple-system,Segoe UI,sans-serif;background:#111;color:#eee;padding:32px 24px;text-align:center'><h2 style='margin:0 0 6px'>Da Barre</h2><p style='opacity:.7;margin:0 0 28px'>Playlists from your PC</p><a href='$open' style='display:block;background:#a78bfa;color:#000;padding:18px;border-radius:16px;font-weight:700;font-size:18px;text-decoration:none'>Open in Da Barre</a><p style='margin-top:26px'><a href='share.zip' style='color:#a78bfa'>Download the file instead</a></p></body>"
    $hb=[Text.Encoding]::UTF8.GetBytes($html); $hdr="HTTP/1.1 200 OK\`r\`nContent-Type: text/html; charset=utf-8\`r\`nContent-Length: $($hb.Length)\`r\`nConnection: close\`r\`n\`r\`n"
    $b=[Text.Encoding]::ASCII.GetBytes($hdr); $s.Write($b,0,$b.Length); $s.Write($hb,0,$hb.Length)
  } elseif ($line -match "^GET /$tok/") {
    $len=(Get-Item $file).Length; $hdr="HTTP/1.1 200 OK\`r\`nContent-Type: application/zip\`r\`nContent-Length: $len\`r\`nContent-Disposition: attachment; filename=\`"$([Uri]::EscapeDataString($name))\`"\`r\`nConnection: close\`r\`n\`r\`n"
    $b=[Text.Encoding]::ASCII.GetBytes($hdr); $s.Write($b,0,$b.Length)
    [Console]::Out.WriteLine("SENDING"); [Console]::Out.Flush()
    $fs=[IO.File]::OpenRead($file); $fs.CopyTo($s); $fs.Close()
    [Console]::Out.WriteLine("SENT"); [Console]::Out.Flush()
  } else { $b=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 404 Not Found\`r\`nContent-Length: 0\`r\`nConnection: close\`r\`n\`r\`n"); $s.Write($b,0,$b.Length) }
  $c.Close()
}
$l.Stop()`;
  const b64 = btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((c) => c.charCodeAt(0))).buffer)));
  await stopServer();
  server = await N().os.spawnProcess(`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${b64}`);
  const id = server.id;
  N().events.on('spawnedProcess', (e) => {
    if (e.detail.id !== id) return; const d = String(e.detail.data || '');
    if (e.detail.action === 'stdOut') for (const line of d.split(/\r?\n/)) { const m = /^READY (\S+) (\d+) (\S+)/.exec(line); if (m) onEvent({ type: 'ready', url: `http://${m[1]}:${m[2]}/${m[3]}/` }); if (line === 'SENDING') onEvent({ type: 'sending' }); if (line === 'SENT') onEvent({ type: 'sent' }); }
    if (e.detail.action === 'stdErr') onEvent({ type: 'error', msg: d.slice(0, 200) });
    if (e.detail.action === 'exit') { if (server?.id === id) server = null; }
  });
}
export async function stopServer() { if (server) { try { await N().os.updateSpawnedProcess(server.id, 'exit'); } catch {} server = null; } }

// ---------- UI ----------
export function shareDialog(preselect = []) {
  const sel = new Set(preselect);
  const rows = []; const walk = (ids, d) => { for (const id of ids) { const n = lib.node(id); if (!n) continue; rows.push(`<label class="sh-row" style="padding-left:${10 + d * 20}px"><input type="checkbox" data-n="${n.id}" ${sel.has(n.id) ? 'checked' : ''}><span class="sh-cv">${collectionCover(n, lib.nodeTracks(n.id))}</span><span class="sh-tx"><b>${esc(n.name)}</b><small>${n.type === 'folder' ? 'Folder · ' + lib.nodeTracks(n.id).length + ' songs' : n.tracks.length + ' songs'}</small></span><span class="sh-badge" data-badge="${n.id}"></span></label>`); if (n.type === 'folder') walk(n.children, d + 1); } };
  walk(lib.db.rootNodes, 0);
  const m = modal(`<h2>Share playlists <button class="ib sm" data-close>${ico('x')}</button></h2>
    <p class="set-note" style="margin-top:0">Makes one file with the playlists, their folders and your choice of extras. Import it in Da Barre on your iPhone, iPad or another PC — songs it already has are matched instead of copied.</p>
    <div class="sh-list">${rows.join('') || '<div class="tree-empty">Make a playlist first.</div>'}</div>
    <div class="sh-opts">
      <label><input type="checkbox" data-o="audio" checked> Include the song files</label>
      <label><input type="checkbox" data-o="lyrics" checked> Lyrics</label>
      <label><input type="checkbox" data-o="likes" checked> Liked songs</label>
      <label><input type="checkbox" data-o="folders" checked> Keep folders</label>
      <label title="Untick to send every song again, e.g. if you deleted some on your phone"><input type="checkbox" data-o="skip" checked> Skip songs already on my iPhone</label>
    </div>
    <div class="sh-phone"></div>
    <div class="sh-status"></div>
    <div class="row">${app.isDesktop ? `<button class="pill solid" data-cable title="Fastest: straight into On My iPhone › Da Barre">${ico('laptop')}Send by cable</button><button class="pill" data-wifi>${ico('devices')}Wi-Fi</button>` : ''}<button class="pill${app.isDesktop ? '' : ' solid'}" data-save>${ico('download')}${app.isDesktop ? 'Save file' : 'Share file'}</button></div>`);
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
  const run = async (wifi, cable = false) => {
    const ids = chosen(); if (!ids.length) { toast('Pick at least one playlist'); return; }
    const pls = collect(ids); const name = shareName(pls); m.querySelectorAll('.row button').forEach((b) => (b.disabled = true));
    if (cable) {
      // Walk through Apple Devices / plug in / Trust / app first; continues by itself once everything is ticked off.
      let ready = null; m.classList.add('cabling');
      try { ready = await (await import('./usbphone.js')).cableReady(st, () => !m.isConnected); }
      catch (e) { st.innerHTML = `<b>Couldn’t set up the cable.</b> ${esc(e.message || String(e))}`; m.querySelectorAll('.row button').forEach((b) => (b.disabled = false)); return; }
      m.classList.remove('cabling');
      if (!ready) { m.querySelectorAll('.row button').forEach((b) => (b.disabled = false)); return; }
      refreshPhone();
    }
    try {
      if (app.isDesktop) {
        let path;
        if (wifi || cable) { try { await N().filesystem.createDirectory(app.P.dataDir + '/share'); } catch {} path = app.P.dataDir + '/share/' + name; }
        else { path = await N().os.showSaveDialog('Save Da Barre share', { defaultPath: name, filters: [{ name: 'Da Barre share', extensions: ['zip'] }] }); if (!path) return; path = path.replace(/\\/g, '/'); if (!/\.zip$/i.test(path)) path += '.zip'; }
        const o = opts(); if (o.skip && (wifi || cable)) o.skip = (t) => known(t); else delete o.skip;
        const r = await buildShare(ids, o, await fileSink(path), prog);
        const remember = () => { const s0 = sent(); for (const id of r.ids) { const t = lib.track(id); if (t) s0[songKey(t.title, t.artist)] = Date.now(); } localStorage.setItem(SENT, JSON.stringify(s0)); };
        if (cable) {
          const { sendByCable } = await import('./usbphone.js');
          try {
            const mb = (b) => (b / 1048576).toFixed(b < 1e8 ? 1 : 0) + ' MB';
            const d = await sendByCable(path, name, (t) => { st.innerHTML = `<span class="spin"></span> ${esc(t)}`; },
              (done, total) => { st.innerHTML = `<div class="cable-prog"><b>Copying over the cable… ${Math.round(done * 100 / Math.max(1, total))}%</b><div class="bar"><i style="width:${(done * 100 / Math.max(1, total)).toFixed(1)}%"></i></div><small>${mb(done)} of ${mb(total)}</small></div>`; });
            st.innerHTML = `<b>Sent to ${esc(d.name)} ✓</b> Open Da Barre on the iPhone and it adds ${r.playlists} playlist${r.playlists === 1 ? '' : 's'} (${r.songs} songs) by itself.`;
            toast('Sent over the cable'); remember(); setTimeout(refreshPhone, 8000);
          } catch (e) { st.innerHTML = `<b>Couldn’t send by cable.</b> ${esc(e.message || String(e))}`; }
          finally { N().filesystem.remove(path).catch(() => {}); }
          return;
        }
        if (!wifi) { st.textContent = `Saved ${r.playlists} playlist${r.playlists === 1 ? '' : 's'} (${r.songs} songs). Send the file any way you like, then open it from Da Barre on your phone. Or by cable: in Apple Devices › your iPhone › Files › Da Barre, drag the file in and Da Barre imports it by itself.`; return; }
        st.innerHTML = '<span class="spin"></span> Starting the share on your Wi-Fi…';
        await serveOnWifi(path, name, async (ev) => {
          if (ev.type === 'ready') {
            const { default: qrcode } = await import('./vendor/qrcode.js'); const q = qrcode(0, 'M'); q.addData(ev.url); q.make();
            st.innerHTML = `<div class="sh-qr">${q.createSvgTag({ cellSize: 5, margin: 2, scalable: true })}<div><b>Scan with your iPhone’s camera</b><p>Same Wi-Fi needed. Tap <b>Open in Da Barre</b> and the playlists, songs, likes and lyrics come straight in. (Or in Da Barre on the phone: Settings → <b>Get playlists from your PC</b> → Scan.)</p><code>${esc(ev.url)}</code><small>The link works for 20 minutes. If Windows asks about PowerShell and private networks, allow it.</small></div></div>`;
          } else if (ev.type === 'sending') st.querySelector('b') && (st.querySelector('b').textContent = 'Sending to your phone…');
          else if (ev.type === 'sent') { st.querySelector('b') && (st.querySelector('b').textContent = 'Sent ✓ — your phone is adding it now'); toast('Sent to your phone'); remember(); badges(); }
          else if (ev.type === 'error') st.textContent = 'Couldn’t start the Wi-Fi share: ' + ev.msg;
        });
      } else {
        const sink = memSink(); const r = await buildShare(ids, opts(), sink, prog);
        const file = new File([new Blob(sink.parts, { type: 'application/zip' })], name, { type: 'application/zip' });
        if (navigator.canShare?.({ files: [file] })) { await navigator.share({ files: [file], title: name }).catch(() => {}); st.textContent = `Ready: ${r.playlists} playlists, ${r.songs} songs.`; }
        else { const a = document.createElement('a'); a.href = URL.createObjectURL(file); a.download = name; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 60000); st.textContent = `Downloaded ${name}.`; }
      }
    } catch (e) { st.textContent = 'Couldn’t make the share: ' + (e.message || e); }
    finally { m.querySelectorAll('.row button').forEach((b) => (b.disabled = false)); }
  };
  m.querySelector('[data-save]').onclick = () => run(false);
  m.querySelector('[data-wifi]')?.addEventListener('click', () => run(true));
  m.querySelector('[data-cable]')?.addEventListener('click', () => run(false, true));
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
