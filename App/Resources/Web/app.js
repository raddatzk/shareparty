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
  if (!s.revokedAt) {
    const actions = el('div', { class: 'actions' });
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
    const withdrawBtn = el('button', { class: 'link danger', text: 'Withdraw' });
    withdrawBtn.addEventListener('click', () => withdrawShare(s.id));
    actions.append(withdrawBtn);
    children.push(actions);
  }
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

async function withdrawShare(id) {
  const response = await fetch(`/api/shares/${id}/withdraw`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
  });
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

function uploadFile() {
  const input = $('file');
  const file = input.files[0];
  const error = $('upload-error');
  error.hidden = true;
  if (!file) return;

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
    if (xhr.status === 401) { route(); return; }
    if (xhr.status === 201) {
      input.value = '';
      refresh();
    } else if (xhr.status === 413) {
      error.textContent = 'That file is too large.';
      error.hidden = false;
    } else {
      error.textContent = 'Upload failed.';
      error.hidden = false;
    }
  });
  xhr.addEventListener('error', () => {
    prog.hidden = true;
    $('upload').disabled = false;
    error.textContent = 'Upload failed.';
    error.hidden = false;
  });
  xhr.send(file);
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

document.addEventListener('DOMContentLoaded', () => {
  $('login-form').addEventListener('submit', login);
  $('logout').addEventListener('click', logout);
  $('retry').addEventListener('click', route);
  $('share').addEventListener('click', share);
  $('upload').addEventListener('click', uploadFile);
  route();
});
