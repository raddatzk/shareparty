'use strict';

const $ = (id) => document.getElementById(id);
const { t } = SPI18n; // the page's texts in the browser's language (i18n.js)

// Content-encryption state (CONCEPT.md "Content encryption"): whether the Mac has it on, and the
// content key for this tab session once unwrapped. Both off/null when the layer is disabled.
const state = { encryption: false, contentKey: null };

function el(tag, props = {}, children = []) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key === 'text') node.textContent = value; // never innerHTML
    else if (key === 'class') node.className = value;
    else node.setAttribute(key, value);
  }
  for (const child of children) node.append(child);
  return node;
}

/// Shows exactly one of the top-level sections.
function show(id) {
  for (const section of ['loading', 'setup-needed', 'login', 'app']) {
    $(section).hidden = section !== id;
  }
}

let eventSource = null;

function startLiveUpdates() {
  refresh();
  if (eventSource) return;
  // Server-Sent Events: the server pushes a "changed" event on every store change; we re-fetch.
  eventSource = new EventSource('/api/events');
  eventSource.addEventListener('changed', refresh);
}

function stopLiveUpdates() {
  if (eventSource) { eventSource.close(); eventSource = null; }
}

/// Decides what to render from the server's view of the session.
async function route() {
  show('loading');
  let me;
  try {
    me = await (await fetch('/api/me')).json();
  } catch (e) {
    show('setup-needed');
    return;
  }
  state.encryption = !!me.encryption;
  if (me.needsSetup) {
    stopLiveUpdates();
    show('setup-needed');
  } else if (!me.authenticated) {
    stopLiveUpdates();
    show('login');
    $('password').focus();
  } else {
    // With encryption on, the app needs the content key. It lives in sessionStorage for the tab; if it
    // isn't there (a fresh tab), ask for the password again to unlock it, even though the session is
    // still valid.
    if (state.encryption) {
      state.contentKey = await SPCrypto.recallKey();
      if (!state.contentKey) {
        stopLiveUpdates();
        show('login');
        $('login-hint').hidden = false;
        $('password').focus();
        return;
      }
    } else {
      state.contentKey = null;
      SPCrypto.forgetKey();
    }
    show('app');
    startLiveUpdates();
  }
}

async function login(event) {
  event.preventDefault();
  const error = $('login-error');
  error.hidden = true;
  const response = await fetch('/api/login', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      password: $('password').value,
      deviceName: $('device-name').value.trim(),
    }),
  });
  if (response.ok) {
    const password = $('password').value;
    $('password').value = '';
    if (state.encryption) {
      try {
        const blob = await (await fetch('/api/content-key')).arrayBuffer();
        state.contentKey = await SPCrypto.unwrapContentKey(blob, password);
        await SPCrypto.rememberKey(state.contentKey);
      } catch (e) {
        error.textContent = t('unlockFailed');
        error.hidden = false;
        return;
      }
    }
    $('login-hint').hidden = true;
    route();
  } else if (response.status === 429) {
    error.textContent = t('tooManyAttempts');
    error.hidden = false;
  } else {
    error.textContent = t('wrongPassword');
    error.hidden = false;
  }
}

async function logout() {
  await fetch('/api/logout', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
  });
  stopLiveUpdates();
  SPCrypto.forgetKey();
  state.contentKey = null;
  route();
}

function formatSize(bytes) {
  if (bytes == null) return '';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let n = bytes, i = 0;
  while (n >= 1024 && i < units.length - 1) { n /= 1024; i += 1; }
  return ` · ${i === 0 ? n : n.toLocaleString(undefined, { minimumFractionDigits: 1, maximumFractionDigits: 1 })} ${units[i]}`;
}

