// Da Barre account: sign in (Apple, Google, email) and keep the light stuff in step across your devices
// (Windows, iPhone, iPad): playlists and folders, likes, play counts, settings, keys, and what's playing.
// Songs themselves are never uploaded; each device plays its own copy, matched by title and artist.
//
// Talks to Supabase over plain HTTPS (Auth + REST), no SDK. The same "state" document is used by the
// iPhone app (CloudSync.State): every item carries when it last changed, and on each sync the newer
// side wins per item. Play counts are kept per device and added up.
import { SUPABASE_URL, SUPABASE_KEY, LOOPBACK } from './cloud-config.js';
import { lib, primaryArtist } from './library.js';
import { player } from './player.js';
import { debounce } from './util.js';

const N = () => window.Neutralino;
const K = { sess: 'pulse.account', shadow: 'pulse.cloud.shadow', applied: 'pulse.cloud.applied', alias: 'pulse.cloud.aliases', me: 'pulse.cloud.device', last: 'pulse.cloud.last', pkce: 'pulse.cloud.pkce', off: 'pulse.cloud.off' };
const read = (k, d) => { try { const v = localStorage.getItem(k); return v ? JSON.parse(v) : d; } catch { return d; } };
const write = (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) { console.warn('cloud: storage full?', e); } };

// Settings that stay on this PC (window places, frame, keys handled separately).
const LOCAL_ONLY = new Set(['mini', 'winFrame', 'freesoundKey', 'lastView', 'panel', 'volume', 'muted']);

let appRef = null;
export const cloud = {
  configured: !!(SUPABASE_URL && SUPABASE_KEY),
  get user() { return read(K.sess, null)?.user || null; },
  get enabled() { return !read(K.off, false); },
  set enabled(v) { write(K.off, !v); if (v) cloud.sync(); emit(); },
  status: '', lastSync: read(K.last, null), remoteNow: null, busy: false,
  listeners: new Set(),
  on(f) { this.listeners.add(f); return () => this.listeners.delete(f); },
  device: (() => { let d = read(K.me, null); if (!d) { d = 'win-' + Math.random().toString(36).slice(2, 10); write(K.me, d); } return d; })()
};
const emit = () => cloud.listeners.forEach((f) => { try { f(); } catch {} });

