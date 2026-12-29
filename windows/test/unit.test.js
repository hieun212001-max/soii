'use strict';
const { test, beforeEach, afterEach } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs'), os = require('os'), path = require('path');
const { once } = require('events');
const { SoiServer } = require('../src/server');
const { Store, plainVault } = require('../src/store');
const P = require('../src/protocol');
const { PhoneClient } = require('./phone-client');

let s, port, dir, store;
beforeEach(async () => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'soi-'));
  store = new Store(dir, plainVault);
  s = new SoiServer({ store, hostname: 'PC-TEST', network: 'Nha-Lan-5G' });
  port = await s.listen(0, '127.0.0.1');
});
afterEach(() => { s.shutdown(); fs.rmSync(dir, { recursive: true, force: true }); });
const until = async (f) => { for (let i = 0; i < 300; i++) { if (f()) return; await new Promise((r) => setTimeout(r, 10)); } assert.fail('timeout'); };
async function pair(opts) {
  const c = new PhoneClient(opts || {}).connect(port);
  await once(c, 'need-code'); c.enter(s.code); await once(c, 'open'); return c;
}

test('ghép nối đúng mã, rồi kết nối chiếu bằng khóa đã lưu', async () => {
  const c = await pair();
  assert.equal(s.state.name, 'ready'); assert.equal(s.state.phone, 'iPhone của Lan');
  assert.ok(new Store(dir, plainVault).pairing('phone-1').key.equals(c.psk));
  const v = new PhoneClient({ role: 'stream', psk: c.psk }).connect(port);
  await once(v, 'open'); assert.equal(s.state.name, 'live');
  const got = once(s, 'packet'); v.video(true, 1, 5, Buffer.from('abc'));
  const [p] = await got; assert.equal(p.type, 3); assert.equal(p.body.subarray(10).toString(), 'abc');
});
test('sai mã: từ chối, mã đổi ở lần sau', async () => {
  const c = new PhoneClient({}).connect(port); await once(c, 'need-code');
  const old = s.code; c.enter(old.slice(0, 5) + ((+old[5] + 1) % 10));
  assert.deepEqual(await once(c, 'refused'), ['wrong-code']);
  await until(() => s.state.name === 'idle'); assert.equal(store.list().length, 0);
});
test('sai 5 lần thì khóa ghép nối tạm thời', async () => {
  for (let i = 0; i < 5; i++) {
    const c = new PhoneClient({}).connect(port); await once(c, 'need-code');
    c.enter(String((+s.code[0] + 1) % 10) + s.code.slice(1)); await once(c, 'refused'); await until(() => s.state.name === 'idle');
  }
  assert.deepEqual(await once(new PhoneClient({}).connect(port), 'refused'), ['locked']);
});
test('máy lạ không chiếu được, khóa sai không vào được', async () => {
  assert.deepEqual(await once(new PhoneClient({ role: 'stream' }).connect(port), 'refused'), ['unpaired']);
  (await pair()).close();
  assert.deepEqual(await once(new PhoneClient({ role: 'stream', psk: Buffer.alloc(32) }).connect(port), 'refused'), ['unpaired']);
  assert.notEqual(s.state.name, 'live');
});
test('mất kết nối, nối lại, rồi dừng chủ động', async () => {
  const { psk } = await pair();
  const a = new PhoneClient({ role: 'stream', psk }).connect(port); await once(a, 'open');
  a.close(); await until(() => s.state.name === 'lost');
  const b = new PhoneClient({ role: 'stream', psk }).connect(port); await once(b, 'open'); assert.equal(s.state.name, 'live');
  b.control({ t: 'bye' }); await until(() => s.state.name === 'ready');
});
test('đang chiếu thì máy thứ hai bị báo bận', async () => {
  const { psk } = await pair();
  await once(new PhoneClient({ role: 'stream', psk }).connect(port), 'open');
  assert.deepEqual(await once(new PhoneClient({ id: 'other' }).connect(port), 'refused'), ['busy']);
});
test('dừng từ máy tính và quên thiết bị', async () => {
  const { psk } = await pair();
  const v = new PhoneClient({ role: 'stream', psk }).connect(port); await once(v, 'open');
  const seen = []; v.on('control', (m) => seen.push(m.t));
  s.stop(); await once(v, 'close'); assert.ok(seen.includes('stop')); assert.equal(s.state.name, 'idle');
  s.forget('phone-1');
  assert.deepEqual(await once(new PhoneClient({ role: 'stream', psk }).connect(port), 'refused'), ['unpaired']);
});
test('gói bị sửa hoặc dữ liệu rác làm đóng kết nối, máy chủ vẫn sống', async () => {
  const c = await pair(); const sealed = c.sealer.seal(1, Buffer.from('{"t":"bye"}')); sealed[3] ^= 1; c.raw(sealed); await once(c, 'close');
  const n = require('net').connect(port, '127.0.0.1'); n.on('error', () => {}); n.write(Buffer.from('GET / HTTP/1.1\r\n\r\n')); await once(n, 'close');
  (await pair({ id: 'phone-2' })).close();
});
test('Deframer ghép đúng khi dữ liệu tới từng byte', () => {
  const d = new P.Deframer(100), all = Buffer.concat([P.frame(Buffer.from('xin')), P.frame(Buffer.alloc(0)), P.frame(Buffer.from('chào'))]), out = [];
  for (const x of all) { d.push(Buffer.from([x])); let m; while ((m = d.next())) out.push(m.toString()); }
  assert.deepEqual(out, ['xin', '', 'chào']);
});
