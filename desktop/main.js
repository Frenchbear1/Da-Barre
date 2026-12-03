// Da Barre for Windows: an Electron shell around the web app (same approach as Updated PDF Merger).
// A frameless window (frame: false) that Windows itself rounds, shadows, snaps and maximizes; the app draws its
// own title bar, which drags via -webkit-app-region. The app talks to Windows through a small Neutralino-shaped
// bridge (preload.js) so the web code didn't have to change; this file answers those calls.
const { app, BrowserWindow, ipcMain, dialog, shell, Notification, Tray, Menu, clipboard, screen, nativeImage, net } = require('electron');
const path = require('path');
const fs = require('fs');
const fsp = fs.promises;
const http = require('http');
const { exec, spawn } = require('child_process');

const APP_DIR = path.join(__dirname, 'app');                 // the web app (index.html, js, css, icons)
const RES_DIR = app.isPackaged ? process.resourcesPath : __dirname;
const exePath = process.env.PORTABLE_EXECUTABLE_FILE || process.execPath;

// ---------- data folder: keep using the one the old (Neutralino) app wrote, wherever it is ----------
function findDataPath() {
  const roam = app.getPath('appData'), local = process.env.LOCALAPPDATA || path.join(roam, '..', 'Local');
  const named = ['app.pulse.player', 'Da Barre', 'DaBarre', 'Pulse', 'Pulse-win_x64'];
  const cands = [];
  for (const base of [roam, local]) {
    for (const n of named) cands.push(path.join(base, n));
    try { for (const d of fs.readdirSync(base)) cands.push(path.join(base, d)); } catch {}
  }
  let best = null, bestT = 0;
  for (const c of cands) {
    try { const t = fs.statSync(path.join(c, 'PulseData', 'library.json')).mtimeMs; if (t > bestT) { best = c; bestT = t; } } catch {}
  }
  return best || path.join(roam, 'app.pulse.player');
}
const DATA_PATH = findDataPath();
app.setPath('userData', path.join(app.getPath('appData'), 'Da Barre', 'web'));
app.setAppUserModelId('app.pulse.player');

// ---------- one copy at a time; a second launch (a shortcut with --play=...) goes to the running one ----------
if (!app.requestSingleInstanceLock()) { app.quit(); process.exit(0); }
app.on('second-instance', (_e, argv) => {
  const spec = argv.map((a) => /^--play=(.*)$/.exec(a)?.[1]).find(Boolean) || null;
  try {
    const dir = path.join(DATA_PATH, 'PulseData', 'ipc'); fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'remote.json'), JSON.stringify({ at: Date.now(), spec: spec && spec.replace(/^"|"$/g, ''), shuffle: argv.includes('--shuffle') }));
  } catch {}
  if (mainWin) { if (mainWin.isMinimized()) mainWin.restore(); mainWin.show(); mainWin.focus(); }
});