// Web links in shared text (CONCEPT.md "Links in shared text"): only http://, https:// and www.,
// the same rules as LinkDetector in the app. Trailing sentence punctuation and closing brackets
// without an opening partner in the link are left out.
const LINK_PATTERN = /(?:https?:\/\/|www\.)[^\s<>"'`]+/gi;

function trimLink(link) {
  const pairs = { ')': '(', ']': '[', '}': '{' };
  const count = (s, c) => s.split(c).length - 1;
  while (link.length > 0) {
    const last = link[link.length - 1];
    if ('.,;:!?'.includes(last)) link = link.slice(0, -1);
    else if (pairs[last] && count(link, last) > count(link, pairs[last])) link = link.slice(0, -1);
    else break;
  }
  return link;
}

function linkHref(link) {
  try {
    const url = new URL(/^www\./i.test(link) ? `https://${link}` : link);
    return (url.protocol === 'http:' || url.protocol === 'https:') && url.hostname ? url.href : null;
  } catch (e) {
    return null;
  }
}

/// Appends `text` to `parent` as text nodes and <a> elements for its links. User content only ever
/// goes through textContent/text nodes, and an href is set only for a parsed http(s) URL.
function appendLinkified(parent, text) {
  let at = 0;
  for (const match of text.matchAll(LINK_PATTERN)) {
    const link = trimLink(match[0]);
    const href = link && linkHref(link);
    if (!href) continue;
    if (match.index > at) parent.append(text.slice(at, match.index));
    parent.append(el('a', { href, target: '_blank', rel: 'noopener noreferrer', text: link }));
    at = match.index + link.length;
  }
  if (at < text.length) parent.append(text.slice(at));
}

function itemView(s) {
  const when = new Date(s.createdAt).toLocaleString();
  const body = s.kind === 'text' ? (s.text ?? '') : (s.title ?? s.kind);
  const size = s.kind !== 'text' ? formatSize(s.size) : '';
  const kinds = { text: t('kindText'), upload: t('kindUpload'), fileRef: t('kindFileRef') };
  const kind = kinds[s.kind] ?? s.kind;
  const pre = el('pre');
  if (s.kind === 'text' && !s.revokedAt) appendLinkified(pre, body);
  else pre.textContent = body;
  const children = [
    pre,
    el('span', { class: 'muted small', text: `${kind}${size} · ${when}${s.revokedAt ? ` · ${t('withdrawn')}` : ''}` }),
  ];
  // Copy/Download only while the share is active; Delete always (also clears older withdrawn entries).
  const actions = el('div', { class: 'actions' });
  if (!s.revokedAt) {
    if (s.kind === 'text') {
      const copyBtn = el('button', { class: 'link', text: t('copy') });
      copyBtn.addEventListener('click', () => copyShare(s.id, body, copyBtn));
      actions.append(copyBtn);
    }
    if (s.kind === 'upload' || s.kind === 'fileRef') {
      if (state.encryption) {
        // Encrypted: the browser must decrypt before saving, so a plain link won't do — stream it
        // through the service worker instead (see secureDownload).
        const dl = el('button', { class: 'link', text: t('download') });
        dl.addEventListener('click', () => secureDownload(s, dl));
        actions.append(dl);
      } else {
        const dl = el('a', { class: 'link', href: `/api/shares/${s.id}/download`, text: t('download') });
        dl.setAttribute('download', '');
        actions.append(dl);
      }
    }
  }
  const deleteBtn = el('button', { class: 'link danger', text: t('delete') });
  deleteBtn.addEventListener('click', () => deleteShare(s.id));
  actions.append(deleteBtn);
  children.push(actions);
  return el('div', { class: s.revokedAt ? 'item revoked' : 'item' }, children);
}

async function copyShare(id, text, button) {
  try {
    await navigator.clipboard.writeText(text);
  } catch (e) {
    // Fallback for browsers without the async clipboard API in this context.
    const area = el('textarea', {});
    area.value = text;
    document.body.append(area);
    area.select();
    document.execCommand('copy');
    area.remove();
  }
  button.textContent = t('copied');
  setTimeout(() => { button.textContent = t('copy'); }, 1500);
  // Record the pickup; ignore failures, the copy already happened.
  fetch(`/api/shares/${id}/copied`, { method: 'POST', headers: { 'Content-Type': 'application/json' } })
    .then(() => refresh());
}

// Deletes a share for good: it disappears from the log, and an uploaded file is removed from the Mac.
async function deleteShare(id) {
  const response = await fetch(`/api/shares/${id}`, { method: 'DELETE' });
  if (response.status === 401) { route(); return; }
  refresh();
}

async function refresh() {
  try {
    const response = await fetch('/api/shares');
    if (response.status === 401) { route(); return; } // session expired
    const shares = await response.json();
    // When encryption is on, a text share's content arrives as ciphertext; decrypt it for display.
    if (state.encryption && state.contentKey) {
      for (const share of shares) {
        if (share.kind === 'text' && share.text) {
          try { share.text = await SPCrypto.openText(state.contentKey, share.text); }
          catch (e) { share.text = t('cannotDecrypt'); }
        }
      }
    }
    $('log').replaceChildren(...shares.map(itemView));
  } catch (e) {
    $('log').replaceChildren(el('p', { class: 'muted', text: t('activityFailed') }));
  }
}

let uploadStatusTimer = null;

/// Briefly confirms a successful upload, then fades the message out on its own.
function flashUploadStatus(message) {
  const node = $('upload-status');
  if (!node) return;
  node.textContent = message; // textContent: the file name is user content, never innerHTML
  node.hidden = false;
  clearTimeout(uploadStatusTimer);
  uploadStatusTimer = setTimeout(() => { node.hidden = true; }, 3000);
}

/// Uploads one File, streaming it to /api/shares/upload with progress. Resolves true on success.
/// Used by both the file picker and drag-and-drop.
function upload(file) {
  return new Promise((resolve) => {
    const error = $('upload-error');
    error.hidden = true;

    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/shares/upload');
    xhr.setRequestHeader('X-Filename', encodeURIComponent(file.name));
    xhr.setRequestHeader('Content-Type', file.type || 'application/octet-stream');

    const prog = $('progress');
    prog.hidden = false;
    prog.value = 0;
    $('upload').disabled = true;

    xhr.upload.addEventListener('progress', (e) => {
      if (e.lengthComputable) prog.value = (e.loaded / e.total) * 100;
    });
    xhr.addEventListener('load', () => {
      prog.hidden = true;
      $('upload').disabled = false;
      if (xhr.status === 401) { route(); resolve(false); return; }
      if (xhr.status === 201) {
        flashUploadStatus(t('uploaded', { name: file.name }));
        refresh();
        resolve(true);
      } else {
        error.textContent = xhr.status === 413 ? t('tooLarge') : t('uploadFailed');
        error.hidden = false;
        resolve(false);
      }
    });
    xhr.addEventListener('error', () => {
      prog.hidden = true;
      $('upload').disabled = false;
      error.textContent = t('uploadFailed');
      error.hidden = false;
      resolve(false);
    });
    xhr.send(file);
  });
}

function uploadFromPicker() {
  const input = $('file');
  const file = input.files[0];
  if (!file) return;
  const run = state.encryption ? secureUpload : upload;
  run(file).then((ok) => { if (ok) input.value = ''; });
}

async function share() {
  const text = $('text').value.trim();
  if (!text) return;
  const payload = state.encryption ? await SPCrypto.sealText(state.contentKey, text) : text;
  const response = await fetch('/api/shares/text', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ text: payload }),
  });
  if (response.status === 401) { route(); return; }
  if (response.ok) {
    $('text').value = '';
    refresh();
  }
}

