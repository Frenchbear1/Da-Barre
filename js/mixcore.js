// Mix engine core (no DOM): Camelot math, song ordering, transition presets and their automation curves.
// Shared by the player (to perform transitions) and the Mix page (to draw them).

export const VOL = {
  smooth: 'Smooth crossfade', overlap: 'Overlap', fadecut: 'Fade in, cut out', center: 'Center cut', dip: 'Fade in, fade out',
};
export const EQ = { center: 'Bass swap in the middle', end: 'Bass swap at the end', bands: '3-band handoff', none: 'None' };
export const FLT = {
  hphalf: 'High-pass the outgoing song', lplp: 'Low-pass in and out', hphp: 'High-pass in and out', lphp: 'Low-pass in, high-pass out', none: 'None',
};

// beats = how long the handoff lasts, in beats of the outgoing song
export const PRESETS = {
  fade: { name: 'Fade', vol: 'smooth', eq: 'center', flt: 'none', beats: 16, desc: 'A clean, even crossfade' },
  rise: { name: 'Rise', vol: 'overlap', eq: 'end', flt: 'lphp', beats: 32, desc: 'The next song opens up as this one lifts away' },
  blend: { name: 'Blend', vol: 'overlap', eq: 'bands', flt: 'none', beats: 32, desc: 'Long beat-matched blend, band by band' },
  wave: { name: 'Wave', vol: 'overlap', eq: 'center', flt: 'lplp', beats: 16, desc: 'Muffled in, muffled out, swap in the middle' },
  melt: { name: 'Melt', vol: 'dip', eq: 'center', flt: 'hphp', beats: 16, desc: 'Thins out, then the next song thickens in' },
  slam: { name: 'Slam', vol: 'center', eq: 'none', flt: 'none', beats: 2, desc: 'Hard cut right on the beat' },
  dissolve: { name: 'Dissolve', vol: 'fadecut', eq: 'end', flt: 'hphalf', beats: 16, desc: 'This song washes out while the next fades up' },
  surge: { name: 'Surge', vol: 'fadecut', eq: 'end', flt: 'hphalf', beats: 8, desc: 'A quick, punchy wash into the drop' },
  afterglow: { name: 'Afterglow', vol: 'smooth', eq: 'center', flt: 'none', beats: 48, desc: 'Long and slow, for winding down' },
  none: { name: 'No transition', vol: 'center', eq: 'none', flt: 'none', beats: 0, desc: 'Songs play back to back' },
};
export const PRESET_ORDER = ['auto', 'fade', 'rise', 'blend', 'wave', 'melt', 'slam', 'dissolve', 'surge', 'afterglow', 'none'];

// ---------- Camelot ----------
export const camParse = (k) => { const m = /^(\d{1,2})([AB])$/.exec(k || ''); return m ? { n: +m[1], l: m[2] } : null; };
const wheel = (a, b) => { const d = Math.abs(a - b) % 12; return Math.min(d, 12 - d); };
/** 0 = same key, 1 = perfect neighbour, 2 = energy-boost step, 3+ = clash */
export function keyDist(a, b) {
  const x = camParse(a), y = camParse(b); if (!x || !y) return 1.5;
  const w = wheel(x.n, y.n);
  if (x.l === y.l) return w === 0 ? 0 : w === 1 ? 1 : w === 2 ? 2.2 : w === 7 ? 2.4 : 3 + w * 0.3;
  return w === 0 ? 1 : w === 1 ? 2 : 3.2 + w * 0.3;
}
export const keyMatch = (a, b) => { const d = keyDist(a, b); return d <= 1 ? 'good' : d <= 2.4 ? 'ok' : 'clash'; };
export const camHue = (k) => { const x = camParse(k); return x ? ((x.n - 1) * 30 + 15) % 360 : 0; };

/** best tempo ratio between two songs, treating half and double time as the same groove */
export function tempoFit(a, b) {
  if (!a || !b) return { r: 1, pct: 0, rate: 1 };
  let best = { r: 1, pct: Infinity };
  for (const r of [1, 2, 0.5]) { const pct = Math.abs(Math.log((b * r) / a)) * 100; if (pct < best.pct) best = { r, pct }; }
  best.rate = a / (b * best.r);   // speed the incoming song plays at to lock to the outgoing one
  return best;
}

