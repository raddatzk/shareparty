'use strict';

const $ = (id) => document.getElementById(id);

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
  if (me.needsSetup) {
    stopLiveUpdates();
    show('setup-needed');
  } else if (!me.authenticated) {
    stopLiveUpdates();
    show('login');
    $('password').focus();
  } else {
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
    $('password').value = '';
    route();
  } else if (response.status === 429) {
    error.textContent = 'Too many attempts. Wait a moment and try again.';
    error.hidden = false;
  } else {
    error.textContent = 'Wrong password.';
    error.hidden = false;
  }
}

async function logout() {
  await fetch('/api/logout', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
  });
  stopLiveUpdates();
  route();
}

function formatSize(bytes) {
  if (bytes == null) return '';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let n = bytes, i = 0;
  while (n >= 1024 && i < units.length - 1) { n /= 1024; i += 1; }
  return ` · ${i === 0 ? n : n.toFixed(1)} ${units[i]}`;
}

function itemView(s) {
  const when = new Date(s.createdAt).toLocaleString();
  const body = s.kind === 'text' ? (s.text ?? '') : (s.title ?? s.kind);
  const size = s.kind !== 'text' ? formatSize(s.size) : '';
  const children = [
    el('pre', { text: body }),
    el('span', { class: 'muted small', text: `${s.kind}${size} · ${when}${s.revokedAt ? ' · withdrawn' : ''}` }),
  ];
  // Copy/Download only while the share is active; Delete always (also clears older withdrawn entries).
  const actions = el('div', { class: 'actions' });
  if (!s.revokedAt) {
    if (s.kind === 'text') {
      const copyBtn = el('button', { class: 'link', text: 'Copy' });
      copyBtn.addEventListener('click', () => copyShare(s.id, body, copyBtn));
      actions.append(copyBtn);
    }
    if (s.kind === 'upload' || s.kind === 'fileRef') {
      const dl = el('a', { class: 'link', href: `/api/shares/${s.id}/download`, text: 'Download' });
      dl.setAttribute('download', '');
      actions.append(dl);
    }
  }
  const deleteBtn = el('button', { class: 'link danger', text: 'Delete' });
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
  button.textContent = 'Copied';
  setTimeout(() => { button.textContent = 'Copy'; }, 1500);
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
    $('log').replaceChildren(...shares.map(itemView));
  } catch (e) {
    $('log').replaceChildren(el('p', { class: 'muted', text: 'Could not load activity.' }));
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
        flashUploadStatus(`Uploaded “${file.name}”`);
        refresh();
        resolve(true);
      } else {
        error.textContent = xhr.status === 413 ? 'That file is too large.' : 'Upload failed.';
        error.hidden = false;
        resolve(false);
      }
    });
    xhr.addEventListener('error', () => {
      prog.hidden = true;
      $('upload').disabled = false;
      error.textContent = 'Upload failed.';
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
  upload(file).then((ok) => { if (ok) input.value = ''; });
}

async function share() {
  const text = $('text').value.trim();
  if (!text) return;
  const response = await fetch('/api/shares/text', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ text }),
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
  $('login-form').addEventListener('submit', login);
  $('logout').addEventListener('click', logout);
  $('retry').addEventListener('click', route);
  $('share').addEventListener('click', share);
  $('upload').addEventListener('click', uploadFromPicker);
  setupDragAndDrop();
  route();
});
