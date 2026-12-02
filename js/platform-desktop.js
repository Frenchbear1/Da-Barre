// Windows desktop adapter (Neutralinojs). Reads music straight from your folders,
// streams via the built-in local server (with HTTP range support) and caches covers as files.
import { isAudio } from './tags.js';
import { hashStr, cachedReader, debounce } from './util.js';

const N = () => window.Neutralino;
const IMG_NAMES = ['cover', 'folder', 'front', 'album', 'albumart', 'albumartsmall'];

let _db;
const idb = () => (_db ||= new Promise((res, rej) => { const r = indexedDB.open('pulse-covers', 1); r.onupgradeneeded = () => r.result.createObjectStore('c'); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error); }));
const idbOp = async (mode, fn) => { const d = await idb(); return new Promise((res, rej) => { const t = d.transaction('c', mode); const q = fn(t.objectStore('c')); t.oncomplete = () => res(q?.result); t.onerror = () => rej(t.error); }); };
const idbPut = (k, v) => idbOp('readwrite', (s) => s.put(v, k));
const idbGet = (k) => idbOp('readonly', (s) => s.get(k));
const idbDel = (k) => idbOp('readwrite', (s) => s.delete(k));
const idbAllKeys = () => idbOp('readonly', (s) => s.getAllKeys());
// videos saved from a link when no video folder is set up live in their own small database
let _vdb;
const vdb = () => (_vdb ||= new Promise((res, rej) => { const r = indexedDB.open('pulse-videos', 1); r.onupgradeneeded = () => r.result.createObjectStore('v'); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error); }));
const vOp = async (mode, fn) => { const d = await vdb(); return new Promise((res, rej) => { const t = d.transaction('v', mode); const q = fn(t.objectStore('v')); t.oncomplete = () => res(q?.result); t.onerror = () => rej(t.error); t.onabort = () => rej(t.error); }); };
const VIDEO_RE = /\.(mp4|m4v|mov|qt|webm|mkv|avi|wmv|asf|flv|f4v|mpg|mpeg|m2ts|mts|m2t|3gp|3g2|ogv|vob|divx|dv|mxf)$/i, SUB_RE = /\.(vtt|srt)$/i;

