import { app, BrowserWindow, dialog, Menu } from 'electron';
import { createServer } from 'node:http';
import { mkdirSync } from 'node:fs';
import { readFile, stat } from 'node:fs/promises';
import { dirname, extname, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const smokeTest = process.argv.includes('--smoke-test');
const defaultPort = 43817;
const contentTypes = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.wasm': 'application/wasm',
};

let server;
let mainWindow;

if (process.env.PORTABLE_EXECUTABLE_DIR) {
  const portableData = resolve(process.env.PORTABLE_EXECUTABLE_DIR, 'paint-z-data');
  mkdirSync(portableData, { recursive: true });
  app.setPath('userData', portableData);
}

function webRoot() {
  return app.isPackaged ? resolve(process.resourcesPath, 'web') : resolve(here, '../zig-out/web');
}

function listen(webServer, port) {
  return new Promise((resolveServer, rejectServer) => {
    const onError = (error) => {
      webServer.removeListener('listening', onListening);
      rejectServer(error);
    };
    const onListening = () => {
      webServer.removeListener('error', onError);
      resolveServer();
    };
    webServer.once('error', onError);
    webServer.once('listening', onListening);
    webServer.listen(port, '127.0.0.1');
  });
}

async function startWebServer(root) {
  server = createServer(async (request, response) => {
    try {
      if (request.method !== 'GET' && request.method !== 'HEAD') {
        response.writeHead(405);
        response.end();
        return;
      }
      const pathname = decodeURIComponent(new URL(request.url, 'http://127.0.0.1').pathname);
      const file = resolve(root, `.${pathname === '/' ? '/index.html' : pathname}`);
      if (!file.startsWith(root + sep) || !(await stat(file)).isFile()) {
        response.writeHead(404);
        response.end();
        return;
      }
      const bytes = await readFile(file);
      response.writeHead(200, {
        'Content-Type': contentTypes[extname(file)] || 'application/octet-stream',
        'Cache-Control': 'no-store',
        'Content-Length': bytes.length,
      });
      response.end(request.method === 'HEAD' ? undefined : bytes);
    } catch {
      response.writeHead(404);
      response.end('Not found. Build the web editor first.');
    }
  });
  try {
    await listen(server, defaultPort);
    return defaultPort;
  } catch (error) {
    if (error.code !== 'EADDRINUSE') throw error;
    console.warn(`paint-z: port ${defaultPort} is in use; opening on another port. Saved documents may not reappear.`);
    await listen(server, 0);
    return server.address().port;
  }
}

async function waitForEditor(window) {
  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    if (window.isDestroyed()) throw new Error('Window closed before the editor initialized');
    const initialized = await window.webContents.executeJavaScript(
      'Boolean(window.paintZ && typeof window.paintZ.getState === "function" && document.getElementById("canvas"))',
    );
    if (initialized) return;
    await new Promise((done) => setTimeout(done, 100));
  }
  throw new Error('Timed out waiting for the paint-z WebAssembly editor');
}

const hasInstanceLock = app.requestSingleInstanceLock();
if (!hasInstanceLock) {
  if (smokeTest) {
    console.error('paint-z smoke-test: another instance is already running');
    app.exit(1);
  } else {
    app.quit();
  }
}

app.on('second-instance', () => {
  if (!mainWindow) return;
  if (mainWindow.isMinimized()) mainWindow.restore();
  mainWindow.focus();
});

if (hasInstanceLock) app.whenReady().then(async () => {
  try {
    const port = await startWebServer(webRoot());
    Menu.setApplicationMenu(null);
    mainWindow = new BrowserWindow({
      width: 1440,
      height: 900,
      minWidth: 1024,
      minHeight: 700,
      backgroundColor: '#151719',
      webPreferences: {
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true,
      },
    });
    mainWindow.removeMenu();
    await mainWindow.loadURL(`http://127.0.0.1:${port}/`);
    if (port !== defaultPort && !smokeTest) {
      await dialog.showMessageBox(mainWindow, {
        type: 'warning',
        title: 'paint-z',
        message: '默认本地端口正在被占用。paint-z 已在备用端口启动，本次启动可能无法读取之前保存的自动恢复文档和偏好设置。',
        buttons: ['继续'],
      });
    }
    if (smokeTest) {
      await waitForEditor(mainWindow);
      console.log('paint-z smoke-test: WebAssembly editor initialized');
      server?.close();
      app.exit(0);
    }
  } catch (error) {
    console.error(`paint-z desktop startup failed: ${error.message}`);
    if (!smokeTest) dialog.showErrorBox('paint-z 启动失败', error.message);
    server?.close();
    app.exit(1);
  }
});

app.on('before-quit', () => {
  server?.close();
});