// ---------------- HTTP ----------------
async function http(path, { method = 'GET', body, auth = true, prefer } = {}) {
  if (!cloud.configured) throw new Error('Accounts aren’t set up in this version yet.');
  const headers = { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' };
  if (auth) { const s = await session(); if (!s) throw new Error('Signed out'); headers.Authorization = 'Bearer ' + s.access_token; }
  if (prefer) headers.Prefer = prefer;
  const r = await fetch(SUPABASE_URL.replace(/\/$/, '') + path, { method, headers, body: body == null ? undefined : JSON.stringify(body) });
  const text = await r.text(); let data = null; try { data = text ? JSON.parse(text) : null; } catch { data = text; }
  if (!r.ok) throw new Error(data?.msg || data?.error_description || data?.message || data?.error || `HTTP ${r.status}`);
  return data;
}

// ---------------- Session ----------------
function keep(d) {
  if (!d?.access_token) throw new Error('Sign-in didn’t return a session');
  const s = { access_token: d.access_token, refresh_token: d.refresh_token, expires_at: d.expires_at || Math.floor(Date.now() / 1000) + (d.expires_in || 3600), user: { id: d.user?.id, email: d.user?.email || d.user?.user_metadata?.email || '', provider: d.user?.app_metadata?.provider || '' } };
  write(K.sess, s);
  if (typeof rtSend === 'function' && ws?.readyState === 1) rtSend('access_token', { access_token: s.access_token });
  emit(); return s;
}
let refreshing = null;
async function session() {
  const s = read(K.sess, null); if (!s) return null;
  if (s.expires_at - 60 > Date.now() / 1000) return s;
  refreshing ||= http('/auth/v1/token?grant_type=refresh_token', { method: 'POST', auth: false, body: { refresh_token: s.refresh_token } })
    .then(keep).catch((e) => { if (/invalid|not found|revoked/i.test(e.message)) { localStorage.removeItem(K.sess); emit(); } return null; })
    .finally(() => { refreshing = null; });
  return refreshing;
}

export async function signUpEmail(email, password) {
  const d = await http('/auth/v1/signup', { method: 'POST', auth: false, body: { email, password } });
  if (d?.access_token) { keep(d); cloud.sync(); return 'in'; }
  return 'confirm';   // the project asks people to confirm their email first
}
export async function signInEmail(email, password) {
  keep(await http('/auth/v1/token?grant_type=password', { method: 'POST', auth: false, body: { email, password } }));
  cloud.sync();
}
export async function resetPassword(email) { await http('/auth/v1/recover', { method: 'POST', auth: false, body: { email } }); }
export async function signOut() {
  try { await http('/auth/v1/logout', { method: 'POST' }); } catch {}
  for (const k of [K.sess, K.shadow, K.applied, K.alias, K.last]) localStorage.removeItem(k);
  cloud.remoteNow = null; cloud.lastSync = null; emit();
}

// Google / Apple: PKCE in your normal browser. On Windows a tiny one-time listener on this PC catches the
// redirect; on the web app the page itself is the redirect.
const b64url = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
async function pkce() {
  const verifier = b64url(crypto.getRandomValues(new Uint8Array(48)));
  const challenge = b64url(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)));
  return { verifier, challenge };
}
export async function signInWith(provider) {
  const { verifier, challenge } = await pkce();
  const desktop = !!N()?.os;
  const redirect = desktop ? LOOPBACK : location.origin + location.pathname;
  const url = `${SUPABASE_URL.replace(/\/$/, '')}/auth/v1/authorize?provider=${provider}&redirect_to=${encodeURIComponent(redirect)}&code_challenge=${challenge}&code_challenge_method=s256`;
  if (!desktop) { write(K.pkce, verifier); location.href = url; return; }
  const code = await loopbackCode(url);
  keep(await http('/auth/v1/token?grant_type=pkce', { method: 'POST', auth: false, body: { auth_code: code, code_verifier: verifier } }));
  cloud.sync();
}
export async function finishWebSignIn() {
  const q = new URLSearchParams(location.search); const code = q.get('code'); const verifier = read(K.pkce, null);
  if (!code || !verifier || !cloud.configured) return false;
  localStorage.removeItem(K.pkce);
  history.replaceState(null, '', location.pathname);
  keep(await http('/auth/v1/token?grant_type=pkce', { method: 'POST', auth: false, body: { auth_code: code, code_verifier: verifier } }));
  return true;
}
function loopbackCode(authURL) {
  const port = new URL(LOOPBACK).port;
  const ps = `$l=[System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, ${port}); $l.Start()
[Console]::Out.WriteLine('READY'); [Console]::Out.Flush()
$deadline=(Get-Date).AddMinutes(5)
while ((Get-Date) -lt $deadline) {
  if (-not $l.Pending()) { Start-Sleep -Milliseconds 150; continue }
  $c=$l.AcceptTcpClient(); $s=$c.GetStream(); $r=New-Object System.IO.StreamReader($s); $line=$r.ReadLine()
  while (($x=$r.ReadLine()) -ne '' -and $x -ne $null) {}
  $q = if ($line -match '^GET [^?]*\\?(\\S*) ') { $matches[1] } else { '' }
  $html = "<!doctype html><meta charset=utf-8><title>Da Barre</title><body style='font-family:Segoe UI,sans-serif;background:#111;color:#eee;display:grid;place-items:center;height:90vh;text-align:center'><div><h2>You're signed in to Da Barre</h2><p style='opacity:.7'>You can close this tab and go back to the app.</p></div>"
  $b=[Text.Encoding]::UTF8.GetBytes($html); $h=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK\`r\`nContent-Type: text/html; charset=utf-8\`r\`nContent-Length: $($b.Length)\`r\`nConnection: close\`r\`n\`r\`n")
  $s.Write($h,0,$h.Length); $s.Write($b,0,$b.Length); $c.Close()
  if ($q) { [Console]::Out.WriteLine('Q ' + $q); [Console]::Out.Flush(); break }
}
$l.Stop()`;
  const b64 = btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((c) => c.charCodeAt(0))).buffer)));
  return new Promise(async (resolve, reject) => {
    const proc = await N().os.spawnProcess(`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${b64}`);
    let out = '';
    const h = (e) => {
      if (e.detail.id !== proc.id) return;
      if (e.detail.action === 'stdOut') {
        out += e.detail.data;
        if (/READY/.test(e.detail.data)) N().os.open(authURL);
        const m = /Q (\S+)/.exec(out);
        if (m) { const q = new URLSearchParams(m[1]); q.get('code') ? resolve(q.get('code')) : reject(new Error(q.get('error_description') || q.get('error') || 'Sign-in was cancelled')); }
      }
      if (e.detail.action === 'exit') { N().events.off('spawnedProcess', h); reject(new Error('Sign-in timed out. Try again.')); }
    };
    N().events.on('spawnedProcess', h);
  });
}