export function pairCost(A, B) {
  if (!A || !B) return 5;
  const t = tempoFit(A.bpm, B.bpm);
  return keyDist(A.key, B.key) + t.pct * 0.22 + (t.r !== 1 ? 0.35 : 0) + Math.abs((A.eo ?? A.e) - (B.ei ?? B.e)) * 0.04;
}

/** Order songs so each one flows into the next. Keeps the first song first; unanalyzed songs go at the end. */
export function orderForMix(ids, info) {
  const known = ids.filter((id) => info(id)), rest = ids.filter((id) => !info(id));
  if (known.length < 3) return known.concat(rest);
  const n = known.length, A = known.map(info);
  const cost = (i, j) => (pairCost(A[i], A[j]) + pairCost(A[j], A[i])) / 2;
  // greedy nearest neighbour from the first song
  const used = new Uint8Array(n), path = [0]; used[0] = 1;
  for (let s = 1; s < n; s++) {
    const cur = path[s - 1]; let bj = -1, bc = Infinity;
    for (let j = 0; j < n; j++) if (!used[j]) { const c = cost(cur, j); if (c < bc) { bc = c; bj = j; } }
    path.push(bj); used[bj] = 1;
  }
  // 2-opt polish (time-boxed so big playlists stay snappy)
  const t0 = performance.now(); let improved = true;
  while (improved && performance.now() - t0 < 250) {
    improved = false;
    for (let i = 1; i < n - 1; i++) {
      for (let k = i + 1; k < n; k++) {
        const a = path[i - 1], b = path[i], c = path[k], d = path[k + 1];
        const before = cost(a, b) + (d != null ? cost(c, d) : 0);
        const after = cost(a, c) + (d != null ? cost(b, d) : 0);
        if (after + 1e-6 < before) { path.splice(i, k - i + 1, ...path.slice(i, k + 1).reverse()); improved = true; }
      }
      if (performance.now() - t0 > 250) break;
    }
  }
  return path.map((i) => known[i]).concat(rest);
}

/** What "Auto" picks for a pair of songs */
export function autoPreset(A, B) {
  if (!A || !B) return 'fade';
  const t = tempoFit(A.bpm, B.bpm), k = keyDist(A.key, B.key);
  const lift = (B.ei ?? B.e) - (A.eo ?? A.e);
  const steady = Math.min(A.st ?? 0.5, B.st ?? 0.5) > 0.35;
  if (t.pct <= 4 && k <= 1 && steady) return lift > 4 ? 'rise' : 'blend';
  if (t.pct <= 8 && steady) return lift > 5 ? 'surge' : k > 2 ? 'wave' : 'rise';
  if (lift > 6) return 'slam';
  if (lift < -6) return (A.bpm || 120) < 100 ? 'afterglow' : 'melt';
  return t.pct > 12 ? 'dissolve' : 'fade';
}

/** Resolve the saved setting for a pair into a full transition description */
export function resolveTransition(A, B, saved = {}) {
  const pk = saved.p && saved.p !== 'auto' ? saved.p : autoPreset(A, B);
  const p = PRESETS[pk] || PRESETS.fade;
  const t = tempoFit(A?.bpm, B?.bpm);
  const canMatch = !!(A?.bpm && B?.bpm) && t.pct <= 8;
  return {
    preset: pk, auto: !saved.p || saved.p === 'auto',
    vol: saved.vol || p.vol, eq: saved.eq || p.eq, flt: saved.flt || p.flt,
    beats: saved.beats ?? p.beats,
    beatmatch: canMatch && (saved.bm ?? true),
    canMatch, rate: canMatch ? t.rate : 1, tempo: t,
  };
}

