'use strict';
const net = require('net');
const crypto = require('crypto');
const { EventEmitter } = require('events');
const P = require('./protocol');

const CODE_LIFE = 120_000;
const PING_EVERY = 2_000;
const DEAD_AFTER = 7_000;
const LOST_LIMIT = 75_000;
const READY_GRACE = 90_000; // app iPhone bị iOS tạm dừng ngay khi người dùng rời app

const newCode = () => String(crypto.randomInt(0, 10 ** P.DIGITS)).padStart(P.DIGITS, '0');
const b64 = (b) => b.toString('base64');
const clean = (s, max = 40) => String(s ?? '').replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069]/g, '').trim().slice(0, max);

/** Một kết nối TCP từ iPhone. */
class Peer {
  constructor(server, socket) {
    this.server = server;
    this.socket = socket;
    this.inbox = new P.Deframer(P.MAX_PLAIN);
    this.stage = 'hello';
    this.lastSeen = Date.now();
    socket.setNoDelay(true);
    socket.on('data', (d) => this.onData(d));
    socket.on('error', () => {});
    socket.on('close', () => { clearTimeout(this.timer); server.onClose(this); });
    this.deadline(10_000);
  }
  deadline(ms) { clearTimeout(this.timer); if (ms) this.timer = setTimeout(() => this.close(), ms); }
  close() { this.socket.destroy(); }
  plain(obj) { this.socket.write(P.frame(Buffer.from(JSON.stringify(obj)))); }
  fail(code) { this.stage = 'closed'; this.plain({ t: 'error', code }); this.socket.end(); this.deadline(1_000); }
  control(obj) {
    if (this.stage === 'open' && this.socket.writable) {
      this.socket.write(P.frame(this.sealer.seal(P.T.CONTROL, Buffer.from(JSON.stringify(obj)))));
    }
  }

  onData(chunk) {
    this.lastSeen = Date.now();
    this.inbox.push(chunk);
    try {
      let msg;
      while (this.stage !== 'closed' && !this.socket.destroyed && (msg = this.inbox.next())) {
        if (this.stage === 'open') this.server.onPacket(this, this.opener.open(msg));
        else this.onPlain(msg);
      }
    } catch (e) {
      this.server.emit('warn', e);
      this.stage = 'closed';
      this.close();
    }
  }

  onPlain(raw) {
    const m = JSON.parse(raw.toString('utf8'));
    if (this.stage === 'hello' && m.t === 'hello') return this.onHello(m, raw);
    if (this.stage === 'commit' && m.t === 'commit' && m.i === this.round) return this.onCommit(m);
    if (this.stage === 'reveal' && m.t === 'reveal' && m.i === this.round) return this.onReveal(m);
    if (this.stage === 'proof' && m.t === 'proof') return this.onProof(m);
    throw new Error(`unexpected ${m.t} at ${this.stage}`);
  }

  onHello(m, raw) {
    if (m.v !== P.VERSION) return this.fail('version');
    this.id = clean(m.id, 64);
    this.name = clean(m.name) || 'iPhone';
    this.role = m.role === 'stream' ? 'stream' : 'app';
    if (!this.id) throw new Error('missing id');
    const saved = this.server.store.pairing(this.id);
    const known = Boolean(saved) && m.paired === true;
    if (this.role === 'stream' && !known) return this.fail('unpaired');
    const refuse = this.server.admission(this, known);
    if (refuse) return this.fail(refuse);

    const pair = P.newKeyPair();
    const reply = Buffer.from(JSON.stringify({
      t: 'hello', v: P.VERSION, id: this.server.store.id, name: this.server.hostname,
      network: this.server.network, pub: b64(pair.raw), nonce: b64(crypto.randomBytes(16)), paired: known,
    }));
    this.secret = P.ecdh(pair.privateKey, Buffer.from(String(m.pub), 'base64'));
    this.tr = P.transcript(raw, reply);
    this.socket.write(P.frame(reply));
    if (known) {
      this.keys = P.sessionKeys(Buffer.concat([this.secret, saved.key]), this.tr);
      this.stage = 'proof';
    } else {
      this.pairing = true;
      this.round = 0;
      this.stage = 'commit';
      this.deadline(300_000);
      this.server.beginPairing(this);
    }
  }

