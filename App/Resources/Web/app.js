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

let pollTimer = null;

function startPolling() {
  refresh();
  if (!pollTimer) pollTimer = setInterval(refresh, 3000); // until SSE is wired up (v0.1)
}

function stopPolling() {
  if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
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
    stopPolling();
    show('setup-needed');
  } else if (!me.authenticated) {
    stopPolling();
    show('login');
    $('password').focus();
  } else {
    show('app');
    startPolling();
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
  stopPolling();
  route();
}

async function refresh() {
  try {
    const response = await fetch('/api/shares');
    if (response.status === 401) { route(); return; } // session expired
    const shares = await response.json();
    $('log').replaceChildren(...shares.map((s) => {
      const when = new Date(s.createdAt).toLocaleString();
      const body = s.kind === 'text' ? (s.text ?? '') : (s.title ?? s.kind);
      return el('div', { class: s.revokedAt ? 'item revoked' : 'item' }, [
        el('pre', { text: body }),
        el('span', { class: 'muted small', text: `${s.kind} · ${when}${s.revokedAt ? ' · withdrawn' : ''}` }),
      ]);
    }));
  } catch (e) {
    $('log').replaceChildren(el('p', { class: 'muted', text: 'Could not load activity.' }));
  }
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
  route();
});
