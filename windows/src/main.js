'use strict';
const { app, BrowserWindow, ipcMain, safeStorage, powerSaveBlocker, screen, shell, nativeTheme } = require('electron');
const { execFile } = require('child_process');
const os = require('os');
const path = require('path');
const fs = require('fs');
const { SoiServer } = require('./server');
const { Advertiser, addresses } = require('./discovery');
const { Store, plainVault } = require('./store');

const PORT = 47800;
const CHROME = 82;              // thanh tiêu đề 36 + thanh công cụ 46
const HOME = [660, 520];
const isWin = process.platform === 'win32';

if (process.env.SOI_DATA) app.setPath('userData', process.env.SOI_DATA);
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
if (!app.requestSingleInstanceLock()) app.quit();

let win, server, advert, store, blocker = null, ratio = 9 / 19.5, network = '';

// Tên mạng theo Windows. Không dùng `netsh wlan` vì Windows 11 bắt bật quyền Vị trí mới đọc được.
function readNetwork() {
  return new Promise((ok) => {
    if (!isWin) return ok(process.env.SOI_NETWORK || '');
    const script = '[Console]::OutputEncoding=[Text.Encoding]::UTF8;$r=Get-NetRoute -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue|Sort-Object {$_.RouteMetric+$_.InterfaceMetric}|Select-Object -First 1;if($r){(Get-NetConnectionProfile -InterfaceIndex $r.InterfaceIndex|Select-Object -First 1).Name}';
    execFile('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script], { windowsHide: true, timeout: 8000 }, (e, out) => ok(e ? null : out.trim().slice(0, 60)));
  });
}
const send = (ch, ...a) => { if (win && !win.isDestroyed()) win.webContents.send(ch, ...a); };
const info = () => ({
  hostname: os.hostname(), network, port: server.port,
  addresses: addresses().map((a) => a.address), settings: store.settings, phones: store.list(),
});
const pushInfo = () => send('info', info());

let lastNet = '';
async function watchNetwork() {
  const name = await readNetwork();
  if (name !== null) network = name;
  const key = JSON.stringify([network, addresses()]);
  if (key === lastNet) return;
  lastNet = key;
  server.network = network;
  advert?.update(txt());
  pushInfo();
}
const txt = () => ({ v: 1, id: store.id, net: network });

function fitVideo() {
  if (!win || win.isFullScreen() || win.isMaximized()) return;
  const b = win.getBounds();
  const area = screen.getDisplayMatching(b).workArea;
  let h = Math.min(area.height * 0.86, ratio < 1 ? 900 : 620) - CHROME;
  let w = h * ratio;
  if (w > area.width * 0.8) { w = area.width * 0.8; h = w / ratio; }
  const width = Math.max(300, Math.round(w)), height = Math.round(h + CHROME);
  const x = Math.min(Math.max(area.x, Math.round(b.x + (b.width - width) / 2)), area.x + area.width - width);
  const y = Math.min(Math.max(area.y, Math.round(b.y + (b.height - height) / 2)), area.y + area.height - height);
  win.setMinimumSize(280, 240);
  win.setBounds({ x, y, width, height });
}
function fitHome() {
  if (!win) return;
  if (win.isFullScreen()) win.setFullScreen(false);
  const b = win.getBounds();
  win.setMinimumSize(480, 440);
  win.setBounds({ x: Math.max(0, Math.round(b.x + (b.width - HOME[0]) / 2)), y: Math.max(0, Math.round(b.y + (b.height - HOME[1]) / 2)), width: HOME[0], height: HOME[1] });
}

function onState(s) {
  const onVideo = s.name === 'live' || s.name === 'lost';
  const was = win.onVideo;
  win.onVideo = onVideo;
  if (onVideo && !was) fitVideo();
  if (!onVideo && was) fitHome();
  win.setAlwaysOnTop(onVideo && store.settings.onTop);
  if (onVideo && blocker === null) blocker = powerSaveBlocker.start('prevent-display-sleep');
  if (!onVideo && blocker !== null) { powerSaveBlocker.stop(blocker); blocker = null; }
  if (s.name === 'pairing' && !win.isFocused()) { win.show(); win.flashFrame(true); }
  send('state', s);
  if (s.name === 'ready' || s.name === 'idle') pushInfo();
}

function createWindow() {
  win = new BrowserWindow({
    width: HOME[0], height: HOME[1], minWidth: 480, minHeight: 440, frame: false, show: false,
    title: 'Soi', backgroundColor: nativeTheme.shouldUseDarkColors ? '#1b2a2f' : '#fbfcfc',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), sandbox: true, contextIsolation: true, nodeIntegration: false, backgroundThrottling: false },
  });
  win.loadFile(path.join(__dirname, 'ui', 'index.html'));
  win.once('ready-to-show', () => win.show());
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.on('resized', () => { // giữ cửa sổ ôm theo tỉ lệ iPhone
    if (!win.onVideo || win.isFullScreen() || win.isMaximized()) return;
    const b = win.getBounds();
    win.setBounds({ ...b, height: Math.round(b.width / ratio) + CHROME });
  });
  win.on('enter-full-screen', () => send('fullscreen', true));
  win.on('leave-full-screen', () => send('fullscreen', false));
  win.on('closed', () => { win = null; app.quit(); });
}

