'use strict';
const $ = (s) => document.querySelector(s), $$ = (s) => document.querySelectorAll(s);
const text = (s, t) => $$(s).forEach((e) => { e.textContent = t; });
let state = { name: 'idle' }, info = null, overlay = null, toastTimer, stillTimer;

const player = new Player($('#screen'), {
  needKeyframe: () => soi.keyframe(),
  onSize: (w, h) => soi.videoSize(w, h),
  onFirstFrame: () => { $('#wait').hidden = true; },
});
window.player = player;

function show() {
  document.body.dataset.view = overlay || state.name;
  $('#gearBtn').hidden = overlay === 'settings';
  text('#liveText', state.name === 'lost' ? 'Mất kết nối' : 'Đang chiếu');
}
function applyState(s) {
  const prev = state;
  state = s;
  if (s.name !== 'idle' && s.name !== prev.name) overlay = null;
  if (s.phone) text('.phoneName', s.phone);
  if (s.name === 'live' && prev.name !== 'live') {
    if (prev.name === 'lost') player.closeDecoder(); // giữ khung hình cuối tới khi có hình mới
    else { player.reset(); player.ctx.clearRect(0, 0, 1e4, 1e4); $('#wait').hidden = false; }
  }
  if (s.name === 'idle' || s.name === 'ready') player.reset();
  if (s.name === 'lost') { player.stopAudio(); lostText(); }
  if (s.name === 'pairing') { $('#code').textContent = `${s.code.slice(0, 3)} ${s.code.slice(3)}`; $('#code').setAttribute('aria-label', `Mã ${s.code.split('').join(' ')}`); tick(); }
  const note = { ended: 'iPhone đã dừng chiếu.', gone: 'Không kết nối lại được với iPhone.' }[s.notice];
  $('#notice').hidden = !note; $('#notice').textContent = note || '';
  show();
}
function lostText() {
  if (!info) return;
  const off = !info.addresses.length;
  text('#lostTitle', off ? 'Máy tính đã mất mạng' : 'Mất kết nối với iPhone');
  text('#lostText', off ? 'Kết nối lại mạng để tiếp tục chiếu.' : `Kiểm tra iPhone còn ở ${info.network ? `mạng ${info.network}` : 'cùng mạng'}. Đang chờ kết nối lại.`);
}
function applyInfo(i) {
  info = i;
  text('.hostname', i.hostname);
  text('.network', i.network || (i.addresses[0] ? `Địa chỉ ${i.addresses[0]}` : 'Chưa kết nối mạng'));
  $('#addresses').replaceChildren(...(i.addresses.length ? i.addresses : ['Chưa kết nối mạng']).map((a) => {
    const d = document.createElement('div'); d.textContent = a.includes('.') && i.port !== 47800 ? `${a}:${i.port}` : a; return d;
  }));
  for (const el of $$('[data-set]')) { const v = i.settings[el.dataset.set]; if (el.type === 'checkbox') el.checked = v; else el.value = String(v); }
  $('#pinBtn').setAttribute('aria-pressed', i.settings.onTop);
  player.volume = i.settings.audio; if (!i.settings.audio) player.stopAudio();
  const rows = i.phones.map((p) => {
    const d = document.createElement('div'), n = document.createElement('b'), b = document.createElement('button');
    n.textContent = p.name; b.className = 'a'; b.textContent = 'Quên'; b.setAttribute('aria-label', `Quên ${p.name}`); b.onclick = () => soi.forget(p.id);
    d.append(n, b); return d;
  });
  if (!rows.length) { const p = document.createElement('p'); p.textContent = 'Chưa có iPhone nào.'; rows.push(p); }
  $('#phones').replaceChildren(...rows);
  if (state.name === 'lost') lostText();
}
function tick() {
  if (state.name !== 'pairing') return;
  const s = Math.max(0, Math.ceil((state.until - Date.now()) / 1000));
  text('#codeLeft', s >= 60 ? `Mã đổi sau ${Math.ceil(s / 60)} phút.` : `Mã đổi sau ${s} giây.`);
}
setInterval(tick, 500);
function toast(msg, withOpen) {
  $('#toast span').textContent = msg; $('#openShot').hidden = !withOpen; $('#toast').hidden = false;
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { $('#toast').hidden = true; }, 5000);
}
async function shot() {
  if (!player.first) return;
  try { await soi.screenshot(await player.snapshot()); toast('Đã lưu ảnh', true); } catch { toast('Không lưu được ảnh. Kiểm tra thư mục Ảnh còn chỗ trống.', false); }
}
const go = (v) => { overlay = v === 'back' ? null : v; show(); };

$$('[data-go]').forEach((b) => { b.onclick = () => go(b.dataset.go); });
$$('[data-win]').forEach((b) => { b.onclick = () => soi.window(b.dataset.win); });
$$('[data-set]').forEach((el) => { el.onchange = () => soi.setting(el.dataset.set, el.type === 'checkbox' ? el.checked : /^\d+$/.test(el.value) ? Number(el.value) : el.value); });
$('#gearBtn').onclick = () => go('settings');
$('#cancelPair').onclick = () => soi.cancelPairing();
$('#disconnect').onclick = $('#stopBtn').onclick = () => soi.stop();
$('#shot').onclick = shot;
$('#openShot').onclick = () => soi.showShot();
$('#pinBtn').onclick = () => soi.setting('onTop', !info.settings.onTop);
$('#screen').ondblclick = () => soi.window('full');
addEventListener('keydown', (e) => {
  if (e.key === 'F11') { e.preventDefault(); if (['live', 'lost'].includes(document.body.dataset.view) || document.body.classList.contains('fs')) soi.window('full'); }
  if (e.key === 'Escape') { if (document.body.classList.contains('fs')) soi.window('exitfull'); else if (overlay) go('back'); }
});
function wake() { document.body.classList.remove('still'); clearTimeout(stillTimer); if (document.body.classList.contains('fs')) stillTimer = setTimeout(() => document.body.classList.add('still'), 2200); }
addEventListener('mousemove', wake);

soi.on('info', applyInfo);
soi.on('state', applyState);
soi.on('packet', (type, data) => { try { player.packet(type, data); } catch (e) { console.warn('packet', e.message); } });
soi.on('fullscreen', (on) => { document.body.classList.toggle('fs', on); wake(); });
soi.init().then(({ info: i, state: s }) => { applyInfo(i); applyState(s); });
