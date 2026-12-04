// Mix analysis: tempo, beat grid, musical key (Camelot), loudness and where the sound starts/ends.
// Input: mono Float32 samples at `sr` (22050). Runs in a worker so the UI never stutters.
self.onmessage = (e) => {
  const { id, pcm, sr } = e.data;
  try { self.postMessage({ id, result: analyze(pcm, sr) }); }
  catch (err) { self.postMessage({ id, error: String(err && err.message || err) }); }
};

function fft(re, im) {
  const n = re.length;
  for (let i = 1, j = 0; i < n; i++) {
    let bit = n >> 1; for (; j & bit; bit >>= 1) j ^= bit; j ^= bit;
    if (i < j) { let t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
  }
  for (let len = 2; len <= n; len <<= 1) {
    const ang = -2 * Math.PI / len, wr = Math.cos(ang), wi = Math.sin(ang), half = len >> 1;
    for (let i = 0; i < n; i += len) {
      let cr = 1, ci = 0;
      for (let k = 0; k < half; k++) {
        const a = i + k, b = a + half;
        const tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr;
        re[b] = re[a] - tr; im[b] = im[a] - ti; re[a] += tr; im[a] += ti;
        const ncr = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = ncr;
      }
    }
  }
}
const hann = (n) => { const w = new Float32Array(n); for (let i = 0; i < n; i++) w[i] = 0.5 - 0.5 * Math.cos(2 * Math.PI * i / (n - 1)); return w; };

// Krumhansl–Kessler key profiles
const MAJ = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88];
const MIN = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17];
// pitch class (C=0) -> Camelot number
const CAM_MAJ = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1];
const CAM_MIN = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10];
const NAMES = ['C', 'D♭', 'D', 'E♭', 'E', 'F', 'F♯', 'G', 'A♭', 'A', 'B♭', 'B'];

function pearson(a, b) {
  let ma = 0, mb = 0; for (let i = 0; i < 12; i++) { ma += a[i]; mb += b[i]; } ma /= 12; mb /= 12;
  let n = 0, da = 0, db = 0; for (let i = 0; i < 12; i++) { const x = a[i] - ma, y = b[i] - mb; n += x * y; da += x * x; db += y * y; }
  return n / Math.sqrt(da * db || 1);
}

