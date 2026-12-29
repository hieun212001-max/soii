'use strict';
// Quảng bá máy tính trong mạng nội bộ (Bonjour, _soi._tcp) để iPhone tự tìm thấy.
const os = require('os');
const multicastDns = require('multicast-dns');

const TYPE = '_soi._tcp.local';
const META = '_services._dns-sd._udp.local';

function addresses() {
  const list = [];
  for (const [nic, addrs] of Object.entries(os.networkInterfaces())) {
    for (const a of addrs) {
      if (a.family === 'IPv4' && !a.internal && !a.address.startsWith('169.254.')) list.push({ nic, address: a.address });
    }
  }
  // Card mạng ảo (Hyper-V, VMware, WSL...) xếp sau để địa chỉ hiện ra là địa chỉ thật.
  const virtual = /vEthernet|virtual|vmware|vbox|wsl|docker|tailscale|zerotier|bluetooth/i;
  return list.sort((a, b) => virtual.test(a.nic) - virtual.test(b.nic));
}

class Advertiser {
  constructor({ name, port, txt, onWarn = () => {} }) {
    Object.assign(this, { name, port, txt, onWarn });
    this.sockets = new Map();
    this.refresh();
    this.timer = setInterval(() => this.refresh(), 5_000);
  }
  get instance() { return `${this.name.replace(/\./g, '-')}.${TYPE}`; }
  get host() { return `${this.name.replace(/[^A-Za-z0-9-]/g, '-')}-soi.local`; }

  records(address, ttl = 120) {
    return [
      { name: TYPE, type: 'PTR', ttl, data: this.instance },
      { name: this.instance, type: 'SRV', ttl, flush: true, data: { port: this.port, target: this.host } },
      { name: this.instance, type: 'TXT', ttl, flush: true, data: Object.entries(this.txt).map(([k, v]) => `${k}=${v}`) },
      { name: this.host, type: 'A', ttl, flush: true, data: address },
    ];
  }

  refresh() {
    const now = new Set(addresses().map((a) => a.address));
    for (const [ip, m] of this.sockets) if (!now.has(ip)) { m.destroy(); this.sockets.delete(ip); }
    for (const ip of now) if (!this.sockets.has(ip)) this.open(ip);
  }

  open(ip) {
    const m = multicastDns({ interface: ip, bind: '0.0.0.0', reuseAddr: true });
    this.sockets.set(ip, m);
    const drop = (e) => { this.onWarn(e); m.destroy(); if (this.sockets.get(ip) === m) this.sockets.delete(ip); };
    m.on('error', drop);
    m.on('warning', this.onWarn);
    m.on('query', (q, from) => {
      const all = this.records(ip);
      const same = (a, b) => a.toLowerCase() === b.toLowerCase();
      const answers = [];
      for (const question of q.questions) {
        if (same(question.name, META)) answers.push({ name: META, type: 'PTR', ttl: 120, data: TYPE });
        for (const r of all) if (same(r.name, question.name) && ['ANY', r.type].includes(question.type)) answers.push(r);
      }
      if (!answers.length) return;
      const reply = { answers, additionals: all.filter((r) => !answers.includes(r)) };
      if (from.port === 5353) m.respond(reply);
      else m.respond({ ...reply, id: q.id, questions: q.questions }, from);
    });
    m.on('ready', () => this.announce(ip));
    setTimeout(() => this.announce(ip), 1_200).unref?.();
  }
  announce(ip) { if (this.sockets.has(ip)) this.sockets.get(ip).respond({ answers: this.records(ip) }); }
  update(txt) { this.txt = txt; for (const ip of this.sockets.keys()) this.announce(ip); }

  async close() {
    clearInterval(this.timer);
    await Promise.all([...this.sockets].map(([ip, m]) => new Promise((ok) => {
      const t = setTimeout(ok, 400);
      m.respond({ answers: this.records(ip, 0) }, () => { clearTimeout(t); m.destroy(ok); });
    })));
    this.sockets.clear();
  }
}

module.exports = { Advertiser, addresses };
