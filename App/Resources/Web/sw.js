'use strict';

// Streaming-download service worker (CONCEPT.md "Content encryption"; pattern from the sibling veyq
// project's src/web/src/sw/). It holds NO key and does NO crypto: the page decrypts and pushes
// plaintext over a MessagePort, one chunk per "pull", and this worker answers a single navigation to
// `/__download/<handle>` with an attachment whose body streams that plaintext straight to disk. The
// credit (one pull → one chunk) makes the browser's write-to-disk speed the backpressure, so a large
// file never buffers here. A stream that errors fails the download rather than saving a short file.

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

const sessions = new Map(); // handle -> { size, name, mime, port }

self.addEventListener('message', (event) => {
  const msg = event.data;
  if (!msg || typeof msg !== 'object') return;
  if (msg.type === 'sp-handshake') {
    event.ports[0]?.postMessage({ type: 'sp-handshake-ack' });
  } else if (msg.type === 'sp-dl-register') {
    sessions.set(msg.handle, { size: msg.size, name: msg.name, mime: msg.mime, port: event.ports[0] });
    event.ports[0].postMessage({ type: 'sp-dl-ack' });
  }
  // 'sp-keepalive' needs no handling; receiving a message is what keeps an idle worker alive.
});

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (url.origin !== self.location.origin || !url.pathname.startsWith('/__download/')) return;
  const handle = decodeURIComponent(url.pathname.slice('/__download/'.length));
  const session = sessions.get(handle);
  if (!session) { event.respondWith(new Response('gone', { status: 410 })); return; }
  sessions.delete(handle); // one navigation per handle

  const { port, size, name, mime } = session;
  const body = new ReadableStream({
    pull(controller) {
      return new Promise((resolve) => {
        port.onmessage = (e) => {
          const m = e.data;
          if (m.type === 'sp-dl-data') { controller.enqueue(new Uint8Array(m.buf)); resolve(); }
          else if (m.type === 'sp-dl-end') { controller.close(); port.postMessage({ type: 'sp-dl-done' }); resolve(); }
          else if (m.type === 'sp-dl-error') { controller.error(new Error(m.error || 'download failed')); resolve(); }
        };
        port.postMessage({ type: 'sp-dl-pull' });
      });
    },
    cancel() { port.postMessage({ type: 'sp-dl-cancel' }); },
  });

  const headers = new Headers({
    'Content-Type': mime || 'application/octet-stream',
    'Content-Disposition': contentDisposition(name),
    'Cache-Control': 'no-store',
  });
  if (Number.isFinite(size) && size >= 0) headers.set('Content-Length', String(size));
  event.respondWith(new Response(body, { headers }));
});

// An `attachment` disposition with an ASCII fallback and an RFC 5987 UTF-8 name, with control and
// path characters stripped so the name can't split the header or forge an extension.
function contentDisposition(rawName) {
  const name = String(rawName || 'download')
    .replace(/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g, '')
    .replace(/[\\/]/g, '_')
    .slice(0, 200) || 'download';
  const ascii = name.replace(/[^\x20-\x7e]/g, '_').replace(/["\\%]/g, '_');
  const utf8 = encodeURIComponent(name).replace(/['()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  return `attachment; filename="${ascii}"; filename*=UTF-8''${utf8}`;
}
