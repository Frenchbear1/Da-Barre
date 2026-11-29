// Da Barre video engine (Windows). Two jobs, both outside the web view so the app stays light:
//  • thumbnails + length straight from Windows' own thumbnail cache (what Explorer shows), no video decoding here
//  • any format plays: iPhone HEVC/HDR/Dolby Vision, MKV, AVI, WMV, FLV, MPEG-TS… A small ffmpeg (downloaded once,
//    on demand) re-packages the file — or, if this PC can't decode it, converts it on the fly with the GPU — into a
//    stream the player reads while it's being written. Playback starts in about a second; seeking ahead restarts the
//    conversion at that spot. A finished conversion is kept in a size-limited cache so the next play is instant.
import { HELPER_CS } from './vhelper.cs.js';

const N = () => window.Neutralino;
export const FF_URL = 'https://github.com/eugeneware/ffmpeg-static/releases/download/b6.0/ffmpeg-win32-x64.gz';
const FF_SHA = '450D66226C79405C724E821F291CAB0911E934BFA9FA2231ADCAB587F3E07B50', FF_BYTES = 28894894;
export const FF_MB = 29;
const HELPER = 'dbvid2';
let D = '', ENG = '', CACHE = '', ready = false;
const W = (p) => String(p).replace(/\//g, '\\');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const FF = () => ENG + '/ffmpeg.exe';
// Windows command-line quoting for one argument
const arg = (x) => { x = String(x); return x === '' || /[\s"]/.test(x) ? '"' + x.replace(/(\\*)"/g, '$1$1\\"').replace(/(\\+)$/, '$1$1') + '"' : x; };
const args = (xs) => xs.map(arg).join(' ');
const psq = (p) => "'" + W(p).replace(/'/g, "''") + "'";
function psLine(body) {
  const b = new Uint8Array(body.length * 2);
  for (let i = 0; i < body.length; i++) { const c = body.charCodeAt(i); b[2 * i] = c & 255; b[2 * i + 1] = c >> 8; }
  let s = ''; for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand ${btoa(s)}`;
}
const fsize = async (p) => { try { return (await N().filesystem.getStats(p)).size; } catch { return -1; } };
const rm = async (p) => { try { await N().filesystem.remove(p); } catch {} };

export async function init(dataDir) {
  if (ready) return; ready = true;
  D = dataDir; ENG = D + '/engine'; CACHE = D + '/vcache';
  for (const d of [ENG, CACHE]) { try { await N().filesystem.createDirectory(d); } catch {} }
  try { await N().server.mount('/vcache', CACHE); } catch {}
  // leftovers from a session that didn't close cleanly
  try { for (const e of await N().filesystem.readDirectory(CACHE)) if (/^(part_|tmp_)/.test(e.entry)) rm(CACHE + '/' + e.entry); } catch {}
  loadIndex();
}

// ---------- the helper process ----------
let H = null, fails = 0, jobN = 0;
const thumbs = new Map(), jobs = new Map();
function lines(fn) { let b = ''; return (s) => { b += s; let i; while ((i = b.indexOf('\n')) >= 0) { const l = b.slice(0, i).replace(/\r$/, ''); b = b.slice(i + 1); if (l) fn(l); } }; }
const procs = new Map(), early = new Map(); let wired = false;
function wire() {
  if (wired) return; wired = true;
  N().events.on('spawnedProcess', (e) => {
    const d = e.detail, h = procs.get(d.id); if (h) return h(d);
    const a = early.get(d.id) || []; if (a.length < 40) a.push(d); early.set(d.id, a);
    if (early.size > 30) early.delete(early.keys().next().value);
  });
}
function onLine(l) {
  const t1 = l.indexOf('\t'), t2 = l.indexOf('\t', t1 + 1); const k = l.slice(0, t1), id = l.slice(t1 + 1, t2 < 0 ? undefined : t2), rest = t2 < 0 ? '' : l.slice(t2 + 1);
  if (k === 't') { const cb = thumbs.get(id); if (cb) { thumbs.delete(id); cb(rest.split('\t')); } return; }
  const j = jobs.get(id); if (!j) return;
  if (k === 'o') j.out?.(rest); else if (k === 'e') j.err?.(rest); else if (k === 'q') { jobs.delete(id); j.resolve(+rest); }
}
export const helperOK = () => fails < 2;
export function warm() { helper().catch(() => {}); }
async function helper() {
  if (H) return H;
  if (fails >= 2) throw new Error('video helper unavailable');
  H = (async () => {
    wire();
    const cs = ENG + `/${HELPER}.cs`, dll = ENG + `/${HELPER}.dll`;
    if ((await fsize(dll)) <= 0) await N().filesystem.writeFile(cs, HELPER_CS);
    const body = `$ErrorActionPreference='Stop'; $d=${psq(dll)}; if (!(Test-Path -LiteralPath $d)) { Add-Type -TypeDefinition ([IO.File]::ReadAllText(${psq(cs)})) -ReferencedAssemblies System.Drawing -OutputAssembly $d }; Add-Type -Path $d; [DaBarreVid]::Serve(${window.NL_PID})`;
    const pr = await N().os.spawnProcess(psLine(body));
    let ok; const isReady = new Promise((r) => (ok = r));
    const out = lines((l) => (l === 'ready' ? ok(true) : onLine(l)));
    let errTxt = '';
    const h = (d) => {
      if (d.action === 'stdOut') out(String(d.data));
      else if (d.action === 'stdErr') { errTxt = (errTxt + d.data).slice(-2000); }
      else if (d.action === 'exit') {
        procs.delete(pr.id); H = null; ok(false);
        for (const cb of thumbs.values()) cb(null); thumbs.clear();
        for (const j of jobs.values()) j.resolve(-1); jobs.clear();
        if (errTxt) console.warn('[video helper]', errTxt);
      }
    };
    procs.set(pr.id, h); (early.get(pr.id) || []).forEach(h); early.delete(pr.id);
    const good = await Promise.race([isReady, sleep(45000).then(() => false)]);
    if (!good) { fails++; try { await N().os.updateSpawnedProcess(pr.id, 'exit'); } catch {} H = null; throw new Error('video helper failed to start ' + errTxt.slice(0, 300)); }
    fails = 0;
    return { write: (s) => N().os.updateSpawnedProcess(pr.id, 'stdIn', s) };
  })();
  try { return await H; } catch (e) { H = null; throw e; }
}
const clean = (s) => W(s).replace(/[\t\r\n]/g, ' ');
// Windows' thumbnail + metadata. Resolves {ok, dur, w, h, size} or null if the helper isn't available.
export async function shellThumb(id, path, outBase) {
  let hp; try { hp = await helper(); } catch { return null; }
  return new Promise((res) => {
    const t = setTimeout(() => { thumbs.delete(id); res(null); }, 30000);
    thumbs.set(id, (a) => { clearTimeout(t); res(a && { ok: a[0] === '1', dur: (+a[1] || 0) / 1000, w: +a[2] || 0, h: +a[3] || 0, size: +a[4] || 0 }); });
    hp.write(`t\t${id}\t${clean(path)}\t${outBase ? clean(outBase) : ''}\n`).catch(() => { clearTimeout(t); thumbs.delete(id); res(null); });
  });
}
// Run a program; resolves {done: Promise<exit code>, kill()}
export async function run(exe, argv, { out, err, low } = {}) {
  const hp = await helper(); const id = 'j' + ++jobN;
  let resolve; const done = new Promise((r) => (resolve = r));
  jobs.set(id, { out, err, resolve });
  await hp.write(`r\t${id}\t${clean(exe)}\t${args(argv).replace(/[\t\r\n]/g, ' ')}\t${low ? 1 : 0}\n`);
  return { id, done, kill: () => hp.write(`k\t${id}\n`).catch(() => {}) };
}

// ---------- ffmpeg (downloaded once, only when a video needs it) ----------
let ffOK = null, installing = null;
export async function hasFF() { if (ffOK) return true; ffOK = (await fsize(FF())) > 5e7; return ffOK; }
export function installFF(onProg) {
  if (installing) { if (onProg) installing.listeners.push(onProg); return installing.p; }
  const listeners = onProg ? [onProg] : []; const tell = (x) => listeners.forEach((f) => { try { f(x); } catch {} });
  const p = (async () => {
    const gz = ENG + '/ffmpeg.gz.part';
    await rm(gz);
    let e1 = '';
    const j = await run('curl.exe', ['-L', '--fail', '-s', '-S', '--retry', '2', '-o', W(gz), FF_URL], { err: (l) => (e1 += l) });
    const poll = setInterval(async () => { const s = await fsize(gz); if (s > 0) tell(Math.min(0.96, s / FF_BYTES)); }, 400);
    const code = await j.done; clearInterval(poll);
    if (code !== 0) throw new Error('Download failed — check your internet connection' + (e1 ? ` (${e1.slice(0, 120)})` : ''));
    tell(0.97);
    const hp = await helper(); const id = 'j' + ++jobN; let resolve; const done = new Promise((r) => (resolve = r)); let e2 = '';
    jobs.set(id, { resolve, err: (l) => (e2 += l) }); await hp.write(`g\t${id}\t${clean(gz)}\t${clean(FF())}\t${FF_SHA}\n`);
    const c2 = await done;
    if (c2 !== 0) { await rm(gz); throw new Error(c2 === 3 ? 'The download was damaged — try again' : 'Couldn’t unpack the video engine' + (e2 ? ` (${e2.slice(0, 120)})` : '')); }
    ffOK = true; tell(1); return true;
  })().finally(() => { installing = null; });
  installing = { p, listeners };
  return p;
}
export const installingFF = () => !!installing;

// ---------- what's inside a file ----------
export function parseProbe(t) {
  const d = /Duration: (\d+):(\d\d):(\d\d(?:\.\d+)?)/.exec(t);
  const L = t.split('\n');
  const vs = L.find((l) => /Stream #\S+.*: Video: /.test(l) && !/attached pic/.test(l)) || '';
  const as = L.find((l) => /Stream #\S+.*: Audio: /.test(l)) || '';
  const dim = /, (\d{2,5})x(\d{2,5})/.exec(vs);
  const rot = /rotation of (-?\d+(?:\.\d+)?) degrees/.exec(t);
  const r = Math.abs(Math.round(rot ? +rot[1] : 0)) % 180 === 90;
  return {
    dur: d ? +d[1] * 3600 + +d[2] * 60 + +d[3] : 0, start: +((/Duration: [^,]+, start: (-?\d+(?:\.\d+)?)/.exec(t) || [])[1] || 0),
    vcodec: (/Video: (\w+)/.exec(vs) || [])[1] || null,
    acodec: (/Audio: (\w+)/.exec(as) || [])[1] || null,
    w: dim ? +(r ? dim[2] : dim[1]) : 0, h: dim ? +(r ? dim[1] : dim[2]) : 0,
    tenBit: /p10|p12|10le|12le|10be/.test(vs), hdr: /smpte2084|arib-std-b67/.test(vs),
    container: (/Input #0, ([\w,]+)/.exec(t) || [])[1] || ''
  };
}
const probes = new Map();
export async function probe(path) {
  if (probes.has(path)) return probes.get(path);
  const p = (async () => { let txt = ''; const j = await run(FF(), ['-hide_banner', '-nostdin', '-i', W(path)], { err: (l) => (txt += l + '\n') }); await j.done; return parseProbe(txt); })();
  probes.set(path, p); p.catch(() => probes.delete(path));
  return p;
}
const MT = (c) => { try { return !!window.MediaSource?.isTypeSupported(c); } catch { return false; } };
// codec strings the web view can play from an MP4, if it can play that codec at all
function copyCodec(i) {
  const c = { h264: i.tenBit ? null : 'avc1.640028', hevc: i.tenBit ? 'hvc1.2.4.L153.B0' : 'hvc1.1.6.L153.B0', vp9: i.tenBit ? 'vp09.02.50.10' : 'vp09.00.50.08', av1: i.tenBit ? 'av01.0.12M.10' : 'av01.0.12M.08' }[i.vcodec];
  return c && MT(`video/mp4; codecs="${c}"`) ? c : null;
}
const NATIVE_A = ['aac', 'mp3', 'opus', 'vorbis', 'flac'];
// Can the plain <video> element play this file as it is?
export function playsNatively(i, ext) {
  if (!i.vcodec) return false;
  if (/^(mp4|m4v|mov)$/.test(ext)) return !!copyCodec(i) && (!i.acodec || ['aac', 'mp3', 'opus', 'flac', 'alac'].includes(i.acodec) && i.acodec !== 'alac');
  if (ext === 'webm') return ['vp8', 'vp9', 'av1'].includes(i.vcodec) && (!i.acodec || ['opus', 'vorbis'].includes(i.acodec));
  return false;
}

// ---------- converted-video cache (size-limited, oldest out first) ----------
let IDX = {};
function loadIndex() { N().filesystem.readFile(CACHE + '/index.json').then((t) => { IDX = JSON.parse(t) || {}; }).catch(() => {}); }
let idxT = 0; const saveIndex = () => { clearTimeout(idxT); idxT = setTimeout(() => N().filesystem.writeFile(CACHE + '/index.json', JSON.stringify(IDX)).catch(() => {}), 800); };
export function cachedURL(v) {
  const e = IDX[v.id]; if (!e || e.rel !== v.rel || (e.size && v.size && e.size !== v.size)) return null;
  e.last = Date.now(); saveIndex();
  return location.origin + '/vcache/' + v.id + '.mp4?' + e.t;
}
export const cacheBytes = () => Object.values(IDX).reduce((a, e) => a + (e.bytes || 0), 0);
export async function clearCache(id) {
  for (const k of Object.keys(IDX)) if (!id || k === id) { await rm(CACHE + '/' + k + '.mp4'); delete IDX[k]; }
  saveIndex();
}
async function trimCache(limit) {
  const ks = Object.keys(IDX).sort((a, b) => (IDX[a].last || 0) - (IDX[b].last || 0));
  let tot = cacheBytes();
  for (const k of ks) { if (tot <= limit) break; tot -= IDX[k].bytes || 0; await rm(CACHE + '/' + k + '.mp4'); delete IDX[k]; }
  saveIndex();
}
async function finalize(v, part, limitGB) {
  const tmp = CACHE + `/tmp_${v.id}.mp4`, fin = CACHE + '/' + v.id + '.mp4';
  const j = await run(FF(), ['-hide_banner', '-nostdin', '-loglevel', 'error', '-i', W(part), '-map', '0', '-c', 'copy', '-movflags', '+faststart', '-y', W(tmp)], { low: true });
  const code = await j.done;
  if (code !== 0) { await rm(tmp); return; }
  await rm(fin);
  try { await N().filesystem.move(tmp, fin); } catch { await rm(tmp); return; }
  IDX[v.id] = { rel: v.rel, size: v.size || 0, bytes: await fsize(fin), last: Date.now(), t: Date.now().toString(36) };
  await trimCache((limitGB || 10) * 1073741824);
}

// ---------- thumbnails with ffmpeg (when Windows has none, e.g. HEVC without its codec pack) ----------
const TM = 'zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p';
export async function ffThumb(path, outBase) {
  const i = await probe(path);
  if (!i.vcodec) return { ok: false, ...i };
  const at = i.dur > 8 ? Math.min(i.dur * 0.12, 90) : i.dur > 1.5 ? 0.8 : 0;
  const pre = i.hdr ? TM + ',' : '';
  const run1 = async (fc) => { const j = await run(FF(), ['-hide_banner', '-nostdin', '-loglevel', 'error', '-threads', '2', '-ss', at.toFixed(2), '-i', W(path), '-an', '-sn', '-filter_complex', fc, '-map', '[a]', '-frames:v', '1', '-q:v', '4', '-y', W(outBase + '.jpg'), '-map', '[c]', '-frames:v', '1', '-q:v', '5', '-y', W(outBase + '_s.jpg')], { low: true }); return j.done; };
  // pick the best of a dozen frames (skips black fades); fall back to the plain frame if a filter isn't available
  let code = await run1(`[0:V:0]${pre}scale=640:-2,thumbnail=12,split[a][b];[b]scale=320:-2[c]`);
  if (code !== 0 && pre) code = await run1(`[0:V:0]scale=640:-2,thumbnail=12,split[a][b];[b]scale=320:-2[c]`);
  return { ok: code === 0 && (await fsize(outBase + '_s.jpg')) > 0, ...i };
}

// ---------- streaming playback (Media Source) ----------
const AHEAD = 50, BEHIND = 25, CHUNK = 1 << 21;
const ENCODERS = {
  h264_nvenc: ['-preset', 'p4', '-rc', 'vbr', '-cq', '23', '-b:v', '0', '-profile:v', 'high'],
  h264_qsv: ['-preset', 'faster', '-global_quality', '23', '-profile:v', 'high'],
  h264_amf: ['-quality', 'speed', '-rc', 'cqp', '-qp_i', '21', '-qp_p', '23', '-profile:v', 'high'],
  libx264: ['-preset', 'veryfast', '-crf', '22', '-profile:v', 'high']
};
const PIX = { h264_qsv: 'nv12', h264_amf: 'nv12' };
const be32 = (b, o) => ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) >>> 0;
const typ = (b, o) => String.fromCharCode(b[o], b[o + 1], b[o + 2], b[o + 3]);
// reads part of a file that's still being written: over the local server when it can (binary, fast), else natively
let rangeOK = true;
async function readAt(file, pos, size) {
  if (rangeOK && file.startsWith(CACHE + '/')) {
    try {
      const r = await fetch(location.origin + '/vcache/' + file.slice(CACHE.length + 1), { headers: { Range: `bytes=${pos}-${pos + size - 1}` }, cache: 'no-store' });
      if (r.status === 206) { const b = new Uint8Array(await r.arrayBuffer()); if (b.length === size) return b; }
      else if (r.ok) { const b = new Uint8Array(await r.arrayBuffer()); if (b.length >= pos + size) return b.subarray(pos, pos + size); }
      rangeOK = false;
    } catch { rangeOK = false; }
  }
  return new Uint8Array(await N().filesystem.readBinaryFile(file, { pos, size }));
}
function* boxes(b, from, to) { let o = from; while (o + 8 <= to) { let s = be32(b, o); const t = typ(b, o + 4); let h = 8; if (s === 1) { s = be32(b, o + 8) * 4294967296 + be32(b, o + 12); h = 16; } if (s < h) return; yield { t, o, s, h }; o += s; } }
function parseMoov(b) {
  let vid = 0, scale = 0;
  for (const tr of boxes(b, 8, b.length)) if (tr.t === 'trak') {
    let id = 0, ts = 0, hd = '';
    for (const x of boxes(b, tr.o + tr.h, tr.o + tr.s)) {
      if (x.t === 'tkhd') id = be32(b, x.o + x.h + (b[x.o + x.h] === 1 ? 20 : 12));
      if (x.t === 'mdia') for (const y of boxes(b, x.o + x.h, x.o + x.s)) {
        if (y.t === 'mdhd') ts = be32(b, y.o + y.h + (b[y.o + y.h] === 1 ? 20 : 12));
        if (y.t === 'hdlr') hd = typ(b, y.o + y.h + 8);
      }
    }
    if (hd === 'vide' && !vid) { vid = id; scale = ts; }
  }
  return { vid, scale };
}
function moofTime(b, vid, scale) {
  for (const tf of boxes(b, 8, b.length)) if (tf.t === 'traf') {
    let id = 0, t = null;
    for (const x of boxes(b, tf.o + tf.h, tf.o + tf.s)) {
      if (x.t === 'tfhd') id = be32(b, x.o + x.h + 4);
      if (x.t === 'tfdt') t = b[x.o + x.h] === 1 ? be32(b, x.o + x.h + 4) * 4294967296 + be32(b, x.o + x.h + 8) : be32(b, x.o + x.h + 4);
    }
    if (t != null && (id === vid || !vid)) return scale ? t / scale : null;
  }
  return null;
}

// size for converting: at most 1920 on the long side (fast on any PC), never upscaled. No filter expressions,
// so nothing depends on how a platform quotes command lines.
function fit(i) {
  const w = i.w || 0, h = i.h || 0, m = Math.max(w, h); if (!m || m <= 1920) return '';
  const k = 1920 / m, ev = (x) => Math.max(2, Math.round(x * k / 2) * 2);
  return `scale=${ev(w)}:${ev(h)}`;
}
export class Stream {
  // video: <video>, v: the video record, path: its file, info: probe(), opts: {cacheGB, onState(text|null), onFail(msg)}
  constructor(video, v, path, info, opts = {}) {
    Object.assign(this, { video, v, path, info, opts, parts: [], closed: false, req: null, rp: null, pos: 0, n: 0 });
    const vc = info.forceEncode ? null : copyCodec(info);
    this.copy = !!vc; this.vcodec = vc || 'avc1.640028';
    this.acopy = info.acodec === 'aac';
    this.mime = `video/mp4; codecs="${this.vcodec}${info.acodec ? ',mp4a.40.2' : ''}"`;
  }
  async start(at = 0) {
    const ms = (this.ms = new MediaSource());
    this.url = URL.createObjectURL(ms);
    this.video.src = this.url;
    await new Promise((r) => ms.addEventListener('sourceopen', r, { once: true }));
    if (this.closed) return;
    try { if (this.info.dur) ms.duration = this.info.dur; } catch {}
    this.sb = ms.addSourceBuffer(this.mime);
    this.sb.mode = 'segments';
    this.onSeek = () => this.seekTo(this.video.currentTime);
    this.video.addEventListener('seeking', this.onSeek);
    await this.startJob(at);
    this.loop();
  }
  ffArgs(at, out, enc) {
    const i = this.info;
    const v = this.copy ? ['-c:v', 'copy', ...(i.vcodec === 'hevc' ? ['-tag:v', 'hvc1'] : [])]
      : ['-vf', [fit(i), i.hdr && !this.noTM ? TM : '', 'format=' + (PIX[enc] || 'yuv420p')].filter(Boolean).join(','), '-c:v', enc, ...ENCODERS[enc], '-g', '48'];
    // audio is copied only alongside copied video: mixing a copied stream with a converted one after a seek misaligns them
    const a = !i.acodec ? ['-an'] : this.acopy && this.copy ? ['-c:a', 'copy'] : ['-c:a', 'aac', '-b:a', '192k', '-ac', '2'];
    return ['-hide_banner', '-nostdin', '-loglevel', 'error', '-progress', 'pipe:1', '-nostats', ...(at > 0.5 ? ['-ss', at.toFixed(3)] : []), '-i', W(this.path),
      '-map', '0:V:0', ...(i.acodec ? ['-map', '0:a:0'] : []), '-sn', '-dn', ...v, ...a, '-max_muxing_queue_size', '4096',
      '-f', 'mp4', '-movflags', '+frag_keyframe+empty_moov+default_base_moof', '-frag_duration', '1000000', '-y', W(out)];
  }
  async startJob(at) {
    for (const p of this.parts) if (!p.exited && !(this.copy && p.start < 1)) { p.killed = true; p.job?.kill(); }
    // re-packaging starts at the keyframe before `at`; converting starts exactly at `at`
    const off = this.copy && at > 0.5 ? await this.keyBefore(at) : at;
    const p = { start: off, off, file: CACHE + `/part_${this.v.id}_${++this.n}.mp4`, index: [], idxPos: 0, initEnd: 0, doneT: at, exited: false, code: null, job: null };
    this.parts.push(p);
    this.opts.onState?.('Preparing video…');
    const tries = this.copy ? ['copy'] : [...new Set([localStorage.getItem('dabarre.enc'), 'h264_nvenc', 'h264_qsv', 'h264_amf', 'libx264'].filter((x) => x && ENCODERS[x]))];
    for (let k = 0; k < tries.length; k++) {
      const enc = tries[k];
      if (this.closed) return;
      let err = '';
      const j = await run(FF(), this.ffArgs(at, p.file, enc), { out: (l) => { const m = /^out_time_us=(\d+)/.exec(l); if (m) p.doneT = Math.max(p.doneT, off + +m[1] / 1e6); }, err: (l) => (err = (err + l + '\n').slice(-1500)) });
      p.job = j;
      // a hardware encoder that isn't there fails within a moment; anything that writes a fragment is good
      const first = await Promise.race([j.done.then((c) => ({ c })), (async () => { for (let i = 0; i < 300 && !this.closed; i++) { if ((await fsize(p.file)) > 4096) return { ok: 1 }; await sleep(100); } return { ok: 1 }; })()]);
      if (first.ok || first.c === 0) {
        if (enc !== 'copy') try { localStorage.setItem('dabarre.enc', enc); } catch {}
        j.done.then((c) => { p.exited = true; p.code = c; if (c === 0) p.doneT = Infinity; else if (!this.closed && !p.killed) console.warn('[video engine]', err); this.maybeFinalize(p); });
        return;
      }
      console.warn('[video engine]', enc, 'failed:', err.slice(-400));
      await rm(p.file);
      if (this.info.hdr && !this.noTM && /zscale|tonemap|No such filter/i.test(err)) { this.noTM = true; k--; continue; } // no HDR tone-mapping in this build: plain conversion
      if (enc === 'copy' && !this.closed) { this.copy = false; this.vcodec = 'avc1.640028'; return this.restartAs264(at); }
    }
    p.exited = true; p.code = -1; p.killed = true;
    this.opts.onFail?.('This video couldn’t be converted.');
  }
  async keyBefore(at) {
    let tb = 1 / 1000, k = null;
    try {
      const j = await run(FF(), ['-hide_banner', '-nostdin', '-loglevel', 'error', '-ss', at.toFixed(3), '-copyts', '-i', W(this.path), '-map', '0:V:0', '-c', 'copy', '-frames:v', '1', '-f', 'framecrc', '-'], {
        out: (l) => { const m = /^#tb 0: (\d+)\/(\d+)/.exec(l); if (m) tb = +m[1] / +m[2]; const f = /^0,\s*(-?\d+),/.exec(l); if (f && k == null) k = +f[1] * tb; }
      });
      await j.done;
    } catch {}
    return k == null ? at : Math.max(0, Math.min(at, k - (this.info.start || 0)));
  }
  async restartAs264(at) {
    // the stream can't be re-packaged as it is: switch the Media Source to H.264 and convert instead
    this.mime = `video/mp4; codecs="avc1.640028${this.info.acodec ? ',mp4a.40.2' : ''}"`;
    try { this.ms.removeSourceBuffer(this.sb); } catch {}
    this.sb = this.ms.addSourceBuffer(this.mime); this.sb.mode = 'segments';
    this.parts = []; this.rp = null;
    return this.startJob(at);
  }
  maybeFinalize(p) {
    if (p.code === 0 && p.start <= 1 && !this.finalizing) { this.finalizing = true; p.keep = true; finalize(this.v, p.file, this.opts.cacheGB).finally(() => { p.keep = false; if (this.closed) rm(p.file); }); }
  }
  covers(p, T) { return T >= p.start - 1 && (p.exited ? p.code === 0 || T <= p.doneT : T <= p.doneT + (this.copy ? 600 : 6)); }
  buffered(T) { const b = this.sb?.buffered; if (!b) return false; for (let i = 0; i < b.length; i++) if (T >= b.start(i) - 0.05 && T < b.end(i) - 0.1) return true; return false; }
  seekTo(T) {
    if (this.closed || this.buffered(T)) return;
    const p = [...this.parts].reverse().find((x) => this.covers(x, T));
    if (p) { if (p === this.rp && T >= this.readT - 1 && T <= this.readT + 4) return; this.req = { p, T }; }
    else { this.req = { T, fresh: true }; }
  }
  async doJump({ p, T, fresh }) {
    if (fresh) { await this.startJob(T); p = this.parts[this.parts.length - 1]; }
    await this.settle(); try { this.sb.abort(); } catch {}
    // remove what's around the new spot so stale frames from another part can't overlap
    let off = 0;
    if (p.index.length) { let e = null; for (const x of p.index) if (x.t <= T + 0.05) e = x; else break; off = e ? e.off : p.initEnd || 0; }
    this.useOffset(p);
    if (off && p.initEnd) { const init = await readAt(p.file, 0, p.initEnd); await this.append(init); }
    this.rp = p; this.pos = off; this.readT = T;
  }
  useOffset(p) { try { this.sb.timestampOffset = p.off || 0; } catch (e) { console.warn('[video stream] offset', e); } }
  settle() { return this.sb.updating ? new Promise((r) => this.sb.addEventListener('updateend', r, { once: true })) : Promise.resolve(); }
  async append(buf) {
    for (let k = 0; k < 4; k++) {
      await this.settle();
      try { this.sb.appendBuffer(buf); await this.settle(); return; }
      catch (e) { if (e.name !== 'QuotaExceededError') throw e; await this.evict(true); }
    }
  }
  async evict(hard) {
    const t = this.video.currentTime, b = this.sb.buffered; if (!b.length) return;
    const keep = hard ? 8 : BEHIND;
    if (b.start(0) < t - keep - 5) { await this.settle(); try { this.sb.remove(0, Math.max(0, t - keep)); } catch {} await this.settle(); }
    if (hard && b.end(b.length - 1) > t + AHEAD + 10) { await this.settle(); try { this.sb.remove(t + AHEAD, Infinity); } catch {} await this.settle(); }
  }
  ahead() { const t = this.video.currentTime, b = this.sb.buffered; for (let i = 0; i < b.length; i++) if (t >= b.start(i) - 0.3 && t <= b.end(i)) return b.end(i) - t; return 0; }
  async index(p, size) {
    let n = 0;
    while (p.idxPos + 16 <= size && n++ < 400) {
      const h = await readAt(p.file, p.idxPos, 16); let s = be32(h, 0); const t = typ(h, 4); if (s === 1) s = be32(h, 8) * 4294967296 + be32(h, 12);
      if (s < 8) break;
      if (t === 'moov' || t === 'moof') {
        if (p.idxPos + s > size) break;
        if (s < 4e6) {
          const b = await readAt(p.file, p.idxPos, s);
          if (t === 'moov') { Object.assign(p, parseMoov(b)); p.initEnd = p.idxPos + s; }
          else { let tm = moofTime(b, p.vid, p.scale); if (tm != null) { tm += p.off; p.index.push({ off: p.idxPos, t: tm }); if (!p.exited || p.code !== 0) p.doneT = Math.max(p.doneT, tm); } }
        }
      }
      p.idxPos += s;
    }
  }
  async loop() {
    let said = true;
    while (!this.closed) {
      try {
        if (this.req) { const r = this.req; this.req = null; await this.doJump(r); continue; }
        if (!this.rp) { const p0 = this.parts[this.parts.length - 1]; if (!p0) { await sleep(100); continue; } await this.settle(); this.useOffset(p0); this.rp = p0; this.pos = 0; }
        const p = this.rp;
        await this.evict(false);
        if (this.ahead() > AHEAD) { if (said) { said = false; this.opts.onState?.(null); } await sleep(250); continue; }
        const size = await fsize(p.file);
        if (size > 0) await this.index(p, size);
        if (this.pos < size) {
          const n = Math.min(size - this.pos, CHUNK); const buf = await readAt(p.file, this.pos, n);
          if (this.req || this.closed) continue;
          await this.append(buf); this.pos += n;
          const last = p.index.filter((x) => x.off < this.pos).pop(); if (last) this.readT = last.t;
          if (said && this.ahead() > 0.5) { said = false; this.opts.onState?.(null); }
          continue;
        }
        if (p.exited && p.code === 0 && this.ms.readyState === 'open' && !this.sb.updating && !this.req) { try { this.ms.endOfStream(); } catch {} }
        if (p.exited && p.code !== 0 && !p.killed && !this.req && this.parts[this.parts.length - 1] === p && this.ahead() < 0.5) { this.opts.onFail?.('This video stopped converting partway through.'); p.killed = true; }
        await sleep(p.exited ? 400 : 120);
      } catch (e) { if (this.closed) return; console.warn('[video stream]', e); await sleep(400); }
    }
  }
  close() {
    if (this.closed) return; this.closed = true;
    this.video.removeEventListener('seeking', this.onSeek);
    for (const p of this.parts) { if (!p.exited) { p.killed = true; p.job?.kill(); } }
    setTimeout(() => { for (const p of this.parts) if (!p.keep) rm(p.file); }, 1500);
    try { URL.revokeObjectURL(this.url); } catch {}
  }
}