  // Mỗi vòng chỉ lộ một chữ số, sau khi cả hai bên đã cam kết. Kẻ đứng giữa không dò được mã.
  onCommit(m) {
    if (this.round === 0) this.code = this.server.code;
    this.theirs = Buffer.from(m.c, 'base64');
    this.nonce = crypto.randomBytes(32);
    this.stage = 'reveal';
    this.plain({ t: 'commit', i: this.round, c: b64(P.commitment(this.nonce, this.tr, 'W', this.round, this.code[this.round])) });
  }
  onReveal(m) {
    const n = Buffer.from(m.n, 'base64');
    if (n.length !== 32 || !P.same(this.theirs, P.commitment(n, this.tr, 'P', this.round, this.code[this.round]))) {
      this.server.pairingFailed(this);
      return this.fail('wrong-code');
    }
    this.plain({ t: 'reveal', i: this.round, n: b64(this.nonce) });
    this.round += 1;
    this.stage = 'commit';
    if (this.round === P.DIGITS) {
      this.newKey = P.hkdf(this.secret, this.tr, 'soi pairing');
      this.keys = P.sessionKeys(Buffer.concat([this.secret, this.newKey]), this.tr);
      this.stage = 'proof';
      this.deadline(10_000);
    }
  }
  onProof(m) {
    if (!P.same(Buffer.from(m.m, 'base64'), P.hmac(this.keys.confirm, 'phone'))) return this.fail('unpaired');
    this.plain({ t: 'proof', m: b64(P.hmac(this.keys.confirm, 'pc')) });
    this.sealer = new P.Sealer(this.keys.pc);
    this.opener = new P.Opener(this.keys.phone);
    this.inbox.limit = P.MAX_SEALED;
    this.stage = 'open';
    this.deadline(0);
    if (this.newKey) this.server.store.savePairing(this.id, { name: this.name, key: this.newKey, at: Date.now() });
    this.secret = this.keys = this.newKey = null;
    this.server.onOpen(this);
  }
}

/**
 * Trạng thái: idle -> pairing -> ready -> live <-> lost -> idle.
 * Sự kiện: state(obj), packet({type, body}), warn(err)
 */
class SoiServer extends EventEmitter {
  constructor({ store, hostname, network = '' }) {
    super();
    Object.assign(this, { store, hostname, network });
    this.state = { name: 'idle' };
    this.failures = 0;
    this.lockedUntil = 0;
    this.peers = new Set();
  }

  listen(port, host = '0.0.0.0') {
    this.net = net.createServer((s) => {
      if (this.peers.size >= 16) return s.destroy();
      this.peers.add(new Peer(this, s));
    });
    this.heart = setInterval(() => this.beat(), PING_EVERY);
    return new Promise((ok, bad) => {
      this.net.once('error', bad);
      this.net.listen(port, host, () => { this.net.off('error', bad); this.net.on('error', (e) => this.emit('warn', e)); ok(this.net.address().port); });
    });
  }
  shutdown() {
    this.closing = true;
    clearInterval(this.heart); clearTimeout(this.codeTimer); clearTimeout(this.lostTimer); clearTimeout(this.graceTimer);
    for (const p of this.peers) p.close();
    this.net?.close();
  }

  set(state) { this.state = state; this.emit('state', state); }
  toIdle(notice) {
    clearTimeout(this.lostTimer); clearTimeout(this.graceTimer);
    this.stream = null;
    this.set({ name: 'idle', notice });
  }

  admission(peer, known) {
    const busy = ['live', 'lost'].includes(this.state.name) && this.state.id !== peer.id;
    if (busy) return 'busy';
    if (!known) {
      if (Date.now() < this.lockedUntil) return 'locked';
      if (this.pairingPeer && this.pairingPeer.id !== peer.id) return 'busy';
      if (this.state.name === 'live' || this.state.name === 'lost') return 'busy';
    }
    return null;
  }

