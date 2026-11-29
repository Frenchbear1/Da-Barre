// "Transcribe lyrics" — when no lyrics exist anywhere, listen to the song with Whisper (on-device AI) and build
// time-synced lines. Singing over music is harder than speech, so results are a best effort; they can be edited.
import { app, lib } from './core.js';

let worker = null;
const fmt = (s) => { const m = Math.floor(s / 60), x = s - m * 60; return `[${String(m).padStart(2, '0')}:${x.toFixed(2).padStart(5, '0')}]`; };
async function decode16k(t) {
  const url = await app.P.audioURL(t); const buf = await (await fetch(url)).arrayBuffer();
  const ctx = new (window.AudioContext || window.webkitAudioContext)(); let a; try { a = await ctx.decodeAudioData(buf); } finally { ctx.close().catch?.(() => {}); } // iPhone limits open audio contexts
  const off = new OfflineAudioContext(1, Math.ceil(a.duration * 16000), 16000);
  const src = off.createBufferSource(); src.buffer = a; src.connect(off.destination); src.start();
  return (await off.startRendering()).getChannelData(0);
}
// one song at a time: the worker answers a single request
let chain = Promise.resolve();
const queued = (fn) => (...args) => { if (app.lowMem) return Promise.reject(new Error('The AI lyrics run in the Windows app — iPhone Safari doesn’t give web apps enough memory for it')); const run = chain.then(() => fn(...args)); chain = run.catch(() => {}); return run; };
function listen(audio, onStatus, words) {
  worker ||= new Worker(new URL('./transcribe-worker.js', import.meta.url), { type: 'module' });
  return new Promise((resolve, reject) => {
    worker.onmessage = (e) => {
      const m = e.data;
      if (m.type === 'download') onStatus?.('Downloading the AI model (one time, ~75 MB)…', m.pct);
      else if (m.type === 'listening') onStatus?.('Listening to the song…', 0);
      else if (m.type === 'progress') onStatus?.('Listening to the song…', m.pct);
      else if (m.type === 'done') resolve(m); else if (m.type === 'error') reject(new Error(m.message));
    };
    worker.postMessage({ audio, words }, [audio.buffer]);
  });
}
export const transcribeLyrics = queued(async (t, onStatus) => {
  if (!t || t.live) return null;
  onStatus?.('Reading the song…', 0);
  const res = await listen(await decode16k(t), onStatus, false);
  // Whisper hallucinates on instrumentals ("Thank you.", "[Music]"): drop those
  const lines = (res.chunks || []).map((c) => ({ t: c.timestamp?.[0] ?? 0, txt: (c.text || '').trim() }))
    .filter((l) => l.txt && !/^[\[\(♪].*[\]\)♪]?$/.test(l.txt) && !/^(thank you\.?|thanks for watching!?|you)$/i.test(l.txt));
  if (lines.length < 2) return null;
  const lrc = lines.map((l) => fmt(l.t) + l.txt).join('\n');
  lib.db.lyrics[t.id] = lrc; (lib.db.lyricSrc ||= {})[t.id] = 'ai'; (lib.db.lyricVer ||= {})[t.id] = 2; delete lib.db.noLyrics?.[t.id]; t.hasLyrics = true; lib.save();
  return lrc;
});

