// Gives the web app the API it was written for (window.Neutralino + NL_* globals); every call is answered by the
// Rust side (src-tauri/src/lib.rs). Injected before the page's own scripts, in every Da Barre window.
(() => {
  if (window.Neutralino && window.Neutralino.__tauri) return;
  const info = window.__NL_INFO || {};
  Object.assign(window, info);
  const T = () => window.__TAURI_INTERNALS__;

  const fail = (e) => {
    const m = (e && (e.message || (typeof e === 'string' ? e : JSON.stringify(e)))) || 'error';
    throw Object.assign(new Error(m), { code: (e && e.code) || 'NE_RT_NATRTER' });
  };
  const call = (name) => (...args) => T().invoke('nl', { name, args: args.map((a) => (a === undefined ? null : a)) }).catch(fail);
  const group = (ns, names) => Object.fromEntries(names.map((n) => [n, call(ns + '.' + n)]));
  const bytes = (d) => (d instanceof Uint8Array ? d : d instanceof ArrayBuffer ? new Uint8Array(d) : ArrayBuffer.isView(d) ? new Uint8Array(d.buffer, d.byteOffset, d.byteLength) : new Uint8Array(d || []));
  const writeBin = (append) => (p, d) => T().invoke('nl_write', bytes(d), { headers: { 'x-path': encodeURIComponent(p), 'x-append': append ? '1' : '0' } }).catch(fail);

  // events from Rust ({ win, name, detail }) -> the app's listeners
  const listeners = new Map();
  const deliver = (name, detail) => { for (const h of [...(listeners.get(name) || [])]) { try { h({ detail }); } catch (err) { console.error(err); } } };
  let hooked = false;
  const hook = () => {
    if (hooked || !T()) return; hooked = true;
    const cb = T().transformCallback((ev) => { const p = ev && ev.payload; if (p && (!p.win || p.win === info.NL_LABEL)) deliver(p.name, p.detail); });
    T().invoke('plugin:event|listen', { event: 'nl-event', target: { kind: 'WebviewWindow', label: info.NL_LABEL }, handler: cb }).catch((e) => console.warn('[da barre] events', e));
  };
  hook();
  if (!hooked) { const iv = setInterval(() => { hook(); if (hooked) clearInterval(iv); }, 20); }

  window.Neutralino = {
    __tauri: true,
    init() {},
    app: group('app', ['exit', 'restartProcess']),
    window: group('window', ['minimize', 'maximize', 'unmaximize', 'toggleMaximize', 'isMaximized', 'show', 'hide', 'focus', 'setAlwaysOnTop', 'setBorderless',
      'startDragging', 'getPosition', 'move', 'setSize', 'getSize', 'create', 'setDraggableRegion', 'unsetDraggableRegion']),
    filesystem: {
      ...group('filesystem', ['createDirectory', 'writeFile', 'appendFile', 'readFile', 'getStats', 'remove', 'move', 'copy', 'readDirectory', 'createWatcher', 'removeWatcher']),
      writeBinaryFile: writeBin(false),
      appendBinaryFile: writeBin(true),
      readBinaryFile: (p, o) => T().invoke('nl_bin', { path: p, pos: o?.pos ?? null, size: o?.size ?? null }).then((r) => (r instanceof ArrayBuffer ? r : new Uint8Array(r).buffer)).catch(fail)
    },
    os: group('os', ['execCommand', 'spawnProcess', 'updateSpawnedProcess', 'open', 'getPath', 'getEnv', 'getEnvs', 'showFolderDialog', 'showOpenDialog', 'showSaveDialog', 'showMessageBox', 'showNotification', 'trashItem', 'setTray']),
    server: group('server', ['mount', 'unmount', 'getMounts']),
    net: group('net', ['get']),
    clipboard: group('clipboard', ['writeText', 'readText']),
    resources: group('resources', ['getFiles', 'extractFile', 'extractDirectory']),
    events: {
      on: async (name, h) => { if (!listeners.has(name)) listeners.set(name, new Set()); listeners.get(name).add(h); if (name === 'ready') setTimeout(() => h({ detail: null }), 0); },
      off: async (name, h) => { listeners.get(name)?.delete(h); },
      dispatch: async (name, detail) => deliver(name, detail)
    }
  };

  // Show the main window once the page has painted (no white flash on start).
  if (info.NL_MAIN) addEventListener('DOMContentLoaded', () => requestAnimationFrame(() => setTimeout(() => window.Neutralino.window.show(), 30)), { once: true });
})();
