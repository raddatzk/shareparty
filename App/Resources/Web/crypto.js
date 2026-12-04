'use strict';

// Page-side content encryption (CONCEPT.md "Content encryption"). Mirrors Swift `ContentCrypto`
// byte-for-byte — the same conformance vector pins both — using only `crypto.subtle` (AES-256-GCM,
// PBKDF2), so there is no dependency and no WASM and the strict CSP is untouched. The service worker
// holds no key; all crypto happens here on the page.
//
// Wire formats (see ContentCrypto.swift):
//   content frame: "SPc1" ‖ id(8) ‖ chunk*   where chunk = isLast(1) ‖ u32be(len) ‖ (ciphertext‖tag)
//     nonce = id ‖ u32be(index);  AAD = id ‖ u32be(index) ‖ isLast(1)
//   key envelope:  "SPk1" ‖ u32be(rounds) ‖ salt(16) ‖ nonce(12) ‖ (ciphertext‖tag);  AAD = "SPk1"
const SPCrypto = (() => {
  const te = new TextEncoder();
  const td = new TextDecoder();
  const MAGIC = te.encode('SPc1');
  const WRAP_MAGIC = te.encode('SPk1');
  const ID_BYTES = 8;
  const TAG_BYTES = 16;
  const CHUNK = 1 << 20; // 1 MiB plaintext per frame — must match ContentCrypto.chunkSize

  const concat = (arrays) => {
    let n = 0;
    for (const a of arrays) n += a.length;
    const out = new Uint8Array(n);
    let o = 0;
    for (const a of arrays) { out.set(a, o); o += a.length; }
    return out;
  };
  const u32be = (n) => new Uint8Array([(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]);
  const readU32be = (b, o) => ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) >>> 0;
  const eq = (a, b) => a.length === b.length && a.every((v, i) => v === b[i]);
  const randomBytes = (n) => crypto.getRandomValues(new Uint8Array(n));
  const b64enc = (bytes) => { let s = ''; for (const x of bytes) s += String.fromCharCode(x); return btoa(s); };
  const b64dec = (str) => { const s = atob(str); const b = new Uint8Array(s.length); for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i); return b; };

  const nonce = (id, index) => concat([id, u32be(index)]);
  const aad = (id, index, isLast) => concat([id, u32be(index), new Uint8Array([isLast ? 1 : 0])]);

  const sealChunk = async (key, plain, id, index, isLast) =>
    new Uint8Array(await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv: nonce(id, index), additionalData: aad(id, index, isLast) }, key, plain));

  const openChunk = (key, sealed, id, index, isLast) =>
    crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: nonce(id, index), additionalData: aad(id, index, isLast) }, key, sealed)
      .then((pt) => new Uint8Array(pt));

  // One frame per chunk; `isLast ‖ u32be(len) ‖ sealed`.
  const framedChunk = (sealed, isLast) => concat([new Uint8Array([isLast ? 1 : 0]), u32be(sealed.length), sealed]);

  async function sealBytes(key, bytes) {
    const id = randomBytes(ID_BYTES);
    const chunks = Math.max(1, Math.ceil(bytes.length / CHUNK));
    const parts = [MAGIC, id];
    for (let i = 0; i < chunks; i++) {
      const start = i * CHUNK;
      const isLast = i === chunks - 1;
      const sealed = await sealChunk(key, bytes.subarray(start, Math.min(start + CHUNK, bytes.length)), id, i, isLast);
      parts.push(framedChunk(sealed, isLast));
    }
    return concat(parts);
  }

  async function openBytes(key, framed) {
    if (framed.length < MAGIC.length + ID_BYTES || !eq(framed.subarray(0, 4), MAGIC)) throw new Error('malformed');
    const id = framed.slice(4, 4 + ID_BYTES);
    let o = 4 + ID_BYTES;
    const out = [];
    let index = 0;
    for (;;) {
      if (o + 5 > framed.length) throw new Error('truncated');
      const isLast = framed[o] === 1;
      const len = readU32be(framed, o + 1);
      o += 5;
      if (o + len > framed.length) throw new Error('truncated');
      out.push(await openChunk(key, framed.subarray(o, o + len), id, index, isLast));
      o += len;
      if (isLast) break;
      index += 1;
    }
    if (o !== framed.length) throw new Error('malformed');
    return concat(out);
  }

  const sealText = async (key, text) => b64enc(await sealBytes(key, te.encode(text)));
  const openText = async (key, b64) => td.decode(await openBytes(key, b64dec(b64)));

  // Reassembles a sealed stream (the download) that arrives in arbitrary network buffers, emitting the
  // plaintext of each chunk as it completes. Mirrors Swift's FrameDecoder; caps a chunk at the frame
  // size so a crafted length can't force a huge allocation.
  class StreamDecoder {
    constructor(key) { this.key = key; this.buf = new Uint8Array(0); this.id = null; this.index = 0; this.done = false; }
    async push(bytes) {
      if (this.done) throw new Error('data after end');
      this.buf = concat([this.buf, bytes]);
      const out = [];
      for (;;) {
        if (!this.id) {
          if (this.buf.length < MAGIC.length + ID_BYTES) break;
          if (!eq(this.buf.subarray(0, 4), MAGIC)) throw new Error('malformed');
          this.id = this.buf.slice(4, 4 + ID_BYTES);
          this.buf = this.buf.slice(4 + ID_BYTES);
          continue;
        }
        if (this.buf.length < 5) break;
        const isLast = this.buf[0] === 1;
        const len = readU32be(this.buf, 1);
        if (len < TAG_BYTES || len > CHUNK + TAG_BYTES) throw new Error('malformed');
        if (this.buf.length < 5 + len) break;
        out.push(await openChunk(this.key, this.buf.subarray(5, 5 + len), this.id, this.index, isLast));
        this.buf = this.buf.slice(5 + len);
        if (isLast) { this.done = true; break; }
        this.index += 1;
      }
      return out;
    }
    finish() {
      if (!this.done) throw new Error('truncated');
      if (this.buf.length) throw new Error('trailing bytes');
    }
  }

  // --- key envelope ---------------------------------------------------------

  async function unwrapContentKey(blob, password) {
    const b = new Uint8Array(blob);
    if (b.length < 4 + 4 + 16 + 12 + TAG_BYTES || !eq(b.subarray(0, 4), WRAP_MAGIC)) throw new Error('malformed wrap');
    const rounds = readU32be(b, 4);
    const salt = b.subarray(8, 24);
    const iv = b.subarray(24, 36);
    const ct = b.subarray(36);
    const base = await crypto.subtle.importKey('raw', te.encode(password), 'PBKDF2', false, ['deriveKey']);
    const wrapKey = await crypto.subtle.deriveKey(
      { name: 'PBKDF2', salt, iterations: rounds, hash: 'SHA-256' }, base,
      { name: 'AES-GCM', length: 256 }, false, ['decrypt']);
    const raw = await crypto.subtle.decrypt({ name: 'AES-GCM', iv, additionalData: WRAP_MAGIC }, wrapKey, ct);
    // Extractable so it can be kept in sessionStorage across a reload within the tab.
    return crypto.subtle.importKey('raw', raw, 'AES-GCM', true, ['encrypt', 'decrypt']);
  }

  // The content key for the tab session. Kept in sessionStorage so a reload doesn't force a re-login;
  // sessionStorage is origin-scoped and cleared when the tab closes, and the key is the same one the
  // Mac holds. Cleared on logout.
  const KEY_SS = 'sp_content_key';
  const rememberKey = async (key) =>
    sessionStorage.setItem(KEY_SS, b64enc(new Uint8Array(await crypto.subtle.exportKey('raw', key))));
  const recallKey = async () => {
    const s = sessionStorage.getItem(KEY_SS);
    return s ? crypto.subtle.importKey('raw', b64dec(s), 'AES-GCM', true, ['encrypt', 'decrypt']) : null;
  };
  const forgetKey = () => sessionStorage.removeItem(KEY_SS);

  return {
    CHUNK, ID_BYTES, MAGIC, concat, u32be, framedChunk, sealChunk,
    newMessageID: () => randomBytes(ID_BYTES),
    streamHeader: (id) => concat([MAGIC, id]),
    sealBytes, openBytes, sealText, openText, StreamDecoder,
    unwrapContentKey, rememberKey, recallKey, forgetKey, b64enc, b64dec,
  };
})();
