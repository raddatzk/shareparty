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

function formatBytes(n) {
  const units = ['B', 'KiB', 'MiB', 'GiB'];
  let i = 0;
  while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
  return `${n.toFixed(i ? 1 : 0)} ${units[i]}`;
}

// Every result shows up on the page and in the Mac's terminal.
async function report(test, ok, detail = '') {
  $('results').prepend(el('li', { class: ok ? 'pass' : 'fail', text: `${ok ? 'PASS' : 'FAIL'} · ${test} · ${detail}` }));
  try {
    await fetch('/api/report', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ test, ok, detail: String(detail) }),
    });
  } catch (e) { /* the page shows it anyway */ }
}

// 1 · Environment
function showEnvironment() {
  const rows = [
    ['Secure context', String(window.isSecureContext)],
    ['navigator.clipboard', String(Boolean(navigator.clipboard && navigator.clipboard.writeText))],
    ['execCommand', String(typeof document.execCommand === 'function')],
    ['EventSource', String(typeof EventSource === 'function')],
    ['Origin', location.origin],
    ['Browser', navigator.userAgent],
  ];
  for (const [key, value] of rows) $('env').append(el('dt', { text: key }), el('dd', { class: 'mono', text: value }));
  report('environment', window.isSecureContext,
    `secureContext=${window.isSecureContext} clipboardAPI=${Boolean(navigator.clipboard)} origin=${location.origin} ua=${navigator.userAgent}`);
}

// 2 · Certificate
async function showInfo() {
  const info = await (await fetch('/api/info')).json();
  $('urls').textContent = info.urls.join('  ');
  $('fingerprint').textContent = info.fingerprint[0];
  $('ca-name').textContent = info.caName[0];
}

// 3 · Clipboard
async function copyWithAPI(text) {
  if (!navigator.clipboard || !navigator.clipboard.writeText) throw new Error('navigator.clipboard is not available');
  await navigator.clipboard.writeText(text);
}

function copyWithExec(text) {
  const area = el('textarea', { readonly: '', class: 'offscreen' });
  area.value = text;
  document.body.append(area);
  area.select();
  const ok = document.execCommand('copy');
  area.remove();
  if (!ok) throw new Error('execCommand returned false');
}

async function copy(text) {
  try { await copyWithAPI(text); return 'clipboard API'; } catch (e) {
    copyWithExec(text);
    return 'execCommand (API failed: ' + e.message + ')';
  }
}

function setupClipboardTests() {
  const sample = () => `shareparty clipboard test ${new Date().toLocaleTimeString()}`;
  $('copy-api').addEventListener('click', async () => {
    try { await copyWithAPI(sample()); report('copy: clipboard API', true, 'writeText resolved'); } catch (e) { report('copy: clipboard API', false, e.message); }
  });
  $('copy-exec').addEventListener('click', () => {
    try { copyWithExec(sample()); report('copy: execCommand', true, 'returned true'); } catch (e) { report('copy: execCommand', false, e.message); }
  });
}

// 4 · Upload, streamed with XHR (fetch has no upload progress)
function upload(file) {
  const bar = el('progress', { max: '100', value: '0' });
  const label = el('span', { class: 'mono small', text: `${file.name} · ${formatBytes(file.size)}` });
  $('progress').prepend(el('div', { class: 'item' }, [label, bar]));
  const start = performance.now();
  return new Promise((resolve) => {
    const xhr = new XMLHttpRequest();
    xhr.open('PUT', '/upload');
    xhr.setRequestHeader('X-Filename', encodeURIComponent(file.name));
    xhr.setRequestHeader('Content-Type', 'application/octet-stream');
    xhr.upload.onprogress = (e) => {
      if (!e.lengthComputable) return;
      bar.value = (e.loaded / e.total) * 100;
      const seconds = (performance.now() - start) / 1000;
      label.textContent = `${file.name} · ${formatBytes(e.loaded)} / ${formatBytes(e.total)} · ${formatBytes(e.loaded / seconds)}/s`;
    };
    xhr.onload = () => {
      const seconds = (performance.now() - start) / 1000;
      const ok = xhr.status === 201;
      report('upload', ok, `${file.name} ${formatBytes(file.size)} in ${seconds.toFixed(1)} s (${formatBytes(file.size / seconds)}/s), HTTP ${xhr.status}`);
      resolve();
    };
    xhr.onerror = () => { report('upload', false, `${file.name}: network error`); resolve(); };
    xhr.send(file);
  });
}

async function uploadAll(files) {
  for (const file of files) await upload(file); // one after the other
}

function setupUpload() {
  const drop = $('drop');
  $('file').addEventListener('change', (e) => { uploadAll([...e.target.files]); e.target.value = ''; });
  drop.addEventListener('dragover', (e) => { e.preventDefault(); drop.classList.add('over'); });
  drop.addEventListener('dragleave', () => drop.classList.remove('over'));
  drop.addEventListener('drop', (e) => {
    e.preventDefault();
    drop.classList.remove('over');
    uploadAll([...e.dataTransfer.files]);
  });
}

// 5 · Text
function setupText() {
  $('share').addEventListener('click', async () => {
    const text = $('text').value;
    if (!text) return;
    const response = await fetch('/api/text', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ text }),
    });
    report('share text', response.status === 201, `HTTP ${response.status}, ${text.length} characters`);
    if (response.ok) $('text').value = '';
  });
}

// State from the Mac: texts with copy buttons, uploads with download links
async function refresh() {
  const state = await (await fetch('/api/state')).json();
  $('texts').replaceChildren(...state.texts.map((t) => {
    const button = el('button', { text: 'Copy' });
    button.addEventListener('click', async () => {
      try { report('copy text', true, await copy(t.text)); } catch (e) { report('copy text', false, e.message); }
    });
    return el('div', { class: 'item' }, [
      el('pre', { text: t.text }),
      el('span', { class: 'muted small', text: `${t.from} · ${new Date(t.at).toLocaleTimeString()}` }),
      button,
    ]);
  }));
  $('uploads').replaceChildren(...state.uploads.map((u) => el('div', { class: 'item' }, [
    el('a', { href: `/files/${u.id}`, download: '', text: u.name }),
    el('span', { class: 'muted small', text: `${formatBytes(u.size)} · from ${u.from} · ${new Date(u.at).toLocaleTimeString()}` }),
  ])));
}

// 7 · Live updates
function setupEvents() {
  let reported = false;
  const source = new EventSource('/api/events');
  source.addEventListener('changed', () => {
    $('sse').textContent = 'connected';
    $('sse').className = 'badge ok';
    if (!reported) { reported = true; report('server-sent events', true, 'first event received'); }
    refresh();
  });
  source.onerror = () => { $('sse').textContent = 'reconnecting…'; $('sse').className = 'badge warn'; };
}

document.addEventListener('DOMContentLoaded', () => {
  showEnvironment();
  showInfo();
  setupClipboardTests();
  setupUpload();
  setupText();
  setupEvents();
  refresh();
});