  beginPairing(peer) {
    const old = this.pairingPeer;
    this.pairingPeer = peer;
    if (old) old.close();
    this.rotateCode();
  }
  rotateCode() {
    clearTimeout(this.codeTimer);
    if (!this.pairingPeer) return;
    this.code = newCode();
    this.codeTimer = setTimeout(() => this.rotateCode(), CODE_LIFE);
    this.set({ name: 'pairing', phone: this.pairingPeer.name, code: this.code, until: Date.now() + CODE_LIFE });
  }
  pairingFailed() {
    this.failures += 1;
    if (this.failures >= 5) { this.failures = 0; this.lockedUntil = Date.now() + 60_000; }
  }
  cancelPairing() {
    const p = this.pairingPeer;
    if (p) p.fail('cancelled');
  }

  onOpen(peer) {
    if (peer === this.pairingPeer) { this.pairingPeer = null; this.code = null; clearTimeout(this.codeTimer); this.failures = 0; }
    this.store.touch(peer.id, peer.name);
    peer.control(this.settingsMessage());
    if (peer.role === 'app') {
      this.app?.close();
      this.app = peer;
      if (!['live', 'lost'].includes(this.state.name)) this.toReady(peer);
      return;
    }
    const old = this.stream;
    this.stream = peer;
    if (old) old.close();
    clearTimeout(this.lostTimer); clearTimeout(this.graceTimer);
    this.set({ name: 'live', phone: peer.name, id: peer.id });
  }
  toReady(peer) {
    clearTimeout(this.graceTimer);
    this.set({ name: 'ready', phone: peer.name, id: peer.id });
  }

  onPacket(peer, { type, body }) {
    if (type === P.T.CONTROL) {
      const m = JSON.parse(body.toString('utf8'));
      if (m.t === 'bye') { peer.bye = true; peer.close(); }
      if (m.t === 'rename') { peer.name = clean(m.name) || 'iPhone'; this.store.touch(peer.id, peer.name); }
      return;
    }
    if (peer === this.stream) this.emit('packet', { type, body });
  }

  onClose(peer) {
    this.peers.delete(peer);
    if (this.closing) return;
    if (peer === this.pairingPeer) {
      this.pairingPeer = null; this.code = null; clearTimeout(this.codeTimer);
      if (this.state.name === 'pairing') this.toIdle();
    } else if (peer === this.app) {
      this.app = null;
      if (this.state.name !== 'ready') return;
      if (peer.bye) this.toIdle();
      else this.graceTimer = setTimeout(() => { if (this.state.name === 'ready') this.toIdle(); }, READY_GRACE);
    } else if (peer === this.stream) {
      this.stream = null;
      if (peer.bye) { if (this.app) this.toReady(this.app); else this.toIdle('ended'); return; }
      this.set({ name: 'lost', phone: peer.name, id: peer.id });
      this.lostTimer = setTimeout(() => this.toIdle('gone'), LOST_LIMIT);
    }
  }

  beat() {
    const now = Date.now();
    for (const p of this.peers) {
      if (p.stage !== 'open') continue;
      if (now - p.lastSeen > DEAD_AFTER) p.close(); else p.control({ t: 'ping' });
    }
  }

  settingsMessage() {
    const { height, fps, audio } = this.store.settings;
    return { t: 'settings', height, fps, audio };
  }
  pushSettings() { for (const p of [this.app, this.stream]) p?.control(this.settingsMessage()); }
  requestKeyframe() { this.stream?.control({ t: 'keyframe' }); }

  /** Dừng chiếu, hoặc ngắt kết nối khi đang ở màn hình đã ghép nối. */
  stop() {
    const { stream, app } = this;
    for (const p of [stream, app]) if (p) { p.bye = true; p.control({ t: 'stop' }); p.socket.end(); p.deadline(1_000); }
    this.app = this.stream = null;
    this.toIdle();
  }
  forget(id) {
    for (const p of this.peers) if (p.id === id && p.stage === 'open') { p.control({ t: 'unpaired' }); p.bye = true; p.socket.end(); p.deadline(1_000); }
    this.store.removePairing(id);
  }
}

module.exports = { SoiServer };