// ---------------- Rows ----------------
async function getRows() {
  const s = await session(); if (!s) return {};
  const rows = await http(`/rest/v1/user_data?select=key,value,device,updated_at&user_id=eq.${s.user.id}`);
  return Object.fromEntries((rows || []).map((r) => [r.key, r]));
}
async function putRow(key, value) {
  const s = await session(); if (!s) return;
  await http('/rest/v1/user_data?on_conflict=user_id,key', { method: 'POST', prefer: 'resolution=merge-duplicates,return=minimal', body: [{ user_id: s.user.id, key, value, device: cloud.device, updated_at: new Date().toISOString() }] });
}

// ---------------- State (same shape as the iPhone's CloudSync.State) ----------------
const fold = (s) => String(s || '').normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase();
export const fingerprint = (t) => fold(t.title) + '|' + fold(primaryArtist(t.artist || 'Unknown Artist'));
const enc64 = (obj) => btoa(unescape(encodeURIComponent(JSON.stringify(obj))));
const dec64 = (b) => { try { return JSON.parse(decodeURIComponent(escape(atob(b)))); } catch { return undefined; } };
const emptyState = () => ({ likes: {}, plays: {}, lastPlayed: {}, items: {}, settings: {}, hidden: {}, removed: {} });
const clone = (o) => JSON.parse(JSON.stringify(o));

function indexSongs() {
  const byFP = {}, fpOf = {};
  for (const [id, t] of Object.entries(lib.db.tracks)) { if (t.ext) continue; const fp = fingerprint(t); (byFP[fp] ||= []).push(id); fpOf[id] = fp; }
  return { byFP, fpOf };
}

/** Same playlist/folder made separately on two devices before signing in: give the local one the account's
 *  id, so they're one item from now on (instead of showing up twice). */
function linkByName(remote) {
  const items = Object.entries(remote.items || {}).filter(([, it]) => !it.deleted);
  const depth = (rid) => { let d = 0, p = remote.items[rid]?.parent; while (p && d < 20) { d++; p = remote.items[p]?.parent; } return d; };
  items.sort((a, b) => depth(a[0]) - depth(b[0]));
  let changed = false;
  for (const [rid, it] of items) {
    if (lib.db.nodes[rid]) continue;
    const parent = it.parent || null;
    const siblings = parent ? lib.db.nodes[parent]?.children || [] : lib.db.rootNodes;
    const match = siblings.map((id) => lib.db.nodes[id]).find((n) => n && (n.type === 'folder') === !!it.folder && fold(n.name) === fold(it.name) && !remote.items[n.id]);
    if (match) { rekeyNode(match.id, rid); changed = true; }
  }
  if (changed) lib.save();
}
function rekeyNode(old, id) {
  const db = lib.db, n = db.nodes[old]; if (!n || db.nodes[id]) return;
  n.id = id; db.nodes[id] = n; delete db.nodes[old];
  const list = n.parent ? db.nodes[n.parent]?.children : db.rootNodes;
  if (list) { const i = list.indexOf(old); if (i >= 0) list[i] = id; }
  for (const c of n.children || []) if (db.nodes[c]) db.nodes[c].parent = id;
}

