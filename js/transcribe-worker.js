// Runs Whisper (speech-to-text) entirely on this device via transformers.js. The model downloads once, then is cached.
let asr = null;
self.onmessage = async (e) => {
  const { audio, model, words } = e.data;
  try {
    if (!asr) {
      const { pipeline, env } = await import('https://cdn.jsdelivr.net/npm/@xenova/transformers@2.17.2');
      env.allowLocalModels = false;
      asr = await pipeline('automatic-speech-recognition', model || 'Xenova/whisper-base.en', {
        quantized: true,
        progress_callback: (p) => { if (p.status === 'progress' && p.file?.endsWith('.onnx')) self.postMessage({ type: 'download', pct: p.progress || 0 }); }
      });
    }
    self.postMessage({ type: 'listening' });
    // The song is cut into 30 s windows (5 s overlap) here, and each window's own start time is added to its
    // timestamps. Letting the library chunk long audio made later timestamps creep early, so lyrics rushed more
    // and more as the song went on. Each word is kept by the window it sits in the middle of.
    const SR = 16000, WIN = 30, HOP = 25, n = audio.length, total = Math.max(1, Math.ceil(Math.max(0, n / SR - (WIN - HOP)) / HOP));
    const chunks = []; let done = 0, text = '';
    for (let s0 = 0; s0 < n; s0 += HOP * SR) {
      const seg = audio.slice(s0, Math.min(n, s0 + WIN * SR)); if (seg.length < SR * 0.4) break;
      const off = s0 / SR, last = s0 + HOP * SR >= n - SR * 0.4;
      const own0 = s0 === 0 ? -Infinity : off + (WIN - HOP) / 2, own1 = last ? Infinity : off + HOP + (WIN - HOP) / 2;
      let out; try { out = await asr(seg, { return_timestamps: words ? 'word' : true }); } catch (err) { if (!words) throw err; out = await asr(seg, { return_timestamps: true }); }
      for (const c of out.chunks || []) {
        const a0 = c.timestamp?.[0], a1 = c.timestamp?.[1];
        if (a0 == null) continue;
        const t0 = a0 + off; if (t0 < own0 || t0 >= own1) continue;
        chunks.push({ text: c.text, timestamp: [t0, a1 == null ? null : a1 + off] }); text += c.text;
      }
      done++; self.postMessage({ type: 'progress', pct: Math.min(99, (done / total) * 100) });
      if (last) break;
    }
    self.postMessage({ type: 'done', chunks, text });
  } catch (err) { self.postMessage({ type: 'error', message: String(err?.message || err) }); }
};
