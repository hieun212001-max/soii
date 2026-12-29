'use strict';
/** Giải mã H.264 (WebCodecs, dùng GPU khi có) và vẽ lên canvas; phát PCM qua Web Audio. */
class Player {
  constructor(canvas, { needKeyframe, onSize, onFirstFrame }) {
    Object.assign(this, { canvas, needKeyframe, onSize, onFirstFrame });
    this.ctx = canvas.getContext('2d', { alpha: false, desynchronized: true });
    this.turns = new Map();
    this.software = false;
    this.volume = true;
    this.frames = 0;
  }
  reset() {
    this.closeDecoder();
    this.config = null; this.first = false; this.frames = 0; this.lastKeyAsk = 0;
    this.stopAudio();
  }
  closeDecoder() { if (this.decoder && this.decoder.state !== 'closed') this.decoder.close(); this.decoder = null; this.turns.clear(); }

  packet(type, u8) {
    const v = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
    if (type === 2) this.configure(u8.slice(4));
    else if (type === 3) this.video(v.getUint8(0) & 1, v.getUint8(1), Number(v.getBigUint64(2)), u8.subarray(10));
    else if (type === 4 && this.volume) this.audio(v.getUint32(0), v.getUint8(4), u8.slice(13));
  }

  configure(avcC) {
    const hex = (n) => n.toString(16).padStart(2, '0');
    this.config = { codec: `avc1.${hex(avcC[1])}${hex(avcC[2])}${hex(avcC[3])}`, description: avcC, optimizeForLatency: true };
    this.openDecoder();
  }
  openDecoder() {
    this.closeDecoder();
    this.waitKey = true;
    const d = new VideoDecoder({
      output: (f) => { if (d === this.decoder) this.draw(f); f.close(); },
      error: (e) => {
        if (d !== this.decoder) return;
        console.warn('decoder', e.message);
        this.software = true; // GPU không nhận luồng này: chuyển sang giải mã bằng CPU
        this.openDecoder(); this.askKey();
      },
    });
    this.decoder = d;
    d.configure({ ...this.config, hardwareAcceleration: this.software ? 'prefer-software' : 'no-preference' });
  }
  askKey() {
    const now = performance.now();
    if (now - (this.lastKeyAsk || -1e9) < 500) return;
    this.lastKeyAsk = now; this.needKeyframe();
  }
  video(key, turn, pts, data) {
    if (!this.decoder || this.decoder.state !== 'configured') return;
    if (this.waitKey && !key) return this.askKey();
    // Máy giải mã không kịp: bỏ phần tồn đọng, bắt đầu lại từ khung khóa để không trễ dần.
    if (this.decoder.decodeQueueSize > 30 && !key) { this.openDecoder(); return this.askKey(); }
    this.waitKey = false;
    this.turns.set(pts, turn);
    this.decoder.decode(new EncodedVideoChunk({ type: key ? 'key' : 'delta', timestamp: pts, data }));
  }
  draw(f) {
    const turn = this.turns.get(f.timestamp) ?? 1;
    for (const k of this.turns.keys()) { if (k <= f.timestamp) this.turns.delete(k); else break; }
    const side = turn === 6 || turn === 8, w = f.displayWidth, h = f.displayHeight;
    const W = side ? h : w, H = side ? w : h, c = this.canvas, x = this.ctx;
    if (c.width !== W || c.height !== H) { c.width = W; c.height = H; this.onSize(W, H); }
    x.setTransform(1, 0, 0, 1, W / 2, H / 2);
    x.rotate({ 3: Math.PI, 6: Math.PI / 2, 8: -Math.PI / 2 }[turn] || 0);
    x.drawImage(f, -w / 2, -h / 2, w, h);
    this.frames++;
    if (!this.first) { this.first = true; this.onFirstFrame(); }
  }

  audio(rate, channels, bytes) {
    if (!(rate >= 8000 && rate <= 96000) || channels < 1 || channels > 2) return;
    if (!this.ac) { this.ac = new AudioContext({ latencyHint: 'interactive' }); this.at = 0; }
    const pcm = new Int16Array(bytes.buffer, bytes.byteOffset, bytes.byteLength >> 1), n = Math.floor(pcm.length / channels);
    if (!n) return;
    const now = this.ac.currentTime;
    if (this.at > now + 0.35) return;              // trễ quá thì bỏ để tiếng khớp hình
    if (this.at < now + 0.01) this.at = now + 0.07; // vừa bị hụt: chừa đệm
    const buf = this.ac.createBuffer(channels, n, rate);
    for (let ch = 0; ch < channels; ch++) { const out = buf.getChannelData(ch); for (let i = 0; i < n; i++) out[i] = pcm[i * channels + ch] / 32768; }
    const s = this.ac.createBufferSource(); s.buffer = buf; s.connect(this.ac.destination); s.start(this.at); this.at += buf.duration;
  }
  stopAudio() { this.ac?.close(); this.ac = null; }
  snapshot() { return new Promise((ok, bad) => this.canvas.toBlob((b) => (b ? b.arrayBuffer().then(ok, bad) : bad(new Error('empty'))), 'image/png')); }
}