function snapshot(shadow, applied, songs) {
  const now = Date.now() / 1000; const s = clone(shadow); const { byFP, fpOf } = songs; const db = lib.db;
  // likes
  const liked = new Set(Object.keys(db.liked).map((id) => fpOf[id]).filter(Boolean));
  for (const fp of liked) if (shadow.likes[fp]?.on !== true) s.likes[fp] = { on: true, at: now };
  for (const [fp, st] of Object.entries(shadow.likes)) if (st.on && byFP[fp] && !liked.has(fp)) s.likes[fp] = { on: false, at: now };
  // plays (this PC's own count) and last played
  const own = {}; for (const [id, n] of Object.entries(db.plays)) { const fp = fpOf[id]; if (fp) own[fp] = (own[fp] || 0) + n; }
  for (const [fp, n] of Object.entries(own)) { const mine = Math.max(0, n - (applied[fp] || 0)); if (mine > 0) (s.plays[fp] ||= {})[cloud.device] = mine; }
  for (const [id, t] of Object.entries(db.last)) { const fp = fpOf[id]; if (fp) s.lastPlayed[fp] = Math.max(s.lastPlayed[fp] || 0, t / 1000); }
  // hidden songs (on/off, last change wins) and songs deleted for good (kept forever)
  s.hidden ||= {}; s.removed ||= {};
  for (const [fp, h] of Object.entries(db.hidden || {})) if (shadow.hidden?.[fp]?.on !== true) s.hidden[fp] = { on: true, at: Math.max(now, (h.at || 0) / 1000), title: h.title, artist: h.artist };
  for (const [fp, h] of Object.entries(shadow.hidden || {})) if (h.on && !db.hidden?.[fp] && !db.removed?.[fp]) s.hidden[fp] = { ...h, on: false, at: now };
  for (const [fp, r] of Object.entries(db.removed || {})) if (!shadow.removed?.[fp]) s.removed[fp] = { at: (r.at || Date.now()) / 1000, title: r.title, artist: r.artist };
  // playlists and folders
  const seen = new Set();
  const place = (ids, parent) => ids.forEach((lid, i) => {
    const n = db.nodes[lid]; if (!n) return; const rid = lid; seen.add(rid);
    const item = { folder: n.type === 'folder', name: n.name, parent: parent ?? null, index: i, deleted: false, at: now };
    if (n.type === 'playlist') {
      let songsList = (n.tracks || []).map((id) => fpOf[id] || (db.tracks[id] ? fingerprint(db.tracks[id]) : null)).filter(Boolean);
      const old = shadow.items[rid]?.songs;
      if (old) { const projected = old.filter((fp) => byFP[fp]); if (JSON.stringify(projected) === JSON.stringify(songsList)) songsList = old; else songsList = reinsert(old, songsList, byFP); }
      item.songs = songsList; if (n.desc) item.summary = n.desc;
    }
    const prev = shadow.items[rid];
    s.items[rid] = prev && same(prev, item) ? prev : item;
    if (n.type === 'folder') place(n.children || [], rid);
  });
  place(db.rootNodes, null);
  const wasReset = !seen.size && Object.values(shadow.items).filter((x) => !x.deleted).length > 2;
  if (!wasReset) for (const [rid, it] of Object.entries(shadow.items)) if (!it.deleted && !seen.has(rid)) s.items[rid] = { ...it, deleted: true, at: now };
  // settings: this PC's look & sound, plus the Freesound key (shared with the iPhone)
  const mineS = Object.fromEntries(Object.entries(appRef.S).filter(([k]) => !LOCAL_ONLY.has(k)).sort(([a], [b]) => (a < b ? -1 : 1)));
  putSetting(s, shadow, 'win.settings', mineS, now);
  if (appRef.S.freesoundKey) putSetting(s, shadow, 'shared.freesoundKey', appRef.S.freesoundKey, now);
  return s;
}
function putSetting(s, shadow, key, value, now) { const v = enc64(value); if (shadow.settings[key]?.value !== v) s.settings[key] = { value: v, at: now }; }
const same = (a, b) => a.folder === b.folder && a.name === b.name && (a.parent ?? null) === (b.parent ?? null) && a.index === b.index && JSON.stringify(a.songs || null) === JSON.stringify(b.songs || null) && (a.summary || null) === (b.summary || null) && !!a.deleted === !!b.deleted;
function reinsert(old, local, available) {
  const attached = {}; let anchor = '';
  for (const fp of old) { if (available[fp]) anchor = fp; else (attached[anchor] ||= []).push(fp); }
  const out = [...(attached[''] || [])]; const used = new Set(['']);
  for (const fp of local) { out.push(fp); if (attached[fp] && !used.has(fp)) { out.push(...attached[fp]); used.add(fp); } }
  for (const [k, v] of Object.entries(attached)) if (!used.has(k)) out.push(...v);
  return out;
}
function merge(local, remote) {
  const m = clone(local);
  for (const [fp, r] of Object.entries(remote.likes || {})) if ((m.likes[fp]?.at ?? -1) < r.at) m.likes[fp] = r;
  for (const [fp, devs] of Object.entries(remote.plays || {})) for (const [dev, n] of Object.entries(devs)) if (dev !== cloud.device) (m.plays[fp] ||= {})[dev] = Math.max(n, m.plays[fp]?.[dev] || 0);
  for (const [fp, d] of Object.entries(remote.lastPlayed || {})) m.lastPlayed[fp] = Math.max(d, m.lastPlayed[fp] || 0);
  for (const [id, r] of Object.entries(remote.items || {})) if ((m.items[id]?.at ?? -1) < r.at) m.items[id] = r;
  for (const [k, r] of Object.entries(remote.settings || {})) if ((m.settings[k]?.at ?? -1) < r.at) m.settings[k] = r;
  m.hidden ||= {}; m.removed ||= {};
  for (const [fp, r] of Object.entries(remote.hidden || {})) if ((m.hidden[fp]?.at ?? -1) < r.at) m.hidden[fp] = r;
  for (const [fp, r] of Object.entries(remote.removed || {})) if (!m.removed[fp]) m.removed[fp] = r;
  return m;
}
function apply(m, applied, songs, local) {
  const db = lib.db; const { byFP } = songs; let changed = false;
  // likes
  for (const [fp, st] of Object.entries(m.likes)) for (const id of byFP[fp] || []) {
    if (st.on && !db.liked[id]) { db.liked[id] = Math.round(st.at * 1000); changed = true; }
    if (!st.on && db.liked[id]) { delete db.liked[id]; changed = true; }
  }
  // plays from other devices
  const next = {};
  for (const [fp, devs] of Object.entries(m.plays)) if (byFP[fp]) next[fp] = Object.entries(devs).filter(([d]) => d !== cloud.device).reduce((a, [, n]) => a + n, 0);
  for (const [fp, total] of Object.entries(next)) { const id = byFP[fp][0]; const delta = total - (applied[fp] || 0); if (delta) { db.plays[id] = Math.max(0, (db.plays[id] || 0) + delta); changed = true; } }
  Object.assign(applied, next);
  for (const [fp, t] of Object.entries(m.lastPlayed)) { const id = byFP[fp]?.[0]; if (id && (db.last[id] || 0) < t * 1000) { db.last[id] = Math.round(t * 1000); changed = true; } }
  // folders, then playlists, then the order
  const L = (rid) => rid;
  const entries = Object.entries(m.items);
  for (const [rid, it] of entries.filter(([, x]) => x.folder).concat(entries.filter(([, x]) => !x.folder))) {
    const lid = L(rid); const n = db.nodes[lid];
    if (it.deleted) { if (n) { removeNode(lid); changed = true; } continue; }
    const tracks = it.folder ? undefined : (it.songs || []).map((fp) => byFP[fp]?.[0]).filter(Boolean);
    if (!n) { db.nodes[lid] = { id: lid, type: it.folder ? 'folder' : 'playlist', name: it.name, parent: null, children: [], tracks: tracks || [], cover: null, desc: it.summary || '', created: Date.now() }; changed = true; continue; }
    if (n.name !== it.name) { n.name = it.name; changed = true; }
    if (!it.folder && JSON.stringify(n.tracks) !== JSON.stringify(tracks)) { n.tracks = tracks; n.updated = Math.round(it.at * 1000); changed = true; }
    if (!it.folder && (n.desc || '') !== (it.summary || '')) { n.desc = it.summary || ''; changed = true; }
  }
  // tree order from the merged state; anything here the state doesn't know stays at the end
  const live = entries.filter(([, it]) => !it.deleted);
  const known = new Set(live.map(([rid]) => L(rid)));
  const kids = (rparent) => live.filter(([, it]) => (it.parent ?? null) === rparent).sort((a, b) => a[1].index - b[1].index || (a[0] < b[0] ? -1 : 1)).map(([rid]) => L(rid)).filter((id) => db.nodes[id]);
  const order = (list, mine) => [...list, ...mine.filter((id) => !known.has(id) && db.nodes[id])];
  const newRoot = order(kids(null), db.rootNodes);
  if (JSON.stringify(newRoot) !== JSON.stringify(db.rootNodes)) { db.rootNodes = newRoot; changed = true; }
  for (const id of newRoot) if (db.nodes[id]) db.nodes[id].parent = null;
  for (const [rid, it] of live) {
    if (!it.folder) continue; const f = db.nodes[L(rid)]; if (!f) continue;
    const ch = order(kids(rid), f.children || []);
    if (JSON.stringify(ch) !== JSON.stringify(f.children)) { f.children = ch; changed = true; }
    for (const c of ch) if (db.nodes[c]) db.nodes[c].parent = f.id;
  }
  // hidden songs, and songs another device deleted for good (their files go to the Recycle Bin here too)
  let hiddenChanged = false; const toDelete = [];
  for (const [fp, h] of Object.entries(m.hidden || {})) {
    if (h.on && !db.hidden[fp] && !db.removed[fp]) { db.hidden[fp] = { at: Math.round(h.at * 1000), title: h.title, artist: h.artist }; hiddenChanged = true; }
    if (!h.on && db.hidden[fp] && (local.hidden?.[fp]?.at ?? 0) <= h.at) { delete db.hidden[fp]; hiddenChanged = true; }
  }
  for (const [fp, r] of Object.entries(m.removed || {})) {
    if (db.removed[fp]) continue;
    db.removed[fp] = { at: Math.round(r.at * 1000), title: r.title, artist: r.artist, file: '' }; hiddenChanged = true;
    for (const [id, t] of Object.entries(db.tracks).concat(Object.entries(db.parked))) if (lib.fp(t) === fp) toDelete.push(id);
  }
  if (hiddenChanged) {
    applying = true;
    try {
      lib.applyHidden();
      if (toDelete.length) lib.deleteHidden(toDelete).then((n) => n && import('./core.js').then((c) => c.toast(`${n} song${n === 1 ? '' : 's'} you deleted on another device ${n === 1 ? 'was' : 'were'} moved to the Recycle Bin`)));
      else lib.writeRemovedLog();
      lib.emit('hiddenchange');
    } finally { applying = false; }
  }
  // settings
  let settingsChanged = false;
  // Only when another device changed them (the merged value differs from what this PC has now).
  const w = m.settings['win.settings'];
  if (w && w.value !== local.settings['win.settings']?.value) { const v = dec64(w.value); if (v) { Object.assign(appRef.S, v); settingsChanged = true; } }
  const fk = m.settings['shared.freesoundKey'];
  if (fk && fk.value !== local.settings['shared.freesoundKey']?.value) { const v = dec64(fk.value); if (typeof v === 'string' && v !== appRef.S.freesoundKey) { appRef.S.freesoundKey = v; settingsChanged = true; } }
  if (changed) { applying = true; try { lib.save(); lib.emit('nodes'); lib.emit('liked'); } finally { applying = false; } }
  if (settingsChanged) { appRef.saveS(); appRef.onSyncedSettings?.(); }
  return changed || settingsChanged || hiddenChanged;
}
let applying = false;
function removeNode(id) {
  const n = lib.db.nodes[id]; if (!n) return;
  for (const c of [...(n.children || [])]) removeNode(c);
  const list = n.parent ? lib.db.nodes[n.parent]?.children : lib.db.rootNodes;
  if (list) { const i = list.indexOf(id); if (i >= 0) list.splice(i, 1); }
  delete lib.db.nodes[id];
}