function analyze(x, sr) {
  const N = x.length, dur = N / sr;
  // ---- loudness per 20 ms, where sound starts and ends ----
  const rh = Math.round(sr * 0.02), nr = Math.floor(N / rh), rms = new Float32Array(nr);
  let peak = 1e-9;
  for (let f = 0; f < nr; f++) { let s = 0; for (let i = f * rh, e = i + rh; i < e; i++) s += x[i] * x[i]; rms[f] = Math.sqrt(s / rh); if (rms[f] > peak) peak = rms[f]; }
  const thr = Math.max(peak * 0.01, 0.003);   // 40 dB under the loudest part (or near-silence)
  let s0 = 0; while (s0 < nr && rms[s0] < thr) s0++;
  let s1 = nr - 1; while (s1 > s0 && rms[s1] < thr) s1--;
  const start = s0 * 0.02, end = Math.min(dur, (s1 + 1) * 0.02);
  let es = 0, ec = 0; for (let f = s0; f <= s1; f++) { es += rms[f] * rms[f]; ec++; }
  const loud = 20 * Math.log10(Math.sqrt(es / (ec || 1)) + 1e-9);
  // energy of the opening and closing 30 s (for the flow from song to song)
  const segE = (a, b) => { a = Math.max(s0, a); b = Math.min(s1, b); let q = 0, c = 0; for (let f = a; f <= b; f++) { q += rms[f] * rms[f]; c++; } return 20 * Math.log10(Math.sqrt(q / (c || 1)) + 1e-9); };
  const eIn = segE(s0, s0 + 1500), eOut = segE(s1 - 1500, s1);

  // ---- onset strength (log spectral flux, 100 frames/s) ----
  const W = sr > 16000 ? 1024 : 512, hop = Math.round(sr / 100), fps = sr / hop, win = hann(W);
  const nf = Math.max(0, Math.floor((N - W) / hop));
  const re = new Float32Array(W), im = new Float32Array(W), prev = new Float32Array(W / 2), on = new Float32Array(nf), lowOn = new Float32Array(nf);
  const lowBin = Math.max(2, Math.round(160 / (sr / W)));
  const maxBin = Math.min(W / 2, Math.round(8000 / (sr / W)));
  for (let f = 0; f < nf; f++) {
    const o = f * hop;
    for (let i = 0; i < W; i++) { re[i] = x[o + i] * win[i]; im[i] = 0; }
    fft(re, im);
    let flux = 0, lf = 0;
    for (let k = 1; k < maxBin; k++) { const m = Math.log1p(100 * Math.hypot(re[k], im[k])); const d = m - prev[k]; if (d > 0) { flux += d; if (k < lowBin) lf += d; } prev[k] = m; }
    on[f] = flux; lowOn[f] = lf;
  }
  // remove the slow trend, keep the hits
  const ma = Math.round(fps * 0.4), sm = new Float32Array(nf);
  { let acc = 0; for (let i = 0; i < nf; i++) { acc += on[i]; if (i >= ma) acc -= on[i - ma]; sm[i] = acc / Math.min(i + 1, ma); } }
  for (let i = 0; i < nf; i++) { const v = on[i] - sm[Math.min(nf - 1, i + (ma >> 1))]; on[i] = v > 0 ? v : 0; }
  // beats land where the kick lands: a low-end-weighted envelope for placing the grid
  let sOn = 0, sLo = 0; for (let i = 0; i < nf; i++) { sOn += on[i]; sLo += lowOn[i]; }
  const grid = new Float32Array(nf), kw = sLo > 0 ? (sOn / sLo) * 1.5 : 0;
  for (let i = 0; i < nf; i++) grid[i] = on[i] + lowOn[i] * kw;

  // ---- tempo: autocorrelation over 70–180 BPM with octave help + a gentle prior near 120 ----
  const sample = (arr, p) => { const i = Math.floor(p), f = p - i; return i + 1 < arr.length ? arr[i] * (1 - f) + arr[i + 1] * f : 0; };
  const ac = (lag) => { let s = 0; const lim = nf - Math.ceil(lag) - 1; for (let i = 0; i < lim; i += 2) s += on[i] * sample(on, i + lag); return s; };
  let best = 120, bestS = -1;
  const score = (bpm) => { const L = 60 * fps / bpm; const pr = Math.exp(-0.5 * Math.pow(Math.log2(bpm / 120) / 0.9, 2)); return (ac(L) + 0.5 * ac(2 * L) + 0.25 * ac(L / 2)) * pr; };
  for (let bpm = 70; bpm <= 180; bpm += 0.5) { const s = score(bpm); if (s > bestS) { bestS = s; best = bpm; } }
  // refine with a comb that also finds where the beats fall
  let fine = best, phase = 0, top = -1;
  for (let bpm = best - 1.2; bpm <= best + 1.2; bpm += 0.05) {
    const P = 60 * fps / bpm;
    for (let ph = 0; ph < P; ph += 1) {
      let s = 0; for (let t = ph; t < nf; t += P) s += sample(grid, t);
      if (s > top) { top = s; fine = bpm; phase = ph; }
    }
  }
  const bpm = Math.round(fine * 10) / 10, period = 60 / bpm;
  let beat0 = (phase + W / 2 / hop) / fps + 0.012;   // frame centre, corrected for where the flux peaks
  if (beat0 < start - 0.03) beat0 += Math.ceil((start - beat0) / period) * period;
  // how steady the beat is (0..1): electronic ≈ high, ballads ≈ low
  let onBeat = 0, all = 0; const P = 60 * fps / bpm;
  for (let i = 0; i < nf; i++) all += on[i];
  for (let t = phase; t < nf; t += P) { onBeat += Math.max(sample(on, t - 1), sample(on, t), sample(on, t + 1)); }
  const steady = Math.max(0, Math.min(1, (onBeat / (all || 1)) * P / 3));

  // ---- key: chroma from a long FFT, matched to major/minor profiles ----
  const KW = sr > 16000 ? 8192 : 4096, khop = KW / 2, kwin = hann(KW), kre = new Float32Array(KW), kim = new Float32Array(KW);
  const chroma = new Float64Array(12), binHz = sr / KW;
  const pcOf = new Int8Array(KW / 2).fill(-1), lo = Math.ceil(60 / binHz), hi = Math.min(KW / 2 - 1, Math.floor(2100 / binHz));
  for (let k = lo; k <= hi; k++) { const midi = 69 + 12 * Math.log2(k * binHz / 440); const r = Math.round(midi); if (Math.abs(midi - r) < 0.35) pcOf[k] = ((r % 12) + 12) % 12; }
  const kStart = Math.floor(start * sr), kEnd = Math.floor(end * sr) - KW;
  const step = Math.max(khop, Math.floor((kEnd - kStart) / 700) || khop);   // at most ~700 frames
  const c = new Float64Array(12);
  for (let o = kStart; o < kEnd; o += step) {
    for (let i = 0; i < KW; i++) { kre[i] = x[o + i] * kwin[i]; kim[i] = 0; }
    fft(kre, kim); c.fill(0); let tot = 0;
    for (let k = lo; k <= hi; k++) { const p = pcOf[k]; if (p < 0) continue; const m = Math.hypot(kre[k], kim[k]); c[p] += m; tot += m; }
    if (tot > 0) for (let p = 0; p < 12; p++) chroma[p] += Math.sqrt(c[p] / tot);
  }
  let kBest = -2, key = 0, minor = false;
  for (let r = 0; r < 12; r++) {
    const rot = (prof) => prof.map((_, i) => prof[(i - r + 12) % 12]);
    const a = pearson(chroma, rot(MAJ)), b = pearson(chroma, rot(MIN));
    if (a > kBest) { kBest = a; key = r; minor = false; }
    if (b > kBest) { kBest = b; key = r; minor = true; }
  }
  const cam = (minor ? CAM_MIN[key] : CAM_MAJ[key]) + (minor ? 'A' : 'B');
  return {
    v: 1, bpm, b0: +beat0.toFixed(3), key: cam, kn: NAMES[key] + (minor ? 'm' : ''), kc: +kBest.toFixed(2),
    st: +steady.toFixed(2), e: +loud.toFixed(1), ei: +eIn.toFixed(1), eo: +eOut.toFixed(1), s: +start.toFixed(2), x: +end.toFixed(2), d: +dur.toFixed(2),
  };
}