// ---------- Sync real lyrics to the song ----------
// The words come from a lyrics source (correct text); the AI only listens for *when* each word is sung.
// Recognised words are lined up against the lyric words (sequence alignment with fuzzy matching), and each
// line starts when its first matched word is heard. Lines the AI missed are placed between their neighbours.
const tok = (s) => s.toLowerCase().replace(/[’']/g, '').replace(/[^a-z0-9\s]/g, ' ').split(/\s+/).filter(Boolean);
function sim(a, b) {
  if (a === b) return 1; if (!a || !b) return 0; if (Math.abs(a.length - b.length) > 3) return 0;
  const m = a.length, n = b.length; let prev = Array.from({ length: n + 1 }, (_, j) => j);
  for (let i = 1; i <= m; i++) { const cur = [i]; for (let j = 1; j <= n; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1)); prev = cur; }
  return 1 - prev[n] / Math.max(m, n);
}
export function alignLines(lines, heard, raw = false) {
  const L = []; lines.forEach((ln, li) => tok(ln).forEach((w) => L.push({ w, li })));
  const H = heard; const n = L.length, m = H.length; if (!n || !m) return null;
  // banded DP keeps memory/time small for long songs
  const band = Math.max(60, Math.abs(n - m) + 60), NEG = -1e9;
  const score = new Float32Array((n + 1) * (m + 1)).fill(NEG), back = new Uint8Array((n + 1) * (m + 1));
  const at = (i, j) => i * (m + 1) + j; score[0] = 0;
  for (let i = 0; i <= n; i++) {
    const jc = Math.round(i * m / n), j0 = Math.max(0, jc - band), j1 = Math.min(m, jc + band);
    for (let j = j0; j <= j1; j++) {
      if (!i && !j) continue; let best = NEG, b = 0;
      if (i && j && score[at(i - 1, j - 1)] > NEG) { const s2 = sim(L[i - 1].w, H[j - 1].w); const v = score[at(i - 1, j - 1)] + (s2 >= 0.7 ? 2 * s2 : -1); if (v > best) { best = v; b = 1; } }
      if (i && score[at(i - 1, j)] > NEG) { const v = score[at(i - 1, j)] - 0.6; if (v > best) { best = v; b = 2; } }
      if (j && score[at(i, j - 1)] > NEG) { const v = score[at(i, j - 1)] - 0.4; if (v > best) { best = v; b = 3; } }
      score[at(i, j)] = best; back[at(i, j)] = b;
    }
  }
  const start = new Array(lines.length).fill(null);
  let i = n, j = m;
  while (i > 0 || j > 0) { const b = back[at(i, j)]; if (b === 1) { if (sim(L[i - 1].w, H[j - 1].w) >= 0.7) { const li = L[i - 1].li; start[li] = Math.min(start[li] ?? Infinity, H[j - 1].t); } i--; j--; } else if (b === 2) i--; else if (b === 3) j--; else break; }
  if (raw) return start;
  // fill gaps by interpolation and keep times increasing
  const known = start.map((t, k) => (t == null ? null : [k, t])).filter(Boolean);
  if (known.length < Math.max(2, lines.length * 0.25)) return null; // too little matched to trust
  for (let k = 0; k < lines.length; k++) {
    if (start[k] != null) continue;
    const a = [...known].reverse().find(([x]) => x < k), b = known.find(([x]) => x > k);
    start[k] = a && b ? a[1] + (b[1] - a[1]) * (k - a[0]) / (b[0] - a[0]) : a ? a[1] + (k - a[0]) * 3 : Math.max(0, b[1] - (b[0] - k) * 3);
  }
  for (let k = 1; k < start.length; k++) if (start[k] < start[k - 1] + 0.3) start[k] = start[k - 1] + 0.3;
  return start;
}
export const syncLyrics = queued(async (t, plain, onStatus) => {
  if (!t || t.live || !plain) return null;
  const lines = plain.replace(/\[[^\]]*\]/g, '').split('\n').map((x) => x.trim());
  const sung = lines.map((x, k) => ({ x, k })).filter((o) => o.x && !/^\(?(chorus|verse|bridge|intro|outro|pre-chorus|hook)\b.*\)?:?$/i.test(o.x));
  onStatus?.('Reading the song…', 0);
  const res = await listen(await decode16k(t), onStatus, true);
  const heard = []; for (const c of res.chunks || []) for (const w of tok(c.text || '')) heard.push({ w, t: c.timestamp?.[0] ?? 0 });
  const times = alignLines(sung.map((o) => o.x), heard);
  if (!times) return null;
  const lrc = sung.map((o, k) => fmt(times[k]) + o.x).join('\n');
  if (t.virtual) return lrc;
  lib.db.lyrics[t.id] = lrc; (lib.db.lyricSrc ||= {})[t.id] = 'synced'; (lib.db.lyricVer ||= {})[t.id] = 2; t.hasLyrics = true; lib.save();
  return lrc;
});

