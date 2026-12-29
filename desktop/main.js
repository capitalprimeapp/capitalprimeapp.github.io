const { app, BrowserWindow, protocol, net, shell, dialog, Menu, session } = require('electron');
const path = require('path');
const fs = require('fs');
const { pathToFileURL } = require('url');
const { route, HOST } = require('./route');

const APP_DIR = path.join(__dirname, 'app');
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript; charset=utf-8', '.json': 'application/json', '.webmanifest': 'application/manifest+json', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.svg': 'image/svg+xml', '.ico': 'image/x-icon', '.css': 'text/css; charset=utf-8', '.woff2': 'font/woff2', '.webp': 'image/webp', '.bin': 'application/octet-stream', '.mp3': 'audio/mpeg' };

if (!app.requestSingleInstanceLock()) { app.quit(); }

let win = null;
function createWindow() {
  win = new BrowserWindow({
    width: 1360, height: 900, minWidth: 420, minHeight: 600, show: false,
    backgroundColor: '#14110d', title: 'Capital Prime',
    icon: path.join(APP_DIR, 'icon-512.png'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: false, nodeIntegration: false, sandbox: false, spellcheck: false },
  });
  Menu.setApplicationMenu(null);
  win.once('ready-to-show', () => win.show());
  // links externos abrem no navegador do computador; o resto fica dentro do programa
  win.webContents.setWindowOpenHandler(({ url }) => {
    try { const u = new URL(url); if (u.host === HOST) return { action: 'allow' }; if (/^(https?|mailto|tel|whatsapp):$/.test(u.protocol)) shell.openExternal(url); } catch (e) {}
    return { action: 'deny' };
  });
  win.webContents.on('will-navigate', (e, url) => {
    try { const u = new URL(url); if (u.host !== HOST) { e.preventDefault(); if (/^https?:$/.test(u.protocol)) shell.openExternal(url); } } catch (x) { e.preventDefault(); }
  });
  win.loadURL('https://' + HOST + '/');
}

function serveLocal(rel) {
  const file = path.join(APP_DIR, rel);
  if (!file.startsWith(APP_DIR) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) return new Response('Not found', { status: 404 });
  const buf = fs.readFileSync(file);
  return new Response(buf, { status: 200, headers: { 'content-type': MIME[path.extname(file).toLowerCase()] || 'application/octet-stream', 'cache-control': 'no-cache' } });
}

function setupUpdater() {
  if (!app.isPackaged) return;
  let autoUpdater; try { ({ autoUpdater } = require('electron-updater')); } catch (e) { return; }
  autoUpdater.autoDownload = true; autoUpdater.autoInstallOnAppQuit = true;
  autoUpdater.on('update-downloaded', (info) => {
    if (!win) return;
    dialog.showMessageBox(win, { type: 'info', buttons: ['Reiniciar agora', 'Depois'], defaultId: 0, cancelId: 1, title: 'Capital Prime', message: 'Nova versão pronta (' + info.version + ').', detail: 'Reinicie para usar a versão mais nova. Se escolher "Depois", ela é instalada quando você fechar o programa.' })
      .then(r => { if (r.response === 0) autoUpdater.quitAndInstall(); });
  });
  autoUpdater.on('error', () => {}); // sem internet: tenta de novo mais tarde
  const check = () => autoUpdater.checkForUpdates().catch(() => {});
  check(); setInterval(check, 30 * 60 * 1000);
}

app.whenReady().then(() => {
  session.defaultSession.protocol.handle('https', (request) => {
    const r = route(request.url);
    if (r && r.file) return serveLocal(r.file);
    if (r && r.notFound) return new Response('Not found', { status: 404 });
    return net.fetch(request, { bypassCustomProtocolHandlers: true });
  });
  createWindow();
  setupUpdater();
  app.on('second-instance', () => { if (win) { if (win.isMinimized()) win.restore(); win.focus(); } });
  app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
});
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit(); });