// ---------------- Sync ----------------
let running = null;
cloud.sync = async function sync() {
  if (running) return running;
  if (!cloud.configured || !cloud.user || !cloud.enabled) return;
  if (!Object.keys(lib.db.tracks).length && !lib.db.rootNodes.length) return;   // library not loaded yet
  running = (async () => {
    cloud.busy = true;
    try {
      const rows = await getRows();
      const remote = Object.assign(emptyState(), rows.state?.value || {});
      cloud.remoteNow = rows.nowplaying?.value && rows.nowplaying.device !== cloud.device ? rows.nowplaying.value : null;
      const shadow = Object.assign(emptyState(), read(K.shadow, {})); const applied = read(K.applied, {});
      const songs = indexSongs();
      linkByName(remote);
      const local = snapshot(shadow, applied, songs);
      const merged = merge(local, remote);
      apply(merged, applied, songs, local);
      write(K.shadow, merged); write(K.applied, applied);
      if (JSON.stringify(merged) !== JSON.stringify(remote)) await putRow('state', merged);
      cloud.lastSync = Date.now(); write(K.last, cloud.lastSync); cloud.status = '';
    } catch (e) { cloud.status = e.message || String(e); console.warn('cloud sync', e); }
    finally { cloud.busy = false; running = null; emit(); }
  })();
  return running;
};
const syncSoon = debounce(() => cloud.sync(), 4000);