/// Lets a file be dropped anywhere on the page to put it into the file picker, instead of the browser
/// navigating to it or dropping its path into the text field. The drop only stages the file (its name
/// then shows next to the picker); the upload happens when the user confirms with the Upload button.
/// Only reacts to file drags, and only while logged in.
function setupDragAndDrop() {
  const isFileDrag = (e) => Array.from(e.dataTransfer?.types || []).includes('Files');
  let depth = 0; // dragenter/leave fire per element; count them so the overlay clears cleanly

  document.addEventListener('dragenter', (e) => {
    if (!isFileDrag(e) || $('app').hidden) return;
    e.preventDefault();
    depth += 1;
    document.body.classList.add('dragging');
  });
  document.addEventListener('dragover', (e) => {
    if (!isFileDrag(e) || $('app').hidden) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'copy';
  });
  document.addEventListener('dragleave', (e) => {
    if (!isFileDrag(e)) return;
    depth = Math.max(0, depth - 1);
    if (depth === 0) document.body.classList.remove('dragging');
  });
  document.addEventListener('drop', (e) => {
    if (!isFileDrag(e)) return;
    e.preventDefault(); // stop the browser from opening the file / inserting its path
    depth = 0;
    document.body.classList.remove('dragging');
    const files = e.dataTransfer.files;
    if ($('app').hidden || !files || !files.length) return;
    // Stage the drop into the file picker rather than uploading at once, so the name is shown for
    // review and the upload only runs on the Upload click. The picker is single-file: take the first.
    const input = $('file');
    const staged = new DataTransfer();
    staged.items.add(files[0]);
    input.files = staged.files;
    $('upload').focus();
  });
}

