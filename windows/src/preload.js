'use strict';
const { contextBridge, ipcRenderer } = require('electron');
const calls = ['init', 'cancelPairing', 'stop', 'keyframe', 'forget', 'setting', 'videoSize', 'window', 'screenshot', 'showShot'];
const events = ['info', 'state', 'packet', 'fullscreen'];
const api = { on: (name, fn) => { if (events.includes(name)) ipcRenderer.on(name, (_e, ...a) => fn(...a)); } };
for (const c of calls) api[c] = (...a) => ipcRenderer.invoke(c, ...a);
contextBridge.exposeInMainWorld('soi', api);