// ---------- local web server: the app, plus your music folders mounted under /m_<id>, covers, video cache ----------
const mounts = new Map();   // '/covers' -> 'C:/...'
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.json': 'application/json; charset=utf-8', '.webmanifest': 'application/manifest+json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif', '.webp': 'image/webp', '.bmp': 'image/bmp', '.ico': 'image/x-icon', '.mp3': 'audio/mpeg', '.m4a': 'audio/mp4', '.aac': 'audio/aac', '.flac': 'audio/flac', '.wav': 'audio/wav', '.ogg': 'audio/ogg', '.oga': 'audio/ogg', '.opus': 'audio/ogg', '.weba': 'audio/webm', '.wma': 'audio/x-ms-wma', '.alac': 'audio/mp4', '.aiff': 'audio/aiff', '.aif': 'audio/aiff', '.mp4': 'video/mp4', '.m4v': 'video/mp4', '.mov': 'video/quicktime', '.webm': 'video/webm', '.mkv': 'video/x-matroska', '.ogv': 'video/ogg', '.vtt': 'text/vtt; charset=utf-8', '.srt': 'text/plain; charset=utf-8', '.lrc': 'text/plain; charset=utf-8', '.txt': 'text/plain; charset=utf-8', '.wasm': 'application/wasm', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf' };
function resolveUrl(urlPath) {
  let p; try { p = decodeURIComponent(urlPath.split('?')[0]); } catch { return null; }
  let best = null;
  for (const [m, dir] of mounts) if ((p === m || p.startsWith(m + '/')) && (!best || m.length > best[0].length)) best = [m, dir];
  const [root, rel] = best ? [best[1], p.slice(best[0].length)] : [APP_DIR, p === '/' ? '/index.html' : p];
  const full = path.resolve(root, '.' + rel);
  const r = path.resolve(root);
  if (full !== r && !full.startsWith(r + path.sep)) return null;
  return full;
}
const server = http.createServer(async (req, res) => {
  const file = resolveUrl(req.url || '/');
  if (!file) { res.writeHead(403); return res.end(); }
  let st; try { st = await fsp.stat(file); } catch { res.writeHead(404); return res.end(); }
  if (st.isDirectory()) { res.writeHead(404); return res.end(); }
  const type = MIME[path.extname(file).toLowerCase()] || 'application/octet-stream';
  const head = { 'Content-Type': type, 'Accept-Ranges': 'bytes', 'Cache-Control': 'no-cache', 'Access-Control-Allow-Origin': '*' };
  const m = /bytes=(\d*)-(\d*)/.exec(req.headers.range || '');
  if (m) {
    let start = m[1] ? +m[1] : Math.max(0, st.size - +m[2]); let end = m[1] && m[2] ? +m[2] : st.size - 1;
    if (start >= st.size) { res.writeHead(416, { 'Content-Range': `bytes */${st.size}` }); return res.end(); }
    end = Math.min(end, st.size - 1);
    res.writeHead(206, { ...head, 'Content-Range': `bytes ${start}-${end}/${st.size}`, 'Content-Length': end - start + 1 });
    if (req.method === 'HEAD') return res.end();
    return fs.createReadStream(file, { start, end }).on('error', () => res.destroy()).pipe(res);
  }
  res.writeHead(200, { ...head, 'Content-Length': st.size });
  if (req.method === 'HEAD') return res.end();
  fs.createReadStream(file).on('error', () => res.destroy()).pipe(res);
});
let PORT = 41730;
function listen() {
  return new Promise((resolve) => {
    server.once('error', () => { server.listen(0, '127.0.0.1', () => { PORT = server.address().port; resolve(); }); });
    server.listen(PORT, '127.0.0.1', () => { PORT = server.address().port; resolve(); });
  });
}