document.addEventListener('DOMContentLoaded', () => {
  SPI18n.apply(document);
  $('login-form').addEventListener('submit', login);
  $('logout').addEventListener('click', logout);
  $('retry').addEventListener('click', route);
  $('share').addEventListener('click', share);
  $('upload').addEventListener('click', uploadFromPicker);
  setupDragAndDrop();
  route();
});


// --- content encryption: upload and download --------------------------------------------------------

// Whether this browser can send a streaming fetch request body (Chromium can, over HTTP/2 — which the
// server now speaks; Safari/Firefox can't yet). Decides the encrypted-upload path below.
const supportsRequestStreaming = (() => {
  try {
    let duplexAccessed = false;
    const request = new Request('http://x', {
      method: 'POST', body: new ReadableStream(),
      get duplex() { duplexAccessed = true; return 'half'; },
    });
    return duplexAccessed && !request.headers.has('Content-Type');
  } catch (e) {
    return false;
  }
})();

/// A readable stream that seals `file` frame by frame, so an encrypted upload of any size streams to
/// disk-on-the-Mac without being held in memory. Reports progress as a fraction.
function sealingStream(file, key, onProgress) {
  const id = SPCrypto.newMessageID();
  const total = file.size;
  const chunks = Math.max(1, Math.ceil(total / SPCrypto.CHUNK));
  let index = 0;
  let offset = 0;
  let headerSent = false;
  return new ReadableStream({
    async pull(controller) {
      if (!headerSent) { controller.enqueue(SPCrypto.streamHeader(id)); headerSent = true; }
      if (index >= chunks) { controller.close(); return; }
      const end = Math.min(offset + SPCrypto.CHUNK, total);
      const plaintext = new Uint8Array(await file.slice(offset, end).arrayBuffer());
      const isLast = index === chunks - 1;
      const sealed = await SPCrypto.sealChunk(key, plaintext, id, index, isLast);
      controller.enqueue(SPCrypto.framedChunk(sealed, isLast));
      offset = end;
      index += 1;
      if (onProgress) onProgress(offset / (total || 1));
    },
  });
}

/// Encrypted upload. On Chromium it streams the sealed frames straight through (any size); elsewhere
/// it seals the whole file in memory first, capped so a huge file can't exhaust it. Resolves true on
/// success.
const BUFFERED_UPLOAD_CAP = 200 * 1024 * 1024;
async function secureUpload(file) {
  const error = $('upload-error');
  error.hidden = true;
  const prog = $('progress');
  const headers = { 'X-Filename': encodeURIComponent(file.name), 'Content-Type': 'application/octet-stream' };
  prog.hidden = false;
  prog.value = 0;
  $('upload').disabled = true;
  try {
    let response;
    if (supportsRequestStreaming) {
      const body = sealingStream(file, state.contentKey, (f) => { prog.value = f * 100; });
      response = await fetch('/api/shares/upload', { method: 'POST', headers, body, duplex: 'half' });
    } else {
      if (file.size > BUFFERED_UPLOAD_CAP) {
        error.textContent = t('encryptLimit');
        error.hidden = false;
        prog.hidden = true;
        $('upload').disabled = false;
        return false;
      }
      const sealed = await SPCrypto.sealBytes(state.contentKey, new Uint8Array(await file.arrayBuffer()));
      prog.value = 60;
      response = await fetch('/api/shares/upload', { method: 'POST', headers, body: sealed });
    }
    prog.value = 100;
    prog.hidden = true;
    $('upload').disabled = false;
    if (response.status === 401) { route(); return false; }
    if (response.ok) { flashUploadStatus(t('uploaded', { name: file.name })); refresh(); return true; }
    error.textContent = response.status === 413 ? t('tooLarge') : t('uploadFailed');
    error.hidden = false;
    return false;
  } catch (e) {
    prog.hidden = true;
    $('upload').disabled = false;
    error.textContent = t('uploadFailed');
    error.hidden = false;
    return false;
  }
}