// lyric line times (synced) + where the AI heard each line start (raw, null = not heard) -> corrected times, or null
export function retime(synced, raw) {
  const L = synced.map((l) => l.t), N = L.length;
  let A = (raw || []).map((x, k) => (x == null || !synced[k].txt ? null : x));
  // drop matches that disagree with both neighbours (a word recognised in the wrong place)
  const d = A.map((x, k) => (x == null ? null : x - L[k]));
  const idx = d.map((x, k) => (x == null ? -1 : k)).filter((k) => k >= 0);
  for (let q = 0; q < idx.length; q++) {
    const k = idx[q], p = idx[q - 1], n = idx[q + 1];
    if (p != null && n != null && Math.abs(d[p] - d[n]) < 1.5 && Math.abs(d[k] - d[p]) > 3 && Math.abs(d[k] - d[n]) > 3) A[k] = null;
  }
  // keep anchors in time order
  let prev = -Infinity; for (let k = 0; k < N; k++) if (A[k] != null) { if (A[k] <= prev) A[k] = null; else prev = A[k]; }
  const anchors = A.map((x, k) => (x == null ? null : k)).filter((k) => k != null);
  if (anchors.length < Math.max(3, N * 0.25)) return null; // couldn't hear enough to judge: leave as is
  const out = L.map((lt, k) => {
    if (A[k] != null) return A[k];
    const a = anchors.filter((x) => x < k).pop(), b = anchors.find((x) => x > k);
    if (a != null && b != null && L[b] > L[a]) return A[a] + (lt - L[a]) * (A[b] - A[a]) / (L[b] - L[a]);
    const r = a != null ? a : b; return A[r] + (lt - L[r]);
  });
  for (let k = 1; k < N; k++) if (out[k] < out[k - 1] + 0.2) out[k] = out[k - 1] + 0.2;
  const shift = out.reduce((m, x, k) => Math.max(m, Math.abs(x - L[k])), 0);
  if (shift < 0.6) return null; // already in time
  return out;
}

// ---------- Check downloaded synced lyrics against *this* recording ----------
// Online lyrics are timed to the studio version. A music-video rip, radio edit or remaster can have a longer
// intro, an extra break or a different length, so the lines drift and end up running ahead. The AI listens for
// where lines really start; those anchors re-time the lyrics, and lines it didn't catch keep their original
// spacing between the nearest anchors. Returns new LRC text, or null if the lyrics already fit.
export const verifyLyrics = queued(async (t, synced, onStatus) => {
  if (!t || t.live || !synced?.length) return null;
  onStatus?.('Checking the timing against your song…', 0);
  const res = await listen(await decode16k(t), onStatus, true);
  const heard = []; for (const c of res.chunks || []) for (const w of tok(c.text || '')) heard.push({ w, t: c.timestamp?.[0] ?? 0 });
  const raw = alignLines(synced.map((l) => l.txt || ''), heard, true);
  const out = retime(synced, raw);
  if (!out) { (lib.db.lyricVer ||= {})[t.id] = 2; if (!t.virtual) lib.save(); return null; }
  const lrc = synced.map((l, k) => fmt(Math.max(0, out[k])) + (l.txt || '')).join('\n');
  if (t.virtual) return lrc;
  lib.db.lyrics[t.id] = lrc; (lib.db.lyricSrc ||= {})[t.id] = 'LRCLIB'; (lib.db.lyricVer ||= {})[t.id] = 2; t.hasLyrics = true; lib.save();
  return lrc;
});
