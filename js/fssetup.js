// Freesound key setup, one step at a time: links to open, a copy block for every field of
// Freesound's "Create new API credentials" form, and a paste box that checks the key before saving.
import { app, toast, ico, modal, closeLayer, copyText } from './core.js';
import { esc } from './util.js';

export const FS_FORM = {
  name: 'Da Barre',
  url: 'https://frenchbear1.github.io/Da-Barre/get/',
  callback: 'https://freesound.org/home/app_permissions/permission_granted/',
  description: 'Personal use in the Da Barre music player: I search Freesound for Creative Commons 0 (public domain) sleep and focus sounds like rain, ocean waves and campfires, and stream or save them for my own listening. Search only, no uploads.'
};

const copyBlock = (label, value, note = '') => `<div class="fsw-field"><div class="fsw-label">${label}${note ? `<span>${note}</span>` : ''}</div>
  <div class="fsw-copy"><code>${esc(value)}</code><button class="pill solid sm" data-copy="${esc(value)}">${ico('copy')}<span>Copy</span></button></div></div>`;
const linkBtn = (url, label) => `<button class="pill fsw-link" data-url="${url}">${ico('ext')}<span>${label}</span></button>`;

const STEPS = [
  { t: 'Make a free Freesound account', b: () => `<p>Freesound is a free library of sounds people share. Make an account (or sign in if you have one), then click the confirmation link in the email they send you.</p>
      <div class="fsw-row">${linkBtn('https://freesound.org/home/register/', 'Sign up')}${linkBtn('https://freesound.org/home/login/', 'Sign in')}</div>` },
  { t: 'Open the API key form', b: () => `<p>Open this page and scroll down to <b>Create new API credentials</b>.</p>
      <div class="fsw-row">${linkBtn('https://freesound.org/apiv2/apply/', 'Open freesound.org/apiv2/apply')}</div>` },
  { t: 'Fill in Name and URL', b: () => `<p>Copy each one into the matching box on the Freesound page.</p>
      ${copyBlock('Name', FS_FORM.name, 'required')}${copyBlock('URL', FS_FORM.url, 'optional')}` },
  { t: 'Fill in Callback URL', b: () => `<p>Da Barre doesn't use the sign-in redirect, so Freesound asks for this address of theirs:</p>
      ${copyBlock('Callback URL', FS_FORM.callback)}` },
  { t: 'Fill in Description', b: () => `<p>Freesound asks what you'll use the key for. Copy this:</p>${copyBlock('Description', FS_FORM.description, 'required')}` },
  { t: 'Accept and request', b: () => `<p>Tick <b>Check this box to accept the terms of use of the Freesound API</b>, then press <b>Request new access credentials</b>.</p>
      <p class="fsw-dim">A new line appears in the table at the top of the page.</p>` },
  { t: 'Copy your key and paste it here', b: () => `<p>In that table, copy the long code under <b>Client secret/Api key</b> (not the shorter Client id) and paste it below.</p>
      <div class="fsw-key"><input class="inp" type="password" placeholder="Paste your key" spellcheck="false"><button class="pill" data-paste>${ico('import')}<span>Paste</span></button></div>
      <p class="fsw-msg"></p>` }
];

/** Opens the walkthrough. `onDone` runs after a key is saved. */
export function freesoundSetup(onDone) {
  let i = 0;
  const m = modal(`<h2><span class="fsw-title"></span><button class="ib sm" data-close>${ico('x')}</button></h2>
    <div class="fsw-dots">${STEPS.map(() => '<i></i>').join('')}</div>
    <div class="fsw-body"></div>
    <div class="row"><button class="pill" data-back>Back</button><button class="pill solid" data-next>Next</button></div>`);
  m.classList.add('fsw');
  const body = m.querySelector('.fsw-body'), next = m.querySelector('[data-next]'), back = m.querySelector('[data-back]');
  const draw = () => {
    m.querySelector('.fsw-title').textContent = `Step ${i + 1} of ${STEPS.length}: ${STEPS[i].t}`;
    body.innerHTML = STEPS[i].b();
    m.querySelectorAll('.fsw-dots i').forEach((d, k) => d.classList.toggle('on', k <= i));
    back.style.visibility = i ? '' : 'hidden';
    next.textContent = i === STEPS.length - 1 ? 'Check & save' : 'Next';
    body.querySelector('input')?.focus();
  };
  const save = async () => {
    const input = body.querySelector('input'), msg = body.querySelector('.fsw-msg');
    const key = input.value.trim();
    if (key.length < 20) { msg.textContent = 'That looks too short. Copy the Client secret/Api key, not the Client id.'; return; }
    msg.textContent = 'Checking with Freesound…'; next.disabled = true;
    try {
      const r = await fetch(`https://freesound.org/apiv2/search/text/?query=rain&page_size=1&fields=id&token=${encodeURIComponent(key)}`);
      if (r.status === 401 || r.status === 403) { msg.textContent = 'Freesound didn’t accept that key. Check you copied the Client secret/Api key.'; return; }
    } catch { /* offline: save anyway, it's checked on first use */ }
    finally { next.disabled = false; }
    app.S.freesoundKey = key; app.saveS();
    closeLayer(); toast('Freesound connected 🎉'); onDone?.();
  };
  m.addEventListener('click', async (e) => {
    const u = e.target.closest('[data-url]'); if (u) { app.P.openURL(u.dataset.url); return; }
    const c = e.target.closest('[data-copy]'); if (c) { await copyText(c.dataset.copy); c.querySelector('span').textContent = 'Copied'; c.classList.add('done'); return; }
    if (e.target.closest('[data-paste]')) { try { body.querySelector('input').value = (await navigator.clipboard.readText()).trim(); } catch { toast('Press Ctrl+V in the box'); } return; }
    if (e.target.closest('[data-back]') && i > 0) { i--; draw(); return; }
    if (e.target.closest('[data-next]')) { if (i < STEPS.length - 1) { i++; draw(); } else save(); }
  });
  m.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target.matches('input')) save(); });
  draw();
}
