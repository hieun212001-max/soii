'use strict';
// iPhone giả lập ở mức giao thức, dùng cho kiểm thử.
const net = require('net');
const crypto = require('crypto');
const { EventEmitter } = require('events');
const P = require('../src/protocol');
const b64 = (b) => b.toString('base64');

class PhoneClient extends EventEmitter {
  constructor({ id = 'phone-1', name = 'iPhone của Lan', role = 'app', psk = null, code = null }) {
    super(); Object.assign(this, { id, name, role, psk, code }); this.stage = 'hello';
  }
  connect(port, host = '127.0.0.1') {
    this.inbox = new P.Deframer(P.MAX_SEALED);
    this.sock = net.connect(port, host, () => {
      this.pair = P.newKeyPair();
      this.mine = Buffer.from(JSON.stringify({ t: 'hello', v: 1, role: this.role, id: this.id, name: this.name, pub: b64(this.pair.raw), nonce: b64(crypto.randomBytes(16)), paired: !!this.psk }));
      this.raw(this.mine);
    });
    this.sock.on('data', (d) => { this.inbox.push(d); let m; while ((m = this.inbox.next())) this.onMsg(m); });
    this.sock.on('error', () => {}); this.sock.on('close', () => this.emit('close'));
    return this;
  }
  raw(b) { this.sock.write(P.frame(b)); }
  plain(o) { this.raw(Buffer.from(JSON.stringify(o))); }
  onMsg(raw) {
    if (this.stage === 'open') {
      const { type, body } = this.opener.open(raw);
      const m = type === 1 ? JSON.parse(body) : null;
      if (m?.t === 'ping' && !this.mute) this.control({ t: 'pong' });
      return void this.emit('control', m);
    }
    const m = JSON.parse(raw);
    if (m.t === 'error') return void this.emit('refused', m.code);
    if (m.t === 'hello') {
      this.pc = m; this.secret = P.ecdh(this.pair.privateKey, Buffer.from(m.pub, 'base64')); this.tr = P.transcript(this.mine, raw);
      if (m.paired) return this.prove();
      this.emit('need-code'); this.round = 0; if (this.code) this.commit();
    } else if (m.t === 'commit') { this.theirs = Buffer.from(m.c, 'base64'); this.plain({ t: 'reveal', i: this.round, n: b64(this.nonce) }); }
    else if (m.t === 'reveal') {
      if (!P.same(this.theirs, P.commitment(Buffer.from(m.n, 'base64'), this.tr, 'W', this.round, this.code[this.round]))) return void this.emit('refused', 'pc-wrong');
      if (++this.round < 6) return this.commit();
      this.psk = P.hkdf(this.secret, this.tr, 'soi pairing'); this.prove();
    } else if (m.t === 'proof') {
      if (!P.same(Buffer.from(m.m, 'base64'), P.hmac(this.keys.confirm, 'pc'))) throw new Error('pc proof');
      this.sealer = new P.Sealer(this.keys.phone); this.opener = new P.Opener(this.keys.pc); this.stage = 'open'; this.emit('open');
    }
  }
  enter(code) { this.code = code; this.commit(); }
  commit() { this.nonce = crypto.randomBytes(32); this.plain({ t: 'commit', i: this.round, c: b64(P.commitment(this.nonce, this.tr, 'P', this.round, this.code[this.round])) }); }
  prove() { this.keys = P.sessionKeys(Buffer.concat([this.secret, this.psk]), this.tr); this.plain({ t: 'proof', m: b64(P.hmac(this.keys.confirm, 'phone')) }); }
  send(type, body) { this.raw(this.sealer.seal(type, body)); }
  control(o) { this.send(1, Buffer.from(JSON.stringify(o))); }
  config(w, h, avcC) { const b = Buffer.alloc(4); b.writeUInt16BE(w, 0); b.writeUInt16BE(h, 2); this.send(2, Buffer.concat([b, avcC])); }
  video(key, turn, us, avcc) { const b = Buffer.alloc(10); b[0] = key ? 1 : 0; b[1] = turn; b.writeBigUInt64BE(BigInt(us), 2); this.send(3, Buffer.concat([b, avcc])); }
  pcm(rate, ch, us, data) { const b = Buffer.alloc(13); b.writeUInt32BE(rate, 0); b[4] = ch; b.writeBigUInt64BE(BigInt(us), 5); this.send(4, Buffer.concat([b, data])); }
  close() { this.sock.destroy(); }
}

/** Đọc H.264 Annex B thành avcC và danh sách khung hình dạng AVCC. */
function readH264(buf) {
  const starts = [];
  for (let i = buf.indexOf('000001', 0, 'hex'); i >= 0; i = buf.indexOf('000001', i + 3, 'hex')) starts.push(i);
  let sps, pps; const frames = [];
  starts.forEach((s, k) => {
    let end = k + 1 < starts.length ? starts[k + 1] : buf.length;
    while (end > s && buf[end - 1] === 0) end--;
    const nal = buf.subarray(s + 3, end), t = nal[0] & 31;
    if (t === 7) sps = nal; else if (t === 8) pps = nal; else if (t === 1 || t === 5) frames.push({ key: t === 5, data: P.frame(nal) });
  });
  const len = (n) => Buffer.from([n.length >> 8, n.length & 255]);
  const avcC = Buffer.concat([Buffer.from([1, sps[1], sps[2], sps[3], 0xff, 0xe1]), len(sps), sps, Buffer.from([1]), len(pps), pps]);
  return { avcC, frames };
}
module.exports = { PhoneClient, readH264 };
