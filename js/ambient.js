// White, pink and brown noise made in real time by the Web Audio API: an AudioWorklet computes every
// sample as it plays (nothing streamed, nothing looped). Each noise hands Da Barre a MediaStream, so it
// plays through the normal player (bar, mini player, media keys, volume, output device) like any song.

const SR = 44100;

// One generator per channel. Pink: Paul Kellet's filter. Brown: leaky integrated white noise.
function makeGen(kind) {
  let b0 = 0, b1 = 0, b2 = 0, b3 = 0, b4 = 0, b5 = 0, b6 = 0, last = 0;
  return () => {
    const w = Math.random() * 2 - 1;
    if (kind === 'white') return w * 0.25;
    if (kind === 'pink') {
      b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759; b2 = 0.969 * b2 + w * 0.153852;
      b3 = 0.8665 * b3 + w * 0.3104856; b4 = 0.55 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.016898;
      const p = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362; b6 = w * 0.115926; return p * 0.09;
    }
    last = (last + 0.02 * w) / 1.02; return last * 2.6;
  };
}
const WORKLET = `${makeGen.toString()}
class DaBarreNoise extends AudioWorkletProcessor {
  constructor(o) { super(); const k = o.processorOptions.kind; this.g = [makeGen(k), makeGen(k)]; }
  process(_, outs) { const out = outs[0]; for (let c = 0; c < out.length; c++) { const d = out[c], g = this.g[c % 2]; for (let i = 0; i < d.length; i++) d[i] = g(); } return true; }
}
registerProcessor('dabarre-noise', DaBarreNoise);`;
let workletURL = null;
const wurl = () => (workletURL ||= URL.createObjectURL(new Blob([WORKLET], { type: 'application/javascript' })));

async function noiseNode(ctx, kind) {
  if (ctx.audioWorklet) {
    try { await ctx.audioWorklet.addModule(wurl()); return new AudioWorkletNode(ctx, 'dabarre-noise', { numberOfInputs: 0, outputChannelCount: [2], processorOptions: { kind } }); }
    catch { /* fall back below */ }
  }
  // Older browsers: the same maths in a ScriptProcessor (still generated live).
  const sp = ctx.createScriptProcessor(4096, 0, 2), g = [makeGen(kind), makeGen(kind)];
  sp.onaudioprocess = (e) => { for (let c = 0; c < 2; c++) { const d = e.outputBuffer.getChannelData(c); for (let i = 0; i < d.length; i++) d[i] = g[c](); } };
  return sp;
}

export const SOUNDS = [
  { id: 'white', name: 'White Noise', desc: 'Bright and even — masks voices and clatter', grad: ['#e5e7eb', '#6b7280'] },
  { id: 'pink', name: 'Pink Noise', desc: 'Softer, like steady rain — good for sleep', grad: ['#f472b6', '#831843'] },
  { id: 'brown', name: 'Brown Noise', desc: 'Deep rumble, like a distant waterfall', grad: ['#b45309', '#422006'] }
];
export const GLYPH = {
  waves: [0, 1, 2, 3].map((i) => `<path d="M40 ${110 + i * 26} q 55 -26 110 0 t 110 0"/>`).join(''),
  drops: [[80, 70], [150, 100], [215, 60], [110, 150], [190, 170], [60, 190]].map(([x, y]) => `<path d="M${x} ${y} q -14 22 0 30 q 14 -8 0 -30z"/>`).join(''),
  flame: '<path d="M150 60 q 50 60 30 110 q 30 -10 25 -45 q 35 50 0 95 q -55 40 -110 0 q -35 -45 5 -95 q 0 35 25 45 q -25 -50 25 -110z"/>',
  bolt: '<path d="M165 40 l-55 95 h40 l-25 90 l75 -115 h-42 l30 -70z"/>',
  tree: '<path d="M150 40 l55 80 h-30 l45 60 h-140 l45 -60 h-30z"/><path d="M150 180 v45"/>',
  moon: '<path d="M175 60 a70 70 0 1 0 50 110 a55 55 0 1 1 -50 -110z"/><path d="M90 70 l4 10 l10 4 l-10 4 l-4 10 l-4 -10 l-10 -4 l10 -4z"/>',
  wind: '<path d="M40 100 h150 a25 25 0 1 0 -25 -25"/><path d="M40 140 h190 a25 25 0 1 1 -25 25"/><path d="M40 180 h110"/>',
  bird: '<path d="M60 150 q 45 -60 90 0 q 45 -60 90 0"/>',
  rings: [30, 55, 80].map((r) => `<circle cx="150" cy="125" r="${r}"/>`).join(''),
  cup: '<path d="M80 100 h120 v50 a60 60 0 0 1 -120 0z"/><path d="M200 115 h18 a20 20 0 0 1 0 40 h-18"/><path d="M110 60 q10 15 0 25 M150 55 q10 15 0 25"/>',
  noise: Array.from({ length: 13 }, (_, i) => `<path d="M${50 + i * 16} ${125 - (8 + ((i * 37) % 41))} v ${2 * (8 + ((i * 37) % 41))}"/>`).join('')
};
export const coverSVG = (name, grad, glyph) => 'data:image/svg+xml;utf8,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 300"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="${grad[0]}"/><stop offset="1" stop-color="${grad[1]}"/></linearGradient></defs><rect width="300" height="300" fill="url(#g)"/><g fill="none" stroke="#fff" stroke-opacity=".65" stroke-width="7" stroke-linecap="round" stroke-linejoin="round">${GLYPH[glyph] || GLYPH.waves}</g>${name ? `<text x="24" y="272" font-family="system-ui,Segoe UI,sans-serif" font-weight="800" font-size="28" fill="#fff">${name.replace(/&/g, '&amp;')}</text>` : ''}</svg>`);
const svgCover = (s) => coverSVG(s.name, s.grad, 'noise');