// ---------- windows ----------
let mainWin = null, tray = null, quitting = false;
const BG = '#0b0b0f';
function winOf(e) { return BrowserWindow.fromWebContents(e.sender); }
function hook(win, isMain) {
  win.on('close', (e) => {
    if (quitting || win.__exiting) return;
    e.preventDefault();                       // the app decides: hide to tray, or quit after saving
    win.webContents.send('nl-event', 'windowClose', null);
  });
  win.on('maximize', () => win.webContents.send('nl-event', 'windowMaximize', null));
  win.on('unmaximize', () => win.webContents.send('nl-event', 'windowRestore', null));
  win.webContents.setWindowOpenHandler(({ url }) => { shell.openExternal(url); return { action: 'deny' }; });
  win.webContents.on('will-navigate', (e, url) => { if (!url.startsWith(`http://127.0.0.1:${PORT}/`)) { e.preventDefault(); shell.openExternal(url); } });
  win.webContents.on('before-input-event', (_e, input) => { if (input.type === 'keyDown' && input.key === 'F12' && input.control && input.shift) win.webContents.toggleDevTools(); });
  win.__main = isMain;
}
function createMain() {
  mainWin = new BrowserWindow({
    width: 1280, height: 800, minWidth: 720, minHeight: 480,
    backgroundColor: BG,
    frame: false,
    titleBarStyle: 'hidden',
    autoHideMenuBar: true,
    show: false,
    title: 'Da Barre',
    icon: path.join(APP_DIR, 'icons', 'icon-256.png'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: false, nodeIntegration: false, sandbox: false, backgroundThrottling: false, autoplayPolicy: 'no-user-gesture-required' }
  });
  mainWin.removeMenu();
  hook(mainWin, true);
  mainWin.once('ready-to-show', () => mainWin.show());
  if (process.env.DABARRE_DEBUG) {
    mainWin.webContents.on('console-message', (ev) => fs.appendFileSync(process.env.DABARRE_DEBUG + '.log', ['[page]', ev.level, ev.message, (ev.sourceId || '').split('/').pop() + ':' + ev.lineNumber].join(' ') + '\n'));
    if (process.env.DABARRE_TEST) setTimeout(async () => { try { fs.appendFileSync(process.env.DABARRE_DEBUG + '.log', '[test]\n' + await mainWin.webContents.executeJavaScript(fs.readFileSync(process.env.DABARRE_TEST, 'utf8')) + '\n'); } catch (err) { fs.appendFileSync(process.env.DABARRE_DEBUG + '.log', 'test failed ' + err + '\n'); } }, 5000);
    setTimeout(async () => { try { fs.writeFileSync(process.env.DABARRE_DEBUG, (await mainWin.webContents.capturePage()).toPNG()); console.log('[shot]'); } catch (err) { console.log('[shot failed]', err); } }, 9000);
  }
  mainWin.loadURL(`http://127.0.0.1:${PORT}/index.html`);
}
function createChild(url, o = {}) {
  const dip = o.x != null ? screen.screenToDipPoint({ x: o.x, y: o.y }) : null;
  const w = new BrowserWindow({
    width: Math.round(o.width || 400), height: Math.round(o.height || 120),
    ...(dip ? { x: Math.round(dip.x), y: Math.round(dip.y) } : { center: true }),
    frame: false, transparent: !!o.transparent, backgroundColor: o.transparent ? '#00000000' : BG,
    alwaysOnTop: !!o.alwaysOnTop, resizable: o.resizable !== false, skipTaskbar: !!o.skipTaskbar,
    title: o.title || 'Da Barre', show: !o.hidden, hasShadow: true, autoHideMenuBar: true,
    icon: path.join(APP_DIR, 'icons', 'icon-256.png'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: false, nodeIntegration: false, sandbox: false, backgroundThrottling: false }
  });
  w.removeMenu(); hook(w, false);
  w.loadURL(`http://127.0.0.1:${PORT}${url.startsWith('/') ? url : '/' + url}`);
  return w;
}