const handlers = {
  init: () => ({ info: info(), state: server.state }),
  cancelPairing: () => server.cancelPairing(),
  stop: () => server.stop(),
  keyframe: () => server.requestKeyframe(),
  forget: (id) => { server.forget(String(id)); pushInfo(); },
  setting: (k, v) => {
    if (!store.setSetting(k, v)) return;
    if (k === 'onTop') win.setAlwaysOnTop(Boolean(win.onVideo) && v);
    else if (k === 'theme') nativeTheme.themeSource = v;
    else server.pushSettings();
    pushInfo();
  },
  videoSize: (w, h) => {
    if (!(w > 0 && h > 0)) return;
    const next = w / h;
    if (Math.abs(next - ratio) < 0.01) return;
    ratio = next;
    if (win.onVideo) fitVideo();
  },
  window: (what) => {
    if (what === 'min') win.minimize();
    if (what === 'max') win.isMaximized() ? win.unmaximize() : win.maximize();
    if (what === 'full') win.setFullScreen(!win.isFullScreen());
    if (what === 'exitfull') win.setFullScreen(false);
    if (what === 'close') win.close();
  },
  screenshot: async (png) => {
    const dir = path.join(app.getPath('pictures'), 'Soi');
    await fs.promises.mkdir(dir, { recursive: true });
    const d = new Date(), p = (n, l = 2) => String(n).padStart(l, '0');
    const name = `Soi ${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}.${p(d.getMinutes())}.${p(d.getSeconds())}.${p(d.getMilliseconds(), 3)}.png`;
    handlers.lastShot = path.join(dir, name);
    await fs.promises.writeFile(handlers.lastShot, Buffer.from(png));
    return name;
  },
  showShot: () => { if (typeof handlers.lastShot === 'string') shell.showItemInFolder(handlers.lastShot); },
};

app.on('second-instance', () => { if (win) { if (win.isMinimized()) win.restore(); win.focus(); } });
app.on('window-all-closed', () => app.quit());

app.whenReady().then(async () => {
  const vault = safeStorage.isEncryptionAvailable()
    ? { seal: (b) => safeStorage.encryptString(b.toString('base64')).toString('base64'), open: (s) => Buffer.from(safeStorage.decryptString(Buffer.from(s, 'base64')), 'base64') }
    : plainVault;
  store = new Store(app.getPath('userData'), vault);
  nativeTheme.themeSource = store.settings.theme;
  server = new SoiServer({ store, hostname: os.hostname() });
  server.on('warn', (e) => console.warn('[soi]', e.message));
  try { server.port = await server.listen(PORT); } catch { server.port = await server.listen(0); }
  advert = new Advertiser({ name: os.hostname(), port: server.port, txt: txt(), onWarn: (e) => console.warn('[mdns]', e.message) });

  for (const [name, fn] of Object.entries(handlers)) {
    if (typeof fn === 'function') ipcMain.handle(name, (e, ...a) => (e.sender === win?.webContents ? fn(...a) : undefined));
  }
  createWindow();
  server.on('state', onState);
  server.on('packet', ({ type, body }) => send('packet', type, body));
  watchNetwork();
  setInterval(watchNetwork, 15_000);
});

let quitting = false;
app.on('before-quit', (e) => {
  if (quitting || !advert) return;
  e.preventDefault();
  quitting = true;
  for (const p of [server.stream, server.app]) p?.control({ t: 'stop' });
  setTimeout(() => server.shutdown(), 150);
  advert.close().catch(() => {}).finally(() => app.quit());
});
