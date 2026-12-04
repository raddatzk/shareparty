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

async function refresh() {
  try {
    const shares = await (await fetch('/api/shares')).json();
    $('log').replaceChildren(...shares.map((s) => {
      const when = new Date(s.createdAt).toLocaleString();
      const body = s.kind === 'text' ? (s.text ?? '') : (s.title ?? s.kind);
      const item = el('div', { class: s.revokedAt ? 'item revoked' : 'item' }, [
        el('pre', { text: body }),
        el('span', { class: 'muted small', text: `${s.kind} · ${when}${s.revokedAt ? ' · withdrawn' : ''}` }),
      ]);
      return item;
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
  if (response.ok) {
    $('text').value = '';
    refresh();
  }
}

document.addEventListener('DOMContentLoaded', () => {
  $('share').addEventListener('click', share);
  refresh();
  setInterval(refresh, 3000); // polling until SSE is wired up (v0.1)
});
