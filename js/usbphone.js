// Send to iPhone by cable (Windows): copies a share file straight into On My iPhone › Da Barre over USB,
// using dbcable.exe (our copier on libimobiledevice, bundled) on top of Apple's iPhone USB driver. Da Barre on the iPhone picks the
// file up from its Incoming folder and imports it automatically.
import { app } from './core.js';

const BUNDLE = 'com.davidlabarre.dabarre';
const N = () => window.Neutralino;
const win = (p) => p.replace(/\//g, '\\');
let toolsDir = null;

async function tools() {
  if (toolsDir) return toolsDir;
  const dir = app.P.dataDir + '/usbtools';
  const marker = dir + '/.version';
  let have = '';
  try { have = await N().filesystem.readFile(marker); } catch {}
  if (have.trim() !== String(window.NL_APPVERSION || '')) {
    try { await N().filesystem.createDirectory(dir); } catch {}
    try { await N().resources.extractDirectory('/resources/usbtools/', dir); }
    catch (e) {
      // older runtimes: copy them one by one
      try {
        const files = (await N().resources.getFiles()).filter((f) => f.startsWith('/resources/usbtools/'));
        if (!files.length) throw e;
        for (const f of files) await N().resources.extractFile(f, dir + '/' + f.split('/').pop());
      } catch (e2) {
        throw new Error('Couldn’t unpack the cable tools (' + (e2?.code || e2?.message || e?.code || 'unknown') + '). Update Da Barre from the Download page, or use Wi-Fi.');
      }
    }
    try { await N().filesystem.writeFile(marker, String(window.NL_APPVERSION || '')); } catch {}
  }
  return (toolsDir = dir);
}

async function run(exe, args) {
  const dir = await tools();
  const r = await N().os.execCommand(`"${win(dir + '/' + exe)}" ${args}`, { cwd: win(dir) });
  return { ok: r.exitCode === 0, out: `${r.stdOut || ''}\n${r.stdErr || ''}`.trim() };
}

/** Lists connected iPhones/iPads: [{ id, name }]. */
export async function findDevices() {
  const r = await run('idevice_id.exe', '-l');
  const ids = r.out.split(/\s+/).filter((x) => /^[0-9A-Fa-f-]{20,}$/.test(x));
  const out = [];
  for (const id of ids) {
    const n = await run('ideviceinfo.exe', `-u ${id} -k DeviceName`).catch(() => ({ out: '' }));
    out.push({ id, name: (n.ok && n.out.split('\n')[0]) || 'iPhone' });
  }
  return { devices: out, raw: r.out };
}

/** Runs our copier; streams "PROGRESS done total" lines to onProgress. */
function cable(args, onProgress) {
  return new Promise(async (resolve) => {
    const dir = await tools();
    const p = await N().os.spawnProcess(`"${win(dir + '/dbcable.exe')}" ${args}`, { cwd: win(dir) });
    let out = '';
    const h = (e) => {
      if (e.detail.id !== p.id) return;
      if (e.detail.action === 'stdOut' || e.detail.action === 'stdErr') {
        out += e.detail.data;
        for (const m of String(e.detail.data).matchAll(/PROGRESS (\d+) (\d+)/g)) onProgress?.(+m[1], +m[2]);
      }
      if (e.detail.action === 'exit') { N().events.off('spawnedProcess', h); resolve({ ok: +e.detail.data === 0 && /\bOK\b/.test(out), out }); }
    };
    N().events.on('spawnedProcess', h);
  });
}
const cableError = (out) => (/ERROR \w+: (.*)/.exec(out || '') || [])[1];

/** Plain-English reason from libimobiledevice's output. */
export function explain(out) {
  const o = (out || '').toLowerCase();
  if (/no device|unable to connect to usbmuxd|could not connect to lockdownd|no such device/.test(o) && /usbmuxd/.test(o)) return 'Windows can’t see an iPhone. Install Apple Devices from the Microsoft Store (it adds Apple’s iPhone USB driver), then plug in again.';
  if (/pair|trust|password protected|user denied|pairing dialog/.test(o)) return 'On your iPhone, unlock it and tap Trust when it asks about this computer, then try again.';
  if (/house_arrest|instproxy|application not found|could not find|lookup/.test(o)) return 'Da Barre isn’t installed on that iPhone yet (or it’s an older version). Install it from TestFlight, open it once, then try again.';
  return null;
}

// ---------- Guided setup: a live checklist that ticks itself off ----------
const STORE_APP = 'ms-windows-store://pdp/?productid=9NP83LWLPZ9K';
const STORE_WEB = 'https://apps.microsoft.com/detail/9np83lwlpz9k';

/**
 * Is Apple's iPhone USB service there and answering? Checked several ways, because it differs between
 * Apple Devices (Microsoft Store), iTunes and older installs:
 *   - the service answers on its port (127.0.0.1:27015) -> ready
 *   - otherwise ask Windows about any Apple Mobile Device service and the Apple Devices / iTunes apps
 * Returns 'running' | 'stopped' (installed, not answering) | 'missing'.
 */
async function driverInstalled() {
  try {
    const r = await N().os.execCommand('netstat -an -p TCP');
    if (/127\.0\.0\.1:27015\s+\S+\s+LISTENING/i.test(r.stdOut || '') || /0\.0\.0\.0:27015\s+\S+\s+LISTENING/i.test(r.stdOut || '')) return 'running';
  } catch {}
  try {
    // libimobiledevice itself: if it can list devices, the service is up
    const l = await run('idevice_id.exe', '-l');
    if (l.ok && !/usbmuxd|unable to retrieve/i.test(l.out)) return 'running';
  } catch {}
  try {
    const ps = [
      "$s = Get-Service | Where-Object { $_.Name -like '*Apple*Mobile*' -or $_.DisplayName -like '*Apple Mobile Device*' } | Select-Object -First 1",
      "$a = Get-AppxPackage -Name '*AppleDevices*' -ErrorAction SilentlyContinue | Select-Object -First 1",
      "$i = (Test-Path (Join-Path $env:ProgramFiles 'Common Files\\Apple\\Mobile Device Support'))",
      "$st = if ($s) { $s.Status } else { 'none' }; $ap = if ($a) { 'yes' } else { 'no' }",
      "Write-Output \"SVC=$st APP=$ap AMDS=$i\""
    ].join('; ');
    const b64 = btoa(String.fromCharCode(...new Uint8Array(new Uint16Array([...ps].map((c) => c.charCodeAt(0))).buffer)));
    const r = await N().os.execCommand(`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${b64}`);
    const o = r.stdOut || '';
    if (/SVC=Running/i.test(o)) return 'running';
    if (/SVC=(Stopped|StartPending|Paused)/i.test(o) || /APP=yes/i.test(o) || /AMDS=True/i.test(o)) return 'stopped';
  } catch {}
  return 'missing';
}

/** What a plugged-in iPhone looks like right now, in plain words (for "Check now"). */
export async function phoneStatus() {
  const drv = await driverInstalled();
  if (drv === 'missing') return { reason: 'Apple’s iPhone USB driver isn’t installed. Click Send by cable for the quick setup.' };
  if (drv === 'stopped') return { reason: 'Apple Devices is installed but its iPhone service isn’t running. Open Apple Devices once, then check again.' };
  const { devices } = await findDevices().catch(() => ({ devices: [] }));
  if (!devices.length) return { reason: 'No iPhone found. Plug it in with a cable and unlock it.' };
  const v = await run('idevicepair.exe', `-u ${devices[0].id} validate`).catch(() => ({ ok: false, out: '' }));
  if (!(v.ok && /success/i.test(v.out))) { run('idevicepair.exe', `-u ${devices[0].id} pair`).catch(() => {}); return { reason: `Unlock ${devices[0].name} and tap Trust, then check again.` }; }
  const have = await phoneSongs(devices[0]);
  if (!have) return { reason: `Couldn’t read Da Barre on ${devices[0].name}. Open Da Barre on the iPhone once (update it if it’s old), then check again.` };
  localStorage.setItem('pulse.cableReady', '1');
  return { have };
}

/**
 * Walks through cable setup inside `box` (part of the Share dialog), checking every couple of seconds:
 *   1. Apple's iPhone USB driver (comes with the free Apple Devices app)
 *   2. iPhone plugged in and unlocked
 *   3. "Trust This Computer" tapped
 *   4. Da Barre installed (and opened once) on the iPhone
 * Resolves with the device once all four are done; resolves null if `cancelled()` turns true.
 */
export async function cableReady(box, cancelled = () => false) {
  const steps = [
    { k: 'driver', t: 'Apple’s iPhone USB driver', d: 'Comes with Apple Devices, Apple’s free app from the Microsoft Store. Install it, open it once, then come back here.',
      act: `<button class="pill solid sm" data-store>Get Apple Devices (free)</button>` },
    { k: 'plug', t: 'Plug in your iPhone and unlock it', d: 'Use a USB cable that carries data (the one that came with the phone works).' },
    { k: 'trust', t: 'Tap “Trust” on your iPhone', d: 'Your iPhone asks “Trust This Computer?”. Tap Trust and enter your passcode. Didn’t see it? Unplug and plug back in.' },
    { k: 'app', t: 'Da Barre on your iPhone', d: 'Install it (TestFlight for now) and open it once, so its folder exists.' }
  ];
  const state = Object.fromEntries(steps.map((x) => [x.k, 'wait']));
  let note = '';
  const draw = () => {
    box.innerHTML = `<div class="cable-steps"><b>Send by cable: quick setup</b>${steps.map((x, i) => {
      const st = state[x.k], cur = st !== 'ok' && steps.slice(0, i).every((y) => state[y.k] === 'ok');
      const icon = st === 'ok' ? '<span class="cs-ok">✓</span>' : cur ? '<span class="spin"></span>' : `<span class="cs-n">${i + 1}</span>`;
      return `<div class="cs ${st === 'ok' ? 'done' : cur ? 'cur' : ''}">${icon}<div><b>${x.t}</b>${cur ? `<p>${x.d}</p>${x.act || ''}` : ''}</div></div>`;
    }).join('')}${note ? `<p class="cs-note">${note}</p>` : ''}<div class="cs-foot"><button class="pill sm" data-cs-cancel>Cancel</button></div></div>`;
  };
  let stop = false;
  box.onclick = (e) => {
    if (e.target.closest('[data-store]')) { N().os.open(STORE_APP).catch(() => N().os.open(STORE_WEB)); }
    if (e.target.closest('[data-cs-cancel]')) stop = true;
  };
  draw();
  let paired = false, asked = false, looks = 0;
  while (!cancelled() && !stop) {
    note = '';
    // 1. driver
    const drv = await driverInstalled();
    state.driver = drv === 'missing' ? 'wait' : 'ok';
    if (drv === 'stopped') { state.driver = 'wait'; note = 'Apple Devices is installed, but its iPhone service isn’t answering yet. Open Apple Devices once (and plug in your iPhone); this ticks itself off when it starts. If it stays stuck, restart the PC.'; }
    // 2. device
    let dev = null;
    if (state.driver === 'ok') {
      try {
        const { devices, raw } = await findDevices(); dev = devices[0] || null;
        if (!dev && ++looks > 3) note = `Still can’t see an iPhone. Try another cable or USB port, unlock the phone, and close Apple Devices if it’s syncing. Or use <b>Save folder</b> and drag it into Apple Devices instead.${raw ? `<br><small>Details: ${raw.replace(/[<>&]/g, '').slice(0, 300)}</small>` : ''}`;
      } catch (e) { note = e.message; }
    }
    state.plug = dev ? 'ok' : 'wait';
    // 3. trust
    if (dev && !paired) {
      const v = await run('idevicepair.exe', `-u ${dev.id} validate`).catch(() => ({ ok: false, out: '' }));
      paired = v.ok && /success/i.test(v.out);
      if (!paired && !asked) { asked = true; run('idevicepair.exe', `-u ${dev.id} pair`).catch(() => {}); }   // makes the iPhone ask "Trust?"
    }
    state.trust = dev && paired ? 'ok' : 'wait';
    // 4. app
    if (dev && paired) {
      const l = await cable(`-u ${dev.id} ${BUNDLE} check`);
      state.app = l.ok ? 'ok' : 'wait';
      if (!l.ok && /ERROR TRUST/.test(l.out)) { paired = false; asked = false; }
      if (state.app === 'ok') { draw(); localStorage.setItem('pulse.cableReady', '1'); return dev; }
    } else state.app = 'wait';
    draw();
    await new Promise((r) => setTimeout(r, 2000));
  }
  box.innerHTML = '';
  return null;
}

/** Copies `localPath` to On My iPhone › Da Barre › Incoming › name. */
export async function sendByCable(localPath, name, onStatus, onProgress) {
  onStatus?.('Looking for your iPhone…');
  const { devices, raw } = await findDevices();
  if (!devices.length) throw new Error(explain(raw) || 'No iPhone found. Plug it in with the cable, unlock it and tap Trust. If it still doesn’t show up, install Apple Devices from the Microsoft Store (it adds Apple’s iPhone USB driver).');
  const d = devices[0];
  const safe = name.replace(/[^\w .()-]+/g, '_');
  onStatus?.(`Copying to ${d.name} over the cable…`);
  await cable(`-u ${d.id} ${BUNDLE} mkdir /Incoming`);
  const r = await cable(`-u ${d.id} ${BUNDLE} put "${win(localPath)}" "/Incoming/${safe}"`, onProgress);
  if (!r.ok) throw new Error(cableError(r.out) || explain(r.out) || 'The copy didn’t finish. Check the cable and try again.');
  return d;
}

// ---------- What's already on the iPhone ----------
// Da Barre on the iPhone keeps a small list of every song it has at On My iPhone › Da Barre › .dabarre/have.json.
// Over the cable we read it, so only new songs get sent (even if you deleted some on the phone since).
const simple = (s) => String(s || '').toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/\(.*?\)|\[.*?\]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
const firstArtist = (a) => simple(String(a || '').split(/,|;|&| feat\.? | ft\.? | x /i)[0]);
export const songKey = (title, artist) => simple(title) + '|' + firstArtist(artist);

/** Reads the iPhone's song list: Map(songKey -> [durations]), or null if it can't (not plugged in, older app…). */
export async function phoneSongs(dev) {
  try {
    const d = dev || (await findDevices()).devices[0]; if (!d) return null;
    const local = app.P.dataDir + '/share/phone-have.json';
    try { await N().filesystem.createDirectory(app.P.dataDir + '/share'); } catch {}
    const r = await cable(`-u ${d.id} ${BUNDLE} get "/.dabarre/have.json" "${win(local)}"`);
    if (!r.ok) return null;
    const list = JSON.parse(await N().filesystem.readFile(local));
    const m = new Map();
    for (const x of list.songs || []) { const k = songKey(x.t, x.a); (m.get(k) || m.set(k, []).get(k)).push(x.d || 0); }
    m.device = d.name;
    return m;
  } catch { return null; }
}
export const onPhone = (have, t) => {
  const ds = have?.get(songKey(t.title, t.artist)); if (!ds) return false;
  return !t.duration || ds.some((d) => !d || Math.abs(d - t.duration) < 4);
};
