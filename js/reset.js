// "Reset app data": wipes everything Da Barre has stored and starts fresh. Works before the app has booted
// too (the crash-recovery screen uses it), so it only relies on browser APIs and, on Windows, Neutralino.
// Music and video files you added from a folder on your PC are never touched — only Da Barre's own copy of things.

export async function wipeEverything(P) {
  // stop anything from writing the library back while we clear it (page unload saves, debounced settings)
  try { if (P) { P.saveDB = async () => {}; P.mirrorLocal = () => {}; } } catch {}
  window.__dbWiping = true;
  if (window.PULSE_DESKTOP && window.Neutralino) {
    const N = window.Neutralino, dir = (window.NL_DATAPATH || window.NL_PATH) + '/PulseData';
    try { for (const e of await N.filesystem.readDirectory(dir)) { if (e.entry === 'ipc') continue; try { await N.filesystem.remove(dir + '/' + e.entry); } catch {} } } catch {}
  }
  try { await P?.closeDB?.(); } catch {}
  // every IndexedDB database (songs, covers, videos, and anything a library cached)
  const names = new Set(['pulse']);
  try { for (const d of (await indexedDB.databases?.()) || []) if (d.name) names.add(d.name); } catch {}
  await Promise.all([...names].map((n) => new Promise((res) => { try { const r = indexedDB.deleteDatabase(n); r.onsuccess = r.onerror = r.onblocked = () => res(); } catch { res(); } setTimeout(res, 4000); })));
  // cached app files and downloaded AI models
  try { for (const k of await caches.keys()) await caches.delete(k); } catch {}
  try { for (const r of (await navigator.serviceWorker?.getRegistrations?.()) || []) await r.unregister(); } catch {}
  try { localStorage.clear(); sessionStorage.clear(); } catch {}
  if (window.PULSE_DESKTOP && window.Neutralino) { try { await window.Neutralino.app.restartProcess(); return; } catch {} }
  location.replace(location.pathname);
}

const fmt = (b) => (b > 1e9 ? (b / 1e9).toFixed(1) + ' GB' : b > 1e6 ? Math.round(b / 1e6) + ' MB' : Math.round((b || 0) / 1e3) + ' KB');
export async function storageUsed() { try { const e = await navigator.storage.estimate(); return e.usage || 0; } catch { return 0; } }

// The confirm sheet (used from Settings and from the recovery screen)
export function resetConfirm(P, { standalone = false } = {}) {
  return new Promise(async (done) => {
    const used = await storageUsed();
    const desk = !!window.PULSE_DESKTOP;
    const wrap = document.createElement('div');
    wrap.className = 'dbr-reset';
    wrap.innerHTML = `<div class="dbr-card" role="dialog" aria-modal="true">
      <h2>Reset app data?</h2>
      <p>This removes everything Da Barre has stored${used ? ` (about <b>${fmt(used)}</b>)` : ''}: ${desk ? 'your library list, playlists, likes, covers, converted videos, the video engine and all settings' : 'every song and video you imported, playlists, likes, covers, lyrics and all settings'}. It can’t be undone.</p>
      ${desk ? '<p class="dbr-ok">The music and video files in your folders on this PC stay exactly where they are.</p>' : '<p class="dbr-ok">Tip: Settings › Data › Backup library first if you want to keep your playlists.</p>'}
      <label class="dbr-type"><span>Type <b>RESET</b> to confirm</span><input autocomplete="off" autocapitalize="characters" spellcheck="false"></label>
      <div class="dbr-row"><button class="dbr-cancel">Cancel</button><button class="dbr-go" disabled>Reset everything</button></div>
    </div>`;
    document.body.appendChild(wrap);
    const inp = wrap.querySelector('input'), go = wrap.querySelector('.dbr-go');
    inp.addEventListener('input', () => { go.disabled = inp.value.trim().toUpperCase() !== 'RESET'; });
    const close = (v) => { wrap.remove(); done(v); };
    wrap.querySelector('.dbr-cancel').onclick = () => close(false);
    wrap.addEventListener('click', (e) => { if (e.target === wrap && !standalone) close(false); });
    go.onclick = async () => { go.disabled = true; go.textContent = 'Resetting…'; wrap.querySelector('.dbr-cancel').disabled = true; await wipeEverything(P); };
    setTimeout(() => inp.focus(), 50);
  });
}

// Shown at startup when Da Barre didn't survive its last two launches (on iPhone, Safari closes a page that
// runs out of memory). Lets you open without restoring playback, or wipe the data.
export function recoveryScreen() {
  return new Promise((done) => {
    const wrap = document.createElement('div');
    wrap.className = 'dbr-reset dbr-recover';
    wrap.innerHTML = `<div class="dbr-card">
      <h2>Da Barre closed unexpectedly</h2>
      <p>It didn’t finish starting the last couple of times. You can open it in safe mode (nothing plays on its own and the AI stays off), or reset its data if it keeps happening.</p>
      <div class="dbr-col"><button class="dbr-safe">Open in safe mode</button><button class="dbr-go">Reset app data…</button><button class="dbr-cancel">Try again normally</button></div>
    </div>`;
    document.body.appendChild(wrap);
    wrap.querySelector('.dbr-safe').onclick = () => { wrap.remove(); done('safe'); };
    wrap.querySelector('.dbr-cancel').onclick = () => { wrap.remove(); done('normal'); };
    wrap.querySelector('.dbr-go').onclick = async () => { wrap.style.display = 'none'; const ok = await resetConfirm(null, { standalone: true }); if (!ok) wrap.style.display = ''; };
  });
}
