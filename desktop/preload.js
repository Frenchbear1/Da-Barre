// Gives the web app the same small API it used under Neutralino (window.Neutralino + NL_* globals),
// answered by main.js. Runs before the page's own scripts.
const { ipcRenderer } = require('electron');

const info = ipcRenderer.sendSync('nl-info');
Object.assign(window, info, { PULSE_ELECTRON: true });

const call = (name) => async (...args) => {
  const r = await ipcRenderer.invoke('nl', name, ...args);
  if (r && typeof r === 'object' && '__nlErr' in r) {
    // keep Neutralino's error shape ({ code, message }) so existing catch blocks behave the same
    throw Object.assign(new Error(r.__nlErr), { code: r.__code === 'ENOENT' ? 'NE_FS_NOPATHE' : 'NE_RT_NATRTER' });
  }
  return r;
};
const group = (ns, names) => Object.fromEntries(names.map((n) => [n, call(ns + '.' + n)]));

const listeners = new Map();   // event -> Set(handler)
ipcRenderer.on('nl-event', (_e, name, detail) => {
  for (const h of [...(listeners.get(name) || [])]) { try { h({ detail }); } catch (err) { console.error(err); } }
});

const toBuf = (d) => (d instanceof ArrayBuffer ? new Uint8Array(d) : ArrayBuffer.isView(d) ? new Uint8Array(d.buffer, d.byteOffset, d.byteLength) : d);

window.Neutralino = {
  init() {},
  app: group('app', ['exit', 'restartProcess']),
  window: { ...group('window', ['minimize', 'maximize', 'unmaximize', 'isMaximized', 'show', 'hide', 'focus', 'setAlwaysOnTop', 'setBorderless', 'getPosition', 'move', 'getSize', 'create']),
    setSize: (o) => call('window.setSize')(o),
    // Neutralino API names that the app may probe for
    setDraggableRegion: async () => {}, unsetDraggableRegion: async () => {} },
  filesystem: {
    ...group('filesystem', ['createDirectory', 'writeFile', 'appendFile', 'readFile', 'getStats', 'remove', 'move', 'copy', 'readDirectory', 'createWatcher', 'removeWatcher']),
    writeBinaryFile: (p, d) => call('filesystem.writeBinaryFile')(p, toBuf(d)),
    appendBinaryFile: (p, d) => call('filesystem.appendBinaryFile')(p, toBuf(d)),
    readBinaryFile: async (p, o) => { const u = await call('filesystem.readBinaryFile')(p, o); return u.buffer.slice(u.byteOffset, u.byteOffset + u.byteLength); }
  },
  os: group('os', ['execCommand', 'spawnProcess', 'updateSpawnedProcess', 'open', 'getPath', 'getEnv', 'getEnvs', 'showFolderDialog', 'showOpenDialog', 'showSaveDialog', 'showMessageBox', 'showNotification', 'trashItem', 'setTray']),
  server: group('server', ['mount', 'unmount', 'getMounts']),
  net: group('net', ['get']),
  clipboard: group('clipboard', ['writeText', 'readText']),
  resources: group('resources', ['getFiles', 'extractFile', 'extractDirectory']),
  events: {
    on: async (name, h) => { if (!listeners.has(name)) listeners.set(name, new Set()); listeners.get(name).add(h); if (name === 'ready') setTimeout(() => h({ detail: null }), 0); },
    off: async (name, h) => { listeners.get(name)?.delete(h); },
    dispatch: async (name, detail) => { for (const h of [...(listeners.get(name) || [])]) h({ detail }); }
  }
};