// ---------- bridge (preload.js calls these) ----------
const handlers = {
  // app
  'app.exit': (e) => { const w = winOf(e); if (w && !w.__main) { w.__exiting = true; w.destroy(); return; } quitting = true; app.quit(); },
  'app.restartProcess': () => { quitting = true; app.relaunch(); app.exit(0); },
  info: (e) => ({
    NL_OS: 'Windows', NL_PID: process.pid, NL_PATH: path.dirname(exePath).replace(/\\/g, '/'), NL_DATAPATH: DATA_PATH.replace(/\\/g, '/'),
    NL_ARGS: [exePath, ...process.argv.slice(app.isPackaged ? 1 : 2)], NL_APPVERSION: app.getVersion(), NL_PORT: PORT, NL_TOKEN: 'electron', NL_MAIN: !!winOf(e)?.__main
  }),

  // window
  'window.minimize': (e) => winOf(e)?.minimize(),
  'window.maximize': (e) => winOf(e)?.maximize(),
  'window.unmaximize': (e) => winOf(e)?.unmaximize(),
  'window.isMaximized': (e) => !!winOf(e)?.isMaximized(),
  'window.show': (e) => { const w = winOf(e); if (w) { if (w.isMinimized()) w.restore(); w.show(); } },
  'window.hide': (e) => winOf(e)?.hide(),
  'window.focus': (e) => winOf(e)?.focus(),
  'window.setAlwaysOnTop': (e, on) => winOf(e)?.setAlwaysOnTop(!!on),
  'window.setBorderless': () => {},
  // positions in physical pixels (what the app was written for); sizes in CSS pixels
  'window.getPosition': (e) => { const b = winOf(e).getBounds(); return screen.dipToScreenPoint({ x: b.x, y: b.y }); },
  'window.move': (e, x, y) => { const w = winOf(e); const d = screen.screenToDipPoint({ x, y }); const b = w.getBounds(); w.setBounds({ x: Math.round(d.x), y: Math.round(d.y), width: b.width, height: b.height }); },
  'window.setSize': (e, o) => {
    const w = winOf(e); if (!w || w.isMaximized()) return;
    if (o.minWidth != null || o.minHeight != null) w.setMinimumSize(Math.max(1, o.minWidth | 0), Math.max(1, o.minHeight | 0));
    if (o.resizable != null) w.setResizable(!!o.resizable);
    if (o.width && o.height) w.setSize(Math.round(o.width), Math.round(o.height));
  },
  'window.getSize': (e) => { const b = winOf(e).getBounds(); return { width: b.width, height: b.height }; },
  'window.create': (_e, url, o) => { createChild(url, o); },

  // filesystem
  'filesystem.createDirectory': (_e, p) => fsp.mkdir(p, { recursive: true }),
  'filesystem.writeFile': (_e, p, data) => fsp.writeFile(p, data ?? '', 'utf8'),
  'filesystem.appendFile': (_e, p, data) => fsp.appendFile(p, data ?? '', 'utf8'),
  'filesystem.readFile': async (_e, p, o) => (o && (o.pos != null || o.size != null) ? (await readPart(p, o)).toString('utf8') : fsp.readFile(p, 'utf8')),
  'filesystem.writeBinaryFile': (_e, p, data) => fsp.writeFile(p, Buffer.from(data)),
  'filesystem.appendBinaryFile': (_e, p, data) => fsp.appendFile(p, Buffer.from(data)),
  'filesystem.readBinaryFile': async (_e, p, o) => { const b = o && (o.pos != null || o.size != null) ? await readPart(p, o) : await fsp.readFile(p); return new Uint8Array(b.buffer, b.byteOffset, b.byteLength); },
  'filesystem.getStats': async (_e, p) => { const s = await fsp.stat(p); return { size: s.size, isFile: s.isFile(), isDirectory: s.isDirectory(), createdAt: s.birthtimeMs, modifiedAt: s.mtimeMs }; },
  'filesystem.remove': (_e, p) => fsp.rm(p, { recursive: true, force: false }),
  'filesystem.move': (_e, a, b) => fsp.rename(a, b).catch(async (err) => { if (err.code !== 'EXDEV') throw err; await fsp.cp(a, b, { recursive: true }); await fsp.rm(a, { recursive: true }); }),
  'filesystem.copy': (_e, a, b, o = {}) => fsp.cp(a, b, { recursive: o.recursive !== false, force: o.overwrite !== false, errorOnExist: false }),
  'filesystem.readDirectory': async (_e, p, o = {}) => {
    const out = [];
    const walk = async (dir) => {
      let ents; try { ents = await fsp.readdir(dir, { withFileTypes: true }); } catch (err) { if (dir === p) throw err; return; }
      for (const d of ents) {
        const full = path.join(dir, d.name);
        const isDir = d.isDirectory();
        out.push({ entry: d.name, path: full.replace(/\\/g, '/'), parentPath: dir.replace(/\\/g, '/'), type: isDir ? 'DIRECTORY' : 'FILE' });
        if (isDir && o.recursive) await walk(full);
      }
    };
    await walk(p);
    return out;
  },
  'filesystem.createWatcher': (e, p) => {
    const id = ++watchSeq; const wc = e.sender;
    try {
      const w = fs.watch(p, { recursive: true }, (type, file) => { if (!wc.isDestroyed()) wc.send('nl-event', 'watchFile', { id, action: type, dir: p, filename: file }); });
      w.on('error', () => {});
      watchers.set(id, w);
    } catch {}
    return id;
  },
  'filesystem.removeWatcher': (_e, id) => { try { watchers.get(id)?.close(); } catch {} watchers.delete(id); return id; },

  // os
  'os.execCommand': (_e, cmd, o = {}) => new Promise((resolve) => {
    if (o.background) { const c = spawn(cmd, { shell: true, cwd: o.cwd, windowsHide: true, detached: true, stdio: 'ignore' }); c.unref(); return resolve({ pid: c.pid, stdOut: '', stdErr: '', exitCode: 0 }); }
    const c = exec(cmd, { cwd: o.cwd, windowsHide: true, maxBuffer: 256 * 1024 * 1024, encoding: 'utf8' }, (err, stdout, stderr) => resolve({ pid: c.pid, stdOut: stdout || '', stdErr: stderr || '', exitCode: err ? (typeof err.code === 'number' ? err.code : 1) : 0 }));
    if (o.stdIn != null) { c.stdin.write(o.stdIn); c.stdin.end(); }
  }),
  'os.spawnProcess': (e, cmd, o = {}) => {
    const id = ++procSeq; const wc = e.sender;
    const c = spawn(cmd, { shell: true, cwd: o.cwd, windowsHide: true });
    const send = (action, data) => { if (!wc.isDestroyed()) wc.send('nl-event', 'spawnedProcess', { id, pid: c.pid, action, data }); };
    c.stdout.setEncoding('utf8'); c.stderr.setEncoding('utf8');
    c.stdout.on('data', (d) => send('stdOut', d));
    c.stderr.on('data', (d) => send('stdErr', d));
    c.on('close', (code) => { procs.delete(id); send('exit', code ?? 0); });
    c.on('error', (err) => { send('stdErr', String(err.message || err)); });
    procs.set(id, c);
    return { id, pid: c.pid };
  },
  'os.updateSpawnedProcess': (_e, id, action, data) => {
    const c = procs.get(id); if (!c) throw new Error('NE_OS_UNLTOUP: no such process');
    if (action === 'stdIn') c.stdin.write(String(data ?? ''));
    else if (action === 'stdInEnd') c.stdin.end();
    else if (action === 'exit') { try { exec(`taskkill /PID ${c.pid} /T /F`, { windowsHide: true }); } catch {} try { c.kill(); } catch {} }
    return true;
  },
  'os.open': (_e, url) => (/^[a-z][a-z0-9+.-]*:/i.test(url) && !/^[a-z]:[\\/]/i.test(url) ? shell.openExternal(url) : shell.openPath(url.replace(/\//g, '\\'))),
  'os.getPath': (_e, name) => { const map = { music: 'music', downloads: 'downloads', documents: 'documents', pictures: 'pictures', video: 'videos', videos: 'videos', desktop: 'desktop', temp: 'temp', data: 'appData', cache: 'temp', config: 'appData', home: 'home' }; return app.getPath(map[name] || name).replace(/\\/g, '/'); },
  'os.getEnv': (_e, k) => process.env[k] || '',
  'os.getEnvs': () => ({ ...process.env }),
  'os.showFolderDialog': async (e, title, o = {}) => { const r = await dialog.showOpenDialog(winOf(e), { title, defaultPath: o.defaultPath || undefined, properties: ['openDirectory', 'createDirectory'] }); return r.canceled ? '' : r.filePaths[0].replace(/\\/g, '/'); },
  'os.showOpenDialog': async (e, title, o = {}) => { const r = await dialog.showOpenDialog(winOf(e), { title, defaultPath: o.defaultPath || undefined, filters: o.filters, properties: ['openFile', ...(o.multiSelections ? ['multiSelections'] : [])] }); return r.canceled ? [] : r.filePaths.map((f) => f.replace(/\\/g, '/')); },
  'os.showSaveDialog': async (e, title, o = {}) => { const r = await dialog.showSaveDialog(winOf(e), { title, defaultPath: o.defaultPath || undefined, filters: o.filters }); return r.canceled ? '' : r.filePath.replace(/\\/g, '/'); },
  'os.showMessageBox': async (e, title, content) => { await dialog.showMessageBox(winOf(e), { title, message: content }); return 'OK'; },
  'os.showNotification': (_e, title, body) => { try { new Notification({ title, body, icon: path.join(APP_DIR, 'icons', 'icon-256.png') }).show(); } catch {} },
  'os.trashItem': (_e, p) => shell.trashItem(p.replace(/\//g, '\\')),
  'os.setTray': (e, o = {}) => {
    const wc = e.sender;
    if (!tray) {
      const icon = nativeImage.createFromPath(path.join(APP_DIR, 'icons', 'tray.png'));
      tray = new Tray(icon.isEmpty() ? nativeImage.createFromPath(path.join(APP_DIR, 'icons', 'icon-192.png')) : icon);
      tray.setToolTip('Da Barre');
      tray.on('click', () => { if (mainWin) { mainWin.show(); mainWin.focus(); } });
    }
    tray.setContextMenu(Menu.buildFromTemplate((o.menuItems || []).map((it) => (it.text === '-' ? { type: 'separator' } : {
      label: it.text, enabled: !it.isDisabled, ...(it.isChecked != null ? { type: 'checkbox', checked: !!it.isChecked } : {}),
      click: () => { if (!wc.isDestroyed()) wc.send('nl-event', 'trayMenuItemClicked', { id: it.id, text: it.text }); }
    }))));
  },

  // local server
  'server.mount': (_e, p, dir) => { mounts.set(p.replace(/\/+$/, ''), dir); },
  'server.unmount': (_e, p) => { mounts.delete(p.replace(/\/+$/, '')); },
  'server.getMounts': () => Object.fromEntries(mounts),

  // network (no browser CORS limits)
  'net.get': async (_e, url, o = {}) => {
    const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), o.timeout || 10000);
    try { const r = await net.fetch(url, { headers: o.headers || {}, signal: ctl.signal }); return { status: r.status, body: await r.text() }; }
    finally { clearTimeout(t); }
  },
  'clipboard.writeText': (_e, t) => clipboard.writeText(String(t ?? '')),
  'clipboard.readText': () => clipboard.readText(),

  // bundled files (iPhone USB tools) shipped next to the app
  'resources.getFiles': async () => { const out = []; const base = path.join(RES_DIR, 'bundled'); const walk = async (d, rel) => { for (const x of await fsp.readdir(d, { withFileTypes: true }).catch(() => [])) { if (x.isDirectory()) await walk(path.join(d, x.name), rel + x.name + '/'); else out.push('/resources/' + rel + x.name); } }; await walk(base, ''); return out; },
  'resources.extractFile': (_e, p, dest) => fsp.copyFile(bundled(p), dest),
  'resources.extractDirectory': (_e, p, dest) => fsp.cp(bundled(p), dest, { recursive: true, force: true })
};
const bundled = (p) => path.join(RES_DIR, 'bundled', p.replace(/^\/?resources\//, ''));
async function readPart(p, o) {
  const fh = await fsp.open(p, 'r');
  try { const st = await fh.stat(); const pos = o.pos || 0; const size = Math.max(0, Math.min(o.size ?? st.size - pos, st.size - pos)); const b = Buffer.alloc(size); await fh.read(b, 0, size, pos); return b; }
  finally { await fh.close(); }
}
const watchers = new Map(); let watchSeq = 0;
const procs = new Map(); let procSeq = 0;
ipcMain.on('nl-info', (e) => { e.returnValue = handlers.info(e); });
// Errors go back as values (an expected "file not found" shouldn't be logged as a crash); preload rethrows them.
ipcMain.handle('nl', async (e, name, ...args) => {
  const f = handlers[name]; if (!f) return { __nlErr: 'Not available: ' + name };
  try { return await f(e, ...args); } catch (err) { return { __nlErr: String(err?.message || err), __code: err?.code || '' }; }
});

app.whenReady().then(async () => {
  await listen();
  createMain();
});
app.on('before-quit', () => { quitting = true; for (const c of procs.values()) { try { exec(`taskkill /PID ${c.pid} /T /F`, { windowsHide: true }); } catch {} } });
app.on('window-all-closed', () => app.quit());
