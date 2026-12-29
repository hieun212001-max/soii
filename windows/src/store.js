'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const CHOICES = { height: [1080, 720, 540], fps: [60, 30], audio: [true, false], onTop: [true, false], theme: ['system', 'light', 'dark'] };
const DEFAULTS = { height: 1080, fps: 60, audio: true, onTop: true, theme: 'system' };

/** Cài đặt và khóa ghép nối. `vault` mã hóa khóa trước khi ghi ra đĩa (DPAPI trên Windows). */
class Store {
  constructor(dir, vault) {
    this.file = path.join(dir, 'soi.json');
    this.vault = vault;
    let d = {};
    try { d = JSON.parse(fs.readFileSync(this.file, 'utf8')); } catch { /* lần chạy đầu, hoặc file hỏng */ }
    this.id = d.id || crypto.randomUUID();
    this.settings = { ...DEFAULTS };
    for (const [k, v] of Object.entries(d.settings || {})) if (CHOICES[k]?.includes(v)) this.settings[k] = v;
    this.pairings = d.pairings || {};
    if (!d.id) this.write();
  }
  write() {
    fs.mkdirSync(path.dirname(this.file), { recursive: true });
    const tmp = `${this.file}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify({ id: this.id, settings: this.settings, pairings: this.pairings }, null, 2), { mode: 0o600 });
    fs.renameSync(tmp, this.file);
  }
  setSetting(k, v) {
    if (!CHOICES[k]?.includes(v)) return false;
    this.settings[k] = v; this.write(); return true;
  }
  pairing(id) {
    if (!Object.hasOwn(this.pairings, id)) return null;
    const p = this.pairings[id];
    try { return { name: p.name, key: this.vault.open(p.key) }; } catch { return null; }
  }
  savePairing(id, { name, key, at }) { this.pairings[id] = { name, key: this.vault.seal(key), at }; this.write(); }
  touch(id, name) { if (Object.hasOwn(this.pairings, id) && this.pairings[id].name !== name) { this.pairings[id].name = name; this.write(); } }
  removePairing(id) { delete this.pairings[id]; this.write(); }
  list() { return Object.entries(this.pairings).map(([id, p]) => ({ id, name: p.name, at: p.at })); }
}
const plainVault = { seal: (b) => b.toString('base64'), open: (s) => Buffer.from(s, 'base64') };

module.exports = { Store, plainVault };
