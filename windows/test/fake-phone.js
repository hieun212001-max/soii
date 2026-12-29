'use strict';
// iPhone giả lập: node test/fake-phone.js <địa chỉ> <mã 6 số>. Ghép nối rồi gửi một đoạn hình mẫu lặp lại.
const fs = require('fs'), path = require('path'), readline = require('readline/promises');
const { once } = require('events');
const { PhoneClient, readH264 } = require('./phone-client');
(async () => {
  const [host = '127.0.0.1', given] = process.argv.slice(2), turn = Number(process.env.TURN || 1);
  const app = new PhoneClient({ id: 'gia-lap' }).connect(47800, host);
  app.on('refused', (c) => { console.error('Bị từ chối:', c); process.exit(1); });
  await once(app, 'need-code');
  const code = given || await readline.createInterface(process.stdin, process.stdout).question('Mã trên máy tính: ');
  app.enter(code.replace(/\s/g, '')); await once(app, 'open'); console.log('Đã ghép nối');
  const v = new PhoneClient({ id: 'gia-lap', role: 'stream', psk: app.psk }).connect(47800, host);
  v.on('control', (m) => { if (m?.t !== 'ping') console.log('Máy tính:', JSON.stringify(m)); if (m?.t === 'keyframe') i = 0; });
  v.on('close', () => { console.log('Đã đóng'); process.exit(0); });
  let i = 0, n = 0; await once(v, 'open');
  const { avcC, frames } = readH264(fs.readFileSync(path.join(__dirname, 'sample.h264')));
  v.config(886, 1918, avcC); console.log('Đang chiếu', frames.length, 'khung');
  const t0 = performance.now();
  setInterval(() => {
    while ((n / 60) * 1000 < performance.now() - t0) {
      const f = frames[i++ % frames.length]; v.video(f.key, turn, Math.round(n * 1e6 / 60), f.data);
      if (n % 2 === 0) { const b = Buffer.alloc(1470 * 4); for (let k = 0; k < 1470; k++) { const s = Math.sin((n * 735 + k) * 2 * Math.PI * 440 / 44100) * 1500; b.writeInt16LE(s, k * 4); b.writeInt16LE(s, k * 4 + 2); } v.pcm(44100, 2, 0, b); }
      n++;
    }
  }, 4);
})();
