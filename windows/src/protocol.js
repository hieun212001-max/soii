'use strict';
// Giao thức Soi v1. Mô tả đầy đủ ở docs/giao-thuc.md; bản Swift nằm ở ios/Shared/Handshake.swift.
const crypto = require('crypto');

const VERSION = 1;
const DIGITS = 6;
const MAX_PLAIN = 4096;
const MAX_SEALED = 8 * 1024 * 1024;
const X25519_SPKI = Buffer.from('302a300506032b656e032100', 'hex');

const T = { CONTROL: 1, CONFIG: 2, VIDEO: 3, AUDIO: 4 };

function frame(payload) {
  const head = Buffer.allocUnsafe(4);
  head.writeUInt32BE(payload.length);
  return Buffer.concat([head, payload]);
}

/** Cắt dòng TCP thành từng gói [độ dài 4 byte][nội dung]. */
class Deframer {
  constructor(limit) { this.limit = limit; this.chunks = []; this.size = 0; }
  push(chunk) { this.chunks.push(chunk); this.size += chunk.length; }
  peek(n) {
    if (this.chunks[0].length < n) this.chunks = [Buffer.concat(this.chunks)];
    return this.chunks[0];
  }
  next() {
    if (this.size < 4) return null;
    const len = this.peek(4).readUInt32BE(0);
    if (len > this.limit) throw new Error('frame too large');
    if (this.size < 4 + len) return null;
    const all = this.chunks.length > 1 ? Buffer.concat(this.chunks) : this.chunks[0];
    const rest = all.subarray(4 + len);
    this.chunks = rest.length ? [rest] : [];
    this.size = rest.length;
    return all.subarray(4, 4 + len);
  }
}

const hmac = (key, ...parts) => {
  const h = crypto.createHmac('sha256', key);
  for (const p of parts) h.update(p);
  return h.digest();
};
const hkdf = (ikm, salt, info) => Buffer.from(crypto.hkdfSync('sha256', ikm, salt, info, 32));
const same = (a, b) => a.length === b.length && crypto.timingSafeEqual(a, b);

function newKeyPair() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('x25519');
  return { privateKey, raw: publicKey.export({ type: 'spki', format: 'der' }).subarray(-32) };
}
function ecdh(privateKey, rawPeer) {
  if (rawPeer.length !== 32) throw new Error('bad key');
  const publicKey = crypto.createPublicKey({ key: Buffer.concat([X25519_SPKI, rawPeer]), format: 'der', type: 'spki' });
  return crypto.diffieHellman({ privateKey, publicKey });
}
const transcript = (a, b) => crypto.createHash('sha256').update(a).update(b).digest();

/** Cam kết cho một chữ số: HMAC(nonce, transcript | vai | vị trí | chữ số). */
function commitment(nonce, tr, role, i, digit) {
  return hmac(nonce, tr, Buffer.from([role.charCodeAt(0), i, digit.charCodeAt(0)]));
}

function sessionKeys(ikm, tr) {
  return {
    confirm: hkdf(ikm, tr, 'soi confirm'),
    phone: hkdf(ikm, tr, 'soi phone->pc'),
    pc: hkdf(ikm, tr, 'soi pc->phone'),
  };
}

class Sealer {
  constructor(key) { this.key = key; this.n = 0n; }
  nonce() { const b = Buffer.alloc(12); b.writeBigUInt64BE(this.n++, 4); return b; }
  seal(type, body) {
    const c = crypto.createCipheriv('aes-256-gcm', this.key, this.nonce());
    return Buffer.concat([c.update(Buffer.from([type])), c.update(body), c.final(), c.getAuthTag()]);
  }
}
class Opener extends Sealer {
  open(sealed) {
    if (sealed.length < 17) throw new Error('short packet');
    const d = crypto.createDecipheriv('aes-256-gcm', this.key, this.nonce(), { authTagLength: 16 });
    d.setAuthTag(sealed.subarray(-16));
    const plain = Buffer.concat([d.update(sealed.subarray(0, -16)), d.final()]);
    return { type: plain[0], body: plain.subarray(1) };
  }
}

module.exports = {
  VERSION, DIGITS, MAX_PLAIN, MAX_SEALED, T, frame, Deframer, hmac, hkdf, same,
  newKeyPair, ecdh, transcript, commitment, sessionKeys, Sealer, Opener,
};