export function createDesktopPlatform() {
  let dataDir = '', coverDir = '';
  const watchers = new Map();
  const listeners = new Set();


  // Neutralino's transparent window is a WS_EX_LAYERED window drawn by WebView2's compositor, so Windows hit-tests an
  // (often empty) layered surface: clicks fall through to apps behind and after a resize whole areas stop responding.
  // Swap it for DWM per-pixel transparency (what Tauri does): same look, normal hit-testing, real blur on Windows 11.
  const WINFIX_CS = `using System; using System.Text; using System.Runtime.InteropServices;
public static class PulseWin {
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, uint f);
  [DllImport("dwmapi.dll")] static extern int DwmEnableBlurBehindWindow(IntPtr h, ref BB b);
  [DllImport("dwmapi.dll")] static extern int DwmExtendFrameIntoClientArea(IntPtr h, ref MG m);
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
  [DllImport("gdi32.dll")] static extern IntPtr CreateRectRgn(int a, int b, int c, int d);
  [StructLayout(LayoutKind.Sequential)] struct BB { public uint flags; public bool enable; public IntPtr rgn; public bool trans; }
  [StructLayout(LayoutKind.Sequential)] struct MG { public int l, r, t, b; }
  public static string Fix(uint pid, bool acrylic) {
    string log = "";
    EnumWindows((h, l) => {
      uint wp; GetWindowThreadProcessId(h, out wp); if (wp != pid) return true;
      var sb = new StringBuilder(64); GetClassName(h, sb, 64); if (sb.ToString() != "Neutralinojs_webview") return true;
      int ex = GetWindowLong(h, -20);
      SetWindowLong(h, -20, ex & ~0x80000);              // drop WS_EX_LAYERED: Windows hit-tests every pixel again
      var b = new BB(); b.flags = 3; b.enable = true; b.rgn = CreateRectRgn(0, 0, -1, -1);
      int r1 = DwmEnableBlurBehindWindow(h, ref b);       // keeps per-pixel transparency without a layered window
      int r2 = -1;
      var m = new MG(); m.l = m.r = m.t = m.b = acrylic ? -1 : 0; DwmExtendFrameIntoClientArea(h, ref m);
      int dark = 1; DwmSetWindowAttribute(h, 20, ref dark, 4);
      int bd = acrylic ? 3 : 1; r2 = DwmSetWindowAttribute(h, 38, ref bd, 4);   // 3 = acrylic, 1 = none (can switch at runtime)
      int noBorder = unchecked((int)0xFFFFFFFE); DwmSetWindowAttribute(h, 34, ref noBorder, 4);   // no Windows 11 outline
      int corner = acrylic ? 2 : 1; DwmSetWindowAttribute(h, 33, ref corner, 4);                   // round (with blur) / leave our own rounded corners alone
      SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, 0x27);
      log += "hwnd ex=" + ex.ToString("X") + " blur=" + r1 + " acrylic=" + r2 + ";";
      return true;
    }, IntPtr.Zero);
    return log == "" ? "no window" : log;
  }
  // Long-lived guard: re-applies the fix if the window ever becomes layered again, and takes "blur 1/0" commands on stdin.
  [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
  static volatile int want = 0; static volatile bool quit = false;
  public static void Watch(uint pid) {
    var reader = new System.Threading.Thread(() => { string l; while ((l = Console.In.ReadLine()) != null) { l = l.Trim(); if (l == "blur 1") want = 1; else if (l == "blur 0") want = 0; else if (l == "exit") break; } quit = true; });
    reader.IsBackground = true; reader.Start();
    Console.WriteLine(Fix(pid, false)); int applied = 0;
    while (!quit) {
      System.Threading.Thread.Sleep(400);
      try { System.Diagnostics.Process.GetProcessById((int)pid); } catch { return; }
      bool layered = false;
      EnumWindows((h, l) => { uint wp; GetWindowThreadProcessId(h, out wp); if (wp != pid) return true; var sb = new StringBuilder(64); GetClassName(h, sb, 64); if (sb.ToString() == "Neutralinojs_webview" && (GetWindowLong(h, -20) & 0x80000) != 0) layered = true; return true; }, IntPtr.Zero);
      if (layered || applied != want) { applied = want; Console.WriteLine((layered ? "re-fixed " : "") + Fix(pid, want == 1)); }
    }
  }
}`;
  let guard = null;
  const psCmd = (body) => {
    const dll = (dataDir + '/pulsewin6.dll').replace(/\//g, '\\');
    const ps = `$ErrorActionPreference='Stop'; $d='${dll}'; if (Test-Path $d) { Add-Type -Path $d } else { Add-Type -TypeDefinition @'\n${WINFIX_CS}\n'@ -OutputAssembly $d; Add-Type -Path $d }; ${body}`;
    return `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((c) => c.charCodeAt(0))).buffer)))}`;
  };
  async function fixFrame(acrylic) {
    try {
      if (!guard) {
        guard = await N().os.spawnProcess(psCmd(`[PulseWin]::Watch(${window.NL_PID})`));
        if (!fixFrame.wired) fixFrame.wired = true, N().events.on('spawnedProcess', (e) => { if (e.detail.id !== guard?.id) return; if (e.detail.action === 'stdOut') { p.frameFix = String(e.detail.data).trim().split('\n').pop(); console.log('[pulse] window:', p.frameFix); } if (e.detail.action === 'stdErr') p.frameFix = 'error: ' + String(e.detail.data).slice(0, 200); if (e.detail.action === 'exit') guard = null; });
      }
      await N().os.updateSpawnedProcess(guard.id, 'stdIn', acrylic ? 'blur 1\n' : 'blur 0\n');
    } catch (e) {
      // fall back to a one-shot fix
      try { const r = await N().os.execCommand(psCmd(`[PulseWin]::Fix(${window.NL_PID}, $${acrylic ? 'true' : 'false'})`)); p.frameFix = (r.stdOut || r.stdErr || '').trim().slice(0, 300); } catch (e2) { p.frameFix = 'failed: ' + (e2.message || e2); }
    }
  }

  // The app was renamed (Pulse -> Da Barre). If its data ended up under a new folder, bring the old library over.
  async function adoptOldData() {
    const fs = N().filesystem;
    try { await fs.getStats(dataDir + '/library.json'); return; } catch {}
    const base = String(window.NL_DATAPATH || '').replace(/\\/g, '/').replace(/\/+$/, ''), parent = base.replace(/\/[^/]+$/, '');
    for (const old of [parent + '/Pulse/PulseData', parent + '/app.pulse.player/PulseData', parent + '/Pulse-win_x64/PulseData']) {
      if (!parent || old === dataDir) continue;
      try { await fs.getStats(old + '/library.json'); } catch { continue; }
      for (const e of await fs.readDirectory(old)) { if (e.entry === 'ipc') continue; try { await fs.copy(old + '/' + e.entry, dataDir + '/' + e.entry, { recursive: true, overwrite: false }); } catch (err) { console.warn('adopt', e.entry, err); } }
      console.log('[da barre] brought the library over from', old);
      return;
    }
  }
  // Settings live in the web view's storage, which Windows ties to the program's file name; keep a copy next to the
  // library so a rename (or a fresh web view) never resets them.
  const LOCAL_KEYS = ['pulse.settings', 'pulse.open'];
  async function restoreLocal() {
    try {
      if (localStorage.getItem('pulse.settings')) return;
      const d = JSON.parse(await N().filesystem.readFile(dataDir + '/localstore.json'));
      for (const k of LOCAL_KEYS) if (d[k] != null) localStorage.setItem(k, d[k]);
      p.restoredSettings = true;
    } catch {}
  }
  let mirrorT = 0;
  function mirrorLocal() {
    clearTimeout(mirrorT);
    mirrorT = setTimeout(() => { const d = {}; for (const k of LOCAL_KEYS) { const v = localStorage.getItem(k); if (v != null) d[k] = v; } N().filesystem.writeFile(dataDir + '/localstore.json', JSON.stringify(d)).catch(() => {}); }, 1500);
  }

  const p = {
    kind: 'desktop',
    mirrorLocal,
    canWindow: true,
    get dataDir() { return dataDir; },
    get coverDir() { return coverDir; },
    async init() {
      N().init();
      await new Promise((res) => { if (window.NL_TOKEN) res(); else N().events.on('ready', res); setTimeout(res, 1500); });
      dataDir = (window.NL_DATAPATH || window.NL_PATH) + '/PulseData';
      coverDir = dataDir + '/covers';
      for (const d of [dataDir, coverDir]) { try { await N().filesystem.createDirectory(d); } catch {} }
      await adoptOldData();
      await restoreLocal();
      try { await N().server.mount('/covers', coverDir); } catch (e) { console.warn('mount covers failed', e); }
      try { for (const k of (await idbAllKeys()) || []) if (!String(k).endsWith('_s')) p.idbKeys.add(k); } catch {}
      N().events.on('windowClose', () => p.emit('close'));
      N().events.on('watchFile', debounce(() => p.emit('fschange'), 1500));
      N().events.on('trayMenuItemClicked', (e) => p.emit('tray', e.detail.id));
      // Window frame: Da Barre's own (no title bar; rounded by Windows 11 itself, so the outline and the
      // mini player have no square background corners) or, if picked in Settings, the standard Windows one.
      // Solid window either way (no transparency tricks: those broke clicking in the past).
      let wantNative = false;
      try { wantNative = JSON.parse(localStorage.getItem('pulse.settings') || '{}').winFrame === 'windows'; } catch {}
      p.nativeFrame = wantNative;
      if (wantNative) { try { await N().window.setBorderless(false); } catch {} }
      p.fixFrame = async () => {};
      // Windows 11 rounds borderless windows on request (antialiased, with its own shadow); Windows 10 stays square.
      p.osStyle = async (round) => {
        if (window.NL_OS !== 'Windows') return;
        const ps = `Add-Type -TypeDefinition 'using System;using System.Runtime.InteropServices;public class DbWin{[DllImport("dwmapi.dll")]public static extern int DwmSetWindowAttribute(IntPtr h,int a,ref int v,int s);public static void Set(IntPtr h,int corner){int v=1;DwmSetWindowAttribute(h,20,ref v,4);v=corner;DwmSetWindowAttribute(h,33,ref v,4);v=unchecked((int)0xFFFFFFFE);DwmSetWindowAttribute(h,34,ref v,4);}}'; $h=(Get-Process -Id ${window.NL_PID}).MainWindowHandle; [DbWin]::Set($h,${round ? 2 : 1}); if ([Environment]::OSVersion.Version.Build -ge 22000) { 'ROUND' } else { 'SQUARE' }`;
        try {
          const r = await N().os.execCommand(`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((ch) => ch.charCodeAt(0))).buffer)))}`);
          document.body.classList.toggle('os-round', /ROUND/.test(r.stdOut || ''));
        } catch {}
      };
      if (!wantNative) setTimeout(() => p.osStyle(true), 300);
      // Colour the Windows title bar to match the app background (Windows 11; Windows 10 just gets the dark/light bar).
      let tbLast = '';
      const tbSync = debounce(async () => {
        try {
          const cs = getComputedStyle(document.body); let c = cs.backgroundColor;
          if (!c || /rgba\(.*,\s*0\)|transparent/.test(c)) c = getComputedStyle(document.documentElement).getPropertyValue('--bg').trim() || '#0b0b0f';
          const m = c.match(/\d+/g); let r, g, b;
          if (m && m.length >= 3 && c.startsWith('rgb')) [r, g, b] = m.map(Number); else { const hx = c.replace('#', ''); const f = hx.length === 3 ? hx.replace(/./g, '$&$&') : hx; [r, g, b] = [0, 2, 4].map((i) => parseInt(f.substr(i, 2), 16)); }
          if ([r, g, b].some((x) => !(x >= 0))) return;
          const key = [r, g, b].join(','); if (key === tbLast) return; tbLast = key;
          const dark = (r * 299 + g * 587 + b * 114) / 1000 < 140, cref = (b << 16) | (g << 8) | r, txt = dark ? 0xF0F0F0 : 0x202020;
          const ps = `Add-Type -TypeDefinition 'using System;using System.Runtime.InteropServices;public class DbTb{[DllImport("dwmapi.dll")]public static extern int DwmSetWindowAttribute(IntPtr h,int a,ref int v,int s);public static void Set(IntPtr h,int dk,int cap,int tx){int v=dk;DwmSetWindowAttribute(h,20,ref v,4);v=cap;DwmSetWindowAttribute(h,35,ref v,4);DwmSetWindowAttribute(h,34,ref v,4);v=tx;DwmSetWindowAttribute(h,36,ref v,4);}}'; $h=(Get-Process -Id ${window.NL_PID}).MainWindowHandle; [DbTb]::Set($h,${dark ? 1 : 0},${cref},${txt})`;
          await N().os.execCommand(`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((ch) => ch.charCodeAt(0))).buffer)))}`);
        } catch {}
      }, 400);
      p.syncTitleBar = tbSync;
      setTimeout(tbSync, 600);
      new MutationObserver(tbSync).observe(document.documentElement, { attributes: true, attributeFilter: ['style', 'class', 'data-theme'] });
      new MutationObserver(tbSync).observe(document.body, { attributes: true, attributeFilter: ['style', 'class', 'data-theme'] });
    },
    on(fn) { listeners.add(fn); },
    emit(type, data) { listeners.forEach((f) => f(type, data)); },

    // Missing file = first run (null). A damaged file falls back to the last good copy (library.bak);
    // if that fails too it throws, so the app opens read-only instead of saving an empty library over it.
    async loadDB() {
      const fs = N().filesystem, main = dataDir + '/library.json', bak = dataDir + '/library.bak';
      const exists = async (f) => { try { await fs.getStats(f); return true; } catch { return false; } };
      const read = async (f) => JSON.parse(await fs.readFile(f));
      if (await exists(main)) { try { return await read(main); } catch (e) { console.warn('library.json unreadable, trying backup', e); } }
      if (await exists(bak)) return read(bak);
      if (await exists(main)) throw new Error('library.json is damaged');
      return null;
    },
    async saveDB(db) {
      if (window.PULSE_COMPANION) return;
      // write a temp file, keep the previous library as library.bak, then swap the new one in
      const fs = N().filesystem, main = dataDir + '/library.json', bak = dataDir + '/library.bak', tmp = dataDir + '/library.' + Date.now().toString(36) + '.tmp';
      await fs.writeFile(tmp, JSON.stringify(db));
      try { await fs.remove(bak); } catch {}
      try { await fs.move(main, bak); } catch {}
      try { await fs.move(tmp, main); }
      catch (e) { try { await fs.copy(bak, main); } catch {} try { await fs.remove(tmp); } catch {} throw e; }
    },

    // ---- roots ----
    async pickRoot() {
      const path = await N().os.showFolderDialog('Choose a music folder', { defaultPath: await N().os.getPath('music').catch(() => '') });
      return path ? { id: hashStr(path), path: path.replace(/\\/g, '/'), name: path.split(/[\\/]/).filter(Boolean).pop() } : null;
    },
    roots: new Map(),
    async mountRoot(root) {
      p.roots.set(root.id, root);
      try { await N().server.unmount('/m_' + root.id); } catch {}
      await N().server.mount('/m_' + root.id, root.path);
    },
    async watchRoot(root) {
      if (watchers.has(root.id)) return;
      try { watchers.set(root.id, await N().filesystem.createWatcher(root.path)); } catch {}
    },
    async unwatchRoot(root) { const w = watchers.get(root.id); if (w != null) { try { await N().filesystem.removeWatcher(w); } catch {} watchers.delete(root.id); } },

    // List audio files under a root. Returns [{id, rel, name, dirs:[], lrc, folderArt}]
    async listRoot(root) {
      await p.mountRoot(root);
      const entries = await N().filesystem.readDirectory(root.path, { recursive: true });
      const base = root.path.replace(/\/+$/, '') + '/';
      const art = new Map(), lrc = new Set(), files = [];
      for (const e of entries) {
        if (e.type !== 'FILE') continue;
        const full = e.path.replace(/\\/g, '/');
        const rel = full.startsWith(base) ? full.slice(base.length) : e.entry;
        const lower = e.entry.toLowerCase();
        const dir = rel.includes('/') ? rel.slice(0, rel.lastIndexOf('/')) : '';
        if (/\.(jpe?g|png|webp)$/.test(lower)) {
          const nm = lower.replace(/\.[^.]+$/, '');
          const prev = art.get(dir);
          const rank = IMG_NAMES.indexOf(nm) >= 0 ? IMG_NAMES.indexOf(nm) : 50;
          if (!prev || rank < prev.rank) art.set(dir, { rel, rank });
        } else if (lower.endsWith('.lrc')) lrc.add(rel.toLowerCase());
        else if (isAudio(e.entry)) files.push({ rel, name: e.entry, dir });
      }
      return files.map((f) => {
        const l = f.rel.replace(/\.[^.]+$/, '.lrc');
        return { id: hashStr(root.id + '|' + f.rel), root: root.id, rel: f.rel, name: f.name, dirs: f.dir ? f.dir.split('/') : [], lrc: lrc.has(l.toLowerCase()) ? l : null, folderArt: art.get(f.dir)?.rel || null };
      });
    },
    async stat(t) { const root = p.roots.get(t.root); if (!root) throw new Error('root not mounted'); const st = await N().filesystem.getStats(root.path + '/' + t.rel); return { size: st.size, mtime: st.modifiedAt }; },
    trackURL(t) { return location.origin + '/m_' + t.root + '/' + t.rel.split('/').map(encodeURIComponent).join('/'); },
    audioURL(t) { return Promise.resolve(t.url || p.trackURL(t)); },
    releaseAudio() {},
    async reader(t) {
      try { return await p.httpReader(t); }
      catch (e) {
        console.warn('http reader failed, using native read', e);
        const root = p.roots?.get(t.root); if (!root) throw e;
        const path = root.path + '/' + t.rel; const st = await N().filesystem.getStats(path);
        return cachedReader(st.size, (pos, len) => N().filesystem.readBinaryFile(path, { pos, size: len }));
      }
    },
    async httpReader(t) {
      const url = p.trackURL(t);
      const first = await fetch(url, { headers: { Range: 'bytes=0-65535' } });
      const cr = first.headers.get('Content-Range');
      const size = cr ? +cr.split('/')[1] : +(first.headers.get('Content-Length') || 0);
      if (!first.ok) throw new Error('HTTP ' + first.status);
      const firstBuf = await first.arrayBuffer();
      if (first.status === 200 && firstBuf.byteLength > 65536 && size === firstBuf.byteLength) { // server ignored Range: use the whole file
        return cachedReader(size, async (pos, len) => firstBuf.slice(pos, pos + len));
      }
      const raw = async (pos, len) => {
        if (pos === 0 && len <= firstBuf.byteLength) return firstBuf.slice(0, len);
        const r = await fetch(url, { headers: { Range: `bytes=${pos}-${pos + len - 1}` } });
        const buf = await r.arrayBuffer();
        if (r.status === 200 && buf.byteLength !== len) return buf.slice(pos, pos + len); // Range ignored
        return buf;
      };
      return cachedReader(size, raw);
    },
    async readFolderArt(t) {
      const url = location.origin + '/m_' + t.root + '/' + t.folderArt.split('/').map(encodeURIComponent).join('/');
      const r = await fetch(url); const b = new Uint8Array(await r.arrayBuffer());
      return { data: b, mime: r.headers.get('Content-Type') || 'image/jpeg' };
    },
    async readLrc(t) {
      if (!t.lrc) return null;
      const r = await fetch(location.origin + '/m_' + t.root + '/' + t.lrc.split('/').map(encodeURIComponent).join('/'));
      return r.ok ? r.text() : null;
    },
    async deleteTrackFile(t, root) {
      await N().os.trashItem?.(root.path + '/' + t.rel).catch(async () => { await N().filesystem.remove(root.path + '/' + t.rel); });
    },
    revealTrack(t, root) { N().os.execCommand(`explorer.exe /select,"${(root.path + '/' + t.rel).replace(/\//g, '\\')}"`, { background: true }); },

    // ---- covers ----
    // Covers are cached as files (served by the local server). If that ever fails,
    // they go into the app's IndexedDB instead, so art always shows.
    idbKeys: new Set(),
    async hasCover(key) { try { await N().filesystem.getStats(coverDir + '/' + key + '.jpg'); return true; } catch { return p.idbKeys.has(key); } },
    async saveCover(key, big, small) {
      try {
        await N().filesystem.writeBinaryFile(coverDir + '/' + key + '.jpg', await big.arrayBuffer());
        await N().filesystem.writeBinaryFile(coverDir + '/' + key + '_s.jpg', await small.arrayBuffer());
        const chk = await fetch(location.origin + '/covers/' + key + '_s.jpg', { method: 'GET' }); if (!chk.ok) throw new Error('cover not served (' + chk.status + ')');
        return 'file';
      } catch (e) {
        console.warn('cover file write failed, using IndexedDB', e);
        await idbPut(key, big); await idbPut(key + '_s', small); p.idbKeys.add(key);
        return 'idb';
      }
    },
    async deleteCover(key) { for (const s of ['.jpg', '_s.jpg']) { try { await N().filesystem.remove(coverDir + '/' + key + s); } catch {} } try { await idbDel(key); await idbDel(key + '_s'); } catch {} p.idbKeys.delete(key); },
    blobURLs: new Map(),
    coverURL(key, small) {
      if (!key) return Promise.resolve(null);
      if (/^(https?|data|blob):/.test(key)) return Promise.resolve(key);
      if (p.idbKeys.has(key)) { const k = key + (small ? '_s' : ''); if (!p.blobURLs.has(k)) p.blobURLs.set(k, idbGet(k).then((b) => (b ? URL.createObjectURL(b) : null))); return p.blobURLs.get(k); }
      return Promise.resolve(location.origin + '/covers/' + key + (small ? '_s' : '') + '.jpg');
    },
    coverURLSync(key, small) { if (/^(https?|data|blob):/.test(key || '')) return key; return key && !p.idbKeys.has(key) ? location.origin + '/covers/' + key + (small ? '_s' : '') + '.jpg' : null; },

    // ---- window ----
    win: {
      minimize: () => N().window.minimize(),
      // Maximize = true fullscreen (fills the whole monitor, exact pixels, restores the old size/position).
      // Uses SetWindowPos instead of SW_MAXIMIZE, which misroutes clicks on borderless transparent windows.
      _max: false,
      async toggleMax() { return p.win._max ? p.win.restore() : p.win.maximize(); },
      // Fill the monitor with a plain resize + move (the same path as dragging the edges), not Neutralino's
      // setFullScreen: that swaps window styles and can leave Windows hit-testing the old, smaller rectangle.
      _saved: null,
      async maximize() {
        if (p.nativeFrame) { await N().window.maximize(); p.win._max = true; p.emit('maxchange', true); return; }
        // Frameless: fill the work area (above the taskbar) ourselves; Windows' maximize would cover the taskbar.
        if (p.win._max) return;
        try { p.win._saved = { pos: await N().window.getPosition(), size: { width: outerWidth, height: outerHeight } }; } catch {}
        const sc = screen, dpr = devicePixelRatio || 1;
        await p.win.setSize(sc.availWidth, sc.availHeight);
        await N().window.move(Math.round((sc.availLeft || 0) * dpr), Math.round((sc.availTop || 0) * dpr));
        p.win._max = true; p.emit('maxchange', true); p.osStyle?.(false);
      },
      async restore() {
        if (p.nativeFrame) { await N().window.unmaximize(); p.win._max = false; p.emit('maxchange', false); return; }
        if (!p.win._max) return; const s0 = p.win._saved; p.win._max = false;
        if (s0) { await p.win.setSize(s0.size.width, s0.size.height); await N().window.move(s0.pos.x, s0.pos.y); }
        p.emit('maxchange', false); p.osStyle?.(true);
      },
      close: () => p.emit('close'),
      exit: () => N().app.exit(),
      // Sizes in CSS (logical) pixels everywhere. Neutralino reports physical pixels and, depending on settings,
      // sets either — so read the size from the page and calibrate setSize once against what actually happens.
      _k: null, _min: null,
      async setSize(w, h) {
        w = Math.round(w); h = Math.round(h);
        const k = p.win._k ?? 1, mn = p.win._min || [720, 480];
        // the minimum is part of every resize: the config's 720×480 would otherwise stop the mini player shrinking
        const lim = (kk) => ({ minWidth: Math.round(mn[0] * kk), minHeight: Math.round(mn[1] * kk) });
        await N().window.setSize({ width: Math.round(w * k), height: Math.round(h * k), ...lim(k), resizable: true });
        if (p.win._k == null && (devicePixelRatio || 1) !== 1) {
          await new Promise((r) => setTimeout(r, 60));
          // if the window came out ~dpr times too small, setSize takes physical pixels on this machine
          const ratio = w / Math.max(1, outerWidth);
          p.win._k = Math.abs(ratio - devicePixelRatio) < 0.2 ? devicePixelRatio : 1;
          if (p.win._k !== 1) await N().window.setSize({ width: Math.round(w * p.win._k), height: Math.round(h * p.win._k), ...lim(p.win._k), resizable: true });
        }
      },
      getSize: async () => ({ width: outerWidth, height: outerHeight }),
      getPos: () => N().window.getPosition(),
      move: (x, y) => N().window.move(Math.round(x), Math.round(y)),
      // Drag the window ourselves (pointer capture + move) instead of handing the mouse to Windows' move loop,
      // which can leave the page thinking the button is still held — the source of a "dead" title bar.
      dragFrom(e, onEnd) {
        const el = e.currentTarget?.setPointerCapture ? e.currentTarget : e.target; const dpr = devicePixelRatio || 1; const sx = e.screenX, sy = e.screenY;
        let base = null, moved = false, busy = false, want = null;
        N().window.getPosition().then((b) => { base = b; if (want) step(); }).catch(() => {});
        try { el.setPointerCapture(e.pointerId); } catch {}
        const step = async () => { if (busy || !base) return; busy = true; while (want) { const [dx, dy] = want; want = null; try { await N().window.move(Math.round(base.x + dx * dpr), Math.round(base.y + dy * dpr)); } catch {} } busy = false; };
        const mv = (ev) => { const dx = ev.screenX - sx, dy = ev.screenY - sy; if (!moved && Math.abs(dx) + Math.abs(dy) < 4) return; moved = true; want = [dx, dy]; step(); };
        const up = () => { el.removeEventListener('pointermove', mv); el.removeEventListener('pointerup', up); el.removeEventListener('pointercancel', up); try { el.releasePointerCapture(e.pointerId); } catch {} const wait = () => (busy || want ? setTimeout(wait, 16) : onEnd?.(moved)); wait(); };
        el.addEventListener('pointermove', mv); el.addEventListener('pointerup', up); el.addEventListener('pointercancel', up);
      },
      onTop: (v) => N().window.setAlwaysOnTop(!!v),
      // The mini player has no Windows title bar: the frame comes off while it's open and back on after.
      setFrame: async (native) => { try { await N().window.setBorderless(!native); } catch (e) { console.warn('setBorderless', e); } },
      isMax: async () => { if (p.nativeFrame) { try { p.win._max = await N().window.isMaximized(); } catch {} } return p.win._max; },
      unmax: () => p.win.restore(),
      hide: () => N().window.hide(),
      show: async () => { await N().window.show(); await N().window.focus(); if (window.NL_OS === 'Windows') fixFrame(document.body.classList.contains('mini') && !!JSON.parse(localStorage.getItem('pulse.settings') || '{}').mini?.desktopBlur); },
      setTray(items) { return N().os.setTray({ icon: '/resources/icons/tray.png', menuItems: items }).catch(() => {}); },
      notify: (title, body) => N().os.showNotification(title, body).catch(() => {}),
      openURL: (u) => N().os.open(u)
    },
    // Recent Exportify downloads (CSV / ZIP) in the user's Downloads folder
    async findExports(sinceMs = 1000 * 60 * 60 * 24 * 3) {
      let dir; try { dir = (await N().os.getPath('downloads')).replace(/\\/g, '/'); } catch { return []; }
      let entries = []; try { entries = await N().filesystem.readDirectory(dir); } catch { return []; }
      const out = [];
      for (const e of entries) {
        if (e.type !== 'FILE' || !/\.(csv|zip)$/i.test(e.entry)) continue;
        const path = e.path.replace(/\\/g, '/');
        try {
          const st = await N().filesystem.getStats(path);
          if (Date.now() - st.modifiedAt > sinceMs || st.size > 200 * 1024 * 1024) continue;
          out.push({ name: e.entry, path, size: st.size, mtime: st.modifiedAt });
        } catch {}
      }
      return out.sort((a, b) => b.mtime - a.mtime).slice(0, 12);
    },
    async readFileBytes(path) { return new Uint8Array(await N().filesystem.readBinaryFile(path)); },
    // Crate (the Spotify browser extension) writes %APPDATA%\Crate\dabarre.json after every run
    async crateLink() {
      try {
        const appdata = (await N().os.getEnv('APPDATA')).replace(/\\/g, '/');
        const link = JSON.parse(await N().filesystem.readFile(appdata + '/Crate/dabarre.json'));
        try { const st = await N().filesystem.getStats(link.zip); link.zipSize = st.size; link.mtime = st.modifiedAt; } catch { link.zip = null; }
        return link;
      } catch { return null; }
    },
    openURL(u) { return N().os.open(u); },
    async storageInfo() { return null; },
    async writeClipboard(t) { try { await N().clipboard.writeText(t); return true; } catch { return false; } },

    // ---- videos (own folders, never touched on disk except "save from link" into a folder you picked) ----
    // List video files under a video root (mounted like music roots). Subtitles next to a file (name.vtt, name.srt, name.en.srt) are linked.
    async listVideoRoot(root) {
      await p.mountRoot(root);
      const entries = await N().filesystem.readDirectory(root.path, { recursive: true });
      const base = root.path.replace(/\/+$/, '') + '/';
      const subs = new Map(), files = [];
      for (const e of entries) {
        if (e.type !== 'FILE') continue;
        const full = e.path.replace(/\\/g, '/');
        const rel = full.startsWith(base) ? full.slice(base.length) : e.entry;
        const dir = rel.includes('/') ? rel.slice(0, rel.lastIndexOf('/')) : '';
        if (SUB_RE.test(e.entry)) { const stem = rel.replace(SUB_RE, '').toLowerCase(); for (const k of [stem, stem.replace(/\.[a-z]{2,3}(-[a-z]{2})?$/, '')]) { const prev = subs.get(k); if (!prev || (prev.endsWith('.srt') && /\.vtt$/i.test(rel))) subs.set(k, rel); } }
        else if (VIDEO_RE.test(e.entry)) files.push({ rel, name: e.entry, dir });
      }
      return files.map((f) => ({ id: hashStr('v|' + root.id + '|' + f.rel), root: root.id, rel: f.rel, name: f.name, dirs: f.dir ? f.dir.split('/') : [], sub: subs.get(f.rel.replace(/\.[^.]+$/, '').toLowerCase()) || null }));
    },
    videoURL(v, rel = v.rel) { return location.origin + '/m_' + v.root + '/' + rel.split('/').map(encodeURIComponent).join('/'); },
    async readText(v, rel) { const r = await fetch(p.videoURL(v, rel)); if (!r.ok) throw new Error('HTTP ' + r.status); return r.text(); },
    async videoStat(v, root) { try { const st = await N().filesystem.getStats(root.path + '/' + v.rel); return { size: st.size, mtime: st.modifiedAt }; } catch { return null; } },
    async pathExists(path) { try { await N().filesystem.getStats(path); return true; } catch { return false; } },
    // write a download into a folder in pieces (first piece creates the file)
    async writeChunk(path, buf, append) { if (append) await N().filesystem.appendBinaryFile(path, buf); else await N().filesystem.writeBinaryFile(path, buf); },
    async removeFile(path) { try { await N().filesystem.remove(path); } catch {} },
    saveVideoFile(id, blob) { return vOp('readwrite', (s) => s.put(blob, id)); },
    getVideoFile(id) { return vOp('readonly', (s) => s.get(id)); },
    async deleteVideoFile(id) { await vOp('readwrite', (s) => s.delete(id)); try { await vOp('readwrite', (s) => s.delete('sub:' + id)); } catch {} },
    saveVideoSub(id, vtt) { return vOp('readwrite', (s) => s.put(vtt, 'sub:' + id)); },
    async getVideoSub(id) { return (await vOp('readonly', (s) => s.get('sub:' + id))) || null; }
  };
  return p;
}
