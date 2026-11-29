// "Free Music & Sounds": ad-free, free-to-stream music (Openverse / Internet Archive) + endless generated sounds.
// Everything plays through the normal player like your own songs.
import { app, lib, player, toast, go, ico, hydrate } from './core.js';
import { trackMenu, longPress } from './views.js';
import { esc, h, debounce, fmtTime } from './util.js';
import { SOUNDS, soundTrack } from './ambient.js';
import { freeSongs, freeAlbums, albumTracks, onlineOn } from './online.js';

export const GENRES = [['chill', 'Chill'], ['piano', 'Piano'], ['acoustic', 'Acoustic'], ['ambient', 'Ambient'], ['worship', 'Worship'], ['jazz', 'Jazz'], ['classical', 'Classical'], ['cinematic', 'Cinematic'], ['electronic', 'Electronic'], ['indie', 'Indie'], ['folk', 'Folk'], ['pop', 'Pop'], ['rock', 'Rock'], ['hip hop', 'Hip-hop'], ['instrumental', 'Instrumental']];
const NOTE_COVER = 'data:image/svg+xml;utf8,' + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#3b3b58"/><stop offset="1" stop-color="#1c1c28"/></linearGradient></defs><rect width="100" height="100" fill="url(#g)"/><path d="M40 68V30l30-6v36" fill="none" stroke="#a78bfa" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/><circle cx="34" cy="68" r="7" fill="#a78bfa"/><circle cx="64" cy="62" r="7" fill="#a78bfa"/></svg>');

export function playSound(id) {
  const ids = SOUNDS.map((s) => lib.addVirtual(soundTrack(s)));
  player.playList(ids, SOUNDS.findIndex((s) => s.id === id), { type: 'sounds', label: 'Da Barre Sounds' }, { shuffle: false });
}
const freeTrack = (x, src) => ({ id: 'v:free:' + x.id, title: x.title, artist: x.artist, album: x.album || src, duration: x.duration, url: x.url, cover: x.cover && /^https:/.test(x.cover) ? x.cover : NOTE_COVER, ext: true, license: x.license, link: x.link });
export function playFree(list, i, label) {
  const ids = list.map((x) => lib.addVirtual(freeTrack(x, label)));
  player.playList(ids, i, { type: 'free', label: label || 'Free music' }, { shuffle: false });
}
const soundCard = (s) => `<div class="card snd" data-snd="${s.id}"><div class="cv"><img src="${soundTrack(s).cover}" alt="" loading="lazy" class="ok"><button class="fab" data-play>${ico('play')}</button></div><b>${esc(s.name)}</b><small>${esc(s.desc)}</small><button class="ib sm card-more" title="More">${ico('more')}</button></div>`;
const songRow = (x, i) => `<div class="fm-row" data-i="${i}"><span class="fm-n">${i + 1}</span><img src="${esc(x.cover && /^https:/.test(x.cover) ? x.cover : NOTE_COVER)}" alt="" loading="lazy" onerror="this.src='${NOTE_COVER}'"><div class="fm-t"><b>${esc(x.title)}</b><small>${esc([x.artist, x.album].filter(Boolean).join(' • '))}</small></div>${x.license ? `<span class="fm-lic">${esc(x.license)}</span>` : ''}<span class="fm-d">${x.duration ? fmtTime(x.duration) : ''}</span><button class="ib sm fm-more" title="More">${ico('more')}</button></div>`;
const albumCard = (a, i) => `<div class="card fa" data-a="${i}"><div class="cv"><img src="${esc(a.cover)}" alt="" loading="lazy" onload="this.classList.add('ok')" onerror="this.src='${NOTE_COVER}'"><button class="fab" data-play>${ico('play')}</button></div><b>${esc(a.title)}</b><small>${esc(a.artist)}</small></div>`;

const soundMenu = (id, at) => { const s = SOUNDS.find((x) => x.id === id); if (!s) return; trackMenu([lib.addVirtual(soundTrack(s))], at); };
const songMenu = (list, i, label, at) => { const id = lib.addVirtual(freeTrack(list[i], label)); trackMenu([id], at); };
function wireMenus(el, getList, getLabel) {
  el.addEventListener('contextmenu', (e) => {
    const s = e.target.closest('[data-snd]'), r = e.target.closest('.fm-row'); if (!s && !r) return; e.preventDefault();
    if (s) soundMenu(s.dataset.snd, { x: e.clientX, y: e.clientY }); else songMenu(getList(r), +r.dataset.i, getLabel(), { x: e.clientX, y: e.clientY });
  });
  longPress(el, (e) => { const s = e.target.closest('[data-snd]'), r = e.target.closest('.fm-row'); if (s) soundMenu(s.dataset.snd, { x: 0, y: 0 }); else if (r) songMenu(getList(r), +r.dataset.i, getLabel(), { x: 0, y: 0 }); });
  el.addEventListener('click', (e) => {
    const b = e.target.closest('.fm-more, .card-more'); if (!b) return; e.stopPropagation();
    const s = b.closest('[data-snd]'), r = b.closest('.fm-row');
    if (s) soundMenu(s.dataset.snd, { el: b }); else if (r) songMenu(getList(r), +r.dataset.i, getLabel(), { el: b });
  }, true);
}
export function homeSoundsRow() {
  const el = h(`<div><div class="sec"><h2>Focus & sleep sounds</h2><a data-go="listen">Free music & sounds</a></div><div class="grid row">${SOUNDS.map(soundCard).join('')}</div></div>`);
  el.addEventListener('click', (e) => { const c = e.target.closest('[data-snd]'); if (c) playSound(c.dataset.snd); const a = e.target.closest('a[data-go]'); if (a) go(a.dataset.go); });
  wireMenus(el, () => [], () => '');
  return el;
}

