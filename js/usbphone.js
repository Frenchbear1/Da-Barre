// Send to iPhone by cable (Windows): copies a share file straight into On My iPhone › Da Barre over USB,
// using libimobiledevice (bundled) on top of Apple's iPhone USB driver. Da Barre on the iPhone picks the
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
    catch (e) { throw new Error('The cable tools aren’t in this version of Da Barre. Update from the Download page, or use Wi-Fi.'); }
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

/** Plain-English reason from libimobiledevice's output. */
export function explain(out) {
  const o = (out || '').toLowerCase();
  if (/no device|unable to connect to usbmuxd|could not connect to lockdownd|no such device/.test(o) && /usbmuxd/.test(o)) return 'Windows can’t see an iPhone. Install Apple Devices from the Microsoft Store (it adds Apple’s iPhone USB driver), then plug in again.';
  if (/pair|trust|password protected|user denied|pairing dialog/.test(o)) return 'On your iPhone, unlock it and tap Trust when it asks about this computer, then try again.';
  if (/house_arrest|instproxy|application not found|could not find|lookup/.test(o)) return 'Da Barre isn’t installed on that iPhone yet (or it’s an older version). Install it from TestFlight, open it once, then try again.';
  return null;
}

/** Copies `localPath` to On My iPhone › Da Barre › Incoming › name. */
export async function sendByCable(localPath, name, onStatus) {
  onStatus?.('Looking for your iPhone…');
  const { devices, raw } = await findDevices();
  if (!devices.length) throw new Error(explain(raw) || 'No iPhone found. Plug it in with the cable, unlock it and tap Trust. If it still doesn’t show up, install Apple Devices from the Microsoft Store (it adds Apple’s iPhone USB driver).');
  const d = devices[0];
  const safe = name.replace(/[^\w .()-]+/g, '_');
  onStatus?.(`Copying to ${d.name} over the cable…`);
  await run('afcclient.exe', `-u ${d.id} --documents ${BUNDLE} mkdir /Incoming`).catch(() => {});
  const r = await run('afcclient.exe', `-u ${d.id} --documents ${BUNDLE} put -f "${win(localPath)}" "/Incoming/${safe}"`);
  if (!r.ok || /error|fail/i.test(r.out)) throw new Error(explain(r.out) || 'Copy failed: ' + r.out.slice(0, 200));
  return d;
}