// Make a virtual track for a noise (lib.addVirtual it, then play it like a song)
export function soundTrack(s) {
  let ctx = null, dest = null;
  return {
    id: 'v:snd:' + s.id, title: s.name, artist: s.desc, album: 'Da Barre Noise', live: true, gen: true, cover: svgCover(s),
    async stream() {
      if (!ctx) {
        ctx = new (window.AudioContext || window.webkitAudioContext)({ sampleRate: SR, latencyHint: 'playback' });
        dest = ctx.createMediaStreamDestination(); const out = ctx.createGain(); out.gain.value = 0; out.connect(dest);
        (await noiseNode(ctx, s.id)).connect(out);
        out.gain.linearRampToValueAtTime(1, ctx.currentTime + 2); // gentle fade-in
      }
      return dest.stream;
    },
    suspend() { ctx?.suspend(); }, resume() { ctx?.resume(); },
    stop() { try { ctx?.close(); } catch {} ctx = null; dest = null; }
  };
}

// Save a noise as a file (for offline use / other players): N minutes, ends crossfaded so it loops seamlessly
export async function renderSound(s, secs = 600, onProgress) {
  const sr = 24000, xf = 4, n = Math.floor(secs * sr), f = xf * sr, chans = [];
  for (let c = 0; c < 2; c++) {
    const g = makeGen(s.id), o = new Float32Array(n), tail = new Float32Array(f);
    for (let i = 0; i < n; i++) o[i] = g();
    for (let i = 0; i < f; i++) tail[i] = g();
    for (let i = 0; i < f; i++) { const k = i / f; o[i] = tail[i] * (1 - k) + o[i] * k; } // tail fades into the head
    chans.push(o); onProgress?.(40 + c * 40);
    await new Promise((r) => setTimeout(r)); // let the page breathe
  }
  return wav(chans, sr);
}
function wav(chans, sr) {
  const ch = chans.length, n = chans[0].length, bytes = n * ch * 2, b = new ArrayBuffer(44 + bytes), v = new DataView(b);
  const w = (o, str) => { for (let i = 0; i < str.length; i++) v.setUint8(o + i, str.charCodeAt(i)); };
  w(0, 'RIFF'); v.setUint32(4, 36 + bytes, true); w(8, 'WAVEfmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, ch, true);
  v.setUint32(24, sr, true); v.setUint32(28, sr * ch * 2, true); v.setUint16(32, ch * 2, true); v.setUint16(34, 16, true); w(36, 'data'); v.setUint32(40, bytes, true);
  let o = 44; for (let i = 0; i < n; i++) for (let c = 0; c < ch; c++) { const x = Math.max(-1, Math.min(1, chans[c][i])); v.setInt16(o, x < 0 ? x * 0x8000 : x * 0x7fff, true); o += 2; }
  return new Blob([b], { type: 'audio/wav' });
}
export const soundCoverOf = (s) => svgCover(s);
