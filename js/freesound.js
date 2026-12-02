// Freesound.org (REST API v2): public-domain sleep & focus sounds. Only `license:"Creative Commons 0"`
// results are used, and the previews["preview-hq-mp3"] file is what streams (or downloads).
// Key: Settings › Online › Freesound key, or (Windows app) the FREESOUND_API_KEY environment variable.
import { app } from './core.js';
import { getJSON } from './online.js';
import { coverSVG } from './ambient.js';

const enc = encodeURIComponent;
export const CATEGORIES = [
  { id: 'rain', name: 'Rain', q: 'rain', grad: ['#3b82f6', '#1e293b'], glyph: 'drops' },
  { id: 'storm', name: 'Thunderstorm', q: 'thunderstorm rain', grad: ['#64748b', '#0f172a'], glyph: 'bolt' },
  { id: 'ocean', name: 'Ocean waves', q: 'ocean waves', grad: ['#06b6d4', '#0e7490'], glyph: 'waves' },
  { id: 'fire', name: 'Campfire', q: 'campfire crackling', grad: ['#f97316', '#7c2d12'], glyph: 'flame' },
  { id: 'stream', name: 'River & stream', q: 'stream water', grad: ['#10b981', '#065f46'], glyph: 'waves' },
  { id: 'forest', name: 'Forest', q: 'forest ambience', grad: ['#22c55e', '#14532d'], glyph: 'tree' },
  { id: 'night', name: 'Night & crickets', q: 'night crickets', grad: ['#6366f1', '#0b1026'], glyph: 'moon' },
  { id: 'birds', name: 'Birdsong', q: 'birdsong morning', grad: ['#eab308', '#713f12'], glyph: 'bird' },
  { id: 'wind', name: 'Wind', q: 'wind howling', grad: ['#94a3b8', '#334155'], glyph: 'wind' },
  { id: 'train', name: 'Train ride', q: 'train interior', grad: ['#a78bfa', '#312e81'], glyph: 'rings' },
  { id: 'cafe', name: 'Café', q: 'cafe ambience', grad: ['#d97706', '#451a03'], glyph: 'cup' },
  { id: 'fan', name: 'Fan', q: 'fan noise', grad: ['#64748b', '#1e293b'], glyph: 'rings' }
];
export const SEARCH_CAT = { id: 'search', name: 'Sounds', grad: ['#8b5cf6', '#1e1b4b'], glyph: 'waves' };
export const catCover = (c, withName = true) => coverSVG(withName ? c.name : '', c.grad, c.glyph);

export async function fsKey() {
  const k = (app.S.freesoundKey || '').trim(); if (k) return k;
  if (app.isDesktop && window.Neutralino?.os?.getEnv) { try { const v = (await window.Neutralino.os.getEnv('FREESOUND_API_KEY')) || ''; if (v.trim()) return v.trim(); } catch {} }
  return '';
}

const tidy = (name) => (name || 'Sound').replace(/\.(wav|mp3|flac|ogg|aiff?|m4a)$/i, '').replace(/_/g, ' ').replace(/\s{2,}/g, ' ').trim() || name;

// → [{ id, name, user, duration, url }]; throws { code: 'nokey' | 'badkey' | 'offline' }
/** Settings › Online › Freesound sounds (on unless turned off). */
export const fsEnabled = () => app.S.online?.freesound !== false;

export async function searchSounds(query, { page = 1, sort = 'score', min = 20 } = {}) {
  const key = await fsKey(); if (!key) throw Object.assign(new Error('Add a Freesound key'), { code: 'nokey' });
  const filter = `license:"Creative Commons 0" duration:[${min} TO *]`;
  const url = `https://freesound.org/apiv2/search/text/?query=${enc(query)}&filter=${enc(filter)}&sort=${sort}&fields=id,name,username,duration,previews,license&page_size=30&page=${page}&token=${enc(key)}`;
  let j;
  try { j = await getJSON(url, { timeout: 15000 }); }
  catch (e) { const m = String(e.message || e); throw Object.assign(new Error(m), { code: /40[13]/.test(m) ? 'badkey' : /429/.test(m) ? 'busy' : /\b[45]\d\d\b/.test(m) ? 'server' : 'offline' }); }
  return (j?.results || [])
    .filter((x) => /publicdomain\/zero/.test(x.license || '') && x.previews?.['preview-hq-mp3']) // strictly CC0
    .map((x) => ({ id: x.id, name: tidy(x.name), user: x.username || '', duration: x.duration || 0, url: x.previews['preview-hq-mp3'] }));
}

// A virtual track for a Freesound sound (plays on repeat; ⋯ menu can download it)
export const fsTrack = (x, cat) => ({
  id: 'v:fs:' + x.id, title: x.name, artist: x.user ? `${x.user} · Freesound` : 'Freesound', album: cat.name, duration: x.duration,
  url: x.url, cover: catCover(cat, false), ext: true, loop: true, license: 'CC0 (public domain)', link: `https://freesound.org/s/${x.id}/`, genre: 'Ambient'
});