// ---------------- Now playing ----------------
let lastNP = 0;
async function publishNow(force) {
  if (!cloud.user || !cloud.enabled || !player.track) return;
  if (!force && Date.now() - lastNP < 25000) return;
  lastNP = Date.now();
  const t = player.track;
  try { await putRow('nowplaying', npState()); } catch {}
}
/** "Playing on your iPhone" → carry on here from the same spot. */
export function continueHere() {
  const r = cloud.remoteNow; if (!r) return false;
  const by = indexSongs().byFP; const ids = [r.fp, ...(r.next || [])].map((fp) => by[fp]?.[0]).filter(Boolean);
  if (!ids.length || ids[0] !== by[r.fp]?.[0]) return false;
  const pos = r.position + (r.playing ? Math.max(0, Date.now() / 1000 - r.at) : 0);
  // the rest of what was coming up there plays after it here
  if (remote.target) { remote.target = null; emitRemote(); }
  (local.playList || player.playList.bind(player))(ids, 0, { type: 'remote', label: r.source || 'Continued' }, { startAt: Math.min(pos, Math.max(0, (r.duration || 0) - 2)), shuffle: false });
  cloud.remoteNow = null; emit(); return true;
}
export const canContinue = () => !!(cloud.remoteNow && Date.now() / 1000 - cloud.remoteNow.at < 6 * 3600 && indexSongs().byFP[cloud.remoteNow.fp]);