export function renderListen({ tag } = {}) {
  tag = tag || 'chill';
  const off = !onlineOn('freemusic');
  const el = h(`<div class="page listen">
    <div class="page-h"><h1>Free Music & Sounds</h1></div>
    <div class="sec"><h2>Free music</h2><small class="sec-note">No ads, free to stream — Creative Commons music via Openverse and the Internet Archive</small></div>
    <div class="radio-bar"><label class="tb-search radio-q">${ico('search')}<input placeholder="Search free music…" spellcheck="false"></label></div>
    <div class="chips radio-tags">${GENRES.map(([k, l]) => `<a class="chip ${k === tag ? 'on' : ''}" data-tag="${esc(k)}">${l}</a>`).join('')}</div>
    <div class="fm-songs"></div>
    <div class="sec"><h2>Free albums</h2></div>
    <div class="grid fa-grid"></div>
    <div class="sec"><h2>Endless sounds</h2><small class="sec-note">Made live on your device — no internet needed, never repeats</small></div>
    <div class="grid snd-grid">${SOUNDS.map(soundCard).join('')}</div>
  </div>`);
  const songsEl = el.querySelector('.fm-songs'), albumsEl = el.querySelector('.fa-grid');
  let songs = [], albums = [], label = '';
  const spin = '<div class="tree-empty"><span class="spin"></span> Finding music…</div>';
  const load = async (q) => {
    if (off) { songsEl.innerHTML = albumsEl.innerHTML = '<div class="tree-empty">Free music is off. Turn it on in Settings → Online.</div>'; return; }
    songsEl.innerHTML = spin; albumsEl.innerHTML = spin;
    label = q.tag ? (GENRES.find((x) => x[0] === q.tag)?.[1] || q.tag) : `“${q.q}”`;
    const [s, a] = await Promise.all([freeSongs(q).catch(() => []), freeAlbums(q).catch(() => [])]);
    songs = s; albums = a;
    const none = `<div class="tree-empty">Nothing found${navigator.onLine ? '' : ' — you look offline'}.</div>`;
    songsEl.innerHTML = songs.length ? songs.map(songRow).join('') : none;
    albumsEl.innerHTML = albums.length ? albums.map(albumCard).join('') : none;
  };
  load({ tag });
  el.querySelector('.radio-tags').addEventListener('click', (e) => { const c = e.target.closest('[data-tag]'); if (!c) return; el.querySelectorAll('.radio-tags .chip').forEach((x) => x.classList.toggle('on', x === c)); el.querySelector('.radio-q input').value = ''; load({ tag: c.dataset.tag }); });
  el.querySelector('.radio-q input').addEventListener('input', debounce((e) => { const v = e.target.value.trim(); if (v.length > 1) { el.querySelectorAll('.radio-tags .chip').forEach((x) => x.classList.remove('on')); load({ q: v }); } }, 500));
  el.addEventListener('click', async (e) => {
    if (e.target.closest('.fm-more, .card-more')) return;
    const s = e.target.closest('[data-snd]'); if (s) { playSound(s.dataset.snd); return; }
    if (e.target.closest('.fm-more, .card-more')) return;
    const r = e.target.closest('.fm-row'); if (r) { playFree(songs, +r.dataset.i, label + ' • free music'); return; }
    const a = e.target.closest('[data-a]'); if (!a) return; const al = albums[+a.dataset.a];
    if (e.target.closest('[data-play]')) { const tr = await albumTracks(al.id); if (tr.length) playFree(tr, 0, al.title); else toast('This album has no playable files'); }
    else go('freealbum', { id: al.id, title: al.title, artist: al.artist, cover: al.cover });
  });
  wireMenus(el, () => songs, () => label + ' • free music');
  hydrate(el);
  return el;
}

export function renderFreeAlbum({ id, title, artist, cover }) {
  const el = h(`<div class="page">
    <div class="hero"><div class="hero-art"><img src="${esc(cover || NOTE_COVER)}" alt="" onerror="this.src='${NOTE_COVER}'"></div><div class="hero-info"><div class="kind">Free album</div><h1>${esc(title || id)}</h1><div class="stats">${esc(artist || '')}</div></div></div>
    <div class="actions"><button class="bigplay">${ico('play')}</button><button class="pill fa-add">${ico('download')}Add album to library</button><a class="pill fa-link">${ico('ext')}Internet Archive</a></div>
    <div class="fm-songs"><div class="tree-empty"><span class="spin"></span> Loading tracks…</div></div></div>`);
  let tracks = [];
  albumTracks(id).then((t) => { tracks = t; el.querySelector('.fm-songs').innerHTML = t.length ? t.map(songRow).join('') : '<div class="tree-empty">No playable files in this album.</div>'; }).catch(() => {});
  el.querySelector('.bigplay').onclick = () => tracks.length && playFree(tracks, 0, title);
  el.querySelector('.fa-link').onclick = () => app.P.openURL?.(`https://archive.org/details/${encodeURIComponent(id)}`);
  el.querySelector('.fa-add').onclick = async () => {
    if (!tracks.length) return; const S = await import('./save.js');
    const ids = await S.addFreeToLibrary(tracks.map((x) => freeTrack(x, title)));
    const n = lib.createNode('playlist', title, null, { desc: `${artist || ''} — free album from the Internet Archive` }); lib.addToPlaylist(n.id, ids); toast(`Saved “${title}” as a playlist`);
  };
  wireMenus(el, () => tracks, () => title);
  el.addEventListener('click', (e) => { if (e.target.closest('.fm-more')) return; const r = e.target.closest('.fm-row'); if (r) playFree(tracks, +r.dataset.i, title); });
  return el;
}