let swController = null;

/// Registers the download service worker once and returns the worker that controls this page, or null
/// if service workers are unavailable (then an encrypted download can't be offered).
async function ensureServiceWorker() {
  if (swController) return swController;
  if (!('serviceWorker' in navigator)) return null;
  try {
    await navigator.serviceWorker.register('/sw.js');
  } catch (e) {
    return null;
  }
  await navigator.serviceWorker.ready;
  if (navigator.serviceWorker.controller) { swController = navigator.serviceWorker.controller; return swController; }
  // A just-installed worker claims the page asynchronously; wait briefly for it to take control.
  swController = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve(null), 3000);
    navigator.serviceWorker.addEventListener('controllerchange', () => {
      clearTimeout(timer);
      resolve(navigator.serviceWorker.controller);
    }, { once: true });
  });
  return swController;
}

/// A navigation to the synthetic download URL; the service worker answers it with the attachment.
function navigateDownload(handle) {
  const a = el('a', { href: `/__download/${encodeURIComponent(handle)}` });
  document.body.appendChild(a);
  a.click();
  a.remove();
}

/// Encrypted download: fetch the sealed stream, decrypt it chunk by chunk here, and push the plaintext
/// to the service worker, which saves it to disk. Credit-based (one chunk per "pull"), so a large file
/// is never held in memory on either side.
async function secureDownload(share, button) {
  if (!state.contentKey) { route(); return; }
  const sw = await ensureServiceWorker();
  if (!sw) {
    const error = $('upload-error');
    error.textContent = t('cannotStream');
    error.hidden = false;
    return;
  }
  if (button) button.disabled = true;

  const response = await fetch(`/api/shares/${share.id}/download`);
  if (response.status === 401) { route(); return; }
  if (!response.ok) { if (button) button.disabled = false; return; }

  const decoder = new SPCrypto.StreamDecoder(state.contentKey);
  const reader = response.body.getReader();
  const plaintext = (async function* () {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      for (const chunk of await decoder.push(value)) yield chunk;
    }
    decoder.finish();
  })();

  const handle = crypto.randomUUID();
  const channel = new MessageChannel();
  const port = channel.port1;
  let keepalive = null;
  const cleanup = () => {
    clearInterval(keepalive);
    port.onmessage = null;
    port.close();
    if (button) button.disabled = false;
  };
  port.onmessage = async (event) => {
    const msg = event.data;
    if (msg.type === 'sp-dl-ack') { navigateDownload(handle); return; }
    if (msg.type === 'sp-dl-pull') {
      try {
        const { value, done } = await plaintext.next();
        if (done) { port.postMessage({ type: 'sp-dl-end' }); return; }
        const buf = value.slice().buffer; // a standalone buffer to transfer
        port.postMessage({ type: 'sp-dl-data', buf }, [buf]);
      } catch (e) {
        port.postMessage({ type: 'sp-dl-error', error: String(e) });
        cleanup();
      }
    } else if (msg.type === 'sp-dl-done') {
      cleanup();
      refresh(); // the download was logged server-side; reflect the new pickup
    } else if (msg.type === 'sp-dl-cancel') {
      try { await reader.cancel(); } catch (e) { /* already done */ }
      cleanup();
    }
  };

  sw.postMessage({
    type: 'sp-dl-register',
    handle,
    size: Number(share.size) || 0,
    name: share.title || 'download',
    mime: share.contentType || 'application/octet-stream',
  }, [channel.port2]);
  keepalive = setInterval(() => sw.postMessage({ type: 'sp-keepalive' }), 10000);
}