export function initCloud(app) {
  appRef = app;
  if (!cloud.configured) return;
  finishWebSignIn().then((ok) => ok && cloud.sync()).catch((e) => { cloud.status = e.message; emit(); });
  setTimeout(() => cloud.sync(), 2500);
  setInterval(() => cloud.sync(), 60000);
  window.addEventListener('focus', () => cloud.sync());
  lib.on((what) => { if (!applying && (what === 'nodes' || what === 'liked' || what === 'hiddenchange')) syncSoon(); });
  player.on((e) => { if (e === 'track' || e === 'state') { publishNow(true); announce(); } else if (e === 'time') { publishNow(false); announce(false); } if (e === 'played') syncSoon(); });
  wrapPlayer();
  rtConnect();
  cloud.on(() => { if (cloud.user && !ws) rtConnect(); if (!cloud.user && ws) rtClose(); });
  window.addEventListener('beforeunload', () => bcast('bye', { device: cloud.device }));
}

// ---------------- Remote control (your devices, live) ----------------
// A private realtime channel per account (Supabase Realtime, broadcast). Each device announces what it's playing;
// any device can control another: play/pause, next, previous, seek, or start a list there.
export const remote = { devices: new Map(), target: null, connected: false };
const remoteListeners = new Set();
export const onRemote = (f) => { remoteListeners.add(f); return () => remoteListeners.delete(f); };
const emitRemote = () => remoteListeners.forEach((f) => { try { f(); } catch {} });
const REMOTE_OFF = 'pulse.remote.off';
export const remoteEnabled = () => !read(REMOTE_OFF, false);
export function setRemoteEnabled(v) { write(REMOTE_OFF, !v); if (v) rtConnect(); else rtClose(); emitRemote(); }

