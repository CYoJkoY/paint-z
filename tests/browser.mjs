import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { spawn } from 'node:child_process';
import { once } from 'node:events';

const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PAINTZ_PLAYWRIGHT || 'playwright');
const port = 18080;
const server = spawn(process.execPath, ['web/serve.mjs', String(port)], { stdio: ['ignore', 'pipe', 'inherit'] });
let browser;
try {
  await Promise.race([once(server.stdout, 'data'), once(server, 'exit').then(() => { throw new Error('Preview server stopped'); })]);
  browser = await chromium.launch({ headless: true, executablePath: process.env.PAINTZ_BROWSER || undefined });
  const page = await browser.newPage({ viewport: { width: 1440, height: 960 } });
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  await page.addInitScript(() => {
    if (!localStorage.getItem('paint-z.preferences')) localStorage.setItem('paint-z.preferences', JSON.stringify({ tool: 'late-browser-test-tool', zoom: 1.25 }));
    const NativeWorker = window.Worker;
    window.NativeTestWorker = NativeWorker;
    window.previewCommands = [];
    window.previewWorkerCreations = 0;
    window.heldPreviewDispatches = [];
    window.holdPreviewDispatch = false;
    window.holdPreviewResults = false;
    window.heldPreviewResults = [];
    window.previewResults = 0;
    window.previewMessages = [];
    window.histogramCalls = { full: 0, rgb: 0, refresh: 0, refreshRgb: 0 };
    const wrapWasmInstance = (instance) => {
      const exports = {};
      for (const property of Reflect.ownKeys(instance.exports)) {
        const value = Reflect.get(instance.exports, property);
        const counter = {
          pz_histogram: 'full',
          pz_histogram_rgb: 'rgb',
          pz_render_refresh: 'refresh',
          pz_render_refresh_rgb: 'refreshRgb',
        }[property];
        exports[property] = counter
          ? (...callArgs) => {
            window.histogramCalls[counter]++;
            return Reflect.apply(value, instance.exports, callArgs);
          }
          : value;
      }
      return { ...instance, exports };
    };
    const wrapInstantiateResult = (result) => result instanceof WebAssembly.Instance
      ? wrapWasmInstance(result)
      : { ...result, instance: wrapWasmInstance(result.instance) };
    const instantiate = WebAssembly.instantiate.bind(WebAssembly);
    WebAssembly.instantiate = async (...args) => {
      return wrapInstantiateResult(await instantiate(...args));
    };
    window.Worker = class extends NativeWorker {
      constructor(...args) {
        super(...args);
        window.previewWorkerCreations++;
        this.addEventListener('message', (event) => {
          const { data } = event;
          if (window.holdPreviewResults && !data.error && data.session === window.previewCommands.at(-1)?.session) {
            event.stopImmediatePropagation();
            window.heldPreviewResults.push({ worker: this, data });
            return;
          }
          window.previewResults++;
          window.previewMessages.push({ region: data.region, width: data.width, height: data.height, append: data.append, error: data.error, session: data.session, sequence: data.sequence });
        });
      }
      postMessage(message, transfer) {
        if (message.type !== 'dispose') window.previewCommands.push(message);
        if (message.type !== 'dispose' && window.holdPreviewDispatch) {
          const snapshot = structuredClone(message, { transfer });
          window.heldPreviewDispatches.push({ worker: this, message: snapshot, transfer: snapshot.project ? [snapshot.project] : [] });
          return;
        }
        super.postMessage(message, transfer);
      }
    };
    window.releaseHeldPreviewDispatch = () => {
      const held = window.heldPreviewDispatches.shift();
      if (!held) return false;
      window.NativeTestWorker.prototype.postMessage.call(held.worker, held.message, held.transfer);
      return true;
    };
    window.releaseHeldPreviewResults = () => {
      window.holdPreviewResults = false;
      for (const { worker, data } of window.heldPreviewResults.splice(0)) worker.dispatchEvent(new MessageEvent('message', { data }));
    };
  });
  let resumeWasmRequest;
  const wasmRequestGate = new Promise((resolve) => { resumeWasmRequest = resolve; });
  await page.route('**/paint-z.wasm', async (route) => {
    await wasmRequestGate;
    await route.continue();
  });
  await page.goto(`http://127.0.0.1:${port}`, { waitUntil: 'commit' });
  await page.waitForFunction(() => typeof window.paintZ?.registerTool === 'function');
  await page.evaluate(() => {
    window.earlyExtensionSelections = 0;
    window.initialRefreshStates = [];
    window.removeInitialRefreshListener = window.paintZ.on('refresh', () => window.initialRefreshStates.push(window.paintZ.getState().width));
    window.unregisterStartupFailureTool = window.paintZ.registerTool({ id: 'late-browser-test-tool', label: '失败启动扩展', select: () => { throw new Error('saved extension startup failure'); } });
    window.unregisterEarlyExtension = window.paintZ.registerTool({ id: 'early-browser-test-tool', label: '早期扩展', select: () => window.earlyExtensionSelections++ });
  });
  await page.locator('[data-tool="early-browser-test-tool"]').click();
  assert.equal(await page.evaluate(() => window.earlyExtensionSelections), 1, 'an extension can be selected before Wasm initialization');
  assert.equal(await page.locator('[data-tool="early-browser-test-tool"]').getAttribute('aria-pressed'), 'true', 'pre-initialization selection updates the toolbox without editor state');
  await page.locator('[data-tool="stroke"]').click();
  resumeWasmRequest();
  await page.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  assert.deepEqual(await page.evaluate(() => window.initialRefreshStates), [800], 'pre-initialization refresh listeners can read editor state');
  assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('paint-z.preferences')).tool), 'late-browser-test-tool', 'applying saved zoom preserves an unregistered extension tool preference');
  assert.match(await page.locator('#status').textContent(), /saved extension startup failure/, 'session recovery does not hide a saved extension activation error');
  await page.evaluate(() => window.removeInitialRefreshListener());
  const state = () => page.evaluate(() => window.paintZ.getState());
  const command = (operation) => page.evaluate((operation) => window.paintZ.command(operation), operation);
  const overlayHasInk = (horizontal, vertical, width, height) => page.locator('#overlay').evaluate((canvas, area) =>
    canvas.getContext('2d').getImageData(...area).data.some((value, index) => index % 4 === 3 && value > 0),
  [horizontal, vertical, width, height]);
  const assertCoordinates = (actual, expected, message) => {
    assert.equal(actual.length, expected.length, message);
    actual.forEach((value, index) => assert.ok(Math.abs(value - expected[index]) < 0.05, `${message}: coordinate ${index}, expected ${expected[index]}, got ${value}`));
  };
  const overlayCalls = () => page.evaluate(() => window.overlayDrawCalls);
  await page.evaluate(() => window.unregisterStartupFailureTool());
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'a failed late extension activation keeps the brush selected');
  await page.evaluate(() => {
    window.lateExtensionSelections = 0;
    window.unregisterLateExtension = window.paintZ.registerTool({ id: 'late-browser-test-tool', label: '晚注册扩展', select: () => window.lateExtensionSelections++ });
  });
  assert.deepEqual(await page.evaluate(() => [window.lateExtensionSelections, window.paintZ.getTool()]), [1, 'late-browser-test-tool'], 'late registration restores a saved extension tool preference');
  await page.evaluate(() => window.unregisterLateExtension());
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'unregistering the active extension falls back to the brush');
  await page.locator('[data-tool="early-browser-test-tool"]').click();
  assert.equal(await page.evaluate(() => window.earlyExtensionSelections), 2, 'a tool registered before Wasm initialization becomes selectable after startup');
  await page.evaluate(() => { window.unregisterEarlyExtension(); window.unregisterEarlyExtension(); });
  assert.equal(await page.locator('[data-tool="early-browser-test-tool"]').count(), 0, 'an early extension is removed from the toolbox');
  assert.equal(await page.locator('[data-tool="hand"]').count(), 1, 'unregistering an early extension preserves the final built-in tool');
  await page.locator('#viewport').click({ position: { x: 12, y: 12 } });
  await page.setViewportSize({ width: 390, height: 844 });
  assert.deepEqual(await page.evaluate(() => [
    Math.round(document.querySelector('.toolbox').getBoundingClientRect().width),
    Math.round(document.querySelector('.inspector').getBoundingClientRect().width),
    Math.round(document.querySelector('.workbench').getBoundingClientRect().width),
  ]), [60, 116, 214], 'phone layout preserves a wider canvas workspace by compacting the inspector');
  const inspectorToggle = page.getByRole('checkbox', { name: '折叠面板' });
  const inspectorLayers = page.locator('.layers-section');
  assert.ok(await inspectorLayers.isVisible(), 'the inspector is expanded by default on phones');
  await inspectorToggle.press('Space');
  assert.ok(await inspectorToggle.isChecked(), 'Space toggles the focused inspector control');
  assert.ok(await inspectorLayers.isHidden(), 'collapsed controls are hidden from the layout and keyboard navigation');
  assert.deepEqual(await page.evaluate(() => [
    Math.round(document.querySelector('.inspector').getBoundingClientRect().width),
    Math.round(document.querySelector('.workbench').getBoundingClientRect().width),
  ]), [44, 286], 'collapsing the inspector reclaims phone workspace width while keeping the toggle visible');
  await inspectorToggle.press('Space');
  assert.ok(await inspectorLayers.isVisible(), 'the inspector can be expanded again with the keyboard');
  const phoneControlsFit = () => page.evaluate(() => {
    const actions = document.querySelector('.layer-actions');
    const bar = document.querySelector('.canvas-bar');
    const viewport = document.querySelector('#viewport');
    const page = document.documentElement;
    const actionButtonsFit = [...actions.children].every((button) => button.getBoundingClientRect().right <= actions.getBoundingClientRect().right);
    const toolbox = document.querySelector('.toolbox');
    const toolButtonsFit = [...toolbox.querySelectorAll('button[data-tool]')].every((button) => button.getBoundingClientRect().left >= toolbox.getBoundingClientRect().left && button.getBoundingClientRect().right <= toolbox.getBoundingClientRect().right && button.getBoundingClientRect().width >= 36);
    return {
      layerActionsFit: actions.scrollWidth <= actions.clientWidth && actionButtonsFit,
      canvasBarFits: bar.scrollWidth <= bar.clientWidth,
      pageFits: page.scrollWidth <= page.clientWidth,
      viewportVisible: viewport.clientWidth > 0,
      toolboxFits: toolbox.scrollWidth <= toolbox.clientWidth && toolButtonsFit,
    };
  });
  const assertPhoneControlsFit = async (width, height, label) => {
    await page.setViewportSize({ width, height });
    const layout = await phoneControlsFit();
    assert.ok(layout.layerActionsFit && layout.canvasBarFits && layout.pageFits && layout.viewportVisible && layout.toolboxFits, `${label}: ${JSON.stringify(layout)}`);
  };
  await assertPhoneControlsFit(390, 844, '390px phone layout keeps layer actions and canvas controls reachable without horizontal overflow');
  const newButton = page.locator('#new');
  await newButton.focus();
  await page.keyboard.press('Space');
  assert.ok(await page.locator('#new-dialog').isVisible(), 'Space activates a focused native button');
  await page.keyboard.press('Escape');
  const optionsSummary = page.locator('.options-more summary');
  await optionsSummary.focus();
  const optionsDetails = page.locator('.options-more');
  const optionsWasOpen = await optionsDetails.evaluate((node) => node.open);
  await page.keyboard.press('Space');
  assert.notEqual(await optionsDetails.evaluate((node) => node.open), optionsWasOpen, 'Space toggles a focused native summary control');
  await page.keyboard.press('Space');
  assert.equal(await optionsDetails.evaluate((node) => node.open), optionsWasOpen, 'Space toggles a focused summary control back');
  await page.locator('[data-tool="perspective"]').focus();
  await page.keyboard.press('Space');
  assert.equal(await page.locator('[data-tool="perspective"]').getAttribute('aria-pressed'), 'true', 'Space activates a keyboard-focused tool button');
  await assertPhoneControlsFit(320, 640, '320px phone layout keeps layer actions and canvas controls reachable without horizontal overflow');
  assert.ok(await page.locator('#grid').isVisible(), 'the pixel grid remains available in the compact canvas bar');
  await inspectorToggle.check();
  assert.deepEqual(await page.evaluate(() => [
    Math.round(document.querySelector('.inspector').getBoundingClientRect().width),
    Math.round(document.querySelector('.workbench').getBoundingClientRect().width),
  ]), [44, 216], 'the inspector collapse control reclaims workspace width at the smallest phone width');
  await inspectorToggle.uncheck();
  await assertPhoneControlsFit(481, 720, '481px narrow tablet layout keeps canvas controls reachable without horizontal overflow');
  await inspectorToggle.check();
  assert.deepEqual(await page.evaluate(() => [
    Math.round(document.querySelector('.inspector').getBoundingClientRect().width),
    Math.round(document.querySelector('.workbench').getBoundingClientRect().width),
  ]), [44, 377], 'the inspector collapse control also reclaims workspace width on tablets');
  await page.setViewportSize({ width: 1440, height: 960 });
  assert.ok(await inspectorLayers.isVisible(), 'the inspector is visible on desktop even if it was collapsed on tablet');
  assert.ok(await page.locator('#inspector-toggle').isHidden(), 'desktop keeps the narrow-screen control out of its layout');
  assert.deepEqual(await page.evaluate(() => [
    Math.round(document.querySelector('.toolbox').getBoundingClientRect().width),
    Math.round(document.querySelector('.workbench').getBoundingClientRect().width),
    Math.round(document.querySelector('.inspector').getBoundingClientRect().width),
  ]), [72, 1114, 254], 'desktop retains its original inspector and workspace geometry');
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), 'desktop layout has no page-wide horizontal overflow');
  const preferencePage = await browser.newPage({ viewport: { width: 390, height: 844 } });
  await preferencePage.goto(`http://127.0.0.1:${port}`);
  await preferencePage.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  const preferenceToggle = preferencePage.getByRole('checkbox', { name: '折叠面板' });
  await preferenceToggle.check();
  await preferencePage.reload();
  await preferencePage.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  assert.ok(await preferenceToggle.isChecked(), 'the narrow-screen inspector collapse preference survives reload');
  assert.ok(await preferencePage.locator('.layers-section').isHidden(), 'the saved narrow-screen preference is applied to inspector layout');
  await preferencePage.setViewportSize({ width: 1440, height: 960 });
  assert.ok(await preferencePage.locator('.layers-section').isVisible(), 'a saved collapse preference does not hide the desktop inspector');
  await preferencePage.setViewportSize({ width: 390, height: 844 });
  assert.ok(await preferencePage.locator('.layers-section').isHidden(), 'returning to a narrow viewport restores the saved collapse preference');
  await preferencePage.close();
  await page.setViewportSize({ width: 320, height: 640 });
  await inspectorToggle.uncheck();
  await page.locator('[data-tool="grid_warp"]').click();
  assert.equal(await page.evaluate(() => {
    const controls = document.querySelector('.grid-warp-controls');
    const buttons = [...controls.querySelectorAll('button')];
    return !controls.hidden && controls.scrollWidth <= controls.clientWidth && buttons.every((button) => button.getBoundingClientRect().width >= 36 && button.getBoundingClientRect().height >= 36 && button.getBoundingClientRect().right <= controls.getBoundingClientRect().right);
  }), true, '320px phone layout keeps grid-warp controls contained and touch-sized');
  await page.locator('[data-tool="stroke"]').click();
  await page.setViewportSize({ width: 1440, height: 960 });
  assert.equal((await state()).width, 800);
  const jpegBytes = await page.evaluate(async () => {
    const source = document.createElement('canvas');
    source.width = 7; source.height = 5;
    const context = source.getContext('2d');
    context.fillStyle = '#345678'; context.fillRect(0, 0, 7, 5);
    const blob = await new Promise((resolve) => source.toBlob(resolve, 'image/jpeg', 0.9));
    return [...new Uint8Array(await blob.arrayBuffer())];
  });
  await page.evaluate(() => { window.createImageBitmap = () => { throw new Error('JPEG must use the native decoder'); }; });
  await page.locator('#file-input').setInputFiles({ name: 'native-import.jpg', mimeType: 'image/jpeg', buffer: Buffer.from(jpegBytes) });
  assert.equal((await state()).width, 7, 'JPEG opens through the native Wasm decoder');
  assert.equal((await state()).height, 5);
  await page.locator('[aria-label="关闭 native-import"]').click();
  await page.waitForFunction(() => window.paintZ.getState().width === 800);
  const losslessWebp = Buffer.from('5249464640000000574542505650384c340000002f048000101720164ceeb1e4af1787902049f8ffb162d2847df62f6435014982cf7b5eb88f1cc8042c739b14ea2923a2ffd18c0b', 'hex');
  await page.locator('#file-input').setInputFiles({ name: 'native-webp.webp', mimeType: 'image/webp', buffer: losslessWebp });
  await page.waitForFunction(() => window.paintZ.getState().width === 5);
  assert.equal((await state()).height, 3);
  await page.locator('#export').click();
  await page.locator('#export-format').selectOption('webp');
  const webpDownloadEvent = page.waitForEvent('download');
  await page.locator('#export-dialog button[value="ok"]').click();
  const webpDownload = await webpDownloadEvent;
  assert.ok(webpDownload.suggestedFilename().endsWith('.webp'));
  const webpChunks = [];
  for await (const chunk of await webpDownload.createReadStream()) webpChunks.push(chunk);
  const exportedWebp = Buffer.concat(webpChunks);
  assert.equal(exportedWebp.toString('ascii', 8, 16), 'WEBPVP8L');
  const independentlyDecoded = await page.evaluate(async (bytes) => {
    const image = new Image();
    const url = URL.createObjectURL(new Blob([new Uint8Array(bytes)], { type: 'image/webp' }));
    try {
      image.src = url;
      await image.decode();
      const target = document.createElement('canvas');
      target.width = image.width; target.height = image.height;
      const context = target.getContext('2d');
      context.drawImage(image, 0, 0);
      return [...context.getImageData(0, 0, 3, 1).data];
    } finally { URL.revokeObjectURL(url); }
  }, [...exportedWebp]);
  assert.deepEqual(independentlyDecoded.slice(0, 4), [255, 9, 8, 255]);
  assert.deepEqual([independentlyDecoded[7], independentlyDecoded[11]], [128, 0]);
  for (const [channel, expected] of [10, 50, 200].entries()) {
    assert.ok(Math.abs(independentlyDecoded[4 + channel] - expected) <= 1, 'Canvas alpha conversion preserves the visible color');
  }
  await page.locator('[aria-label="关闭 native-webp"]').click();
  await page.waitForFunction(() => window.paintZ.getState().width === 800);
  await command({ op: 'new', width: 320, height: 240 });
  const restoreBuffer = await page.evaluate(() => {
    const canvas = document.getElementById('canvas');
    const context = canvas.getContext('2d');
    const putImageData = context.putImageData.bind(context);
    const seen = [];
    context.putImageData = (data, ...rest) => { seen.push(data); return putImageData(data, ...rest); };
    try {
      window.paintZ.command({ op: 'rectangle', horizontal: 4, vertical: 6, right: 40, bottom: 30, filled: true, color: '#123456' });
      window.paintZ.command({ op: 'rectangle', horizontal: 10, vertical: 12, right: 60, bottom: 50, filled: true, color: '#654321' });
      const pixel = [...context.getImageData(12, 14, 1, 1).data];
      const reused = seen.length === 2 && seen[0] === seen[1] && seen[0].width === 320 && seen[0].height === 240;
      window.paintZ.command({ op: 'new', width: 200, height: 160 });
      const rebuilt = seen.at(-1) !== seen[0] && seen.at(-1).width === 200 && seen.at(-1).height === 160;
      return { reused, rebuilt, pixel };
    } finally {
      delete context.putImageData;
      window.paintZ.command({ op: 'new', width: 320, height: 240 });
    }
  });
  assert.ok(restoreBuffer.reused, 'Consecutive canvas restores reuse the same ImageData buffer');
  assert.ok(restoreBuffer.rebuilt, 'Canvas restores allocate a new ImageData after a size change');
  assert.deepEqual(restoreBuffer.pixel, [101, 67, 33, 255], 'The reused buffer contains the new committed pixels');

  await page.evaluate(() => {
    window.selectionOutlineBuilds = 0;
    window.NativePath2D = window.Path2D;
    window.Path2D = class extends window.NativePath2D {
      constructor(...args) { super(...args); window.selectionOutlineBuilds++; }
    };
    const stroke = CanvasRenderingContext2D.prototype.stroke;
    window.overlayStaticStrokeCalls = 0;
    window.restoreOverlayStrokeCounter = () => { CanvasRenderingContext2D.prototype.stroke = stroke; };
    CanvasRenderingContext2D.prototype.stroke = function (...args) {
      const overlay = document.getElementById('overlay');
      if (this.canvas !== overlay && this.canvas.width === overlay.width && this.canvas.height === overlay.height) window.overlayStaticStrokeCalls++;
      return stroke.apply(this, args);
    };
  });
  await command({ op: 'select_rectangle', horizontal: 12, vertical: 14, right: 180, bottom: 160 });
  assert.equal(await page.evaluate(() => window.selectionOutlineBuilds), 1, 'Selection outline is built when the selection changes');
  const staticOverlayDraws = await page.evaluate(() => window.overlayStaticStrokeCalls);
  assert.ok(staticOverlayDraws > 0, 'Static selection overlay is rasterized into its cache');
  const selectionBounds = await page.locator('#overlay').boundingBox();
  await page.mouse.move(selectionBounds.x + 12, selectionBounds.y + 12);
  await page.mouse.move(selectionBounds.x + 30, selectionBounds.y + 30);
  assert.equal(await page.evaluate(() => window.selectionOutlineBuilds), 1, 'Pointer redraws reuse the cached selection outline');
  assert.equal(await page.evaluate(() => window.overlayStaticStrokeCalls), staticOverlayDraws, 'Pointer redraws reuse the rasterized static overlay');
  const zoomOverlayDraws = await page.evaluate(() => window.overlayStaticStrokeCalls);
  await page.locator('#zoom').selectOption('4');
  assert.ok(await page.evaluate((previous) => window.overlayStaticStrokeCalls > previous, zoomOverlayDraws), 'Zoom changes rebuild the static overlay');
  const gridOverlayDraws = await page.evaluate(() => window.overlayStaticStrokeCalls);
  await page.locator('#grid').check();
  assert.ok(await page.evaluate((previous) => window.overlayStaticStrokeCalls > previous, gridOverlayDraws), 'Enabling the pixel grid rebuilds the static overlay');
  await page.locator('#grid').uncheck();
  await page.locator('#zoom').selectOption('1');
  const hoverRedraws = await page.evaluate(async () => {
    const overlay = document.getElementById('overlay');
    const context = overlay.getContext('2d');
    const clearRect = context.clearRect.bind(context);
    let redraws = 0;
    context.clearRect = (...args) => { redraws++; clearRect(...args); };
    await new Promise(requestAnimationFrame);
    redraws = 0;
    for (let index = 0; index < 12; index++) {
      overlay.dispatchEvent(new PointerEvent('pointermove', { bubbles: true, clientX: 40 + index, clientY: 50 + index }));
    }
    await new Promise(requestAnimationFrame);
    context.clearRect = clearRect;
    return redraws;
  });
  assert.equal(hoverRedraws, 1, 'pointer hover redraws are coalesced to one animation frame');
  await command({ op: 'select_rectangle', horizontal: 20, vertical: 22, right: 200, bottom: 170 });
  assert.equal(await page.evaluate(() => window.selectionOutlineBuilds), 2, 'Changing the selection rebuilds its outline');
  assert.ok(await page.evaluate((previous) => { const count = window.overlayStaticStrokeCalls; window.restoreOverlayStrokeCounter(); return count > previous; }, staticOverlayDraws), 'Changing the selection rebuilds the static overlay');
  await page.evaluate(() => { window.Path2D = window.NativePath2D; });
  await command({ op: 'undo' });
  await command({ op: 'undo' });
  assert.equal((await state()).undo, 0, 'Selection cache setup leaves the canvas history unchanged');
  const bounds = await page.locator('#overlay').boundingBox();
  await page.locator('[data-tool="perspective"]').click();
  assert.equal(await page.locator('[data-tool="perspective"]').getAttribute('aria-label'), '透视变形');
  await page.evaluate(() => {
    window.previewCommands = [];
    window.heldPreviewDispatches = [];
    window.previewResults = 0;
    window.holdPreviewDispatch = true;
  });
  await page.mouse.move(bounds.x + 1, bounds.y + 1);
  await page.mouse.down();
  await page.waitForFunction(() => window.previewCommands.length === 1 && window.heldPreviewDispatches.length === 1);
  assert.equal(await page.evaluate(() => window.previewCommands.length), 1, 'only one preview is sent while the worker is busy');
  for (const [horizontal, vertical] of [[bounds.x + 5, bounds.y + 4], [bounds.x + 10, bounds.y + 8], [bounds.x + 18, bounds.y + 12]]) {
    await page.mouse.move(horizontal, vertical);
    await page.evaluate(() => new Promise(requestAnimationFrame));
  }
  assert.ok(await overlayHasInk(0, 0, 30, 25), 'Perspective shows live corners while dragging');
  assert.equal(await page.evaluate(() => window.previewCommands.length), 1, 'pointer frames remain queued while the worker is busy');
  await page.evaluate(() => window.releaseHeldPreviewDispatch());
  await page.waitForFunction(() => window.previewCommands.length === 2 && window.heldPreviewDispatches.length === 1);
  assert.equal(await page.evaluate(() => window.previewCommands.length), 2, 'superseded pointer frames coalesce into the latest preview');
  assert.deepEqual(await page.evaluate(() => window.previewCommands.at(-1).command.points.at(-1)), { horizontal: 18, vertical: 12, pressure: 1 }, 'the coalesced preview uses the latest pointer position');
  await page.evaluate(() => { window.holdPreviewDispatch = false; window.releaseHeldPreviewDispatch(); });
  await page.waitForFunction(() => window.previewResults === 2);
  await page.mouse.up();
  assert.equal((await state()).undo, 1, 'dragging a perspective corner commits one undoable transform');
  await command({ op: 'undo' });
  assert.equal((await state()).undo, 0);
  await page.mouse.move(bounds.x + 1, bounds.y + 1);
  await page.evaluate(() => new Promise(requestAnimationFrame));
  const perspectiveOverlayBeforeDrag = await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 40, 30).data]);
  await page.mouse.down();
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.notDeepEqual(await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 40, 30).data]), perspectiveOverlayBeforeDrag, 'Pressing a perspective corner moves the live overlay before dragging');
  await page.mouse.move(bounds.x + 20, bounds.y + 14, { steps: 3 });
  const perspectiveUndoBeforeCancel = (await state()).undo;
  await page.evaluate(() => document.getElementById('overlay').dispatchEvent(new PointerEvent('pointercancel', { pointerId: 1, bubbles: true })));
  await page.mouse.up();
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.deepEqual(await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 40, 30).data]), perspectiveOverlayBeforeDrag, 'Cancelling perspective restores the static transform overlay');
  assert.equal((await state()).undo, perspectiveUndoBeforeCancel, 'Cancelling perspective does not commit history');
  const scrollableZoom = '4';
  await page.locator('#zoom').selectOption(scrollableZoom);
  const panBounds = await page.locator('#overlay').boundingBox();
  const viewportScroll = () => page.evaluate(() => {
    const viewport = document.getElementById('viewport');
    return [viewport.scrollLeft, viewport.scrollTop];
  });
  const beforePan = await viewportScroll();
  await page.evaluate(() => {
    const context = document.getElementById('canvas').getContext('2d');
    const putImageData = context.putImageData.bind(context);
    window.panCanvasWrites = 0;
    context.putImageData = (...args) => { window.panCanvasWrites++; return putImageData(...args); };
  });
  // Start inside the overlay, either in the corner's hit area or clear of handles.
  const corner = { x: panBounds.x + 1, y: panBounds.y + 1 };
  const interior = { x: panBounds.x + 100, y: panBounds.y + 100 };
  for (const { tool, start, releaseDuringDrag } of [
    { tool: 'perspective', start: interior },
    { tool: 'perspective', start: corner, releaseDuringDrag: true },
    { tool: 'grid_warp', start: interior },
  ]) {
    const toolButton = page.locator(`[data-tool="${tool}"]`);
    await toolButton.click();
    const historyId = (await state()).history_id;
    const previewCount = await page.evaluate(() => window.previewCommands.length);
    await page.keyboard.down('Space');
    await page.mouse.move(start.x, start.y);
    await page.mouse.down();
    await page.mouse.move(start.x - 20, start.y - 20, { steps: 4 });
    if (releaseDuringDrag) {
      const beforeRelease = await viewportScroll();
      await page.keyboard.up('Space');
      await page.mouse.move(start.x - 40, start.y - 40, { steps: 4 });
      const afterRelease = await viewportScroll();
      assert.ok(afterRelease[0] > beforeRelease[0] && afterRelease[1] > beforeRelease[1], 'Panning continues after Space is released mid-drag');
    }
    // Force an overlay redraw while the pan gesture has no drawing points.
    await page.locator('#grid').dispatchEvent('change');
    await page.evaluate(() => new Promise(requestAnimationFrame));
    assert.equal(await page.evaluate(() => window.previewCommands.length), previewCount, 'Space-drag does not send a transform preview');
    await page.mouse.up();
    if (!releaseDuringDrag) await page.keyboard.up('Space');
    const afterPan = await viewportScroll();
    assert.ok(afterPan[0] > beforePan[0] && afterPan[1] > beforePan[1], `Space-drag pans with ${tool} active`);
    assert.equal(await toolButton.getAttribute('aria-pressed'), 'true', 'Space-drag preserves the active transform tool');
    assert.equal((await state()).history_id, historyId, 'Space-drag does not commit a transform');
    assert.equal(await page.evaluate(() => window.panCanvasWrites), 0, 'A clean Space-drag does not rewrite committed canvas pixels');
    await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforePan);
  }
  await page.locator('[data-tool="stroke"]').click();
  for (const { selector, drags } of [
    { selector: '#zoom-in', drags: 1 },
    { selector: '[data-tool="dodge"]', drags: 2 },
  ]) {
    const button = page.locator(selector);
    await button.click();
    await button.evaluate((node) => {
      window.panButtonClicks = 0;
      node.addEventListener('click', () => window.panButtonClicks++, { once: true });
    });
    const beforeZoom = await page.locator('#zoom').inputValue();
    const historyId = (await state()).history_id;
    const bounds = await page.locator('#overlay').boundingBox();
    for (let dragIndex = 0; dragIndex < drags; dragIndex++) {
      const beforeDrag = await viewportScroll();
      await page.keyboard.down('Space');
      await page.mouse.move(bounds.x + 100, bounds.y + 100);
      await page.mouse.down();
      await page.mouse.move(bounds.x + 80, bounds.y + 80, { steps: 4 });
      await page.mouse.up();
      await page.keyboard.up('Space');
      const afterDrag = await viewportScroll();
      assert.ok(afterDrag[0] > beforeDrag[0] && afterDrag[1] > beforeDrag[1], `Space-drag ${dragIndex + 1} pans after clicking ${selector}`);
      assert.equal((await state()).history_id, historyId, 'Space-drag does not paint or add history');
      assert.equal(await page.evaluate(() => window.panButtonClicks), 0, 'Space-drag does not also activate the focused button');
      assert.equal(await page.locator('#zoom').inputValue(), beforeZoom, 'Releasing Space after a pan does not change zoom');
      await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforeDrag);
    }
    await button.focus();
    await page.keyboard.press('Space');
    assert.equal(await page.evaluate(() => window.panButtonClicks), 1, 'Space without a drag still activates the button');
    await page.locator('#zoom').selectOption(scrollableZoom);
    await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforePan);
  }
  const middlePanButton = page.locator('#zoom-in');
  await middlePanButton.click();
  await middlePanButton.focus();
  await middlePanButton.evaluate((node) => {
    window.panButtonClicks = 0;
    node.addEventListener('click', () => window.panButtonClicks++);
  });
  const middlePanBefore = await viewportScroll();
  await page.keyboard.down('Space');
  await page.mouse.move(bounds.x + 100, bounds.y + 100);
  await page.mouse.down({ button: 'middle' });
  await page.mouse.move(bounds.x + 80, bounds.y + 80, { steps: 4 });
  await page.mouse.up({ button: 'middle' });
  await page.keyboard.up('Space');
  const middlePanAfter = await viewportScroll();
  assert.ok(middlePanAfter[0] > middlePanBefore[0] && middlePanAfter[1] > middlePanBefore[1], 'Space-held middle-drag pans the canvas');
  assert.equal(await page.evaluate(() => window.panButtonClicks), 0, 'Space-held middle-drag does not activate the focused button');
  await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforePan);
  await page.mouse.move(bounds.x + 100, bounds.y + 100);
  await page.mouse.down({ button: 'middle' });
  await page.mouse.move(bounds.x + 80, bounds.y + 80, { steps: 4 });
  await page.keyboard.down('Space');
  await page.keyboard.up('Space');
  const midDragBefore = await viewportScroll();
  await page.mouse.move(bounds.x + 60, bounds.y + 60, { steps: 4 });
  await page.mouse.up({ button: 'middle' });
  const midDragAfter = await viewportScroll();
  assert.ok(midDragAfter[0] > midDragBefore[0] && midDragAfter[1] > midDragBefore[1], 'Middle-drag continues panning after Space is pressed mid-drag');
  assert.equal(await page.evaluate(() => window.panButtonClicks), 0, 'Space pressed during an active middle-drag does not activate the focused button');
  await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforePan);
  for (const tool of ['stroke', 'perspective']) {
    await page.locator(`[data-tool="${tool}"]`).click();
    await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforePan);
    const historyId = (await state()).history_id;
    const undoCount = (await state()).undo;
    const previewCount = await page.evaluate(() => window.previewCommands.length);
    const start = tool === 'perspective' ? corner : interior;
    await page.mouse.move(start.x, start.y);
    await page.mouse.down({ button: 'middle' });
    await page.mouse.move(start.x - 30, start.y - 25, { steps: 4 });
    await page.mouse.up({ button: 'middle' });
    const afterPan = await viewportScroll();
    assert.ok(afterPan[0] > beforePan[0] && afterPan[1] > beforePan[1], `Middle-drag pans the canvas with ${tool} active`);
    assert.equal(await page.locator(`[data-tool="${tool}"]`).getAttribute('aria-pressed'), 'true', 'Middle-drag preserves the active tool');
    assert.equal((await state()).history_id, historyId, 'Middle-drag does not commit an operation');
    assert.equal((await state()).undo, undoCount, 'Middle-drag does not add an undo step');
    assert.equal(await page.evaluate(() => window.previewCommands.length), previewCount, 'Middle-drag does not send a preview');
    assert.equal(await page.evaluate(() => window.panCanvasWrites), 0, 'A clean middle-drag does not rewrite committed canvas pixels');
    await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), beforePan);
  }
  await page.locator('[data-tool="stroke"]').click();
  const historyIdBeforeExtraButton = (await state()).history_id;
  const undoBeforeExtraButton = (await state()).undo;
  const previewResultsBeforeExtraButton = await page.evaluate(() => window.previewResults);
  await page.mouse.move(interior.x, interior.y);
  await page.mouse.down();
  await page.mouse.move(interior.x + 12, interior.y + 8, { steps: 2 });
  await page.waitForFunction((previous) => window.previewResults > previous, previewResultsBeforeExtraButton);
  await page.mouse.down({ button: 'middle' });
  await page.mouse.up({ button: 'middle' });
  assert.equal((await state()).history_id, historyIdBeforeExtraButton, 'Releasing the middle button does not end an active stroke');
  assert.equal((await state()).undo, undoBeforeExtraButton, 'Releasing the middle button does not add an undo step');
  await page.mouse.down({ button: 'middle' });
  await page.mouse.move(interior.x + 24, interior.y + 16, { steps: 2 });
  await page.mouse.up();
  assert.equal((await state()).undo, undoBeforeExtraButton + 1, 'The initiating left-button release commits the active stroke');
  await page.mouse.up({ button: 'middle' });
  await command({ op: 'undo' });
  await page.evaluate(() => { delete document.getElementById('canvas').getContext('2d').putImageData; });
  await page.locator('[data-tool="perspective"]').click();
  await page.mouse.move(corner.x, corner.y);
  await page.mouse.down();
  await page.mouse.move(corner.x + 17, corner.y + 11, { steps: 4 });
  await page.mouse.up();
  assert.equal((await state()).undo, 1, 'Releasing Space resumes perspective handle transforms');
  await command({ op: 'undo' });
  await page.locator('#zoom').selectOption('1');
  await page.locator('[data-tool="stroke"]').click();
  await page.locator('#diameter').fill('18');
  await page.evaluate(() => {
    const context = document.getElementById('canvas').getContext('2d');
    const putImageData = context.putImageData.bind(context);
    window.cancelledPreviewWrites = 0;
    context.putImageData = (...args) => { window.cancelledPreviewWrites++; return putImageData(...args); };
  });
  const previewResultsBeforeCancel = await page.evaluate(() => window.previewResults);
  await page.mouse.move(bounds.x + 80, bounds.y + 80);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 120, bounds.y + 110, { steps: 3 });
  await page.waitForFunction((previous) => window.previewResults > previous, previewResultsBeforeCancel);
  await page.locator('#overlay').dispatchEvent('pointercancel', { pointerId: 1, bubbles: true });
  await page.mouse.up();
  assert.ok(await page.evaluate(() => window.cancelledPreviewWrites > 0), 'Cancelling a drawing restores the committed canvas after its preview');
  await page.evaluate(() => { delete document.getElementById('canvas').getContext('2d').putImageData; });
  await page.evaluate(() => {
    window.overlayDrawCalls = [];
    const overlayContext = document.getElementById('overlay').getContext('2d');
    const originals = new Map();
    for (const method of ['clearRect', 'moveTo', 'lineTo', 'rect', 'ellipse', 'arc']) {
      const original = overlayContext[method];
      originals.set(method, original);
      overlayContext[method] = (...args) => {
        if (method === 'clearRect') window.overlayDrawCalls = [];
        else if (overlayContext.strokeStyle === '#d23e36') window.overlayDrawCalls.push({ method, args });
        return CanvasRenderingContext2D.prototype[method].apply(overlayContext, args);
      };
    }
    window.restoreOverlayDrawCounter = () => { for (const [method, original] of originals) overlayContext[method] = original; };
    const NativePath = window.Path2D;
    window.liveOverlayPaths = [];
    window.Path2D = class extends NativePath {
      constructor(...args) {
        super(...args);
        if (!args.length) {
          this.segments = 0;
          window.liveOverlayPaths.push(this);
        }
      }
      lineTo(...args) {
        if (this.segments != null) this.segments++;
        super.lineTo(...args);
      }
    };
    window.restoreLivePathCounter = () => { window.Path2D = NativePath; };
    window.previewCommands = [];
    window.previewResults = 0;
    window.previewMessages = [];
    window.holdPreviewDispatch = true;
  });
  await page.mouse.move(bounds.x + 30, bounds.y + 40);
  await page.mouse.down();
  await page.waitForFunction(() => window.heldPreviewDispatches.length === 1);
  assert.ok(await page.locator('#overlay').evaluate((canvas) => canvas.getContext('2d').getImageData(30, 40, 1, 1).data[3] > 0), 'Brush feedback appears at the pointer-down position before movement');
  for (let sample = 1; sample <= 4; sample++) {
    await page.mouse.move(bounds.x + 30 + 22.5 * sample, bounds.y + 40 + 10 * sample);
    await page.evaluate(() => new Promise(requestAnimationFrame));
  }
  assert.deepEqual(await page.evaluate(() => window.liveOverlayPaths.map((path) => path.segments)), [4], 'Separate pointer frames append exactly one segment per brush sample');
  assert.ok(await overlayHasInk(60, 45, 30, 30), 'Brush feedback is visible while all worker previews are held');
  await page.evaluate(() => window.releaseHeldPreviewDispatch());
  await page.waitForFunction(() => window.previewResults === 1 && window.heldPreviewDispatches.length === 1);
  assert.ok(await page.evaluate(() => {
    const message = window.previewMessages.at(-1);
    return window.previewCommands.at(-1).command.op === 'stroke' && message.region?.width > 0 && message.region?.height > 0;
  }), 'brush previews use a non-empty RGBA region patch');
  assert.deepEqual(await page.evaluate(() => window.previewCommands.map(({ strokeFrame, command }) => [strokeFrame, command.points.length])),
    [['start', 1], ['append', 4]], 'coalesced brush frames send only unsent samples');
  const canvasAlpha = (horizontal, vertical) => page.evaluate(([horizontal, vertical]) =>
    document.getElementById('canvas').getContext('2d').getImageData(horizontal, vertical, 1, 1).data[3], [horizontal, vertical]);
  assert.ok(await canvasAlpha(30, 40) > 0, 'A completed brush frame is painted while a newer frame is still waiting');
  assert.equal(await canvasAlpha(120, 80), 0, 'The newer frame is still held');
  assert.equal((await state()).undo, 0, 'A visible worker frame does not commit history');
  await page.evaluate(() => {
    window.holdPreviewDispatch = false;
    window.releaseHeldPreviewDispatch();
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
  });
  await page.waitForFunction(() => window.previewResults === 2);
  assert.equal(await page.evaluate(() => window.previewMessages.at(-1).append), true, 'worker returns a delta patch for appended samples');
  await page.mouse.up();
  assert.equal(await canvasAlpha(30, 40), 0, 'Cancelling restores the committed canvas');
  assert.equal(await canvasAlpha(120, 80), 0, 'The late worker frame cannot repaint a cancelled stroke');
  assert.equal(await overlayHasInk(60, 45, 30, 30), false, 'Cancelling clears the live brush path');
  assert.equal((await state()).undo, 0, 'Cancelling does not create a history entry');
  await page.mouse.move(bounds.x + 30, bounds.y + 40);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 220, bounds.y + 80, { steps: 10 });
  assert.deepEqual(await page.evaluate(() => window.liveOverlayPaths.map((path) => path.segments)), [4, 10], 'The next brush gesture starts with a fresh path');
  await page.waitForFunction(() => {
    const pixels = document.getElementById('overlay').getContext('2d').getImageData(0, 0, 320, 240).data;
    for (let offset = 3; offset < pixels.length; offset += 4) if (pixels[offset]) return true;
    return false;
  });
  assert.ok(await page.locator('#overlay').evaluate((canvas) => canvas.getContext('2d').getImageData(30, 30, 80, 60).data.some((value, index) => index % 4 === 3 && value > 0)), 'brush path appears on overlay before pointer release');
  await page.waitForFunction(() => {
    const brush = document.getElementById('canvas').getContext('2d');
    return brush.getImageData(30, 40, 1, 1).data[3] > 0 && brush.getImageData(220, 80, 1, 1).data[3] > 0;
  });
  await page.mouse.up();
  assert.equal((await state()).undo, 1);
  const alpha = await canvasAlpha(125, 60);
  assert.ok(alpha > 0, 'brush gesture paints pixels');
  assert.equal(await overlayHasInk(60, 45, 30, 30), false, 'Committing clears the live brush path');
  const previousDiameter = await page.locator('#diameter').inputValue();
  await page.locator('#diameter').fill('1');
  const previousScroll = await page.evaluate(() => { const viewport = document.getElementById('viewport'); return [viewport.scrollLeft, viewport.scrollTop]; });
  await page.locator('#zoom').selectOption('0.125');
  const lowZoomBounds = await page.locator('#overlay').boundingBox();
  const previousPreviewCount = await page.evaluate(() => window.previewCommands.length);
  const livePathCount = await page.evaluate(() => window.liveOverlayPaths.length);
  await page.evaluate(() => {
    const arc = CanvasRenderingContext2D.prototype.arc;
    window.restoreOverlayArc = () => { CanvasRenderingContext2D.prototype.arc = arc; };
    CanvasRenderingContext2D.prototype.arc = function (...args) {
      if (this.canvas.id === 'overlay') window.liveBrushDabRadius = args[2];
      return arc.apply(this, args);
    };
  });
  await page.mouse.move(lowZoomBounds.x + 100 * 0.125, lowZoomBounds.y + 100 * 0.125);
  await page.mouse.down();
  await page.waitForFunction((previous) => window.previewCommands.length > previous, previousPreviewCount);
  assert.equal(await page.evaluate(() => window.liveBrushDabRadius), 4, 'The initial brush dab matches the minimum visible brush width at low zoom');
  await page.evaluate(() => window.restoreOverlayArc());
  await page.keyboard.press('Escape');
  await page.mouse.up();
  await page.locator('#zoom').selectOption('1');
  await page.evaluate(([left, top]) => document.getElementById('viewport').scrollTo(left, top), previousScroll);
  await page.locator('#diameter').fill(previousDiameter);
  await page.evaluate((count) => { window.liveOverlayPaths.splice(count); }, livePathCount);
  await page.locator('[data-tool="select_lasso"]').click();
  await page.mouse.move(bounds.x + 45, bounds.y + 145);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 115, bounds.y + 145);
  await page.mouse.move(bounds.x + 115, bounds.y + 205);
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.ok(await overlayHasInk(72, 167, 16, 16), 'The active lasso closes back to its starting point');
  await page.mouse.move(bounds.x + 45, bounds.y + 205);
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.equal(await overlayHasInk(72, 167, 16, 16), false, 'Extending the lasso replaces its previous closing edge');
  assert.ok(await overlayHasInk(41, 167, 8, 16), 'The new lasso edge closes back to the start');
  assert.deepEqual(await page.evaluate(() => window.liveOverlayPaths.map((path) => path.segments)), [4, 10, 3], 'The open lasso path also appends each segment once');
  await page.keyboard.press('Escape');
  await page.mouse.up();
  assert.equal(await overlayHasInk(41, 167, 8, 16), false, 'Cancelling clears the lasso path');
  assert.equal((await state()).undo, 1, 'Cancelling a lasso does not commit a selection');
  await page.evaluate(() => window.restoreLivePathCounter());
  const liveShapeCases = [
    ['line', [250, 42, 310, 78]],
    ['rectangle', [250, 92, 310, 138]],
    ['ellipse', [250, 152, 310, 204]],
  ];
  for (const [tool, [startX, startY, endX, endY]] of liveShapeCases) {
    await page.locator(`[data-tool="${tool}"]`).click();
    const beforeCancel = (await state()).undo;
    await page.evaluate(() => { window.overlayDrawCalls = []; });
    await page.mouse.move(bounds.x + startX + 0.25, bounds.y + startY + 0.25);
    await page.mouse.down();
    await page.mouse.move(bounds.x + endX + 0.25, bounds.y + endY + 0.25, { steps: 3 });
    await page.evaluate(() => new Promise(requestAnimationFrame));
    assert.ok(await overlayHasInk(startX - 4, startY - 4, endX - startX + 8, endY - startY + 8), `${tool} shows a live outline while dragging`);
    const outlineCalls = await overlayCalls();
    const drawn = outlineCalls.at(-1);
    if (tool === 'line') {
      assert.deepEqual(outlineCalls.map(({ method }) => method), ['moveTo', 'lineTo']);
      assertCoordinates(outlineCalls.flatMap(({ args }) => args), [startX + 0.25, startY + 0.25, endX + 0.25, endY + 0.25], 'Line preview follows the dragged endpoints');
    } else if (tool === 'rectangle') {
      assert.equal(drawn.method, 'rect', 'Rectangle preview draws a rectangle');
      assert.deepEqual(drawn.args, [startX, startY, endX + 2 - startX, endY + 2 - startY], 'Rectangle preview matches the committed rectangle bounds');
      const { args: [left, top, width, height] } = drawn;
      assert.equal(await overlayHasInk(left + width / 2 - 2, top + height / 2 - 2, 4, 4), false, 'Rectangle preview leaves its interior clear');
    } else {
      assert.equal(drawn.method, 'ellipse', 'Ellipse preview draws an ellipse');
      assert.deepEqual(drawn.args.slice(0, 5), [
        (startX + endX + 2) / 2, (startY + endY + 2) / 2,
        (endX + 2 - startX) / 2, (endY + 2 - startY) / 2, 0,
      ], 'Ellipse preview matches the committed ellipse bounds');
      assert.equal(await overlayHasInk(startX + 1, startY + 1, 3, 3), false, 'Ellipse preview leaves the corner outside its curve clear');
    }
    await page.keyboard.press('Escape');
    await page.mouse.up();
    assert.equal(await overlayHasInk(startX - 4, startY - 4, endX - startX + 8, endY - startY + 8), false, `${tool} cancellation clears its live outline`);
    assert.equal((await state()).undo, beforeCancel, `${tool} cancellation does not commit history`);
    await page.mouse.move(bounds.x + startX, bounds.y + startY);
    await page.mouse.down();
    await page.mouse.move(bounds.x + endX, bounds.y + endY, { steps: 3 });
    await page.mouse.up();
    assert.equal((await state()).undo, beforeCancel + 1, `${tool} release commits its operation`);
    await command({ op: 'undo' });
  }
  await command({ op: 'select_none' });
  await page.locator('[data-tool="move_pixels"]').click();
  await page.mouse.move(bounds.x + 70, bounds.y + 70);
  await page.evaluate(() => new Promise(requestAnimationFrame));
  const beforeMovePixelsDrag = await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 94, bounds.y + 86, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.ok(await overlayHasInk(22, 20, 2, 12), 'Move pixels shows a live transformed outline and handles');
  await page.keyboard.press('Escape');
  await page.mouse.up();
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.deepEqual(await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]), beforeMovePixelsDrag, 'Cancelling a move restores the pre-drag overlay');
  await page.mouse.move(bounds.x + 70, bounds.y + 70);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 94, bounds.y + 86, { steps: 3 });
  const beforeMovePixels = (await state()).undo;
  await page.mouse.up();
  assert.equal((await state()).undo, beforeMovePixels + 1, 'Move pixels commits the transformed layer');
  await command({ op: 'undo' });
  await command({ op: 'select_rectangle', horizontal: 30, vertical: 30, right: 150, bottom: 130 });
  await page.locator('[data-tool="move_selection"]').click();
  await page.mouse.move(bounds.x + 140, bounds.y + 80);
  await page.evaluate(() => new Promise(requestAnimationFrame));
  const moveSelectionOverlayBeforeDrag = await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]);
  assert.deepEqual((await state()).bounds, { left: 30, top: 30, right: 150, bottom: 130 });
  await page.mouse.move(bounds.x + 60, bounds.y + 60);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 82, bounds.y + 74, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.ok(await overlayHasInk(164, 60, 16, 84), 'Move selection shows a live transformed outline and handles');
  assert.ok(await overlayHasInk(164, 136, 16, 16), 'Move selection shows the shifted bottom-right handle');
  assertCoordinates((await overlayCalls()).filter(({ method }) => method === 'moveTo' || method === 'lineTo').flatMap(({ args }) => args), [52, 44, 172, 44, 172, 144, 52, 144], 'Move selection translates every live corner');
  const beforeMoveCancel = (await state()).undo;
  await page.keyboard.press('Escape');
  await page.mouse.up();
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.deepEqual(await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]), moveSelectionOverlayBeforeDrag, 'Cancelling a move selection restores the pre-drag overlay');
  assert.equal((await state()).undo, beforeMoveCancel, 'Cancelling a move keeps history unchanged');
  assert.deepEqual((await state()).bounds, { left: 30, top: 30, right: 150, bottom: 130 }, 'Cancelling a move keeps the original selection bounds');
  for (const [name, start, end, expected, committedBounds] of [
    ['corner', [150, 130], [180, 155], [30, 30, 180, 30, 180, 155, 30, 155], { left: 29, top: 29, right: 181, bottom: 156 }],
    ['edge', [150, 80], [180, 80], [30, 30, 180, 30, 180, 130, 30, 130], { left: 29, top: 30, right: 181, bottom: 130 }],
    ['rotation', [90, 6], [164, 80], [140, 20, 140, 140, 40, 140, 40, 20], { left: 40, top: 20, right: 140, bottom: 140 }],
  ]) {
    await page.mouse.move(bounds.x + start[0], bounds.y + start[1]);
    await page.mouse.down();
    await page.mouse.move(bounds.x + end[0], bounds.y + end[1], { steps: 3 });
    await page.evaluate(() => new Promise(requestAnimationFrame));
    const calls = await overlayCalls();
    assertCoordinates(calls.filter(({ method }) => method === 'moveTo' || method === 'lineTo').flatMap(({ args }) => args), expected, `${name} drag transforms every outline corner`);
    const handles = calls.filter(({ method }) => method === 'arc');
    assert.equal(handles.length, 9, `${name} drag retains all transform handles`);
    assertCoordinates(handles.slice(0, 4).flatMap(({ args }) => args.slice(0, 2)), [...expected.slice(0, 4), ...expected.slice(6, 8), ...expected.slice(4, 6)], `${name} drag keeps corner handles on the outline`);
    await page.keyboard.press('Escape');
    await page.mouse.up();
    assert.deepEqual(await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]), moveSelectionOverlayBeforeDrag, `Cancelling ${name} drag restores the original overlay`);
    assert.equal((await state()).undo, beforeMoveCancel, `Cancelling ${name} drag keeps history unchanged`);
    await page.mouse.move(bounds.x + start[0], bounds.y + start[1]);
    await page.mouse.down();
    await page.mouse.move(bounds.x + end[0], bounds.y + end[1], { steps: 3 });
    await page.mouse.up();
    assert.equal((await state()).undo, beforeMoveCancel + 1, `Releasing ${name} drag commits one operation`);
    assert.deepEqual((await state()).bounds, committedBounds, `Releasing ${name} drag commits the transformed mask including its bilinear fringe`);
    await command({ op: 'undo' });
    assert.deepEqual((await state()).bounds, { left: 30, top: 30, right: 150, bottom: 130 }, `Undoing ${name} drag restores the original bounds`);
  }
  await page.mouse.move(bounds.x + 60, bounds.y + 60);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 82, bounds.y + 74, { steps: 3 });
  await page.mouse.up();
  assert.equal((await state()).undo, beforeMoveCancel + 1, 'Move selection commits one undoable operation');
  assert.deepEqual((await state()).bounds, { left: 52, top: 44, right: 172, bottom: 144 }, 'Move selection shifts the committed selection bounds');
  await command({ op: 'undo' });
  await command({ op: 'undo' });
  const canvasSnapshot = () => page.locator('#canvas').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]);
  const overlaySnapshot = () => page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]);
  const clickTool = async (tool) => {
    await page.locator(`[data-tool="${tool}"]`).evaluate((button) => button.click());
    await page.evaluate(() => new Promise(requestAnimationFrame));
  };
  await clickTool('hand');
  const beforeToolSwitch = { history: (await state()).history_id, pixels: await canvasSnapshot(), overlay: await overlaySnapshot() };
  for (const [tool, target, start, end] of [
    ['line', 'hand', [120, 100], [200, 150]],
    ['gradient', 'hand', [120, 100], [200, 150]],
    ['move_pixels', 'rectangle', [60, 60], [100, 90]],
  ]) {
    await clickTool(tool);
    await page.mouse.move(bounds.x + start[0], bounds.y + start[1]);
    await page.mouse.down();
    await page.mouse.move(bounds.x + end[0], bounds.y + end[1], { steps: 3 });
    await page.evaluate(() => new Promise(requestAnimationFrame));
    await clickTool(target);
    assert.equal(await page.evaluate(() => window.paintZ.getTool()), target, `Switching away from ${tool} selects the new tool`);
    await page.mouse.up();
    await page.evaluate(() => new Promise(requestAnimationFrame));
    assert.equal((await state()).history_id, beforeToolSwitch.history, `Switching tools during a ${tool} drag does not commit history`);
    assert.deepEqual(await canvasSnapshot(), beforeToolSwitch.pixels, `Switching tools during a ${tool} drag does not change pixels`);
    assert.deepEqual(await overlaySnapshot(), beforeToolSwitch.overlay, `Switching tools during a ${tool} drag clears its live overlay`);
  }
  await clickTool('line');
  const beforeReselect = (await state()).undo;
  await page.mouse.move(bounds.x + 120, bounds.y + 100);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 200, bounds.y + 150, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  await clickTool('line');
  await page.mouse.up();
  assert.equal((await state()).undo, beforeReselect + 1, 'Reselecting the active tool keeps the in-progress gesture');
  await command({ op: 'undo' });
  await clickTool('hand');
  const beforeCommandCases = { history: (await state()).history_id, pixels: await canvasSnapshot() };
  for (const [tool, start, end, key] of [
    ['line', [120, 100], [200, 150], 'z'],
    ['line', [120, 100], [200, 150], 'y'],
    ['gradient', [120, 100], [200, 150], 'z'],
    ['move_pixels', [60, 60], [100, 90], 'z'],
  ]) {
    await clickTool(tool);
    await command({ op: 'rectangle', horizontal: 10, vertical: 10, right: 20, bottom: 20, filled: true, color: '#123456' });
    if (key === 'y') await command({ op: 'undo' });
    await page.mouse.move(bounds.x + start[0], bounds.y + start[1]);
    await page.mouse.down();
    await page.mouse.move(bounds.x + end[0], bounds.y + end[1], { steps: 3 });
    await page.evaluate(() => new Promise(requestAnimationFrame));
    const beforeCommand = await state();
    await page.evaluate(() => document.activeElement?.blur?.());
    await page.keyboard.press(`Control+${key}`);
    const afterCommand = await state();
    assert.notEqual(afterCommand.history_id, beforeCommand.history_id, `Ctrl+${key} during a ${tool} drag runs immediately`);
    const afterCommandPixels = await canvasSnapshot();
    await page.mouse.up();
    await page.evaluate(() => new Promise(requestAnimationFrame));
    assert.equal((await state()).history_id, afterCommand.history_id, `Releasing after Ctrl+${key} during a ${tool} drag does not commit the stale gesture`);
    assert.deepEqual(await canvasSnapshot(), afterCommandPixels, `Releasing after Ctrl+${key} during a ${tool} drag leaves command pixels intact`);
    if (key === 'y') await command({ op: 'undo' });
    assert.equal((await state()).history_id, beforeCommandCases.history, `History returns after the ${tool} Ctrl+${key} probe`);
    assert.deepEqual(await canvasSnapshot(), beforeCommandCases.pixels, `History restores the pixels after the ${tool} Ctrl+${key} probe`);
  }
  await clickTool('gradient');
  await page.mouse.move(bounds.x + 120, bounds.y + 100);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 200, bounds.y + 150, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  await page.evaluate(() => {
    window.unregisterSwitchExtensionTool = window.paintZ.registerTool({ id: 'switch-extension-tool', label: '切换扩展', select() {} });
  });
  await clickTool('switch-extension-tool');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'switch-extension-tool', 'Switching to an extension tool during a drag selects it');
  const afterExtensionSwitch = (await state()).history_id;
  await page.mouse.up();
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.equal((await state()).history_id, afterExtensionSwitch, 'Switching to an extension tool during a drag does not commit the old gesture');
  await page.evaluate(() => window.unregisterSwitchExtensionTool());
  await clickTool('gradient');
  await page.mouse.move(bounds.x + 120, bounds.y + 100);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 200, bounds.y + 150, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  await page.evaluate(() => {
    window.unregisterFailingSwitchTool = window.paintZ.registerTool({ id: 'failing-switch-tool', label: '失败切换扩展', select() { throw new Error('switch failed'); } });
  });
  await clickTool('failing-switch-tool');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'gradient', 'A failing extension switch keeps the active tool');
  const beforeFailedSwitchRelease = (await state()).undo;
  await page.mouse.up();
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.equal((await state()).undo, beforeFailedSwitchRelease + 1, 'A failing extension switch preserves the in-progress gesture');
  await page.evaluate(() => window.unregisterFailingSwitchTool());
  await page.evaluate(() => {
    window.unregisterCursorCheckTool = window.paintZ.registerTool({ id: 'cursor-check-tool', label: '光标检查扩展', select() {}, options: document.createElement('span'), cursor: 'help' });
  });
  await page.locator('[data-tool="cursor-check-tool"]').click();
  assert.equal(await page.locator('#overlay').evaluate((canvas) => canvas.style.cursor), 'help', 'custom extension cursor is applied');
  await page.mouse.move(panBounds.x + 150, panBounds.y + 150);
  await page.mouse.down({ button: 'middle' });
  await page.mouse.move(panBounds.x + 170, panBounds.y + 170);
  await page.mouse.up({ button: 'middle' });
  assert.equal(await page.locator('#overlay').evaluate((canvas) => canvas.style.cursor), 'help', 'custom extension cursor returns after panning');
  await page.evaluate(() => window.unregisterCursorCheckTool());
  assert.equal(await page.evaluate(() => {
    try { window.paintZ.registerTool({ id: 42, label: 'Invalid ID', select() {} }); return false; }
    catch (error) { return error instanceof TypeError; }
  }), true, 'extension registration rejects non-string IDs');
  assert.equal(await page.evaluate(() => {
    try { window.paintZ.registerTool({ id: 'missing-label-tool', select() {} }); return false; }
    catch (error) { return error instanceof TypeError; }
  }), true, 'extension registration requires a label');
  assert.equal(await page.evaluate(() => {
    try { window.paintZ.registerTool({ id: 'blank-label-tool', label: '  ', select() {} }); return false; }
    catch (error) { return error instanceof TypeError; }
  }), true, 'extension registration rejects a blank label');
  assert.equal(await page.evaluate(() => {
    try { window.paintZ.registerTool({ id: 'invalid-dispose-tool', label: 'Invalid dispose', select() {}, dispose: true }); return false; }
    catch (error) { return error instanceof TypeError; }
  }), true, 'extension registration rejects a non-function dispose callback');
  await page.evaluate(() => {
    window.extensionSelectionCount = 0;
    window.extensionEvents = [];
    window.extensionToolChanges = [];
    window.extensionOptionDisposals = 0;
    window.removeExtensionEventListener = window.paintZ.on('refresh', () => window.extensionEvents.push('refresh'));
    window.removeToolChangeListener = window.paintZ.on('tool-change', ({ tool }) => window.extensionToolChanges.push(tool));
    window.unregisterTestTool = window.paintZ.registerTool({
      id: 'browser-test-tool', label: '测试扩展', select: () => window.extensionSelectionCount++,
      options: () => { const label = document.createElement('label'); label.textContent = '扩展强度'; return label; },
      dispose: () => window.extensionOptionDisposals++,
    });
  });
  await page.locator('[data-tool="browser-test-tool"]').click();
  assert.equal(await page.evaluate(() => window.extensionSelectionCount), 1, 'registered tool runs its selection callback');
  assert.equal(await page.locator('#tool-extension-options').isVisible(), true, 'extension options become visible with the selected tool');
  assert.equal(await page.locator('#tool-extension-options').textContent(), '扩展强度', 'extension options mount as DOM content');
  assert.equal(await page.locator('#gradient-type-label').isHidden(), true, 'built-in options are hidden for extension tools');
  await page.locator('[data-tool="browser-test-tool"]').click();
  assert.equal(await page.evaluate(() => window.extensionSelectionCount), 2, 'reselecting an active extension preserves its selection callback');
  assert.equal(await page.evaluate(() => window.extensionOptionDisposals), 0, 'reselecting an active extension keeps its mounted options alive');
  assert.deepEqual(await page.evaluate(() => window.extensionToolChanges), ['browser-test-tool'], 'tool-change fires only when the selected tool changes');
  assert.equal(await page.locator('#overlay').evaluate((canvas) => canvas.style.cursor), 'crosshair', 'extension cursor is applied');
  await command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 1, bottom: 1, filled: true, color: '#000000' });
  assert.ok(await page.evaluate(() => window.extensionEvents.includes('refresh')), 'refresh lifecycle listeners receive editor refreshes');
  await page.locator('[data-tool="gradient"]').click();
  assert.equal(await page.locator('#tool-extension-options').isHidden(), true, 'extension options hide when switching to a built-in tool');
  assert.equal(await page.evaluate(() => window.extensionOptionDisposals), 1, 'switching away disposes mounted extension options exactly once');
  assert.equal(await page.locator('#gradient-type-label').isVisible(), true, 'built-in options return for their tool');
  await page.locator('[data-tool="browser-test-tool"]').click();
  await page.evaluate(() => window.unregisterTestTool());
  assert.equal(await page.locator('[data-tool="browser-test-tool"]').count(), 0, 'unregistered tool is removed from the toolbox');
  assert.equal(await page.locator('#tool-extension-options').isHidden(), true, 'unregistering clears the extension option area');
  assert.equal(await page.evaluate(() => window.extensionOptionDisposals), 2, 'unregistering a selected extension disposes its options exactly once');
  await page.evaluate(() => {
    window.repeatReentryCount = 0;
    window.repeatReentryTargetCount = 0;
    window.reenterOnRepeat = false;
    window.unregisterRepeatReentryTarget = window.paintZ.registerTool({ id: 'repeat-reentry-target', label: '重复重入目标', select: () => window.repeatReentryTargetCount++ });
    window.unregisterRepeatReentrySource = window.paintZ.registerTool({
      id: 'repeat-reentry-source', label: '重复重入源',
      select: () => {
        window.repeatReentryCount++;
        if (window.reenterOnRepeat) document.querySelector('[data-tool="repeat-reentry-target"]').click();
      },
    });
  });
  await page.locator('[data-tool="repeat-reentry-source"]').click();
  await page.evaluate(() => { window.reenterOnRepeat = true; });
  await page.locator('[data-tool="repeat-reentry-source"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'repeat-reentry-source', 'repeat-selection callbacks cannot replace the active extension through nested selection');
  assert.deepEqual(await page.evaluate(() => [window.repeatReentryCount, window.repeatReentryTargetCount]), [2, 0], 'repeat-selection activation blocks nested extension callbacks');
  await page.evaluate(() => { window.unregisterRepeatReentrySource(); window.unregisterRepeatReentryTarget(); });
  await page.evaluate(() => {
    window.repeatSelfRemovalCount = 0;
    window.repeatSelfRemovalDisposals = 0;
    window.unregisterRepeatSelfRemovalTool = window.paintZ.registerTool({
      id: 'repeat-self-removal-tool', label: '重复自注销扩展', options: document.createElement('span'),
      select: () => {
        window.repeatSelfRemovalCount++;
        if (window.repeatSelfRemovalCount === 2) window.unregisterRepeatSelfRemovalTool();
      },
      dispose: () => window.repeatSelfRemovalDisposals++,
    });
  });
  await page.locator('[data-tool="repeat-self-removal-tool"]').click();
  await page.locator('[data-tool="repeat-self-removal-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'an active extension that unregisters during reselection falls back to the brush');
  assert.equal(await page.locator('[data-tool="repeat-self-removal-tool"]').count(), 0, 'self-unregistration during reselection removes the extension button');
  assert.equal(await page.evaluate(() => window.repeatSelfRemovalDisposals), 1, 'self-unregistration during reselection disposes mounted options exactly once');
  await page.evaluate(() => {
    window.repeatThrowingRemovalCount = 0;
    window.repeatThrowingRemovalDisposals = 0;
    window.unregisterRepeatThrowingRemovalTool = window.paintZ.registerTool({
      id: 'repeat-throwing-removal-tool', label: '重复异常自注销扩展', options: document.createElement('span'),
      select: () => {
        window.repeatThrowingRemovalCount++;
        if (window.repeatThrowingRemovalCount === 2) {
          window.unregisterRepeatThrowingRemovalTool();
          throw null;
        }
      },
      dispose: () => window.repeatThrowingRemovalDisposals++,
    });
  });
  await page.locator('[data-tool="repeat-throwing-removal-tool"]').click();
  await page.locator('[data-tool="repeat-throwing-removal-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'an extension that unregisters and throws during reselection falls back to the brush');
  assert.equal(await page.locator('[data-tool="repeat-throwing-removal-tool"]').count(), 0, 'throwing self-unregistration removes the extension button');
  assert.equal(await page.evaluate(() => window.repeatThrowingRemovalDisposals), 1, 'throwing self-unregistration disposes mounted options exactly once');
  assert.match(await page.locator('#status').textContent(), /null/, 'throwing self-unregistration reports the callback failure');
  const extensionRefreshCount = await page.evaluate(() => window.extensionEvents.length);
  await page.evaluate(() => window.removeExtensionEventListener());
  await page.evaluate(() => window.removeToolChangeListener());
  await command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 2, bottom: 2, filled: true, color: '#000000' });
  assert.equal(await page.evaluate(() => window.extensionEvents.length), extensionRefreshCount, 'event unsubscribe stops future notifications');
  await page.evaluate(() => { window.unregisterThrowingTool = window.paintZ.registerTool({ id: 'throwing-browser-tool', label: '异常扩展', select: () => { throw null; } }); });
  await page.locator('[data-tool="throwing-browser-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'a failed extension callback leaves the prior tool selected');
  assert.match(await page.locator('#status').textContent(), /null/, 'non-Error extension failures are reported in the status area');
  await page.evaluate(() => window.unregisterThrowingTool());
  await page.evaluate(() => {
    window.throwingOptionsSelectionCount = 0;
    window.unregisterThrowingOptionsTool = window.paintZ.registerTool({ id: 'throwing-options-tool', label: '异常选项扩展', select: () => window.throwingOptionsSelectionCount++, options: () => { throw new Error('intentional options failure'); } });
  });
  await page.locator('[data-tool="throwing-options-tool"]').click();
  assert.equal(await page.evaluate(() => window.throwingOptionsSelectionCount), 0, 'an options factory failure does not run extension activation');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'an options factory failure preserves the current tool');
  await page.evaluate(() => window.unregisterThrowingOptionsTool());
  await page.evaluate(() => {
    window.stableActivationDisposals = 0;
    window.unregisterStableActivationTool = window.paintZ.registerTool({
      id: 'stable-activation-tool', label: '稳定激活扩展', select() {},
      options: () => { const label = document.createElement('label'); label.textContent = '稳定设置'; return label; },
      dispose: () => window.stableActivationDisposals++,
    });
    window.unregisterActiveThrowingOptionsTool = window.paintZ.registerTool({ id: 'active-throwing-options-tool', label: '活动异常选项扩展', select() {}, options: () => { throw new Error('active options failure'); } });
    window.unregisterActiveThrowingSelectTool = window.paintZ.registerTool({ id: 'active-throwing-select-tool', label: '活动异常选择扩展', select: () => { throw new Error('active select failure'); }, options: document.createElement('span') });
    window.invalidPresentationRejected = false;
    try { window.paintZ.registerTool({ id: 'invalid-presentation-tool', label: '无效显示定义', shortcut: Symbol('invalid'), select() {} }); }
    catch (error) { window.invalidPresentationRejected = error instanceof TypeError; }
    const toolContainer = document.getElementById('tools');
    const appendTool = toolContainer.append;
    toolContainer.append = (...children) => {
      const result = appendTool.apply(toolContainer, children);
      if (children.some((child) => child.dataset?.tool === 'append-failure-tool')) throw new Error('intentional tool insertion failure');
      return result;
    };
    window.failedToolInsertionRejected = false;
    try { window.paintZ.registerTool({ id: 'append-failure-tool', label: '插入失败扩展', select() {} }); }
    catch (error) { window.failedToolInsertionRejected = error.message === 'intentional tool insertion failure'; }
    toolContainer.append = appendTool;
    window.unregisterAppendFailureTool = window.paintZ.registerTool({ id: 'append-failure-tool', label: '插入重试扩展', select() {} });
    window.unregisterInvalidOptionsTarget = window.paintZ.registerTool({
      id: 'invalid-options-target-tool', label: '无效节点目标扩展', select() {},
      options: document.implementation.createDocumentType('invalid-options', '', ''),
    });
  });
  assert.equal(await page.evaluate(() => window.invalidPresentationRejected), true, 'invalid optional display fields are rejected before registration');
  assert.equal(await page.locator('[data-tool="invalid-presentation-tool"]').count(), 0, 'a rejected display definition leaves no toolbox button behind');
  assert.equal(await page.evaluate(() => window.failedToolInsertionRejected), true, 'a toolbox insertion failure is reported to the caller');
  assert.equal(await page.locator('[data-tool="append-failure-tool"]').count(), 1, 'a failed registration can be retried without a stale extension entry');
  await page.evaluate(() => window.unregisterAppendFailureTool());
  await page.locator('[data-tool="stable-activation-tool"]').click();
  await page.locator('[data-tool="active-throwing-options-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stable-activation-tool', 'a failed options factory preserves the active extension');
  assert.equal(await page.locator('#tool-extension-options').textContent(), '稳定设置', 'a failed options factory preserves active extension options');
  assert.equal(await page.evaluate(() => window.stableActivationDisposals), 0, 'a failed options factory does not dispose active extension options');
  await page.locator('[data-tool="active-throwing-select-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stable-activation-tool', 'a failed select callback preserves the active extension');
  assert.equal(await page.locator('#tool-extension-options').textContent(), '稳定设置', 'a failed select callback preserves active extension options');
  assert.equal(await page.evaluate(() => window.stableActivationDisposals), 0, 'a failed select callback does not dispose active extension options');
  await page.locator('[data-tool="invalid-options-target-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stable-activation-tool', 'a DOM insertion failure preserves the previously active extension');
  assert.equal(await page.locator('#tool-extension-options').textContent(), '稳定设置', 'a DOM insertion failure preserves the previous options node');
  assert.equal(await page.evaluate(() => window.stableActivationDisposals), 0, 'a DOM insertion failure does not dispose previous extension options');
  await page.evaluate(() => window.unregisterInvalidOptionsTarget());
  await page.evaluate(() => {
    customElements.define('self-unregistering-switch-options', class extends HTMLElement {
      connectedCallback() { window.unregisterSelfUnregisteringSwitchTool(); }
    });
    window.unregisterSelfUnregisteringSwitchTool = window.paintZ.registerTool({
      id: 'self-unregistering-switch-tool', label: '切换时自注销扩展', options: document.createElement('self-unregistering-switch-options'), select() {},
    });
  });
  await page.locator('[data-tool="self-unregistering-switch-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'an incoming extension that unregisters during mount falls back safely');
  assert.equal(await page.evaluate(() => window.stableActivationDisposals), 1, 'a failed reentrant mount disposes the replaced extension options');
  await page.evaluate(() => window.unregisterSelfUnregisteringSwitchTool());
  await page.evaluate(() => { window.unregisterActiveThrowingOptionsTool(); window.unregisterActiveThrowingSelectTool(); window.unregisterStableActivationTool(); });
  await page.evaluate(() => {
    window.disposeTargetSelections = 0;
    window.unregisterDisposeIncomingTarget = window.paintZ.registerTool({ id: 'dispose-incoming-target', label: '清理注销输入目标', select: () => window.disposeTargetSelections++, options: document.createElement('span') });
    window.unregisterDisposeIncomingSource = window.paintZ.registerTool({
      id: 'dispose-incoming-source', label: '清理注销输入源', select() {}, options: document.createElement('span'),
      dispose: () => window.unregisterDisposeIncomingTarget(),
    });
  });
  await page.locator('[data-tool="dispose-incoming-source"]').click();
  await page.locator('[data-tool="dispose-incoming-target"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'disposing the prior tool can invalidate the incoming extension safely');
  assert.equal(await page.locator('[data-tool="dispose-incoming-target"]').count(), 0, 'a target removed during disposal is not mounted');
  assert.equal(await page.locator('#tool-extension-options').isHidden(), true, 'invalidated incoming options remain hidden');
  await page.evaluate(() => window.unregisterDisposeIncomingSource());
  await page.evaluate(() => {
    customElements.define('self-removing-options', class extends HTMLElement {
      connectedCallback() { window.unregisterMountReentryTool(); }
    });
    window.unregisterMountReentryTool = window.paintZ.registerTool({
      id: 'mount-reentry-tool', label: '挂载重入扩展', select() {}, options: document.createElement('self-removing-options'),
    });
  });
  await page.locator('[data-tool="mount-reentry-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'options mount reentry cannot activate a removed extension');
  assert.equal(await page.locator('[data-tool="mount-reentry-tool"]').count(), 0, 'options mount reentry removes the extension button');
  assert.equal(await page.locator('#tool-extension-options').isHidden(), true, 'options mount reentry leaves the options area hidden');
  await page.evaluate(() => {
    window.unregisterThrowingDisposeTool = window.paintZ.registerTool({ id: 'throwing-dispose-tool', label: '清理异常扩展', select() {}, options: document.createElement('span'), dispose: () => { throw new Error('intentional dispose failure'); } });
  });
  await page.locator('[data-tool="throwing-dispose-tool"]').click();
  await page.locator('[data-tool="stroke"]').click();
  await page.waitForFunction(() => document.getElementById('status').textContent.includes('intentional dispose failure'));
  await page.evaluate(() => window.unregisterThrowingDisposeTool());
  await page.evaluate(() => {
    window.reentrantDisposeCount = 0;
    window.unregisterReentrantDisposeTool = window.paintZ.registerTool({
      id: 'reentrant-dispose-tool', label: '重入清理扩展', select() {}, options: document.createElement('span'),
      dispose: () => { window.reentrantDisposeCount++; window.unregisterReentrantDisposeTool(); },
    });
  });
  await page.locator('[data-tool="reentrant-dispose-tool"]').click();
  await page.locator('[data-tool="stroke"]').click();
  assert.equal(await page.evaluate(() => window.reentrantDisposeCount), 1, 'reentrant unregister during dispose invokes cleanup only once');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'reentrant cleanup leaves the built-in fallback selected');
  await page.evaluate(() => {
    window.reentrantActivationCount = 0;
    window.unregisterReentrantActivationTarget = window.paintZ.registerTool({ id: 'reentrant-activation-target', label: '激活目标扩展', select: () => window.reentrantActivationCount++ });
    window.unregisterReentrantActivationSource = window.paintZ.registerTool({
      id: 'reentrant-activation-source', label: '激活源扩展', select: () => document.querySelector('[data-tool="reentrant-activation-target"]').click(),
    });
  });
  await page.locator('[data-tool="reentrant-activation-source"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'reentrant-activation-source', 'nested selection during extension activation cannot replace the requested tool');
  assert.equal(await page.evaluate(() => window.reentrantActivationCount), 0, 'nested extension activation is blocked during the outer activation');
  await page.evaluate(() => { window.unregisterReentrantActivationSource(); window.unregisterReentrantActivationTarget(); });
  await page.evaluate(() => {
    window.unregisterDisposeTarget = window.paintZ.registerTool({ id: 'dispose-unregistered-target', label: '清理注销目标', select() {}, options: document.createElement('span') });
    window.unregisterDisposeSource = window.paintZ.registerTool({
      id: 'dispose-unregister-source', label: '清理注销源', select() {}, options: document.createElement('span'),
      dispose: () => window.unregisterDisposeTarget(),
    });
  });
  await page.locator('[data-tool="dispose-unregister-source"]').click();
  await page.locator('[data-tool="dispose-unregistered-target"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'a target unregistered during prior-tool disposal falls back to a built-in tool');
  assert.equal(await page.locator('[data-tool="dispose-unregistered-target"]').count(), 0, 'dispose-time unregistration removes the target button');
  await page.evaluate(() => window.unregisterDisposeSource());
  await page.evaluate(() => {
    window.reentrantDisconnectCount = 0;
    customElements.define('reentrant-disconnect-options', class extends HTMLElement {
      disconnectedCallback() { document.querySelector('[data-tool="disconnect-reentry-target"]').click(); }
    });
    window.unregisterDisconnectTarget = window.paintZ.registerTool({ id: 'disconnect-reentry-target', label: '断开重入目标', select: () => window.reentrantDisconnectCount++ });
    window.unregisterDisconnectSource = window.paintZ.registerTool({
      id: 'disconnect-reentry-source', label: '断开重入源', select() {}, options: document.createElement('reentrant-disconnect-options'),
    });
  });
  await page.locator('[data-tool="disconnect-reentry-source"]').click();
  await page.locator('[data-tool="stroke"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'custom option disconnection cannot reenter tool selection');
  assert.equal(await page.evaluate(() => window.reentrantDisconnectCount), 0, 'disconnect callbacks cannot activate another extension during cleanup');
  await page.evaluate(() => { window.unregisterDisconnectSource(); window.unregisterDisconnectTarget(); });
  await page.evaluate(() => {
    window.reentrantSelectionCount = 0;
    window.unregisterReentrantTargetTool = window.paintZ.registerTool({ id: 'reentrant-target-tool', label: '重入目标扩展', select: () => window.reentrantSelectionCount++, options: document.createElement('span') });
    window.unregisterReentrantSelectorTool = window.paintZ.registerTool({
      id: 'reentrant-selector-tool', label: '重入选择扩展', select() {}, options: document.createElement('span'),
      dispose: () => document.querySelector('[data-tool="reentrant-target-tool"]').click(),
    });
  });
  await page.locator('[data-tool="reentrant-selector-tool"]').click();
  await page.locator('[data-tool="stroke"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'dispose callbacks cannot replace the tool currently being selected');
  assert.equal(await page.evaluate(() => window.reentrantSelectionCount), 0, 'selection reentered during disposal is ignored');
  await page.evaluate(() => { window.unregisterReentrantSelectorTool(); window.unregisterReentrantTargetTool(); });
  await page.evaluate(() => {
    window.selfRemovingDisposeCount = 0;
    window.unregisterSelfRemovingTool = window.paintZ.registerTool({
      id: 'self-removing-tool', label: '自注销扩展', select: () => window.unregisterSelfRemovingTool(),
      options: document.createElement('span'), dispose: () => window.selfRemovingDisposeCount++,
    });
  });
  await page.locator('[data-tool="self-removing-tool"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'an extension removed during select never becomes the active tool');
  assert.equal(await page.locator('[data-tool="self-removing-tool"]').count(), 0, 'self-unregistration removes the extension button');
  assert.equal(await page.evaluate(() => window.selfRemovingDisposeCount), 0, 'options from a failed activation are never disposed as mounted content');
  await page.evaluate(() => window.removeThrowingRefresh = window.paintZ.on('refresh', () => { throw undefined; }));
  await command({ op: 'rectangle', horizontal: 2, vertical: 2, right: 3, bottom: 3, filled: true, color: '#000000' });
  await page.waitForFunction(() => document.getElementById('status').textContent.includes('undefined'));
  await page.evaluate(() => window.removeThrowingRefresh());
  await page.evaluate(() => {
    window.refreshDispatchSnapshot = [];
    window.removeSnapshotOuter = window.paintZ.on('refresh', () => {
      window.refreshDispatchSnapshot.push('outer');
      window.removeSnapshotLate = window.paintZ.on('refresh', () => window.refreshDispatchSnapshot.push('late'));
    });
  });
  await command({ op: 'rectangle', horizontal: 3, vertical: 3, right: 4, bottom: 4, filled: true, color: '#000000' });
  assert.deepEqual(await page.evaluate(() => window.refreshDispatchSnapshot), ['outer'], 'listeners registered during dispatch do not run in the same refresh event');
  await page.evaluate(() => { window.removeSnapshotOuter(); window.removeSnapshotLate(); });
  await page.evaluate(() => {
    window.dispatchSnapshot = [];
    window.removeDispatchOuter = window.paintZ.on('refresh', () => {
      window.dispatchSnapshot.push('outer');
      window.removeDispatchOuter();
      window.removeDispatchInner();
    });
    window.removeDispatchInner = window.paintZ.on('refresh', () => window.dispatchSnapshot.push('inner'));
  });
  await command({ op: 'rectangle', horizontal: 4, vertical: 4, right: 5, bottom: 5, filled: true, color: '#000000' });
  assert.deepEqual(await page.evaluate(() => window.dispatchSnapshot), ['outer'], 'a listener removed during dispatch does not run in the same refresh event');
  await page.evaluate(() => {
    window.unregisterSnapshotTool = window.paintZ.registerTool({
      id: 'snapshot-dispatch-tool', label: '分发快照扩展', select() {},
      options: document.createElement('span'),
    });
  });
  await page.locator('[data-tool="snapshot-dispatch-tool"]').click();
  await page.evaluate(() => {
    window.toolChangeSnapshot = [];
    window.removeToolChangeOuter = window.paintZ.on('tool-change', () => {
      window.toolChangeSnapshot.push('outer');
      window.removeToolChangeLate = window.paintZ.on('tool-change', () => window.toolChangeSnapshot.push('late'));
    });
  });
  await page.locator('[data-tool="stroke"]').click();
  assert.deepEqual(await page.evaluate(() => window.toolChangeSnapshot), ['outer'], 'tool-change listeners registered during dispatch do not run in the same event');
  await page.evaluate(() => {
    window.removeToolChangeOuter();
    window.removeToolChangeLate();
    window.toolChangeRemovalSnapshot = [];
    window.removeToolChangeRemovalOuter = window.paintZ.on('tool-change', () => {
      window.toolChangeRemovalSnapshot.push('outer');
      window.removeToolChangeRemovalInner();
    });
    window.removeToolChangeRemovalInner = window.paintZ.on('tool-change', () => window.toolChangeRemovalSnapshot.push('inner'));
  });
  await page.locator('[data-tool="snapshot-dispatch-tool"]').click();
  assert.deepEqual(await page.evaluate(() => window.toolChangeRemovalSnapshot), ['outer'], 'tool-change listeners removed during dispatch do not run later in the same event');
  await page.evaluate(() => { window.removeToolChangeRemovalOuter(); window.unregisterSnapshotTool(); });
  await page.evaluate(() => {
    window.throwingDisconnectDisposals = 0;
    customElements.define('throwing-disconnect-options', class extends HTMLElement {
      disconnectedCallback() { throw new Error('disconnect boom'); }
    });
    window.unregisterThrowingDisconnectTool = window.paintZ.registerTool({
      id: 'throwing-disconnect-tool', label: '断开异常扩展', select() {},
      options: document.createElement('throwing-disconnect-options'),
      dispose: () => window.throwingDisconnectDisposals++,
    });
    window.unregisterThrowingDisconnectNext = window.paintZ.registerTool({
      id: 'throwing-disconnect-next', label: '断开异常下一扩展', select() {},
      options: () => { const label = document.createElement('span'); label.textContent = '下一扩展设置'; return label; },
    });
  });
  const errorsBeforeThrowingDisconnect = errors.length;
  await page.locator('[data-tool="throwing-disconnect-tool"]').click();
  await page.locator('[data-tool="throwing-disconnect-next"]').click();
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'throwing-disconnect-next', 'a throwing disconnectedCallback does not block switching to the next tool');
  assert.equal(await page.locator('#tool-extension-options').textContent(), '下一扩展设置', 'a throwing disconnectedCallback still clears disposed extension options before mounting the next tool');
  assert.equal(await page.evaluate(() => window.throwingDisconnectDisposals), 1, 'dispose still runs when disconnectedCallback throws during a switch');
  await new Promise((resolve) => setTimeout(resolve, 50));
  assert.deepEqual(errors.slice(errorsBeforeThrowingDisconnect), ['disconnect boom'], 'a throwing disconnectedCallback is reported as an uncatchable DOM callback error during a switch');
  errors.splice(errorsBeforeThrowingDisconnect);
  await page.evaluate(() => {
    window.throwingDisconnectDisposals = 0;
    window.unregisterThrowingDisconnectSelf = window.paintZ.registerTool({
      id: 'throwing-disconnect-self', label: '断开异常自清理扩展', select() {},
      options: document.createElement('throwing-disconnect-options'),
      dispose: () => window.throwingDisconnectDisposals++,
    });
  });
  const errorsBeforeUnregisterThrowingDisconnect = errors.length;
  await page.locator('[data-tool="throwing-disconnect-self"]').click();
  await page.evaluate(() => window.unregisterThrowingDisconnectSelf());
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'unregistering with a throwing disconnectedCallback still falls back to the brush');
  assert.equal(await page.evaluate(() => window.throwingDisconnectDisposals), 1, 'dispose still runs after a throwing disconnectedCallback');
  assert.equal(await page.locator('#tool-extension-options').isHidden(), true, 'options stay hidden after a throwing disconnectedCallback during unregister');
  await new Promise((resolve) => setTimeout(resolve, 50));
  assert.deepEqual(errors.slice(errorsBeforeUnregisterThrowingDisconnect), ['disconnect boom'], 'a throwing disconnectedCallback is reported as an uncatchable DOM callback error during unregister');
  errors.splice(errorsBeforeUnregisterThrowingDisconnect);
  await page.evaluate(() => { window.unregisterThrowingDisconnectTool(); window.unregisterThrowingDisconnectNext(); });
  await command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 320, bottom: 240, filled: true, color: '#ff0000' });
  await page.waitForSelector('#history-list .history-preview');
  assert.ok(await page.locator('#history-list .history-preview').count() >= 2, 'History entries carry thumbnails');
  const historyOptions = page.locator('#history-list [role="option"]');
  const historyCount = await historyOptions.count();
  const selectedHistoryIndex = await page.locator('#history-list [role="option"][aria-selected="true"]').evaluate((row) => [...row.parentElement.children].indexOf(row));
  assert.equal(await page.locator('#history-list [role="option"][aria-selected="true"]').isDisabled(), false, 'The current history item remains keyboard focusable');
  assert.deepEqual(await historyOptions.evaluateAll((rows) => rows.map((row) => row.tabIndex)), Array.from({ length: historyCount }, (_, index) => index === selectedHistoryIndex ? 0 : -1), 'History exposes one Tab stop');
  {
    const historyState = await state();
    const activeNode = historyState.history_nodes.find((node) => node.id === historyState.history_id);
    const activeCaption = page.locator('#history-list [role="option"][aria-selected="true"] span');
    assert.equal(await activeCaption.textContent(), activeNode.label, 'History keeps labels free of repeated depth prefixes');
    assert.match(await activeCaption.evaluate((caption) => caption.style.paddingInlineStart), /^\d+px$/, 'History shows depth as indentation');
  }
  await historyOptions.nth(selectedHistoryIndex).focus();
  const colorsBeforeHistoryShortcut = await page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]);
  await page.keyboard.press('x');
  assert.deepEqual(await page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]), colorsBeforeHistoryShortcut, 'History navigation focus does not trigger editor shortcuts');
  await page.keyboard.press('ArrowUp');
  assert.equal(await page.locator('#history-list [role="option"][aria-selected="true"]').evaluate((row) => [...row.parentElement.children].indexOf(row)), selectedHistoryIndex - 1, 'ArrowUp selects the previous history item');
  assert.equal(await page.evaluate(() => document.activeElement.getAttribute('aria-selected')), 'true', 'History focus follows the selected entry');
  await page.keyboard.press('Home');
  assert.equal(await page.locator('#history-list [role="option"][aria-selected="true"]').evaluate((row) => [...row.parentElement.children].indexOf(row)), 0, 'Home selects the first history item');
  await page.keyboard.press('ArrowDown');
  assert.equal(await page.locator('#history-list [role="option"][aria-selected="true"]').evaluate((row) => [...row.parentElement.children].indexOf(row)), 1, 'ArrowDown selects the next history item');
  await page.keyboard.press('End');
  assert.equal(await page.locator('#history-list [role="option"][aria-selected="true"]').evaluate((row) => [...row.parentElement.children].indexOf(row)), historyCount - 1, 'End selects the last history item');
  await historyOptions.nth(selectedHistoryIndex).focus();
  await historyOptions.nth(selectedHistoryIndex).click();
  {
    await command({ op: 'new', width: 320, height: 240 });
    await command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 320, bottom: 240, filled: true, color: '#ff0000' });
    await command({ op: 'add_layer', name: 'Stamp target' });
    await command({ op: 'add_layer', name: 'Keyboard layer' });
    await page.waitForFunction(() => window.paintZ.getState().layers.length === 3);
    const layerRows = page.locator('#layers [role="listitem"]');
    const activeLayerId = () => page.evaluate(() => window.paintZ.getState().layers[window.paintZ.getState().active].id);
    const displayOrderIds = () => page.evaluate(() => [...document.querySelectorAll('#layers [role="listitem"]')].map((row) => Number(row.dataset.layerId)));
    assert.deepEqual(await layerRows.evaluateAll((rows) => rows.map((row) => row.tabIndex)), [0, -1, -1], 'Layer list exposes one Tab stop on the active row');
    assert.deepEqual(await layerRows.evaluateAll((rows) => rows.map((row) => row.getAttribute('aria-current'))), ['true', null, null], 'Only the active layer row is marked current');
    assert.equal(await layerRows.nth(0).getAttribute('data-layer-id'), String(await activeLayerId()), 'The topmost row is the active layer when a layer is added');
    await layerRows.nth(0).focus();
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(() => document.activeElement === document.querySelector('#layers [role="listitem"] button')), true, 'Tab reaches a layer visibility button from the active row');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await page.evaluate(() => document.activeElement === document.querySelector('#layers [role="listitem"]')), true, 'Shift+Tab returns from the visibility button to the layer row');
    const colorsBeforeLayerKeys = await page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]);
    await page.keyboard.press('x');
    assert.deepEqual(await page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]), colorsBeforeLayerKeys, 'Layer list focus does not trigger editor shortcuts');
    await page.keyboard.press('ArrowDown');
    assert.equal(await activeLayerId(), (await displayOrderIds())[1], 'ArrowDown selects the next layer in display order');
    await page.waitForFunction((id) => document.activeElement?.dataset?.layerId === String(id), await activeLayerId());
    assert.deepEqual(await layerRows.evaluateAll((rows) => rows.map((row) => row.tabIndex)), [-1, 0, -1], 'Tab stop follows the active layer row');
    await page.keyboard.press('End');
    assert.equal(await activeLayerId(), (await displayOrderIds())[2], 'End selects the bottom layer in display order');
    await page.waitForFunction((id) => document.activeElement?.dataset?.layerId === String(id), await activeLayerId());
    await page.keyboard.press('ArrowUp');
    assert.equal(await activeLayerId(), (await displayOrderIds())[1], 'ArrowUp selects the previous layer in display order');
    await page.waitForFunction((id) => document.activeElement?.dataset?.layerId === String(id), await activeLayerId());
    await page.keyboard.press('Home');
    assert.equal(await activeLayerId(), (await displayOrderIds())[0], 'Home selects the first layer in display order');
    await page.waitForFunction((id) => document.activeElement?.dataset?.layerId === String(id), await activeLayerId());
    await page.keyboard.press('ArrowUp');
    assert.equal(await activeLayerId(), (await displayOrderIds())[0], 'ArrowUp at the top layer keeps the selection');
    await page.waitForFunction((id) => document.activeElement?.dataset?.layerId === String(id), await activeLayerId());
    const layerActions = page.locator('.layer-actions');
    for (const name of ['新建图层', '新建图层组', '放入图层组', '移出图层组', '复制图层', '删除图层', '上移图层', '下移图层', '向下合并']) {
      assert.equal(await layerActions.getByRole('button', { name, exact: true }).count(), 1, `Expected one layer action named ${name}`);
    }
    const swapColors = page.getByRole('button', { name: '交换前景与背景', exact: true });
    const readColors = () => page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]);
    const colorsBeforeSwap = await readColors();
    assert.notEqual(colorsBeforeSwap[0], colorsBeforeSwap[1], 'The color swap regression starts with distinct foreground and background colors');
    await swapColors.click();
    assert.deepEqual(await readColors(), [colorsBeforeSwap[1], colorsBeforeSwap[0]], 'Activating the swap button by its accessible name exchanges the foreground and background colors');
    await swapColors.click();
    assert.deepEqual(await readColors(), colorsBeforeSwap, 'Swapping again restores the original colors');
    const visibility = layerRows.nth(1).locator('button');
    assert.equal(await visibility.getAttribute('aria-label'), '隐藏图层：Stamp target', 'Visibility controls have a layer-specific accessible action name');
    assert.equal(await visibility.getAttribute('aria-pressed'), 'true', 'Visible layers expose a pressed visibility state');
    await visibility.focus();
    const beforeVisibilityActive = await activeLayerId();
    const beforeVisibility = (await state()).layers[1].visible;
    await page.keyboard.press('Enter');
    await page.waitForFunction((visible) => window.paintZ.getState().layers[1].visible === visible, !beforeVisibility);
    assert.equal(await activeLayerId(), beforeVisibilityActive, 'Enter on the visibility button toggles visibility without changing the active layer');
    assert.equal(await visibility.getAttribute('aria-label'), '显示图层：Stamp target', 'The accessible action name updates when visibility changes');
    assert.equal(await visibility.getAttribute('aria-pressed'), 'false', 'Hidden layers expose an unpressed visibility state');
    assert.equal(await page.evaluate(() => document.activeElement?.tagName), 'BUTTON', 'Visibility keyboard toggle keeps focus');
    await page.keyboard.press(' ');
    await page.waitForFunction((visible) => window.paintZ.getState().layers[1].visible === visible, beforeVisibility);
    assert.equal(await activeLayerId(), beforeVisibilityActive, 'Space on the visibility button toggles visibility without changing the active layer');
    await new Promise((resolve) => setTimeout(resolve, 100));
    assert.equal((await state()).layers[1].visible, beforeVisibility, 'Space on the visibility button toggles exactly once');
    await layerRows.nth(1).focus();
    await page.keyboard.press('Space');
    assert.equal(await activeLayerId(), (await displayOrderIds())[1], 'Space on a focused layer row selects it');
    await page.waitForFunction((id) => document.activeElement?.dataset?.layerId === String(id), await activeLayerId());
    await layerRows.nth(2).focus();
    await page.keyboard.press('Enter');
    assert.equal(await activeLayerId(), (await displayOrderIds())[2], 'Enter on a focused layer row selects it');
    await command({ op: 'delete_layer', index: 2 });
    await page.waitForFunction(() => window.paintZ.getState().layers.length === 2);
    assert.equal(await page.locator('#layers [data-layer-id="1"]').count(), 1, 'Removing the keyboard test layer keeps the base layer');
    await command({ op: 'new', width: 320, height: 240 });
    await command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 320, bottom: 240, filled: true, color: '#ff0000' });
    await command({ op: 'add_layer', name: 'Stamp target' });
  }
  await page.evaluate(() => {
    window.cachedBaseLayerRow = document.querySelector('#layers [data-layer-id="1"]');
    window.cachedBaseLayerPreview = window.cachedBaseLayerRow.querySelector('.layer-preview');
    window.cachedHistoryRow = document.querySelector('#history-list button');
  });
  await command({ op: 'rectangle', horizontal: 2, vertical: 2, right: 5, bottom: 5, filled: true, color: '#00ff00' });
  assert.equal(await page.evaluate(() => document.querySelector('#layers [data-layer-id="1"]') === window.cachedBaseLayerRow), true, 'Layer rows are reused across document refreshes');
  assert.equal(await page.evaluate(() => document.querySelector('#layers [data-layer-id="1"] .layer-preview') === window.cachedBaseLayerPreview), true, 'Unchanged layer thumbnails keep their canvas');
  assert.equal(await page.evaluate(() => [...document.querySelectorAll('#history-list button')].includes(window.cachedHistoryRow)), true, 'Existing history rows are reused after adding a branch');
  const rulerRedraws = await page.evaluate(() => {
    const prototype = Object.getPrototypeOf(document.querySelector('#ruler-x').getContext('2d'));
    const original = prototype.fillRect;
    window.rulerRedraws = 0;
    window.restoreRulerCounter = () => { prototype.fillRect = original; };
    prototype.fillRect = function (...args) {
      if (this.canvas.id === 'ruler-x' || this.canvas.id === 'ruler-y') window.rulerRedraws++;
      return original.apply(this, args);
    };
    window.paintZ.command({ op: 'layer', index: 1 });
    return window.rulerRedraws;
  });
  assert.equal(rulerRedraws, 0, 'Editing without layout changes does not redraw ruler canvases');
  await page.locator('#zoom-in').click();
  assert.ok(await page.evaluate(() => { const count = window.rulerRedraws; window.restoreRulerCounter(); return count > 0; }), 'Zoom changes redraw the rulers');
  await page.locator('#zoom-out').click();
  await page.locator('#zoom').selectOption('4');
  const wheelZoom = await page.evaluate(() => {
    const viewport = document.getElementById('viewport');
    const overlay = document.getElementById('overlay');
    const zoom = document.getElementById('zoom');
    viewport.scrollTo(96, 96);
    const viewportBounds = viewport.getBoundingClientRect();
    const clientX = Math.round(viewportBounds.left + viewport.clientWidth / 2);
    const clientY = Math.round(viewportBounds.top + viewport.clientHeight / 2);
    const documentPoint = () => {
      const bounds = overlay.getBoundingClientRect();
      return [(clientX - bounds.left) / +zoom.value, (clientY - bounds.top) / +zoom.value];
    };
    const initial = documentPoint();
    return [-120, 120].map((deltaY) => {
      const event = new WheelEvent('wheel', { bubbles: true, cancelable: true, ctrlKey: true, clientX, clientY, deltaY });
      overlay.dispatchEvent(event);
      return { zoom: +zoom.value, prevented: event.defaultPrevented, drift: documentPoint().map((coordinate, index) => Math.abs(coordinate - initial[index])) };
    });
  });
  assert.deepEqual(wheelZoom.map((sample) => sample.zoom), [5, 4]);
  assert.ok(wheelZoom.every((sample) => sample.prevented && sample.drift.every((axis) => axis <= 1)), `Wheel zoom keeps the cursor's image point within one pixel: ${JSON.stringify(wheelZoom)}`);
  await page.locator('#zoom').selectOption('1');
  await command({ op: 'undo' });
  const refreshAllocations = await page.evaluate(() => {
    const elements = [];
    const createElement = Document.prototype.createElement;
    Document.prototype.createElement = function (...args) { elements.push(args[0]); return createElement.apply(this, args); };
    try { window.paintZ.command({ op: 'layer', index: 1 }); return elements; }
    finally { Document.prototype.createElement = createElement; }
  });
  assert.deepEqual(refreshAllocations, ['button', 'canvas', 'span'], 'A layer-selection refresh creates only the new history entry, not replacement layer rows or thumbnails');
  await page.locator('[data-tool="clone_stamp"]').click();
  assert.equal(await page.locator('#clone-aligned-label').isVisible(), true);
  assert.equal(await page.locator('#sample-layer-label').isVisible(), true);
  await page.locator('#sample-layer').selectOption('merged');
  const stampBounds = await page.locator('#overlay').boundingBox();
  await page.keyboard.down('Alt');
  await page.mouse.click(stampBounds.x + 20, stampBounds.y + 20);
  await page.keyboard.up('Alt');
  await page.mouse.click(stampBounds.x + 200, stampBounds.y + 150);
  const stamped = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(200, 150, 1, 1).data]);
  assert.deepEqual(stamped, [255, 0, 0, 255], 'Clone Stamp samples the composite into the active layer');
  await page.locator('#clone-aligned').uncheck();
  await page.mouse.click(stampBounds.x + 40, stampBounds.y + 40);
  await page.mouse.click(stampBounds.x + 240, stampBounds.y + 80);
  const unaligned = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(240, 80, 1, 1).data]);
  assert.deepEqual(unaligned, [255, 0, 0, 255], 'Unaligned Clone Stamp re-anchors the source at each stroke');
  await page.locator('#clone-aligned').check();
  assert.ok(await page.locator('#sample-layer option', { hasText: 'Stamp target' }).count() === 1, 'The stamp source picker lists every raster layer');
  await command({ op: 'add_layer', name: 'Stamp reference' });
  await command({ op: 'rectangle', horizontal: 10, vertical: 10, right: 20, bottom: 20, filled: true, color: '#00ff00' });
  await command({ op: 'layer', index: 2, visible: false, locked: true });
  await command({ op: 'layer', index: 1 });
  await page.locator('#sample-layer').selectOption({ label: 'Stamp reference' });
  await page.locator('#clone-aligned').uncheck();
  await page.keyboard.down('Alt');
  await page.mouse.click(stampBounds.x + 15, stampBounds.y + 15);
  await page.keyboard.up('Alt');
  await page.mouse.click(stampBounds.x + 120, stampBounds.y + 120);
  const referenced = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(120, 120, 1, 1).data]);
  assert.deepEqual(referenced, [0, 255, 0, 255], 'Clone Stamp samples the hidden reference layer');
  const stampReferenceId = (await state()).layers.find((layer) => layer.name === 'Stamp reference').id;
  assert.equal(await page.locator('#sample-layer').inputValue(), `layer:${stampReferenceId}`, 'The picker keeps the chosen layer across refreshes');
  await command({ op: 'layer', index: 2, visible: true, locked: false });
  await command({ op: 'delete_layer', index: 2 });
  await command({ op: 'delete_layer', index: 1 });
  await command({ op: 'new', width: 321, height: 240 });
  await command({ op: 'new', width: 320, height: 240 });
  await page.locator('.tonal-tools [data-tool="dodge"]').click();
  assert.equal(await page.locator('.tonal-tools [data-tool="dodge"]').isVisible(), true, 'The tonal tool is a dedicated left-side tool');
  assert.equal(await page.locator('.tonal-tools [data-tool="burn"]').count(), 0, 'Brighten and darken share one tonal tool, like PixiEditor');
  assert.equal(await page.locator('[data-tool="dodge"]').getAttribute('aria-label'), '明暗');
  assert.equal(await page.locator('[data-tool="dodge"]').getAttribute('aria-pressed'), 'true');
  assert.match(await page.locator('.tonal-tools').textContent(), /明暗/);
  assert.equal(await page.locator('#strength-label').isVisible(), true);
  assert.equal(await page.locator('#tone-range-label').isVisible(), true);
  assert.match(await page.locator('#tone-range-label').textContent(), /目标色调/);
  assert.equal(await page.locator('#tone-range').inputValue(), 'all', 'Tonal brushes apply across all lightness values by default');
  await page.locator('#diameter').fill('24');
  const tonalBounds = await page.locator('#overlay').boundingBox();
  await page.mouse.move(tonalBounds.x + 60 * tonalBounds.width / 320, tonalBounds.y + 60 * tonalBounds.height / 240);
  const hoverOutlineWidth = () => page.evaluate(() => {
    const pixels = document.getElementById('overlay').getContext('2d').getImageData(0, 0, 160, 160).data;
    let left = 160, right = -1;
    for (let row = 0; row < 160; row++) for (let column = 0; column < 160; column++) {
      if (pixels[(row * 160 + column) * 4 + 3] === 0) continue;
      left = Math.min(left, column); right = Math.max(right, column);
    }
    return right - left + 1;
  });
  const outline = await hoverOutlineWidth();
  assert.ok(outline >= 22 && outline <= 26, `Tonal brush shows a diameter-sized hover outline (measured ${outline})`);
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press(']');
  assert.equal(await page.locator('#diameter').inputValue(), '25');
  const resizedOutline = await hoverOutlineWidth();
  assert.ok(resizedOutline >= 23 && resizedOutline <= 27, `Brush shortcut refreshes the hover outline without pointer movement (measured ${resizedOutline})`);
  await page.locator('#diameter').fill('12');
  await command({ op: 'rectangle', horizontal: 118, vertical: 88, right: 123, bottom: 94, filled: true, color: '#804020' });
  const dodgeBounds = await page.locator('#overlay').boundingBox();
  const beforeDodge = await page.evaluate(() => document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data[1]);
  await page.mouse.move(dodgeBounds.x + 120, dodgeBounds.y + 90);
  await page.mouse.down();
  await page.mouse.move(dodgeBounds.x + 124, dodgeBounds.y + 92, { steps: 2 });
  await page.mouse.up();
  const afterDodge = await page.evaluate(() => document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data[1]);
  assert.ok(afterDodge > beforeDodge, 'The left mouse button lightens painted pixels');
  await command({ op: 'undo' });
  const beforeBurn = await page.evaluate(() => document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data[0]);
  await page.mouse.move(dodgeBounds.x + 120, dodgeBounds.y + 90);
  await page.mouse.down({ button: 'right' });
  await page.mouse.move(dodgeBounds.x + 124, dodgeBounds.y + 92, { steps: 2 });
  await page.mouse.up({ button: 'right' });
  const afterBurn = await page.evaluate(() => document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data[0]);
  assert.ok(afterBurn < beforeBurn, 'The right mouse button darkens pixels');
  await command({ op: 'undo' });
  const beforeAltBurn = await page.evaluate(() => document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data[0]);
  await page.mouse.move(dodgeBounds.x + 120, dodgeBounds.y + 90);
  await page.keyboard.down('Alt');
  await page.mouse.down();
  await page.mouse.move(dodgeBounds.x + 124, dodgeBounds.y + 92, { steps: 2 });
  await page.mouse.up();
  await page.keyboard.up('Alt');
  const afterAltBurn = await page.evaluate(() => document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data[0]);
  assert.ok(afterAltBurn < beforeAltBurn, 'Alt+left darkens pixels for devices without a right button');
  await command({ op: 'undo' });
  await command({ op: 'rectangle', horizontal: 118, vertical: 88, right: 123, bottom: 94, filled: true, color: '#ff0000' });
  await page.locator('.tonal-tools [data-tool="dodge"]').click();
  const beforeSaturatedDodge = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data]);
  await page.mouse.click(dodgeBounds.x + 120, dodgeBounds.y + 90);
  const afterSaturatedDodge = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(120, 90, 1, 1).data]);
  assert.ok(afterSaturatedDodge[1] > beforeSaturatedDodge[1] && afterSaturatedDodge[2] > beforeSaturatedDodge[2], 'Dodge adds a visible highlight to saturated red');
  await command({ op: 'undo' });
  await page.keyboard.press('o');
  assert.equal(await page.locator('[data-tool="dodge"]').getAttribute('aria-pressed'), 'true', 'O selects the tonal tool');
  await page.keyboard.press('u');
  assert.equal(await page.locator('[data-tool="dodge"]').getAttribute('aria-pressed'), 'true', 'U also selects the tonal tool');
  await page.keyboard.press('o');
  await command({ op: 'rectangle', horizontal: 118, vertical: 89, right: 121, bottom: 91, filled: true, color: '#ffffff' });
  await page.locator('[data-tool="liquify"]').click();
  assert.equal(await page.locator('[data-tool="liquify"]').getAttribute('aria-label'), '液化');
  assert.equal(await page.locator('#liquify-mode-label').isVisible(), true);
  assert.equal(await page.locator('#strength-label').isVisible(), true);
  await page.locator('#liquify-mode').selectOption('twirl');
  const liquifyBounds = await page.locator('#overlay').boundingBox();
  const beforeLiquify = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(118, 88, 6, 6).data]);
  await page.mouse.move(liquifyBounds.x + 120, liquifyBounds.y + 90);
  await page.mouse.down();
  await page.mouse.move(liquifyBounds.x + 128, liquifyBounds.y + 96, { steps: 3 });
  await page.mouse.up();
  const afterLiquify = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(118, 88, 6, 6).data]);
  assert.notDeepEqual(afterLiquify, beforeLiquify, 'Liquify warps painted pixels along the gesture');
  await command({ op: 'undo' });
  await command({ op: 'undo' });
  await page.locator('[data-tool="stroke"]').click();
  await page.locator('[data-tool="gradient"]').click();
  assert.equal(await page.locator('#gradient-type-label').isVisible(), true, 'Gradient type is shown only for the gradient tool');
  await page.locator('#gradient-type').selectOption('radial');
  await page.locator('#color').fill('#000000');
  await page.locator('#color').press('Tab');
  await page.locator('#secondary').fill('#ffffff');
  await page.locator('#secondary').press('Tab');
  const gradientBounds = await page.locator('#overlay').boundingBox();
  const beforeGradientCancel = (await state()).undo;
  await page.mouse.move(gradientBounds.x + 16 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240);
  await page.mouse.down();
  await page.mouse.move(gradientBounds.x + 30 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.ok(await overlayHasInk(12, 12, 24, 10), 'Gradient shows its live line and handles while dragging');
  await page.keyboard.press('Escape');
  await page.mouse.up();
  assert.equal(await overlayHasInk(12, 12, 24, 10), false, 'Cancelling a new gradient clears its live overlay');
  assert.equal((await state()).undo, beforeGradientCancel, 'Cancelling a new gradient does not commit history');
  await page.mouse.move(gradientBounds.x + 16 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240);
  await page.mouse.down();
  await page.mouse.move(gradientBounds.x + 30 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240, { steps: 3 });
  await page.mouse.up();
  assert.ok(await overlayHasInk(12, 12, 24, 10), 'Releasing a new gradient keeps its handles visible');
  const gradientPixels = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 0, 320, 240).data]);
  const gradientLuma = (column) => gradientPixels[(16 * 320 + column) * 4];
  assert.ok(gradientLuma(16) < gradientLuma(24), 'Radial gradient brightens away from the start point');
  assert.ok(gradientLuma(24) < gradientLuma(31), 'Radial gradient keeps rising toward the end point');
  const gradientGeometry = async () => (await overlayCalls()).filter(({ method }) => ['moveTo', 'lineTo', 'arc'].includes(method)).flatMap(({ method, args }) => method === 'arc' ? args.slice(0, 2) : args);
  assertCoordinates(await gradientGeometry(), [16, 16, 30, 16, 16, 16, 30, 16], 'Committed gradient endpoints match its handle centers');
  for (const cancellation of ['Escape', 'pointercancel', 'lostpointercapture']) {
    const beforeReplacement = (await state()).undo;
    if (cancellation === 'Escape') {
      assert.equal(await page.evaluate(() => window.heldPreviewResults.length), 0, 'No held result remains before the gradient cancellation probe');
      await page.evaluate(() => { window.holdPreviewResults = true; });
    }
    await page.mouse.move(gradientBounds.x + 80, gradientBounds.y + 60);
    await page.mouse.down();
    await page.mouse.move(gradientBounds.x + 120, gradientBounds.y + 80, { steps: 3 });
    await page.evaluate(() => new Promise(requestAnimationFrame));
    const delayedPreview = cancellation === 'Escape'
      ? await page.waitForFunction(() => window.heldPreviewResults.some(({ data }) => !data.error && data.width === 320 && data.height === 240))
        .then(() => page.evaluate(() => {
          const { data } = window.heldPreviewResults.find(({ data }) => !data.error && data.width === 320 && data.height === 240);
          return { session: data.session, sequence: data.sequence };
        }))
      : null;
    assertCoordinates(await gradientGeometry(), [80, 60, 120, 80, 80, 60, 120, 80], 'Replacement gradient shows only its own endpoints');
    if (cancellation === 'Escape') await page.keyboard.press('Escape');
    else await page.locator('#overlay').dispatchEvent(cancellation, { pointerId: 1, buttons: 0, bubbles: true });
    await page.mouse.up();
    assertCoordinates(await gradientGeometry(), [16, 16, 30, 16, 16, 16, 30, 16], `${cancellation} restores the previous gradient handles`);
    assert.equal((await state()).undo, beforeReplacement, `${cancellation} keeps replacement history unchanged`);
    assert.deepEqual(await page.locator('#canvas').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]), gradientPixels, `${cancellation} restores the committed gradient pixels`);
    if (delayedPreview) {
      await page.evaluate(() => window.releaseHeldPreviewResults());
      await page.waitForFunction(({ session, sequence }) => window.previewMessages.some((message) => message.session === session && message.sequence === sequence), delayedPreview);
      const lateMessage = await page.evaluate(({ session, sequence }) => window.previewMessages.find((message) => message.session === session && message.sequence === sequence), delayedPreview);
      assert.equal(lateMessage.error, undefined, 'The cancelled gradient receives a successful late worker result');
      assert.deepEqual([lateMessage.width, lateMessage.height], [320, 240], 'The late result contains a complete gradient frame');
      await page.evaluate(() => new Promise(requestAnimationFrame));
      assertCoordinates(await gradientGeometry(), [16, 16, 30, 16, 16, 16, 30, 16], 'A late gradient result cannot restore cancelled handles');
      assert.equal((await state()).undo, beforeReplacement, 'A late gradient result cannot change history');
      assert.deepEqual(await page.locator('#canvas').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]), gradientPixels, 'A late gradient result cannot repaint the cancelled preview');
      assert.equal(await page.evaluate(() => window.heldPreviewResults.length), 0, 'The gradient cancellation probe drains its held results');
    }
  }
  await command({ op: 'layer', locked: true });
  const beforeFailedGradient = (await state()).undo;
  await page.mouse.move(gradientBounds.x + 80, gradientBounds.y + 60);
  await page.mouse.down();
  await page.mouse.move(gradientBounds.x + 120, gradientBounds.y + 80, { steps: 3 });
  await page.mouse.up();
  assert.match(await page.locator('#status').textContent(), /LayerLocked/, 'A locked layer rejects replacement gradients');
  assertCoordinates(await gradientGeometry(), [16, 16, 30, 16, 16, 16, 30, 16], 'Failed replacement restores the previous gradient handles');
  assert.equal((await state()).undo, beforeFailedGradient, 'Failed replacement keeps history unchanged');
  assert.deepEqual(await page.locator('#canvas').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 320, 240).data]), gradientPixels, 'Failed replacement keeps committed pixels');
  await command({ op: 'layer', locked: false });
  await page.evaluate(() => {
    const context = document.getElementById('overlay').getContext('2d');
    const stroke = context.stroke;
    window.gradientHandleStrokes = 0;
    context.stroke = function (...args) {
      if (this.strokeStyle === '#d23e36') window.gradientHandleStrokes++;
      return stroke.apply(this, args);
    };
  });
  await page.locator('#zoom').selectOption('4');
  const gradientPanBounds = await page.locator('#overlay').boundingBox();
  await page.evaluate(() => { window.gradientHandleStrokes = 0; });
  await page.keyboard.down('Space');
  await page.mouse.move(gradientPanBounds.x + 100, gradientPanBounds.y + 100);
  await page.mouse.down();
  await page.mouse.move(gradientPanBounds.x + 80, gradientPanBounds.y + 80, { steps: 4 });
  await page.locator('#grid').dispatchEvent('change');
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.ok(await page.evaluate(() => window.gradientHandleStrokes > 0), 'Gradient handles stay visible during Space-pan');
  await page.mouse.up();
  await page.keyboard.up('Space');
  await page.locator('#zoom').selectOption('1');
  const originalGradientPixels = gradientPixels;
  await page.mouse.move(gradientBounds.x + 30 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240);
  await page.mouse.down();
  await page.mouse.move(gradientBounds.x + 40 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240, { steps: 3 });
  await page.mouse.up();
  assert.ok(await overlayHasInk(37, 12, 9, 10), 'Releasing an adjusted gradient redraws its new endpoint immediately');
  const adjustedGradientPixels = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 0, 320, 240).data]);
  assert.notDeepEqual(adjustedGradientPixels, originalGradientPixels, 'Dragging a released gradient endpoint reapplies its saved gradient');
  await command({ op: 'undo' });
  assert.deepEqual(await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 0, 320, 240).data]), originalGradientPixels, 'Endpoint adjustment is one undoable history step');
  await page.locator('#zoom').selectOption('16');
  await page.locator('#overlay').evaluate(() => document.getElementById('viewport').scrollTo(0, 0));
  const fractionalGradientBounds = await page.locator('#overlay').boundingBox();
  await page.mouse.move(fractionalGradientBounds.x + 12.49 * 16, fractionalGradientBounds.y + 12.49 * 16);
  await page.mouse.down();
  await page.mouse.move(fractionalGradientBounds.x + 20.49 * 16, fractionalGradientBounds.y + 14.49 * 16, { steps: 3 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  const liveFractionalGradient = await gradientGeometry();
  assertCoordinates(liveFractionalGradient, [12, 12, 20, 14, 12, 12, 20, 14], 'High-zoom live gradient uses the same rounded endpoints as its command');
  await page.mouse.up();
  assert.deepEqual(await gradientGeometry(), liveFractionalGradient, 'Fractional endpoints do not jump on release at 1600% zoom');
  await command({ op: 'undo' });
  await page.locator('#zoom').selectOption('1');
  await page.evaluate(() => window.restoreOverlayDrawCounter());
  await command({ op: 'undo' });
  await command({ op: 'undo' });
  await command({ op: 'undo' });
  await page.locator('#gradient-type').selectOption('diamond');
  await page.locator('#gradient-repeat').selectOption('mirror');
  const diamondBounds = await page.locator('#overlay').boundingBox();
  await page.mouse.move(diamondBounds.x + 16 * diamondBounds.width / 320, diamondBounds.y + 16 * diamondBounds.height / 240);
  await page.mouse.down();
  await page.mouse.move(diamondBounds.x + 48 * diamondBounds.width / 320, diamondBounds.y + 16 * diamondBounds.height / 240);
  await page.mouse.up();
  const diamondRow = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 32, 80, 1).data]);
  assert.ok(diamondRow[32 * 4] > 220 && diamondRow[64 * 4] < 35, 'Mirrored diamond reverses along the diagonal');
  await command({ op: 'undo' });
  await page.locator('#gradient-repeat').selectOption('none');
  await page.locator('#gradient-type').selectOption('linear');
  await page.locator('#gradient-stops').fill('0:#000000 0.5:#ff0000 1:#ffffff');
  await page.locator('#gradient-stops').press('Tab');
  await page.locator('#gradient-dither').check();
  await page.mouse.move(gradientBounds.x, gradientBounds.y + 16 * gradientBounds.height / 240);
  await page.mouse.down();
  await page.mouse.move(gradientBounds.x + 319 * gradientBounds.width / 320, gradientBounds.y + 16 * gradientBounds.height / 240, { steps: 4 });
  await page.mouse.up();
  const stopPixels = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 0, 320, 240).data]);
  const stopLuma = (column) => stopPixels[(16 * 320 + column) * 4 + 1];
  assert.ok(stopLuma(160) < stopLuma(300), 'Multi-stop gradient continues past the middle stop');
  assert.ok(stopPixels[(16 * 320 + 160) * 4] > 200, 'Middle stop reaches its colour at half way');
  await page.locator('#gradient-dither').uncheck();
  await page.locator('#gradient-stops').fill('');
  await page.locator('#gradient-stops').press('Tab');
  await command({ op: 'undo' });
  await page.locator('[data-tool="select_rectangle"]').click();
  assert.equal(await page.locator('#gradient-repeat-label').isVisible(), false);
  await page.keyboard.press('s');
  const currentBounds = await page.locator('#overlay').boundingBox();
  await page.mouse.move(currentBounds.x + 20, currentBounds.y + 20);
  await page.mouse.down();
  await page.mouse.move(currentBounds.x + 140, currentBounds.y + 100, { steps: 4 });
  await page.mouse.up();
  assert.equal((await state()).selection, true);
  await page.keyboard.press('Control+x');
  await page.keyboard.press('Control+v');
  assert.equal((await state()).layers.length, 2);
  await page.locator('#layer-name').fill('剪贴图层');
  await page.locator('#layer-name').press('Tab');
  assert.equal((await state()).layers[1].name, '剪贴图层');
  await page.locator('#layer-offset-x').fill('3');
  await page.locator('#layer-offset-x').press('Tab');
  assert.equal((await state()).layers[1].offset_x, 3);
  assert.equal(await page.locator('.layer-row .layer-preview').count(), 2);
  assert.ok((await state()).layers[1].thumbnail?.length > 0);
  await page.locator('#diameter').fill('33');
  await page.locator('#hardness').fill('40');
  await page.locator('#brush-opacity').fill('70');
  await page.locator('#brush-preset-name').fill('细节笔');
  await page.locator('#brush-preset-save').click();
  assert.equal(await page.locator('#brush-preset').inputValue(), '细节笔');
  await page.locator('#diameter').fill('5');
  await page.locator('#hardness').fill('100');
  await page.locator('#brush-opacity').fill('100');
  await page.locator('#brush-preset').selectOption('细节笔');
  assert.equal(await page.locator('#diameter').inputValue(), '33');
  assert.equal(await page.locator('#hardness').inputValue(), '40');
  assert.equal(await page.locator('#brush-opacity').inputValue(), '70');
  await page.locator('#layer-offset-x').fill('0');
  await page.locator('#layer-offset-x').press('Tab');
  assert.equal((await state()).layers[1].offset_x, 0);
  await page.locator('#layer-blend').selectOption('soft_light');
  assert.equal((await state()).layers[1].mode, 'soft_light');
  await page.locator('#layer-lock').check();
  await command({ op: 'clear' });
  assert.match(await page.locator('#status').textContent(), /LayerLocked/);
  await page.locator('#layer-lock').uncheck();
  await command({ op: 'select_none' });
  await page.locator('[data-tool="text"]').click();
  const textBounds = await page.locator('#overlay').boundingBox();
  await page.mouse.click(textBounds.x + 40, textBounds.y + 120);
  await page.locator('#text-content').fill('绘画 / Zig\n可编辑文字');
  await page.locator('#text-font').selectOption('serif');
  await page.locator('#text-bold').check();
  await page.locator('#text-italic').check();
  await page.locator('#text-alignment').selectOption('center');
  await page.locator('#text-dialog button[value="ok"]').click();
  await page.waitForFunction(() => window.paintZ.getState().layers.length === 3);
  assert.equal((await state()).layers.length, 3);
  assert.equal((await state()).layers[2].text.content, '绘画 / Zig\n可编辑文字');
  assert.equal((await state()).layers[2].text.font_family, 'serif');
  assert.equal((await state()).layers[2].text.bold, true);
  assert.equal((await state()).layers[2].text.italic, true);
  assert.equal((await state()).layers[2].text.alignment, 'center');
  await page.locator('#edit-text').click();
  assert.equal(await page.locator('#text-font').inputValue(), 'serif');
  assert.equal(await page.locator('#text-bold').isChecked(), true);
  assert.equal(await page.locator('#text-italic').isChecked(), true);
  assert.equal(await page.locator('#text-alignment').inputValue(), 'center');
  await page.locator('#text-content').fill('中文文字 — 第二次编辑');
  await page.locator('#text-dialog button[value="ok"]').click();
  await page.waitForFunction(() => window.paintZ.getState().layers[2].text.content === '中文文字 — 第二次编辑');
  assert.equal((await state()).layers[2].text.content, '中文文字 — 第二次编辑');
  assert.equal((await state()).layers[2].text.font_family, 'serif');
  assert.equal((await state()).layers[2].text.bold, true);
  assert.equal((await state()).layers[2].text.italic, true);
  assert.equal((await state()).layers[2].text.alignment, 'center');
  const downloadEvent = page.waitForEvent('download');
  await page.locator('#save').click();
  const download = await downloadEvent;
  const stream = await download.createReadStream();
  const chunks = [];
  for await (const chunk of stream) chunks.push(chunk);
  const project = Buffer.concat(chunks);
  await page.locator('#file-input').setInputFiles({ name: 'roundtrip.pzdoc', mimeType: 'application/octet-stream', buffer: project });
  await page.waitForFunction(() => window.paintZ.getState().undo === 0);
  assert.equal((await state()).layers[2].text.content, '中文文字 — 第二次编辑');
  assert.equal((await state()).layers[2].text.font_family, 'serif');
  assert.equal((await state()).layers[2].text.bold, true);
  assert.equal((await state()).layers[2].text.italic, true);
  assert.equal((await state()).layers[2].text.alignment, 'center');
  await page.locator('#layer-clipping').check();
  await page.locator('#export').click();
  await page.locator('#export-format').selectOption('psd');
  const clippedDownload = page.waitForEvent('download');
  await page.locator('#export-dialog button[value="ok"]').click();
  const clippedChunks = [];
  for await (const chunk of await (await clippedDownload).createReadStream()) clippedChunks.push(chunk);
  await command({ op: 'undo' });
  await page.locator('#import').click();
  await page.locator('#file-input').setInputFiles({ name: 'clipped.psd', mimeType: 'image/vnd.adobe.photoshop', buffer: Buffer.concat(clippedChunks) });
  await page.waitForFunction(() => window.paintZ.getState().layers.length === 6);
  assert.equal((await state()).layers[5].clipping, true);
  await command({ op: 'undo' });
  assert.equal((await state()).layers.length, 3);
  await page.locator('#export').click();
  await page.locator('#export-format').selectOption('ora');
  await page.locator('#export-name').fill('layer-exchange');
  const oraDownloadEvent = page.waitForEvent('download');
  await page.locator('#export-dialog button[value="ok"]').click();
  const oraDownload = await oraDownloadEvent;
  assert.equal(oraDownload.suggestedFilename(), 'layer-exchange.ora');
  await page.locator('#export').click();
  assert.equal(await page.locator('#export-name').inputValue(), 'roundtrip', 'The export dialog defaults to the active document name');
  await page.locator('#export-name').fill('custom-export-name');
  await page.locator('#export-dialog button[value="cancel"]').click();
  await page.locator('#export').click();
  assert.equal(await page.locator('#export-name').inputValue(), 'roundtrip', 'Reopening the export dialog restores the document name');
  await page.locator('#export-dialog button[value="cancel"]').click();
  const oraChunks = [];
  for await (const chunk of await oraDownload.createReadStream()) oraChunks.push(chunk);
  const ora = Buffer.concat(oraChunks);
  const beforeOraPixels = await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 0, 320, 240).data]);
  await page.locator('#open').click();
  await page.locator('#file-input').setInputFiles({ name: 'layer-exchange.ora', mimeType: 'image/openraster', buffer: ora });
  await page.waitForFunction(() => window.paintZ.getState().layers[2].text === null);
  assert.equal((await state()).layers.length, 3);
  assert.equal((await state()).layers[1].name, '剪贴图层');
  assert.equal((await state()).layers[1].mode, 'soft_light');
  assert.deepEqual(await page.evaluate(() => [...document.getElementById('canvas').getContext('2d').getImageData(0, 0, 320, 240).data]), beforeOraPixels);
  await page.locator('#import').click();
  await page.locator('#file-input').setInputFiles({ name: 'layer-source.ora', mimeType: 'image/openraster', buffer: ora });
  await page.waitForFunction(() => window.paintZ.getState().layers.length === 6);
  assert.equal((await state()).layers[4].name, '剪贴图层');
  assert.equal((await state()).undo, 1, 'importing a layered file is one undoable operation');
  await page.waitForFunction(() => document.getElementById('status').textContent.includes('导入 3 个图层，可一次撤销'));
  await command({ op: 'undo' });
  assert.equal((await state()).layers.length, 3);
  const beforeFailedOpen = await page.locator('#tabs [role="tab"]').count();
  await page.locator('#file-input').setInputFiles({ name: 'broken.ora', mimeType: 'image/openraster', buffer: ora.subarray(0, ora.length - 1) });
  await page.waitForFunction(() => document.getElementById('status').textContent.includes('InvalidOraZip'));
  assert.equal(await page.locator('#tabs [role="tab"]').count(), beforeFailedOpen);
  assert.match(await page.locator('#tabs [aria-selected="true"]').textContent(), /layer-exchange/);
  assert.equal((await state()).layers.length, 3);
  await page.locator('#open').click();
  await page.locator('#file-input').setInputFiles({ name: 'roundtrip.pzdoc', mimeType: 'application/octet-stream', buffer: project });
  await page.waitForFunction(() => window.paintZ.getState().layers[2].text !== null);
  await command({ op: 'rasterize' });
  const undo = (await state()).undo;
  await page.locator('#effects').click();
  await page.locator('#effect-kind').selectOption('sepia');
  await page.waitForTimeout(250);
  await page.locator('#effects-dialog button[value="cancel"]').click();
  assert.equal((await state()).undo, undo);
  await page.locator('#effects').click();
  await page.locator('#effect-kind').selectOption('levels');
  const curveImage = () => page.locator('#curve-graph').evaluate((canvas) => canvas.toDataURL());
  const outputImage = () => page.locator('#adjustment-histogram').evaluate((canvas) => canvas.toDataURL());
  const linearImage = await curveImage();
  assert.ok(await page.locator('#curve-points').isHidden());
  await page.locator('#effect-black').fill('240');
  await page.locator('#effect-white').fill('240');
  assert.ok(await page.locator('#effects-dialog button[value="ok"]').isDisabled());
  await page.locator('#effect-black').fill('16');
  await page.locator('#effect-white').fill('240');
  await page.locator('#effect-gamma').fill('0.8');
  assert.notEqual(await curveImage(), linearImage, 'levels change the plotted mapping');
  await page.locator('#effect-kind').selectOption('curves');
  assert.equal(await page.locator('#effect-gamma').inputValue(), '0.8');
  await page.waitForTimeout(250);
  const histogram = await page.evaluate(() => {
    const chart = document.getElementById('histogram');
    return [...chart.getContext('2d').getImageData(0, 0, chart.width, chart.height).data].some((value, index) => index % 4 !== 3 && value > 40);
  });
  assert.ok(histogram, 'histogram canvas shows channel data');
  await page.locator('#effects-dialog button[value="cancel"]').click();
  await page.locator('#effects').click();
  await page.locator('#effect-kind').selectOption('curves');
  assert.ok(await page.locator('#curve-editor').isVisible(), 'curve graph shows for the curves effect');
  assert.ok(await page.locator('#effect-settings').isHidden(), 'irrelevant numeric controls stay hidden');
  assert.equal(await page.locator('#effect-gamma').inputValue(), '1', 'cancelling discards the levels draft');
  assert.ok(await page.locator('#levels-settings').isVisible(), 'levels stay connected to curves');
  assert.ok(await page.locator('#adjustment-histogram').isVisible(), 'adjustment histogram stays beside the curve graph');
  const originalOutput = await outputImage();
  await page.locator('#curve-points').fill('0:0 64:40 64:80 255:255');
  assert.ok(await page.locator('#effects-dialog button[value="ok"]').isDisabled());
  await page.locator('#curve-preset').selectOption('contrast');
  assert.ok(await page.locator('#effects-dialog button[value="ok"]').isEnabled());
  assert.equal(await page.locator('#curve-points').inputValue(), '0:0 64:42 192:213 255:255', 'curve preset populates active channel');
  await page.locator('#curve-channel').selectOption('red');
  await page.locator('#curve-preset').selectOption('lighten');
  assert.equal(await page.locator('#curve-points').inputValue(), '0:0 128:176 255:255', 'each channel has independent preset points');
  await page.locator('#curve-channel').selectOption('green');
  await page.locator('#curve-preset').selectOption('darken');
  await page.locator('#curve-channel').selectOption('blue');
  await page.locator('#curve-preset').selectOption('negative');
  const overlayColors = await page.locator('#curve-graph').evaluate((canvas) => {
    const context = canvas.getContext('2d');
    return [[255, 92, 86], [101, 214, 138], [94, 156, 255]].map(([red, green, blue]) => {
      const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
      for (let index = 0; index < pixels.length; index += 4) if (Math.abs(pixels[index] - red) < 12 && Math.abs(pixels[index + 1] - green) < 12 && Math.abs(pixels[index + 2] - blue) < 12) return true;
      return false;
    });
  });
  assert.ok(overlayColors.every(Boolean), 'red, green and blue channel curves use distinct overlay colours');
  const overlayVisible = (rgb) => page.locator('#curve-graph').evaluate((canvas, [red, green, blue]) => {
    const pixels = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data;
    for (let index = 0; index < pixels.length; index += 4) if (Math.abs(pixels[index] - red) < 12 && Math.abs(pixels[index + 1] - green) < 12 && Math.abs(pixels[index + 2] - blue) < 12) return true;
    return false;
  }, rgb);
  await page.locator('#curve-channel').selectOption('rgb');
  await page.locator('#curve-channel-overlay').uncheck();
  assert.equal(await overlayVisible([255, 92, 86]), false, 'toggling the overlay hides inactive channel curves');
  await page.locator('#curve-channel-overlay').check();
  assert.equal(await overlayVisible([255, 92, 86]), true, 're-enabling the overlay restores inactive channel curves');
  await page.locator('#curve-channel').selectOption('red');
  await page.locator('#curve-points').fill('0:10 128:150 255:240');
  await page.locator('#curve-points').press('Enter');
  await page.locator('#curve-preset-name').fill('暖调');
  await page.locator('#curve-preset-save').click();
  assert.equal(await page.locator('#curve-preset').inputValue(), 'custom:暖调');
  const customCount = () => page.locator('#curve-preset').locator('option', { hasText: '暖调' }).count();
  assert.equal(await customCount(), 1, 'saved curve preset appears once');
  await page.locator('#curve-channel').selectOption('rgb');
  assert.equal(await page.locator('#curve-preset').inputValue(), 'contrast');
  await page.locator('#curve-reset').click();
  await page.locator('#curve-channel').selectOption('blue');
  assert.equal(await page.locator('#curve-preset').inputValue(), 'negative');
  await page.locator('#adjustment-reset').click();
  assert.equal(await page.locator('#curve-channel').inputValue(), 'rgb');
  assert.equal(await outputImage(), originalOutput);
  await page.locator('#curve-points').fill('0:0 96:180 180:210 255:255');
  await page.locator('#curve-points').press('Enter');
  const graph = await page.locator('#curve-graph').boundingBox();
  await page.mouse.click(graph.x + graph.width * 0.25, graph.y + graph.height * 0.75);
  await page.mouse.click(graph.x + graph.width * 0.5, graph.y + graph.height * 0.5);
  await page.mouse.move(graph.x + graph.width * 0.5, graph.y + graph.height * 0.5);
  await page.mouse.down();
  await page.mouse.move(graph.x + graph.width * 0.55, graph.y + graph.height * 0.4, { steps: 4 });
  await page.mouse.up();
  assert.notEqual(await page.locator('#curve-points').inputValue(), '0:0 96:180 180:210 255:255', 'dragging rewrites the curve text');
  await page.locator('#curve-graph').press('ArrowUp');
  await page.locator('#curve-graph').press('ArrowUp');
  assert.notEqual(await page.locator('#curve-points').inputValue(), '0:0 96:180 180:210 255:255');
  await page.waitForTimeout(250);
  assert.equal((await state()).undo, undo);
  await page.locator('#effects-dialog button[value="cancel"]').click();
  await page.locator('#effects').click();
  await page.locator('#effect-kind').selectOption('curves');
  await page.locator('#curve-points').fill('0:0 96:180 180:210 255:255');
  await page.locator('#curve-points').press('Enter');
  await page.locator('#effect-black').fill('16');
  await page.locator('#curve-channel').selectOption('red');
  await page.locator('#curve-preset').selectOption('negative');
  await page.locator('#effects-dialog button[value="ok"]').click();
  await page.waitForFunction((count) => window.paintZ.getState().undo === count + 1, undo);
  assert.equal((await state()).undo, undo + 1);
  await page.locator('#effects').click();
  await page.locator('#curve-preset').selectOption('lighten');
  await page.keyboard.press('Escape');
  await page.locator('#effects-dialog').waitFor({ state: 'hidden' });
  assert.equal((await state()).undo, undo + 1, 'Escape must not reuse the previous Apply result');
  await page.locator('#histogram-channel').selectOption('red');
  const histogramCallsBeforeEdit = await page.evaluate(() => ({ ...window.histogramCalls }));
  await command({ op: 'rectangle', horizontal: 2, vertical: 2, right: 18, bottom: 18, filled: true, color: '#d04020' });
  assert.deepEqual(await page.evaluate(() => window.histogramCalls), {
    full: histogramCallsBeforeEdit.full,
    rgb: histogramCallsBeforeEdit.rgb + 1,
    refresh: histogramCallsBeforeEdit.refresh,
    refreshRgb: histogramCallsBeforeEdit.refreshRgb + 1,
  }, 'editing in an RGB view refreshes RGB bins without luminance work');
  const redChart = await page.locator('#histogram').evaluate((canvas) => canvas.toDataURL());
  await page.locator('#histogram-channel').selectOption('luminance');
  assert.deepEqual(await page.evaluate(() => window.histogramCalls), {
    full: histogramCallsBeforeEdit.full + 1,
    rgb: histogramCallsBeforeEdit.rgb + 1,
    refresh: histogramCallsBeforeEdit.refresh,
    refreshRgb: histogramCallsBeforeEdit.refreshRgb + 1,
  }, 'switching to luminance computes full bins on demand');
  await page.locator('#histogram-channel').selectOption('blue');
  const blueChart = await page.locator('#histogram').evaluate((canvas) => canvas.toDataURL());
  await page.locator('#histogram-channel').selectOption('all');
  const allChart = await page.locator('#histogram').evaluate((canvas) => canvas.toDataURL());
  assert.notEqual(blueChart, redChart, 'switching channels redraws the selected channel');
  assert.notEqual(allChart, blueChart, 'switching to all channels redraws the combined chart');
  assert.deepEqual(await page.evaluate(() => window.histogramCalls), {
    full: histogramCallsBeforeEdit.full + 1,
    rgb: histogramCallsBeforeEdit.rgb + 1,
    refresh: histogramCallsBeforeEdit.refresh,
    refreshRgb: histogramCallsBeforeEdit.refreshRgb + 1,
  }, 'channel switches reuse the computed histogram bins');
  const histogramCallsBeforeFullEdit = await page.evaluate(() => ({ ...window.histogramCalls }));
  await command({ op: 'rectangle', horizontal: 22, vertical: 2, right: 30, bottom: 10, filled: true, color: '#20a040' });
  assert.deepEqual(await page.evaluate(() => window.histogramCalls), {
    full: histogramCallsBeforeFullEdit.full + 1,
    rgb: histogramCallsBeforeFullEdit.rgb,
    refresh: histogramCallsBeforeFullEdit.refresh + 1,
    refreshRgb: histogramCallsBeforeFullEdit.refreshRgb,
  }, 'editing in all-channel view refreshes full bins');
  await page.locator('#color-profile').selectOption('display_p3');
  assert.equal((await state()).profile, 'display_p3');
  await page.locator('#convert-profile').click();
  assert.equal((await state()).profile, 'display_p3');
  await page.locator('#color-profile').selectOption('srgb');
  await command({ op: 'select_rectangle', horizontal: 0, vertical: 0, right: 160, bottom: 180 });
  await page.locator('#crop').click();
  assert.equal((await state()).width, 160);
  const croppedHistory = (await state()).history_nodes;
  assert.equal(croppedHistory[0].width, 320);
  assert.equal(croppedHistory.at(-1).width, 160);
  await page.evaluate(() => {
    window.extensionDocumentChanges = [];
    window.extensionBlurEvents = 0;
    window.removeDocumentChangeListener = window.paintZ.on('document-change', (detail) => window.extensionDocumentChanges.push(detail));
    window.removeBlurListener = window.paintZ.on('blur', () => window.extensionBlurEvents++);
  });
  await page.locator('#tabs [role="tab"]').first().click();
  assert.equal(await page.evaluate(() => window.extensionDocumentChanges.length), 1, 'document-change fires after selecting another document');
  assert.equal(await page.evaluate(() => window.extensionDocumentChanges[0].index), 0, 'document-change reports the selected document index');
  await page.evaluate(() => window.dispatchEvent(new Event('blur')));
  assert.equal(await page.evaluate(() => window.extensionBlurEvents), 1, 'blur lifecycle listeners receive window blur');
  await page.evaluate(() => { window.removeDocumentChangeListener(); window.removeBlurListener(); });
  await page.locator('#tabs [role="tab"]').last().click();
  assert.deepEqual((await state()).history_nodes, croppedHistory);
  assert.equal(await page.locator('#history-list .history-preview').count(), croppedHistory.length);
  await page.locator('#zoom').selectOption('2');
  await page.locator('#grid').check();
  await page.locator('#fit').click();
  const fitZoom = await page.locator('#zoom').inputValue();
  assert.notEqual(fitZoom, '2', 'The fit-to-window result differs from the selected 200% zoom');
  assert.equal(await page.locator('#fit').getAttribute('title'), '适应窗口 (0)');
  await page.locator('#zoom').selectOption('2');
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press('0');
  assert.equal(await page.locator('#zoom').inputValue(), fitZoom, 'The documented 0 shortcut fits the canvas to the window');
  await page.locator('#help').click();
  assert.ok(await page.locator('#help-dialog').getByText('Q / V', { exact: true }).isVisible(), 'Keyboard help lists liquify and move-selection shortcuts');
  assert.ok(await page.locator('#help-dialog').getByText('液化 / 移动选区', { exact: true }).isVisible(), 'Keyboard help explains liquify and move selection');
  const documentedToolKeys = await page.locator('#help-dialog dt').evaluateAll((terms) => terms.flatMap((term) => term.textContent.split(' / ')).filter((key) => /^[A-Z]$/.test(key)));
  const advertisedToolKeys = await page.locator('#tools [data-tool]').evaluateAll((buttons) => buttons.flatMap((button) => button.title.match(/\(([A-Z])\)$/)?.[1] ?? []));
  for (const key of advertisedToolKeys) assert.ok(documentedToolKeys.includes(key), `Keyboard help includes the advertised ${key} tool shortcut`);
  const toolShortcutAttributes = await page.locator('#tools [data-tool]').evaluateAll((buttons) => Object.fromEntries(buttons.map((button) => [button.dataset.tool, button.getAttribute('aria-keyshortcuts')])));
  assert.equal(await page.locator('#tools [data-tool]').count(), 24, 'each built-in tool has exactly one button');
  assert.deepEqual(toolShortcutAttributes, {
    stroke: 'B', pencil: 'P', erase: 'E', picker: 'K', flood: 'F', gradient: 'G',
    line: null, rectangle: null, ellipse: null, select_rectangle: 'S', select_ellipse: null,
    select_lasso: 'L', select_wand: 'W', text: 'T', clone_stamp: 'C', heal: null,
    smudge: null, dodge: 'O U', liquify: 'Q', move_pixels: 'M', move_selection: 'V',
    perspective: null, grid_warp: null, hand: 'H',
  }, 'every built-in tool exposes its own shortcuts or omits the attribute when unbound');
  assert.ok(await page.locator('#help-dialog').getByText('+ / = / - / 0', { exact: true }).isVisible(), 'Keyboard help lists zoom and fit shortcuts');
  assert.ok(await page.locator('#help-dialog').getByText('放大 / 缩小 / 适应窗口', { exact: true }).isVisible(), 'Keyboard help explains zoom and fit shortcuts');
  assert.ok(await page.locator('#help-dialog').getByText('图层列表', { exact: true }).isVisible(), 'Keyboard help lists the layer-list navigation shortcuts');
  assert.ok(await page.locator('#help-dialog').getByText('↑ / ↓ 切换；Home / End 跳到最上 / 最下层；Enter / 空格 选中', { exact: true }).isVisible(), 'Keyboard help explains the layer-list navigation keys');
  await page.locator('#help-dialog button').click();
  for (const toolId of ['constructor', 'toString', '__proto__']) {
    await page.evaluate((id) => {
      window.unregisterInheritedNameExtension = window.paintZ.registerTool({ id, label: id, select() {} });
    }, toolId);
    const extensionButton = page.locator(`[data-tool="${toolId}"]`);
    assert.equal(await extensionButton.count(), 1, 'inherited object property names remain valid extension IDs');
    assert.equal(await extensionButton.getAttribute('aria-keyshortcuts'), null, 'inherited names do not introduce shortcut aliases');
    await extensionButton.click();
    assert.equal(await page.evaluate(() => window.paintZ.getTool()), toolId, 'extensions with inherited names remain selectable');
    await page.evaluate(() => window.unregisterInheritedNameExtension());
    assert.equal(await extensionButton.count(), 0, 'extensions with inherited names unregister cleanly');
  }
  for (const [key, tool] of [['q', 'liquify'], ['v', 'move_selection'], ['o', 'dodge'], ['u', 'dodge']]) {
    await page.locator('[data-tool="stroke"]').click();
    await page.evaluate(() => document.activeElement.blur());
    await page.keyboard.press(key);
    assert.equal(await page.locator(`[data-tool="${tool}"]`).getAttribute('aria-pressed'), 'true', `The documented ${key.toUpperCase()} shortcut selects ${tool}`);
    assert.equal(await page.evaluate(() => window.paintZ.getTool()), tool, 'The selected tool state matches the toolbox');
  }
  await page.evaluate(() => {
    window.unregisterShortcutExtension = window.paintZ.registerTool({ id: 'shortcut-extension-tool', label: '快捷键扩展', shortcut: '  Y  ', select() {} });
    window.unregisterUnshortcutExtension = window.paintZ.registerTool({ id: 'unshortcut-extension-tool', label: '无快捷键扩展', select() {} });
    window.unregisterBlankShortcutExtension = window.paintZ.registerTool({ id: 'blank-shortcut-extension-tool', label: '空白快捷键扩展', shortcut: '   ', select() {} });
  });
  assert.equal(await page.locator('[data-tool="shortcut-extension-tool"]').getAttribute('aria-keyshortcuts'), 'Y', 'extension tool shortcut is exposed to assistive technology');
  assert.equal(await page.locator('[data-tool="shortcut-extension-tool"]').getAttribute('title'), '快捷键扩展 (Y)', 'extension tool title shows the trimmed shortcut token');
  assert.equal(await page.locator('[data-tool="unshortcut-extension-tool"]').getAttribute('aria-keyshortcuts'), null, 'extension tools without a shortcut omit aria-keyshortcuts');
  assert.equal(await page.locator('[data-tool="blank-shortcut-extension-tool"]').getAttribute('aria-keyshortcuts'), null, 'whitespace-only extension shortcuts are treated as absent');
  assert.equal(await page.locator('[data-tool="blank-shortcut-extension-tool"]').getAttribute('title'), '空白快捷键扩展', 'whitespace-only extension shortcuts do not appear in the tool title');
  for (const [label, shortcut] of [['multi', 'Y Z'], ['modifier', 'Control+Y'], ['reserved-x', 'X'], ['reserved-zoom', '0'], ['reserved-brackets', '['], ['reserved-delete', 'Delete'], ['reserved-space', 'Space']]) {
    const rejected = await page.evaluate(([id, value]) => {
      try { window.paintZ.registerTool({ id, label: '拒绝', shortcut: value, select() {} }); return false; }
      catch (error) { return error instanceof TypeError; }
    }, [`rejected-${label}`, shortcut]);
    assert.equal(rejected, true, `extension shortcut ${label} is rejected with TypeError`);
  }
  for (const [label, shortcut, key, expected] of [['builtin', 'B', 'b', 'stroke'], ['alias', 'U', 'u', 'dodge']]) {
    const id = `collision-${label}-tool`;
    await page.evaluate(([toolId, value]) => { window[`unregister-${toolId}`] = window.paintZ.registerTool({ id: toolId, label: '冲突', shortcut: value, select() {} }); }, [id, shortcut]);
    assert.equal(await page.locator(`[data-tool="${id}"]`).getAttribute('aria-keyshortcuts'), null, `extensions do not advertise keys already claimed by a ${label} shortcut`);
    assert.equal(await page.locator(`[data-tool="${id}"]`).getAttribute('title'), '冲突', `extensions do not show a claimed ${label} shortcut in the tool title`);
    await page.locator('[data-tool="stroke"]').click();
    await page.evaluate(() => document.activeElement.blur());
    await page.keyboard.press(key);
    assert.equal(await page.evaluate(() => window.paintZ.getTool()), expected, `a claimed ${label} shortcut keeps selecting its original tool`);
    await page.evaluate(([toolId]) => window[`unregister-${toolId}`](), [id]);
  }
  await page.evaluate(() => {
    window.unregisterFirstCollision = window.paintZ.registerTool({ id: 'first-extension-collision-tool', label: '第一个冲突', shortcut: 'Z', select() {} });
    window.unregisterSecondCollision = window.paintZ.registerTool({ id: 'second-extension-collision-tool', label: '第二个冲突', shortcut: 'Z', select() {} });
  });
  assert.equal(await page.locator('[data-tool="first-extension-collision-tool"]').getAttribute('aria-keyshortcuts'), 'Z', 'the first extension owns a duplicate shortcut');
  assert.equal(await page.locator('[data-tool="second-extension-collision-tool"]').getAttribute('aria-keyshortcuts'), null, 'the later duplicate extension is not advertised initially');
  await page.evaluate(() => window.unregisterFirstCollision());
  assert.equal(await page.locator('[data-tool="second-extension-collision-tool"]').getAttribute('aria-keyshortcuts'), 'Z', 'shortcut metadata is refreshed when the first extension is removed');
  await page.locator('[data-tool="stroke"]').click();
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press('z');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'second-extension-collision-tool', 'the remaining extension receives the released shortcut');
  await page.evaluate(() => window.unregisterSecondCollision());
  await page.locator('[data-tool="stroke"]').click();
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press('y');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'shortcut-extension-tool', 'A registered extension shortcut selects the extension tool');
  await page.evaluate(() => { window.unregisterShortcutExtension(); window.unregisterUnshortcutExtension(); window.unregisterBlankShortcutExtension(); });
  await page.locator('[data-tool="stroke"]').click();
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press('y');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'stroke', 'Unregistering an extension removes its shortcut binding');
  await command({ op: 'new', width: 32, height: 32 });
  await command({ op: 'rectangle', right: 16, bottom: 16, filled: true, color: '#d23e36' });
  const gridBounds = await page.locator('#overlay').boundingBox();
  await page.locator('[data-tool="grid_warp"]').click();
  await page.locator('#grid-controls').getByRole('button', { name: '+ 细分' }).click();
  await page.mouse.move(gridBounds.x + 21, gridBounds.y + 21);
  await page.mouse.down();
  const gridOverlayBeforeDrag = await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 32, 32).data]);
  await page.mouse.move(gridBounds.x + 25, gridBounds.y + 21, { steps: 4 });
  await page.evaluate(() => new Promise(requestAnimationFrame));
  assert.ok(await overlayHasInk(18, 18, 14, 10), 'Grid warp shows live mesh points while dragging');
  assert.notDeepEqual(await page.locator('#overlay').evaluate((canvas) => [...canvas.getContext('2d').getImageData(0, 0, 32, 32).data]), gridOverlayBeforeDrag, 'Grid warp moves the live mesh overlay with the dragged point');
  await page.mouse.up();
  assert.equal((await state()).undo, 2, 'grid warp commits a reversible mesh transform');
  const warpHistory = (await state()).history_nodes;
  await command({ op: 'copy' });
  const tabs = page.locator('#tabs [role="tab"]');
  assert.ok(await tabs.count() >= 2, 'opened documents stay available as tabs');
  const tabCount = await tabs.count();
  const selectedTabIndex = await page.locator('#tabs [role="tab"][aria-selected="true"]').evaluate((tab) => [...tab.parentElement.parentElement.children].indexOf(tab.parentElement));
  assert.deepEqual(await tabs.evaluateAll((items) => items.map((tab) => tab.tabIndex)), Array.from({ length: tabCount }, (_, index) => index === selectedTabIndex ? 0 : -1), 'Document tabs expose one Tab stop');
  await tabs.nth(selectedTabIndex).focus();
  const colorsBeforeTabShortcut = await page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]);
  await page.keyboard.press('x');
  assert.deepEqual(await page.evaluate(() => [document.getElementById('color').value, document.getElementById('secondary').value]), colorsBeforeTabShortcut, 'Tab navigation focus does not trigger editor shortcuts');
  await page.keyboard.press('ArrowRight');
  assert.equal(await page.locator('#tabs [role="tab"][aria-selected="true"]').evaluate((tab) => [...tab.parentElement.parentElement.children].indexOf(tab.parentElement)), (selectedTabIndex + 1) % tabCount, 'ArrowRight selects and focuses the next document tab');
  assert.equal(await page.evaluate(() => document.activeElement.getAttribute('aria-selected')), 'true', 'Tab focus follows the selected document');
  await page.keyboard.press('ArrowLeft');
  assert.equal(await page.locator('#tabs [role="tab"][aria-selected="true"]').evaluate((tab) => [...tab.parentElement.parentElement.children].indexOf(tab.parentElement)), selectedTabIndex, 'ArrowLeft selects the previous document tab');
  await page.keyboard.press('Home');
  assert.equal(await page.locator('#tabs [role="tab"][aria-selected="true"]').evaluate((tab) => [...tab.parentElement.parentElement.children].indexOf(tab.parentElement)), 0, 'Home selects the first document tab');
  await page.keyboard.press('End');
  assert.equal(await page.locator('#tabs [role="tab"][aria-selected="true"]').evaluate((tab) => [...tab.parentElement.parentElement.children].indexOf(tab.parentElement)), tabCount - 1, 'End selects the last document tab');
  await page.locator('#tabs [role="tab"]', { has: page.locator('.tab-title', { hasText: /layer-exchange/ }) }).click();
  await page.waitForFunction(() => window.paintZ.getState().layers.length === 3);
  assert.equal((await state()).layers[1].name, '剪贴图层');
  assert.match(await page.locator('#tabs [role="tab"][aria-selected="true"] .tab-title').textContent(), /layer-exchange$/);
  await page.locator('#export').click();
  assert.equal(await page.locator('#export-name').inputValue(), 'layer-exchange', 'Switching document tabs updates the default export filename');
  await page.locator('#export-dialog button[value="cancel"]').click();
  await page.locator('#tabs [role="tab"]', { has: page.locator('.tab-title', { hasText: /roundtrip/ }) }).first().click();
  await page.waitForFunction(() => window.paintZ.getState().width === 320);
  assert.match(await page.locator('#tabs [role="tab"][aria-selected="true"] .tab-title').textContent(), /roundtrip$/);
  assert.equal((await state()).undo, 0);
  await command({ op: 'paste' });
  assert.equal((await state()).layers.length, 4);
  await page.locator('#undo').click();
  assert.equal((await state()).redo, 1);
  await tabs.nth(3).click();
  await page.waitForFunction(() => window.paintZ.getState().width === 32);
  assert.equal(await page.locator('#tabs [role="tab"][aria-selected="true"] .tab-title').textContent(), '● roundtrip');
  assert.deepEqual((await state()).history_nodes, warpHistory, 'same-name tabs retain independent history');
  await page.locator('[aria-label="关闭 layer-exchange"]').click();
  assert.deepEqual((await state()).history_nodes, warpHistory, 'closing an earlier tab keeps the selected editor');
  await tabs.nth(1).click();
  await page.locator('#redo').click();
  assert.equal((await state()).layers.length, 4, 'redo survives tab changes and closing a neighbor');
  let warpTabFound = false;
  for (let index = 0; index < await tabs.count(); index += 1) {
    await tabs.nth(index).click();
    if (JSON.stringify((await state()).history_nodes) === JSON.stringify(warpHistory)) {
      warpTabFound = true;
      break;
    }
  }
  assert.ok(warpTabFound, 'grid-warp document remains open after closing a neighboring tab');
  await page.locator('#undo').click();
  assert.equal((await state()).undo, 1);
  await page.locator('#redo').click();
  assert.deepEqual((await state()).history_nodes, warpHistory);
  const count = () => page.locator('#brush-preset').locator('option', { hasText: '细节笔' }).count();
  assert.equal(await count(), 1);
  const openDocumentCount = await page.locator('#tabs [role="tab"]').count();
  await page.waitForTimeout(500);
  await page.reload();
  await page.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  assert.equal(await count(), 1, 'brush presets survive a reload');
  assert.equal(await page.locator('#tabs [role="tab"]').count(), openDocumentCount, 'all open document tabs recover after reload');
  assert.equal((await state()).undo, 0, 'reload restores content without undo history');
  await tabs.nth(1).click();
  assert.equal((await state()).layers.length, 4, 'inactive tab snapshot includes its last edit');
  let smallDocumentFound = false;
  for (let index = 0; index < await tabs.count(); index += 1) {
    await tabs.nth(index).click();
    if ((await state()).width === 32) {
      smallDocumentFound = true;
      break;
    }
  }
  assert.ok(smallDocumentFound, '32×32 document is restored after reload');
  assert.equal((await state()).width, 32);
  await page.locator('#brush-preset').selectOption('细节笔');
  await page.locator('#brush-preset-delete').click();
  assert.equal(await count(), 0);
  await page.locator('#effects').click();
  await page.locator('#effect-kind').selectOption('curves');
  assert.equal(await customCount(), 1, 'curve presets survive a reload');
  await page.locator('#curve-preset').selectOption('custom:暖调');
  assert.equal(await page.locator('#curve-points').inputValue(), '0:10 128:150 255:240', 'saved curve preset restores its points');
  await page.locator('#curve-preset-delete').click();
  assert.equal(await customCount(), 0, 'deleting a custom curve preset removes it');
  await page.locator('#effects-dialog button[value="cancel"]').click();
  await page.locator('[data-tool="dodge"]').click();
  await page.locator('#tone-range').selectOption('highlights');
  await page.locator('#color').fill('#123456');
  await page.locator('#zoom').selectOption('4');
  await page.reload();
  await page.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  assert.equal(await page.locator('#zoom').inputValue(), '4', 'zoom survives a reload');
  assert.ok(await page.locator('#grid').isChecked(), 'pixel grid survives a reload');
  assert.equal(await page.locator('#grid-controls output').textContent(), '3 × 3', 'grid warp subdivision survives a reload');
  assert.equal(await page.evaluate(() => window.paintZ.getTool()), 'dodge', 'selected tool survives a reload');
  assert.equal(await page.locator('#tone-range').inputValue(), 'highlights');
  assert.equal(await page.locator('#color').inputValue(), '#123456');
  const zoomOptions = () => page.locator('#zoom option').evaluateAll((options) => options.map((option) => ({ value: option.value, text: option.textContent })));
  const zoomPresets = await zoomOptions();
  assert.equal(zoomPresets.length, 10, 'The zoom menu starts with its ten presets');
  for (let index = 0; index < 6; index += 1) {
    await page.locator('#zoom-out').click();
    const current = await page.locator('#zoom').inputValue();
    const options = await zoomOptions();
    assert.equal(options.length, 11, `Custom zoom step ${index + 1} keeps at most one extra option`);
    assert.deepEqual(options.slice(0, 10), zoomPresets, `Custom zoom step ${index + 1} keeps every preset option`);
    assert.equal(options[10].value, current, `Custom zoom step ${index + 1} keeps the active custom ratio last`);
    assert.equal(options[10].text, `${Math.round(+current * 100)}%`, `Custom zoom step ${index + 1} labels the custom ratio as a percentage`);
  }
  await page.locator('#zoom').selectOption('2');
  assert.deepEqual(await zoomOptions(), zoomPresets, 'Selecting a preset removes the stale custom option');
  await page.locator('#zoom').selectOption('1');
  await page.locator('#zoom-in').click();
  assert.equal(await page.locator('#zoom').inputValue(), '1.25', 'A wheel-style custom ratio stays selected');
  const customOptions = await zoomOptions();
  assert.equal(customOptions.length, 11, 'One custom ratio is available alongside the presets');
  assert.equal(customOptions.at(-1).value, '1.25', 'The current custom ratio is the only extra option');
  await page.reload();
  await page.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  assert.equal(await page.locator('#zoom').inputValue(), '1.25', 'A custom zoom survives a reload');
  const reloadedOptions = await zoomOptions();
  assert.equal(reloadedOptions.length, 11, 'A reloaded custom zoom keeps the menu bounded');
  assert.equal(reloadedOptions.at(-1).value, '1.25', 'A reloaded custom zoom restores its custom option');
  await page.locator('#zoom').selectOption('4');
  await page.reload();
  await page.waitForFunction(() => typeof window.paintZ?.getState === 'function');
  assert.equal(await page.locator('#zoom').inputValue(), '4', 'A preset zoom still survives a reload');
  assert.equal((await zoomOptions()).length, 10, 'A reloaded preset zoom leaves no stale custom option');
  await command({ op: 'new', width: 24, height: 20 });
  await command({ op: 'rectangle', horizontal: 3, vertical: 4, right: 9, bottom: 10, filled: true, color: '#27a45c' });
  await page.waitForTimeout(500);
  page.on('dialog', (dialog) => dialog.accept());
  await page.reload();
  await page.waitForFunction(() => typeof window.paintZ?.getState === 'function' && window.paintZ.getState().width === 24);
  assert.equal((await state()).height, 20, 'active document recovers after reload');
  const recoveredPixel = await page.evaluate(() => [...document.querySelector('#canvas').getContext('2d').getImageData(5, 6, 1, 1).data]);
  assert.deepEqual(recoveredPixel, [39, 164, 92, 255], 'unsaved pixels recover from IndexedDB session snapshot');
  const canvasRefreshes = await page.evaluate(() => {
    const brush = document.getElementById('canvas').getContext('2d');
    const putImageData = brush.putImageData;
    const pixel = () => [...brush.getImageData(5, 6, 1, 1).data];
    let writes = 0;
    brush.putImageData = (...args) => { writes++; return putImageData.apply(brush, args); };
    try {
      if (!window.paintZ.command({ op: 'layer', name: '性能测试', locked: true })) throw new Error('Layer metadata did not apply');
      const metadata = { writes, pixel: pixel(), name: document.getElementById('layer-name').value, locked: document.getElementById('layer-lock').checked };
      if (!window.paintZ.command({ op: 'layer', visible: false })) throw new Error('Layer visibility did not apply');
      return { metadata, visibility: { writes, pixel: pixel() } };
    } finally { delete brush.putImageData; }
  });
  assert.deepEqual(canvasRefreshes.metadata, { writes: 0, pixel: recoveredPixel, name: '性能测试', locked: true }, 'Metadata edits update the inspector without rewriting canvas pixels');
  assert.equal(canvasRefreshes.visibility.writes, 1, 'A visibility change still writes the updated composite');
  assert.notDeepEqual(canvasRefreshes.visibility.pixel, recoveredPixel, 'Hiding a layer changes the visible pixel');
  const sizeBeforeDialog = await state();
  await page.locator('#new').click();
  await page.locator('#new-width').fill('9000');
  await page.locator('#new-height').fill('9000');
  await page.locator('#new-dialog button[value="ok"]').click();
  assert.equal(await page.locator('#new-dialog').isVisible(), true, 'An oversized canvas keeps the size dialog open');
  assert.match(await page.locator('#size-error').textContent(), /67,108,864/, 'The size dialog explains the pixel limit before Wasm rejects the request');
  assert.deepEqual(await page.evaluate(() => [document.getElementById('new-width').value, document.getElementById('new-height').value]), ['9000', '9000'], 'Rejected sizes stay in the inputs');
  const sizeAfterRejection = await state();
  assert.deepEqual([sizeAfterRejection.width, sizeAfterRejection.height], [sizeBeforeDialog.width, sizeBeforeDialog.height], 'A rejected size does not change the document');
  await page.locator('#new-width').fill('320');
  await page.locator('#new-height').fill('240');
  await page.locator('#new-dialog button[value="ok"]').click();
  await page.waitForFunction(() => window.paintZ.getState().width === 320);
  assert.equal(await page.locator('#new-dialog').isVisible(), false, 'A valid size closes the dialog');
  await page.locator('#resize').click();
  await page.locator('#new-width').fill('320');
  await page.locator('#new-height').fill('240');
  const unchangedHistory = (await state()).history_id;
  await page.locator('#new-dialog button[value="ok"]').click();
  assert.equal((await state()).history_id, unchangedHistory, 'Resizing to the current size does not add a history entry');
  if (process.env.PAINTZ_SCREENSHOT) await page.screenshot({ path: process.env.PAINTZ_SCREENSHOT });
  assert.deepEqual(errors, []);
  console.log('PASS: browser OpenRaster export/import/rendering/error rollback, brush, selection, clipboard, layers, Chinese text, project, histogram, levels preview/cancel, effects, crop and zoom');
} finally {
  if (browser) await browser.close();
  server.kill();
  if (server.exitCode === null) await once(server, 'exit');
}