/** Where to start the handoff (in the outgoing song) and where the next song starts, in seconds */
export function timing(A, B, tr, durA) {
  const bpm = A?.bpm || 120, P = 60 / bpm;
  const end = Math.min(durA || Infinity, A?.x || durA || 0);
  let D = tr.preset === 'none' ? 0.04 : Math.max(0.05, Math.min(32, tr.beats * P));
  let outAt = end - D;
  if (A?.bpm && A.b0 != null && tr.preset !== 'none') {
    // land on the beat, and on a bar when the handoff is long
    const bar = tr.beats >= 8 ? 4 : 1;
    const k = Math.floor((outAt - A.b0) / P / bar) * bar;
    const snapped = A.b0 + k * P; if (snapped > 4) outAt = snapped;
  }
  outAt = Math.max(0, outAt);
  let inAt = 0;
  if (B) inAt = B.b0 != null && tr.beatmatch && B.b0 - (B.s || 0) < 10 ? B.b0 : (B.s || 0);
  return { outAt, inAt: Math.max(0, inAt), D: Math.max(0.04, Math.min(D, (end - outAt) + 0.5)) };
}

// ---------- automation curves ----------
const clamp = (v) => (v < 0 ? 0 : v > 1 ? 1 : v);
const ramp = (t, a, b) => clamp((t - a) / (b - a || 1e-6));
const S = (u) => Math.sin(u * Math.PI / 2);
const expF = (u, f0, f1) => f0 * Math.pow(f1 / f0, clamp(u));
const KILL = -26;
export const NEUTRAL = { g: 1, low: 0, mid: 0, high: 0, hp: 10, lp: 22000 };

/** Value of every control for both songs at progress t (0..1). out = song ending, in = song starting. */
export function curvesAt(tr, t) {
  const out = { ...NEUTRAL }, inn = { ...NEUTRAL };
  switch (tr.vol) {
    case 'smooth': out.g = Math.cos(t * Math.PI / 2); inn.g = S(t); break;
    case 'overlap': inn.g = S(ramp(t, 0, 0.3)); out.g = S(1 - ramp(t, 0.7, 1)); break;
    case 'fadecut': inn.g = S(ramp(t, 0, 0.92)); out.g = t < 0.97 ? 1 : 0; break;
    case 'center': out.g = t < 0.5 ? 1 : 0; inn.g = t < 0.5 ? 0 : 1; break;
    case 'dip': out.g = S(1 - ramp(t, 0, 0.6)); inn.g = S(ramp(t, 0.4, 1)); break;
  }
  switch (tr.eq) {
    case 'center': { const u = ramp(t, 0.47, 0.53); inn.low = KILL * (1 - u); out.low = KILL * u; break; }
    case 'end': { const u = ramp(t, 0.84, 0.9); inn.low = KILL * (1 - u); out.low = KILL * u; break; }
    case 'bands':
      inn.high = KILL * (1 - ramp(t, 0, 0.3)); inn.mid = KILL * (1 - ramp(t, 0.3, 0.6)); inn.low = KILL * (1 - ramp(t, 0.62, 0.68));
      out.low = KILL * ramp(t, 0.62, 0.68); out.mid = KILL * ramp(t, 0.66, 0.9); out.high = KILL * ramp(t, 0.8, 1);
      break;
  }
  switch (tr.flt) {
    case 'hphalf': out.hp = expF(ramp(t, 0.5, 1), 10, 1400); break;
    case 'lplp': inn.lp = expF(ramp(t, 0, 0.5), 350, 22000); out.lp = expF(ramp(t, 0.5, 1), 22000, 350); break;
    case 'hphp': inn.hp = expF(ramp(t, 0, 0.5), 1600, 10); out.hp = expF(ramp(t, 0.5, 1), 10, 1600); break;
    case 'lphp': inn.lp = expF(ramp(t, 0, 0.5), 350, 22000); out.hp = expF(ramp(t, 0.5, 1), 10, 1400); break;
  }
  return { out, in: inn };
}

/** Sampled curves for Web Audio setValueCurveAtTime: { out: {g:[...], ...}, in: {...} } */
export function sampleCurves(tr, n = 96) {
  const keys = Object.keys(NEUTRAL), res = { out: {}, in: {} };
  for (const side of ['out', 'in']) for (const k of keys) res[side][k] = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const c = curvesAt(tr, i / (n - 1));
    for (const k of keys) { res.out[k][i] = c.out[k]; res.in[k][i] = c.in[k]; }
  }
  // the song that's starting must end every control exactly at neutral
  for (const k of keys) res.in[k][n - 1] = NEUTRAL[k];
  res.out.g[n - 1] = Math.min(res.out.g[n - 1], 0.0001);
  return res;
}