let ws = null, wsRef = 0, topic = '', hb = null, joinRef = '', retry = null;
function rtSend(event, payload, t = topic) { if (ws?.readyState === 1) ws.send(JSON.stringify({ topic: t, event, payload, ref: String(++wsRef) })); }
function bcast(event, payload) { if (remote.connected) rtSend('broadcast', { type: 'broadcast', event, payload }); }
function rtClose() { clearInterval(hb); try { ws?.close(); } catch {} ws = null; remote.connected = false; remote.devices.clear(); remote.target = null; }
async function rtConnect() {
  if (ws || !cloud.configured || !cloud.user || !cloud.enabled || !remoteEnabled()) return;
  const s = await session(); if (!s) return;
  topic = 'realtime:user:' + s.user.id;
  try { ws = new WebSocket(SUPABASE_URL.replace(/^http/, 'ws').replace(/\/$/, '') + `/realtime/v1/websocket?apikey=${encodeURIComponent(SUPABASE_KEY)}&vsn=1.0.0`); } catch { ws = null; return; }
  ws.onopen = () => {
    joinRef = String(++wsRef);
    ws.send(JSON.stringify({ topic, event: 'phx_join', ref: joinRef, payload: { config: { broadcast: { self: false, ack: false }, presence: { key: '' }, postgres_changes: [], private: true }, access_token: s.access_token } }));
    hb = setInterval(() => rtSend('heartbeat', {}, 'phoenix'), 25000);
  };
  ws.onmessage = (e) => {
    let m; try { m = JSON.parse(e.data); } catch { return; }
    if (m.event === 'phx_reply' && m.ref === joinRef) {
      remote.connected = m.payload?.status === 'ok';
      if (remote.connected) { announce(); bcast('hello', { device: cloud.device }); }
      else console.warn('realtime join', m.payload);
      emitRemote();
    }
    if (m.event === 'broadcast') onBroadcast(m.payload?.event, m.payload?.payload || {});
  };
  ws.onclose = () => { clearInterval(hb); ws = null; remote.connected = false; emitRemote(); clearTimeout(retry); retry = setTimeout(rtConnect, 5000); };
  ws.onerror = () => {};
}
export function npState() {
  const t = player.track;
  const next = player.track ? [...player.upNext, ...player.upcomingContext(150).map((x) => x.id)].map((id) => lib.track(id)).filter(Boolean).slice(0, 150).map(fingerprint) : [];
  return { device: cloud.device, deviceName: 'Windows PC', kind: 'windows', fp: t ? fingerprint(t) : null, title: t?.title || '', artist: t?.artist || '', playing: !!player.playing, position: player.time || 0, duration: player.duration || 0, at: Date.now() / 1000, next, source: player.source?.label || '' };
}
let lastAnnounce = 0;
function announce(force = true) { if (!remote.connected) return; if (!force && Date.now() - lastAnnounce < 15000) return; lastAnnounce = Date.now(); bcast('state', npState()); }
function onBroadcast(event, p) {
  if (event === 'hello') { announce(); return; }
  if (event === 'state' && p.device && p.device !== cloud.device) { remote.devices.set(p.device, { ...p, seen: Date.now() }); emitRemote(); return; }
  if (event === 'bye') { remote.devices.delete(p.device); if (remote.target === p.device) remote.target = null; emitRemote(); return; }
  if (event === 'cmd' && p.to === cloud.device) runCommand(p);
}
function runCommand(p) {
  const L = local;
  switch (p.action) {
    case 'toggle': L.toggle(); break;
    case 'play': L.play(); break;
    case 'pause': L.pause(); break;
    case 'next': L.next(); break;
    case 'prev': L.prev(); break;
    case 'seek': L.seek(+p.value || 0); break;
    case 'playList': {
      const by = indexSongs().byFP; const ids = (p.fps || []).map((fp) => by[fp]?.[0]).filter(Boolean);
      if (ids.length) L.playList(ids, Math.max(0, Math.min(ids.length - 1, p.index || 0)), { type: 'remote', label: p.label || 'From your other device' }, { startAt: p.position || 0, shuffle: false });
      break;
    }
  }
  setTimeout(() => announce(), 400);
}
/** Control another device from this one (null = back to this PC). */
export function controlDevice(id) {
  remote.target = id && remote.devices.has(id) ? id : null;
  if (remote.target && player.playing) local.pause();
  emitRemote();
}
export function sendCommand(action, extra = {}) { if (!remote.target) return false; bcast('cmd', { to: remote.target, from: cloud.device, action, ...extra }); return true; }
/** Move what's playing here to another device (same queue, same spot), or bring theirs here. */
export function transferTo(id) {
  const st = npState(); if (!st.fp) return false;
  remote.target = id; local.pause();
  bcast('cmd', { to: id, from: cloud.device, action: 'playList', fps: [st.fp, ...st.next], index: 0, position: st.position, label: st.source || 'From Windows' });
  emitRemote(); return true;
}
export function bringHere(id) {
  const d = remote.devices.get(id); if (!d?.fp) return false;
  const by = indexSongs().byFP; const ids = [d.fp, ...(d.next || [])].map((fp) => by[fp]?.[0]).filter(Boolean);
  if (!ids.length) return false;
  if (d.playing) bcast('cmd', { to: id, from: cloud.device, action: 'pause' });
  remote.target = null;
  const pos = d.position + (d.playing ? Math.max(0, Date.now() / 1000 - d.at) : 0);
  local.playList(ids, 0, { type: 'remote', label: d.source || 'From ' + (d.deviceName || 'your device') }, { startAt: pos, shuffle: false });
  emitRemote(); return true;
}
// Local player controls; while you're controlling another device, the play/pause/next/previous/seek controls go there.
const local = {};
function wrapPlayer() {
  for (const k of ['toggle', 'play', 'pause', 'next', 'prev', 'seek', 'playList']) local[k] = player[k].bind(player);
  player.toggle = (...a) => (remote.target ? sendCommand('toggle') : local.toggle(...a));
  player.next = (manual = true) => (remote.target && manual !== false ? sendCommand('next') : local.next(manual));
  player.prev = (...a) => (remote.target ? sendCommand('prev') : local.prev(...a));
  player.seek = (t) => (remote.target ? sendCommand('seek', { value: t }) : local.seek(t));
  player.play = (...a) => (remote.target ? sendCommand('play') : local.play(...a));
  player.pause = (...a) => (remote.target ? sendCommand('pause') : local.pause(...a));
  player.playList = (ids, idx = 0, source = null, opts = {}) => {
    if (!remote.target) return local.playList(ids, idx, source, opts);
    const list = ids.filter((i) => lib.track(i)); const fps = list.map((i) => fingerprint(lib.track(i)));
    let start = idx; if (opts.shuffle) { for (let i = fps.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [fps[i], fps[j]] = [fps[j], fps[i]]; } start = 0; }
    sendCommand('playList', { fps: fps.slice(Math.max(0, start), start + 300), index: 0, label: source?.label || '' });
  };
}
// A device that hasn't spoken for 90 s is gone.
setInterval(() => { let ch = false; for (const [k, d] of remote.devices) if (Date.now() - d.seen > 90000) { remote.devices.delete(k); ch = true; if (remote.target === k) remote.target = null; } if (ch) emitRemote(); }, 15000);
