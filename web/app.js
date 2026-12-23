import { createCurveEditor } from './curve-editor.js';
import { deriveHistoryLayout } from './history-layout.js';
import { buildSelectionOutline as createSelectionOutline } from './selection-outline.js';

const element = (id) => document.getElementById(id);
const canvas = element('canvas');
const context = canvas.getContext('2d');
const overlay = element('overlay');
const overlayContext = overlay.getContext('2d');
const viewport = element('viewport');
const decoder = new TextDecoder();
const encoder = new TextEncoder();
let wasm;
let state;
let committedImage = null;
let displayedPreviewRegion = null;
let selectionMask;
let selectionOutline = null;
let zoom = 1;
let rulerLayoutKey = null;
let currentTool = 'stroke';
let gesture = null;
let spaceDown = false;
let spacePanStarted = false;
let dirty = false;
let documentName = '未命名';
const documentMessages = { full: '已达到文档数量上限，请先关闭一个标签', empty: '文件内容为空', changed: '当前文档已切换，请重新导入图层' };
let documents = [{ name: '未命名', dirty: false, slot: 0, live: true }];
let activeDocument = 0;
let sessionDatabase = null;
let sessionSaveTimer = 0;
let sessionRevision = 0;
let importAsLayer = false;
let cloneSource = null;
let cloneOffset = null;
let frame = 0;
let previewTimer = 0;
let textIsNew = true;
let sizeOperation = 'new';
let transformCorner = null;
let hoverPosition = null;
let overlayFrame = 0;
let overlayStatic = null;
let overlayStaticKey = null;
let previewWorker = null;
let previewInFlight = null;
let pendingPreview = null;
let previewSession = 0;
let previewSequence = 0;
let previewDocumentSession = -1;
let gridSubdivision = 2;
let gradientHandles = null;
let curveEditor = null;
let histogramBins = null;
let histogramHasLuminance = false;
let histogramDirty = true;

const tools = [
  ['stroke', '画笔', 'B', '●'], ['pencil', '铅笔', 'P', '\u270E'], ['erase', '橡皮', 'E', '▰'], ['picker', '取色', 'K', '◉'],
  ['flood', '油漆桶', 'F', '▾'], ['gradient', '渐变', 'G', '◧'], ['line', '直线', '', '╱'], ['rectangle', '矩形', '', '□'],
  ['ellipse', '椭圆', '', '○'], ['select_rectangle', '矩形选区', 'S', '▧'], ['select_ellipse', '椭圆选区', '', '◌'], ['select_lasso', '套索', 'L', '⌁'],
  ['select_wand', '魔棒', 'W', '\u2727'], ['text', '文字', 'T', 'T'], ['clone_stamp', '仿制图章', 'C', '\u265F'], ['heal', '修复画笔', '', '\u271A'], ['smudge', '涂抹', '', '≈'], ['dodge', '明暗', 'O', '◐'], ['liquify', '液化', 'Q', '◈'], ['move_pixels', '移动像素', 'M', '↔'], ['move_selection', '移动选区', 'V', '⬚'], ['perspective', '透视变形', '', '◇'], ['grid_warp', '网格变形', '', '▦'], ['hand', '抓手', 'H', '\u270B'],
];
const toolShortcutAliases = { dodge: ['O', 'U'] };
const reservedShortcutKeys = new Set(['x', '[', ']', '+', '=', '-', '0', 'delete', 'backspace']);
const toolShortcutKeys = new Map();
function shortcutTokens(shortcut) {
  return shortcut.trim().split(/\s+/).filter(Boolean);
}
function isReservedShortcutToken(token) {
  return token.length !== 1 || reservedShortcutKeys.has(token.toLowerCase());
}
function rebuildToolShortcutKeys() {
  toolShortcutKeys.clear();
  for (const [id, , shortcut] of tools) {
    for (const token of shortcutTokens(shortcut)) {
      const key = token.toLowerCase();
      if (!toolShortcutKeys.has(key)) toolShortcutKeys.set(key, id);
    }
  }
  for (const [id, aliases] of Object.entries(toolShortcutAliases)) for (const alias of aliases) toolShortcutKeys.set(alias.toLowerCase(), id);
}
rebuildToolShortcutKeys();
function advertisedShortcutTokens(id, shortcut) {
  const aliases = Object.hasOwn(toolShortcutAliases, id) ? toolShortcutAliases[id] : [];
  const tokens = aliases.length ? [...aliases] : shortcutTokens(shortcut);
  return tokens.filter((token) => toolShortcutKeys.get(token.toLowerCase()) === id);
}
function refreshExtensionToolButtons() {
  for (const extension of toolExtensions) {
    const button = toolsElement?.querySelector(`[data-tool="${CSS.escape(extension.id)}"]`);
    if (!button) continue;
    const shortcutKeys = advertisedShortcutTokens(extension.id, extension.shortcut ?? '');
    button.title = `${extension.label}${shortcutKeys.length ? ` (${shortcutKeys.join(' ')})` : ''}`;
    if (shortcutKeys.length) button.setAttribute('aria-keyshortcuts', shortcutKeys.join(' '));
    else button.removeAttribute('aria-keyshortcuts');
  }
}
const brushPathTools = new Set(['stroke', 'pencil', 'erase', 'clone_stamp', 'heal', 'smudge', 'dodge', 'burn', 'liquify']);
const liveStrokeTools = new Set(['stroke', 'pencil', 'erase']);
const blendNames = {
  normal: '正常', multiply: '正片叠底', additive: '相加', color_burn: '颜色加深', color_dodge: '颜色减淡', reflect: '反射', glow: '发光', overlay: '叠加',
  difference: '差值', negation: '反色', lighten: '变亮', darken: '变暗', screen: '滤色', xor: '异或', hard_light: '强光', soft_light: '柔光', exclusion: '排除', subtract: '减去', divide: '划分', linear_burn: '线性加深',
};
const effectNames = {
  invert: '反色', grayscale: '灰度', sepia: '怀旧', brightness: '亮度', contrast: '对比度', saturation: '饱和度', hue: '色相', gamma: '伽马', threshold: '阈值', posterize: '色调分离',
  levels: '色阶', curves: '曲线', noise: '噪点', vignette: '暗角', box_blur: '方框模糊', gaussian_blur: '高斯模糊', sharpen: '锐化', emboss: '浮雕', edge: '边缘检测', pixelate: '像素化',
};
const toolExtensions = [];
const extensionListeners = new Map();
let mountedExtensionOptions = null;
let disposingExtensionOptions = false;
let activatingExtensionTool = false;
let pendingExtensionTool = null;
let applyingPreferences = false;

function emitExtensionEvent(name, detail) {
  const listeners = extensionListeners.get(name);
  if (!listeners) return;
  for (const listener of [...listeners]) {
    if (!listeners.has(listener)) continue;
    try { listener(detail); }
    catch (error) { queueMicrotask(() => status(`扩展事件 ${name} 出错：${extensionErrorMessage(error)}`, true)); }
  }
}

function extensionErrorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

window.paintZ = {
  registerTool(definition) {
    const options = definition?.options;
    const optionalStrings = ['shortcut', 'icon', 'status', 'cursor'];
    if (typeof definition?.id !== 'string' || !definition.id || typeof definition.label !== 'string' || !definition.label.trim() || typeof definition.select !== 'function' || (options !== null && options !== undefined && typeof options !== 'function' && !(options instanceof Node)) || (definition.dispose !== null && definition.dispose !== undefined && typeof definition.dispose !== 'function') || optionalStrings.some((key) => definition[key] !== null && definition[key] !== undefined && typeof definition[key] !== 'string')) throw new TypeError('工具扩展需要字符串 id、非空 label 和 select()；options 必须是 DOM 节点或创建函数，dispose 必须是函数，可选显示字段必须是字符串');
    if (tools.some(([id]) => id === definition.id) || toolExtensions.some((item) => item.id === definition.id)) throw new Error(`工具 ${definition.id} 已存在`);
    const shortcut = definition.shortcut ?? '';
    const shortcutKeyTokens = shortcutTokens(shortcut);
    if (shortcutKeyTokens.length > 1 || shortcutKeyTokens.some(isReservedShortcutToken)) throw new TypeError('工具扩展 shortcut 必须是单个未保留的按键，且不能包含修饰键或空格分隔的多个按键');
    const toolEntry = [definition.id, definition.label, shortcut, definition.icon ?? '◆'];
    toolExtensions.push(definition);
    tools.push(toolEntry);
    rebuildToolShortcutKeys();
    try {
      addToolButton(toolsElement, toolEntry);
    } catch (error) {
      toolsElement.querySelector(`[data-tool="${CSS.escape(definition.id)}"]`)?.remove();
      toolExtensions.pop();
      tools.pop();
      rebuildToolShortcutKeys();
      throw error;
    }
    if (wasm && pendingExtensionTool === definition.id && currentTool === 'stroke') {
      const previousApplyingPreferences = applyingPreferences;
      applyingPreferences = true;
      try { selectTool(definition.id); }
      finally { applyingPreferences = previousApplyingPreferences; }
      if (currentTool === definition.id) pendingExtensionTool = null;
    }
    return () => {
      const index = toolExtensions.indexOf(definition);
      if (index < 0) return;
      toolExtensions.splice(index, 1);
      const toolIndex = tools.findIndex(([id]) => id === definition.id);
      if (toolIndex >= 0) tools.splice(toolIndex, 1);
      rebuildToolShortcutKeys();
      refreshExtensionToolButtons();
      toolsElement.querySelector(`[data-tool="${CSS.escape(definition.id)}"]`)?.remove();
      if (mountedExtensionOptions?.definition === definition) clearExtensionOptions();
      if (currentTool === definition.id) selectTool('stroke');
    };
  },
  on(name, listener) {
    if (!['tool-change', 'refresh', 'document-change', 'blur'].includes(name) || typeof listener !== 'function') throw new TypeError('事件名无效或监听器不是函数');
    const listeners = extensionListeners.get(name) ?? new Set();
    listeners.add(listener);
    extensionListeners.set(name, listeners);
    return () => { listeners.delete(listener); if (!listeners.size) extensionListeners.delete(name); };
  },
};

function clearExtensionOptions() {
  if (!mountedExtensionOptions) return;
  const mounted = mountedExtensionOptions;
  mountedExtensionOptions = null;
  disposingExtensionOptions = true;
  try {
    const container = element('tool-extension-options');
    try { container.replaceChildren(); }
    catch (error) { queueMicrotask(() => status(`扩展清理出错：${extensionErrorMessage(error)}`, true)); }
    container.hidden = true;
    disposeExtensionMount(mounted);
  }
  finally { disposingExtensionOptions = false; }
}

function disposeExtensionMount(mounted) {
  if (!mounted.dispose) return;
  try { mounted.dispose(); }
  catch (error) { queueMicrotask(() => status(`扩展清理出错：${extensionErrorMessage(error)}`, true)); }
}

function extensionOptionsContent(extension) {
  const content = typeof extension.options === 'function' ? extension.options() : extension.options;
  if (content !== null && content !== undefined && !(content instanceof Node)) throw new TypeError('工具扩展 options() 必须返回 DOM 节点');
  return content;
}

function attachExtensionOptions(extension, content) {
  const container = element('tool-extension-options');
  const previous = mountedExtensionOptions;
  const mounted = { definition: extension, dispose: typeof extension.dispose === 'function' ? extension.dispose : null };
  mountedExtensionOptions = mounted;
  try { container.replaceChildren(content ?? null); }
  catch (error) {
    if (mountedExtensionOptions === mounted) mountedExtensionOptions = previous;
    throw error;
  }
  if (mountedExtensionOptions !== mounted) {
    if (previous) {
      disposingExtensionOptions = true;
      try { disposeExtensionMount(previous); }
      finally { disposingExtensionOptions = false; }
    }
    return false;
  }
  container.hidden = !content;
  if (previous && previous !== mounted) {
    disposingExtensionOptions = true;
    try { disposeExtensionMount(previous); }
    finally { disposingExtensionOptions = false; }
  }
  return true;
}

function status(message, error = false) {
  element('status').textContent = message;
  element('status').style.color = error ? '#ff9184' : '';
}

function resultView() {
  return new Uint8Array(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length());
}

function resultBytes() {
  return resultView().slice();
}

function check(result) {
  if (!result) throw new Error(decoder.decode(resultBytes()) || 'Zig 内存分配失败');
}

function withInput(bytes, callback) {
  if (!bytes?.length) return callback(0, 0);
  const pointer = wasm.pz_alloc(bytes.length);
  if (!pointer) throw new Error('无法分配内存，请减小图像尺寸');
  try {
    new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
    return callback(pointer, bytes.length);
  } finally {
    wasm.pz_free(pointer, bytes.length);
  }
}

function send(command, rgba, preview = false) {
  const json = encoder.encode(JSON.stringify(command));
  withInput(json, (pointer, length) => withInput(rgba, (rgbaPointer, rgbaLength) => check(
    preview ? wasm.pz_preview(pointer, length, rgbaPointer, rgbaLength) : wasm.pz_apply(pointer, length, rgbaPointer, rgbaLength),
  )));
}

function command(command, rgba, message) {
  if (gesture) endGesture(null, true);
  const renderImage = commandChangesImage(command);
  try {
    invalidatePreview();
    send(command, rgba);
    histogramDirty ||= renderImage;
    if (command.op === 'new') clearHistoryCache();
    if (['undo', 'redo', 'history_jump'].includes(command.op)) gradientHandles = null;
    if (command.op !== 'copy') markEdited();
    cloneOffset = ['clone_stamp', 'heal'].includes(command.op) ? cloneOffset : null;
    refresh(renderImage);
    status(message || '就绪 · 拖动画布使用工具');
    scheduleSessionSave();
    return true;
  } catch (error) {
    status(error.message, true);
    restoreImage();
    return false;
  }
}

function commandChangesImage(value) {
  if (value.op === 'copy') return false;
  if (value.op !== 'layer') return true;
  return Object.keys(value).some((key) => !['op', 'index', 'name', 'locked', 'select'].includes(key));
}

function refresh(renderImage = true) {
  check(wasm.pz_state());
  state = JSON.parse(decoder.decode(resultBytes()));
  if (renderImage || histogramDirty || !committedImage) {
    if (!histogramDirty) check(wasm.pz_render_refresh_mode(0));
    else check(histogramNeedsLuminance() ? wasm.pz_render_refresh() : wasm.pz_render_refresh_rgb());
    if (!committedImage || committedImage.width !== state.width || committedImage.height !== state.height) {
      committedImage = new ImageData(state.width, state.height);
    }
    committedImage.data.set(resultView());
    if (state.selection) {
      check(wasm.pz_mask());
      selectionMask = resultBytes();
    } else selectionMask = null;
    selectionOutline = state.selection ? buildSelectionOutline() : null;
    overlayStaticKey = null;
    if (histogramDirty) {
      drawHistogram();
      histogramDirty = false;
    }
    if (canvas.width !== state.width || canvas.height !== state.height) {
      canvas.width = overlay.width = state.width;
      canvas.height = overlay.height = state.height;
      cloneSource = cloneOffset = null;
      gradientHandles = null;
    }
    restoreImage();
  } else if (displayedPreviewRegion) {
    const { left, top, width, height } = displayedPreviewRegion;
    context.putImageData(committedImage, 0, 0, left, top, width, height);
    displayedPreviewRegion = null;
  }
  layoutCanvas();
  updateLayers();
  element('dimensions').textContent = `${state.width} × ${state.height}`;
  element('undo').disabled = state.undo === 0;
  element('redo').disabled = state.redo === 0;
  element('history-status').textContent = `${state.undo} 步操作`;
  updateHistory();
  element('selection-info').textContent = state.selection
    ? state.bounds ? `${state.bounds.right - state.bounds.left} × ${state.bounds.bottom - state.bounds.top} · X ${state.bounds.left} / Y ${state.bounds.top}` : '空选区 · 没有可编辑像素'
    : '无选区 · 所有像素可编辑';
  element('filename').textContent = `${dirty ? '● ' : ''}${documentName}.pzdoc`;
  drawOverlay();
  emitExtensionEvent('refresh');
}

function drawHistogram() {
  const needsLuminance = histogramNeedsLuminance();
  if (histogramDirty || !histogramBins || (needsLuminance && !histogramHasLuminance)) {
    check(needsLuminance ? wasm.pz_histogram() : wasm.pz_histogram_rgb());
    histogramBins = JSON.parse(decoder.decode(resultBytes()));
    histogramHasLuminance = needsLuminance;
  }
  paintHistogram(element('histogram'), histogramBins, element('histogram-channel').value);
}

function histogramNeedsLuminance() {
  return ['all', 'luminance'].includes(element('histogram-channel').value);
}

function paintHistogram(target, bins, selected = 'rgb') {
  const chart = target.getContext('2d');
  chart.clearRect(0, 0, target.width, target.height);
  chart.fillStyle = '#111416'; chart.fillRect(0, 0, target.width, target.height);
  const channels = [['red', '#ff5c56'], ['green', '#65d68a'], ['blue', '#5e9cff'], ['luminance', '#e6e2d8']].filter(([name]) => selected === 'all' || selected === name || (selected === 'rgb' && name !== 'luminance'));
  const maximum = Math.max(1, ...channels.flatMap(([name]) => bins[name]));
  for (const [name, color] of channels) {
    chart.beginPath(); chart.strokeStyle = color; chart.globalAlpha = name === 'luminance' ? 0.9 : 0.55;
    bins[name].forEach((count, index) => {
      const y = target.height - 1 - Math.log1p(count) / Math.log1p(maximum) * (target.height - 4);
      if (index === 0) chart.moveTo(index, y); else chart.lineTo(index, y);
    });
    chart.stroke();
  }
  chart.globalAlpha = 1;
}

function buildSelectionOutline() {
  return createSelectionOutline(selectionMask, state.width, state.height, state.bounds);
}

function updateHistory() {
  const list = element('history-list');
  const nodes = state.history_nodes ?? [];
  const { depths, activePath: path } = deriveHistoryLayout(nodes, state.history_id);
  const visibleIds = new Set(nodes.map((node) => node.id));
  for (const id of historyRows.keys()) if (!visibleIds.has(id)) historyRows.delete(id);
  for (const id of historyPreviews.keys()) if (!visibleIds.has(id)) historyPreviews.delete(id);
  const desiredRows = [];
  nodes.forEach((node) => {
    let row = historyRows.get(node.id);
    if (!row) {
      row = document.createElement('button');
      row.setAttribute('role', 'option');
      const preview = historyPreview(node);
      if (preview) row.append(preview);
      const caption = document.createElement('span');
      row.append(caption);
      row.onclick = () => command({ op: 'history_jump', history_id: node.id });
      row.onkeydown = (event) => {
        const rows = [...list.querySelectorAll('[role="option"]')];
        const index = rows.indexOf(row);
        const targetIndex = event.key === 'ArrowDown' ? Math.min(rows.length - 1, index + 1)
          : event.key === 'ArrowUp' ? Math.max(0, index - 1)
            : event.key === 'Home' ? 0
              : event.key === 'End' ? rows.length - 1 : -1;
        if (targetIndex < 0) return;
        event.preventDefault();
        const target = rows[targetIndex];
        target.focus();
        if (target !== row) target.click();
      };
      historyRows.set(node.id, row);
    }
    const depth = depths.get(node.id) ?? 0;
    row.lastElementChild.textContent = `${node.label}${path.has(node.id) ? '' : ' ⑂'}`;
    row.lastElementChild.style.paddingInlineStart = `${depth * 12}px`;
    row.className = node.id === state.history_id ? 'active' : '';
    row.setAttribute('aria-selected', node.id === state.history_id);
    row.tabIndex = node.id === state.history_id ? 0 : -1;
    row.title = `节点 ${node.id} · 差量 ${node.tiles} 个 tile${path.has(node.id) ? '' : ' · 其他分支'}`;
    desiredRows.push(row);
  });
  if (list.children.length !== desiredRows.length || desiredRows.some((row, index) => list.children[index] !== row)) {
    const fragment = document.createDocumentFragment();
    desiredRows.forEach((row) => fragment.append(row));
    list.replaceChildren(fragment);
  }
}

const historyPreviews = new Map();
const historyRows = new Map();

function historyPreview(node) {
  if (!wasm.pz_history_thumbnail) return null;
  const { id } = node;
  let preview = historyPreviews.get(id);
  if (!preview) {
    if (wasm.pz_history_thumbnail(id) !== 1) return null;
    const bytes = resultBytes();
    const longest = Math.max(node.width, node.height);
    const width = Math.max(1, Math.round(24 * node.width / longest));
    const height = Math.max(1, Math.round(24 * node.height / longest));
    if (bytes.length !== width * height * 4) throw new Error(`历史缩略图尺寸不匹配：${bytes.length} bytes, ${width}×${height}`);
    const canvas = document.createElement('canvas');
    canvas.className = 'history-preview';
    canvas.width = 24;
    canvas.height = 24;
    const pixels = new Uint8ClampedArray(24 * 24 * 4);
    const offsetX = Math.floor((24 - width) / 2);
    const offsetY = Math.floor((24 - height) / 2);
    for (let y = 0; y < height; y++) {
      const source = y * width * 4;
      pixels.set(bytes.subarray(source, source + width * 4), ((offsetY + y) * 24 + offsetX) * 4);
    }
    canvas.getContext('2d').putImageData(new ImageData(pixels, 24, 24), 0, 0);
    preview = { bytes, canvas };
    historyPreviews.set(id, preview);
  }
  return preview.canvas;
}

function clearHistoryCache() {
  historyPreviews.clear();
  historyRows.clear();
}

function restoreImage() {
  displayedPreviewRegion = null;
  if (committedImage?.width === state.width && committedImage.height === state.height) context.putImageData(committedImage, 0, 0);
}

function paintPreview({ pixels, region, width, height, append }) {
  if (width !== state.width || height !== state.height) return;
  if (!region) {
    context.putImageData(new ImageData(pixels, width, height), 0, 0);
    displayedPreviewRegion = { left: 0, top: 0, width, height };
    return;
  }
  const previous = displayedPreviewRegion;
  if (append) {
    if (!region.width || !region.height) return;
    context.putImageData(new ImageData(pixels, region.width, region.height), region.left, region.top);
    if (previous) {
      const left = Math.min(previous.left, region.left);
      const top = Math.min(previous.top, region.top);
      displayedPreviewRegion = {
        left, top,
        width: Math.max(previous.left + previous.width, region.left + region.width) - left,
        height: Math.max(previous.top + previous.height, region.top + region.height) - top,
      };
    } else displayedPreviewRegion = region;
    return;
  }
  const restoresPrevious = previous && (region.left > previous.left || region.top > previous.top ||
    region.left + region.width < previous.left + previous.width || region.top + region.height < previous.top + previous.height);
  if (restoresPrevious) {
    context.putImageData(committedImage, 0, 0, previous.left, previous.top, previous.width, previous.height);
  }
  if (region.width && region.height) {
    context.putImageData(new ImageData(pixels, region.width, region.height), region.left, region.top);
    displayedPreviewRegion = region;
  } else if (previous) {
    if (!restoresPrevious) context.putImageData(committedImage, 0, 0, previous.left, previous.top, previous.width, previous.height);
    displayedPreviewRegion = null;
  }
}

function preview(command) {
  try {
    if (!previewWorker) {
      previewWorker = new Worker('preview-worker.js', { type: 'module' });
      previewWorker.onmessage = ({ data }) => {
        const inFlight = previewInFlight && data.session === previewInFlight.session && data.sequence === previewInFlight.sequence;
        if (inFlight) previewInFlight = null;
        const latest = data.sequence === previewSequence;
        const liveGesture = gesture?.previewSession === data.session;
        if (inFlight && data.session === previewSession && (latest || liveGesture)) {
          if (data.error) {
            if (liveGesture) gesture.previewPointCount = 0;
            if (latest) status(data.error, true);
          } else {
            if (data.histogram) paintHistogram(element('adjustment-histogram'), data.histogram);
            paintPreview(data);
          }
        }
        if (inFlight && pendingPreview) {
          const next = pendingPreview;
          pendingPreview = null;
          dispatchPreview(next);
        }
      };
      previewWorker.onerror = (error) => {
        previewInFlight = null;
        pendingPreview = null;
        status(error.message, true);
      };
    }
    let project;
    if (previewDocumentSession !== previewSession) {
      check(wasm.pz_encode(0));
      project = resultBytes();
      previewDocumentSession = previewSession;
    }
    const sequence = ++previewSequence;
    const message = {
      command,
      project: project?.buffer,
      pointCount: gesture?.previewSession === previewSession && liveStrokeTools.has(command.op) ? command.points.length : null,
      width: state.width,
      height: state.height,
      session: previewSession,
      sequence,
    };
    if (previewInFlight) {
      if (!message.project && pendingPreview?.session === message.session) message.project = pendingPreview.project;
      pendingPreview = message;
    }
    else dispatchPreview(message);
  } catch (error) {
    status(error.message, true);
  }
}

function dispatchPreview(message) {
  if (message.pointCount !== null && gesture?.previewSession === message.session) {
    const start = gesture.previewPointCount;
    message.strokeFrame = start ? 'append' : 'start';
    message.command = { ...message.command, points: message.command.points.slice(start, message.pointCount) };
    gesture.previewPointCount = message.pointCount;
  }
  previewInFlight = { session: message.session, sequence: message.sequence };
  previewWorker.postMessage(message, message.project ? [message.project] : []);
}

function invalidatePreview() {
  previewSession++;
  previewSequence++;
  previewDocumentSession = -1;
  previewInFlight = null;
  pendingPreview = null;
  previewWorker?.postMessage({ type: 'dispose' });
}

function layoutCanvas() {
  const key = `${state.width}:${state.height}:${zoom}`;
  if (rulerLayoutKey === key) return;
  rulerLayoutKey = key;
  const width = state.width * zoom;
  const height = state.height * zoom;
  element('paper').style.width = `${width}px`;
  element('paper').style.height = `${height}px`;
  element('sheet').style.width = `${width + 24}px`;
  element('sheet').style.height = `${height + 24}px`;
  drawRuler(element('ruler-x'), state.width, false);
  drawRuler(element('ruler-y'), state.height, true);
}

function drawRuler(ruler, length, vertical) {
  const pixels = Math.ceil(length * zoom);
  ruler.width = vertical ? 22 : pixels;
  ruler.height = vertical ? pixels : 22;
  ruler.style[vertical ? 'height' : 'width'] = `${pixels}px`;
  const brush = ruler.getContext('2d');
  brush.fillStyle = '#282b30';
  brush.fillRect(0, 0, ruler.width, ruler.height);
  brush.strokeStyle = '#767c85';
  brush.fillStyle = '#a7adb5';
  brush.font = '9px Consolas, monospace';
  const step = Math.max(1, 10 ** Math.floor(Math.log10(60 / zoom)));
  for (let mark = 0; mark <= length; mark += step) {
    const major = mark % (step * 5) === 0;
    const position = mark * zoom + 0.5;
    brush.beginPath();
    if (vertical) {
      brush.moveTo(major ? 11 : 17, position);
      brush.lineTo(22, position);
    } else {
      brush.moveTo(position, major ? 11 : 17);
      brush.lineTo(position, 22);
    }
    brush.stroke();
    if (major) {
      brush.save();
      if (vertical) { brush.translate(8, position + 3); brush.rotate(-Math.PI / 2); brush.fillText(mark, 0, 0); }
      else brush.fillText(mark, position + 3, 10);
      brush.restore();
    }
  }
}

function drawOverlay() {
  if (overlayFrame) cancelAnimationFrame(overlayFrame);
  overlayFrame = 0;
  overlayContext.clearRect(0, 0, overlay.width, overlay.height);
  const gridEnabled = element('grid').checked && zoom >= 4;
  const hasStaticOverlay = gridEnabled || (selectionMask && state.selection);
  if (hasStaticOverlay && overlay.width * overlay.height <= 16 * 1024 * 1024) {
    const key = `${overlay.width}:${overlay.height}:${zoom}:${gridEnabled}:${selectionOutline}`;
    if (overlayStaticKey !== key) {
      if (!overlayStatic) overlayStatic = document.createElement('canvas');
      overlayStatic.width = overlay.width;
      overlayStatic.height = overlay.height;
      const context = overlayStatic.getContext('2d');
      if (gridEnabled) {
        context.strokeStyle = '#0003';
        context.lineWidth = 1 / zoom;
        context.beginPath();
        for (let column = 0; column <= state.width; column++) { context.moveTo(column, 0); context.lineTo(column, state.height); }
        for (let row = 0; row <= state.height; row++) { context.moveTo(0, row); context.lineTo(state.width, row); }
        context.stroke();
      }
      if (selectionMask && state.selection) {
        context.lineWidth = 1 / zoom;
        context.strokeStyle = '#fff';
        context.stroke(selectionOutline);
        context.setLineDash([4 / zoom, 4 / zoom]);
        context.strokeStyle = '#131313';
        context.stroke(selectionOutline);
        context.setLineDash([]);
      }
      overlayStaticKey = key;
    }
    overlayContext.drawImage(overlayStatic, 0, 0);
  } else if (hasStaticOverlay) {
    if (gridEnabled) {
      overlayContext.strokeStyle = '#0003';
      overlayContext.lineWidth = 1 / zoom;
      overlayContext.beginPath();
      for (let column = 0; column <= state.width; column++) { overlayContext.moveTo(column, 0); overlayContext.lineTo(column, state.height); }
      for (let row = 0; row <= state.height; row++) { overlayContext.moveTo(0, row); overlayContext.lineTo(state.width, row); }
      overlayContext.stroke();
    }
    if (selectionMask && state.selection) {
      overlayContext.lineWidth = 1 / zoom;
      overlayContext.strokeStyle = '#fff';
      overlayContext.stroke(selectionOutline);
      overlayContext.setLineDash([4 / zoom, 4 / zoom]);
      overlayContext.strokeStyle = '#131313';
      overlayContext.stroke(selectionOutline);
      overlayContext.setLineDash([]);
    }
    overlayStaticKey = null;
  } else overlayStaticKey = null;
  overlayContext.lineWidth = 1 / zoom;
  if (gesture && !gesture.pan) {
    if (brushPathTools.has(gesture.tool)) {
      overlayContext.lineCap = 'round';
      overlayContext.lineJoin = 'round';
      overlayContext.lineWidth = Math.max(1 / zoom, gesture.settings.diameter);
      overlayContext.globalAlpha = Math.max(0.12, gesture.settings.opacity / 255 * 0.55);
      overlayContext.strokeStyle = gesture.tool === 'erase' ? '#ffffff' : gesture.settings.color;
      overlayContext.stroke(gesture.overlayPath);
      if (gesture.points.length === 1) {
        const [{ horizontal, vertical }] = gesture.points;
        overlayContext.beginPath();
        overlayContext.arc(horizontal, vertical, overlayContext.lineWidth / 2, 0, Math.PI * 2);
        overlayContext.fillStyle = overlayContext.strokeStyle;
        overlayContext.fill();
      }
      overlayContext.globalAlpha = 1;
    } else if (gesture.tool.startsWith('select_')) {
      overlayContext.strokeStyle = '#d23e36';
      overlayContext.setLineDash([5 / zoom, 3 / zoom]);
      if (gesture.tool === 'select_lasso') {
        const outline = new Path2D(gesture.overlayPath);
        outline.closePath();
        overlayContext.stroke(outline);
      } else {
        const operation = gestureCommand();
        overlayContext.beginPath();
        if (gesture.tool === 'select_ellipse') overlayContext.ellipse((operation.horizontal + operation.right) / 2, (operation.vertical + operation.bottom) / 2, (operation.right - operation.horizontal) / 2, (operation.bottom - operation.vertical) / 2, 0, 0, Math.PI * 2);
        else overlayContext.rect(operation.horizontal, operation.vertical, operation.right - operation.horizontal, operation.bottom - operation.vertical);
        overlayContext.stroke();
      }
      overlayContext.setLineDash([]);
    } else if (['line', 'rectangle', 'ellipse'].includes(gesture.tool)) {
      const operation = gestureCommand();
      const start = gesture.points[0];
      const end = gesture.points.at(-1);
      overlayContext.strokeStyle = '#d23e36';
      overlayContext.lineWidth = 1.5 / zoom;
      overlayContext.setLineDash([5 / zoom, 3 / zoom]);
      overlayContext.beginPath();
      if (gesture.tool === 'line') {
        overlayContext.moveTo(start.horizontal, start.vertical);
        overlayContext.lineTo(end.horizontal, end.vertical);
      } else if (gesture.tool === 'ellipse') {
        overlayContext.ellipse((operation.horizontal + operation.right) / 2, (operation.vertical + operation.bottom) / 2,
          (operation.right - operation.horizontal) / 2, (operation.bottom - operation.vertical) / 2, 0, 0, Math.PI * 2);
      } else overlayContext.rect(operation.horizontal, operation.vertical, operation.right - operation.horizontal, operation.bottom - operation.vertical);
      overlayContext.stroke();
      overlayContext.setLineDash([]);
    }
  }
  if (currentTool === 'gradient' && (gradientHandles || gesture?.tool === 'gradient') && (!gesture || gesture.pan || gesture.tool === 'gradient')) {
    const activePoints = gesture?.tool === 'gradient' ? gesture.points : null;
    const start = activePoints
      ? { horizontal: Math.round(activePoints[0].horizontal), vertical: Math.round(activePoints[0].vertical) }
      : gradientHandles.start;
    const end = activePoints
      ? { horizontal: Math.round(activePoints.at(-1).horizontal), vertical: Math.round(activePoints.at(-1).vertical) }
      : gradientHandles.end;
    overlayContext.strokeStyle = '#d23e36';
    overlayContext.fillStyle = '#fff';
    overlayContext.setLineDash([5 / zoom, 3 / zoom]);
    overlayContext.beginPath();
    overlayContext.moveTo(start.horizontal, start.vertical);
    overlayContext.lineTo(end.horizontal, end.vertical);
    overlayContext.stroke();
    overlayContext.setLineDash([]);
    for (const handle of [start, end]) {
      overlayContext.beginPath();
      overlayContext.arc(handle.horizontal, handle.vertical, 5 / zoom, 0, Math.PI * 2);
      overlayContext.fill();
      overlayContext.stroke();
    }
  }
  if (['move_pixels', 'move_selection', 'perspective', 'grid_warp'].includes(currentTool)) {
    overlayContext.strokeStyle = '#d23e36';
    overlayContext.fillStyle = '#fff';
    overlayContext.lineWidth = 1.5 / zoom;
    const bounds = state.bounds || { left: 0, top: 0, right: state.width, bottom: state.height };
    const { left, top, right, bottom } = bounds;
    const corners = currentTool === 'perspective' ? livePerspectiveCorners(bounds) :
      (gesture && !gesture.pan && ['move_pixels', 'move_selection'].includes(currentTool) ? liveMoveCorners(bounds) : null);
    const grid = currentTool === 'grid_warp' ? liveGridPoints() : null;
    if (corners) {
      overlayContext.beginPath();
      corners.forEach(([horizontal, vertical], index) => overlayContext[index ? 'lineTo' : 'moveTo'](horizontal, vertical));
      overlayContext.closePath();
      overlayContext.stroke();
    } else if (grid) {
      const columns = gesture?.gridColumns ?? gridSubdivision;
      const rows = gesture?.gridRows ?? gridSubdivision;
      for (let row = 0; row <= rows; row++) {
        overlayContext.beginPath();
        for (let column = 0; column <= columns; column++) overlayContext[column ? 'lineTo' : 'moveTo'](grid[row * (columns + 1) + column].horizontal, grid[row * (columns + 1) + column].vertical);
        overlayContext.stroke();
      }
      for (let column = 0; column <= columns; column++) {
        overlayContext.beginPath();
        for (let row = 0; row <= rows; row++) overlayContext[row ? 'lineTo' : 'moveTo'](grid[row * (columns + 1) + column].horizontal, grid[row * (columns + 1) + column].vertical);
        overlayContext.stroke();
      }
    } else overlayContext.strokeRect(left, top, right - left, bottom - top);
    const handles = corners ? (currentTool === 'perspective' ? corners.map(([horizontal, vertical]) => ({ horizontal, vertical })) : liveMoveHandles(bounds, corners)) : grid ? grid : selectionHandles(bounds);
    for (const { horizontal, vertical } of handles) {
      overlayContext.beginPath();
      overlayContext.arc(horizontal, vertical, (currentTool === 'perspective' ? 5 : 4) / zoom, 0, Math.PI * 2);
      overlayContext.fill();
      overlayContext.stroke();
    }
  }
  if (cloneSource) {
    overlayContext.strokeStyle = '#d23e36';
    overlayContext.beginPath();
    overlayContext.moveTo(cloneSource.horizontal - 6 / zoom, cloneSource.vertical);
    overlayContext.lineTo(cloneSource.horizontal + 6 / zoom, cloneSource.vertical);
    overlayContext.moveTo(cloneSource.horizontal, cloneSource.vertical - 6 / zoom);
    overlayContext.lineTo(cloneSource.horizontal, cloneSource.vertical + 6 / zoom);
    overlayContext.stroke();
  }
  if (hoverPosition && !gesture && brushPathTools.has(currentTool)) {
    const radius = Math.max(0.5, +element('diameter').value / 2);
    overlayContext.beginPath();
    overlayContext.arc(hoverPosition.horizontal, hoverPosition.vertical, radius, 0, Math.PI * 2);
    overlayContext.lineWidth = 1 / zoom;
    overlayContext.strokeStyle = '#fff';
    overlayContext.stroke();
    overlayContext.setLineDash([4 / zoom, 4 / zoom]);
    overlayContext.strokeStyle = '#131313';
    overlayContext.stroke();
    overlayContext.setLineDash([]);
  }
}

function queueOverlayDraw() {
  if (overlayFrame) return;
  overlayFrame = requestAnimationFrame(drawOverlay);
}

function updateLayers() {
  const list = element('layers');
  const layers = state.layers;
  const byId = new Map(layers.map((layer) => [layer.id, layer]));
  const visibleIds = new Set(layers.map((layer) => layer.id));
  for (const id of layerRows.keys()) if (!visibleIds.has(id)) layerRows.delete(id);
  for (const id of layerThumbnails.keys()) if (!visibleIds.has(id)) layerThumbnails.delete(id);
  const desiredRows = [];
  for (let index = state.layers.length - 1; index >= 0; index--) {
    const layer = state.layers[index];
    let row = layerRows.get(layer.id);
    if (!row) {
      row = document.createElement('div');
      row.setAttribute('role', 'listitem');
      row.dataset.layerId = String(layer.id);
      row.tabIndex = -1;
      const visibility = document.createElement('button');
      visibility.type = 'button';
      visibility.onclick = (event) => {
        event.stopPropagation();
        const currentIndex = state.layers.findIndex((item) => item.id === layer.id);
        if (currentIndex >= 0) command({ op: 'layer', index: currentIndex, visible: !state.layers[currentIndex].visible, select: false });
      };
      visibility.onkeydown = (event) => { if (event.key === 'Enter' || event.key === ' ') event.stopPropagation(); };
      const preview = document.createElement('canvas');
      preview.className = 'layer-preview';
      preview.width = preview.height = 32;
      const name = document.createElement('span');
      const kind = document.createElement('small');
      row.append(visibility, preview, name, kind);
      row.onclick = () => {
        const currentIndex = state.layers.findIndex((item) => item.id === layer.id);
        if (currentIndex >= 0) command({ op: 'layer', index: currentIndex });
      };
      row.onkeydown = (event) => {
        if (event.target !== row) return;
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          row.click();
          return;
        }
        const rows = [...list.querySelectorAll('[role="listitem"]')];
        const index = rows.indexOf(row);
        const targetIndex = event.key === 'ArrowUp' ? Math.max(0, index - 1)
          : event.key === 'ArrowDown' ? Math.min(rows.length - 1, index + 1)
            : event.key === 'Home' ? 0
              : event.key === 'End' ? rows.length - 1 : -1;
        if (targetIndex < 0) return;
        event.preventDefault();
        const target = rows[targetIndex];
        if (target === row) return;
        target.click();
        target.focus();
      };
      row.ondblclick = () => { if (state.layers.find((item) => item.id === layer.id)?.text) openText(null, false); };
      layerRows.set(layer.id, row);
    }
    const isActive = index === state.active;
    row.className = `layer-row${isActive ? ' active' : ''}`;
    row.tabIndex = isActive ? 0 : -1;
    if (isActive) row.setAttribute('aria-current', 'true');
    else row.removeAttribute('aria-current');
    const visibility = row.firstElementChild;
    visibility.textContent = layer.visible ? '●' : '○';
    visibility.title = layer.visible ? '隐藏图层' : '显示图层';
    visibility.setAttribute('aria-label', `${layer.visible ? '隐藏' : '显示'}图层：${layer.name}`);
    visibility.setAttribute('aria-pressed', String(layer.visible));
    const name = row.children[2];
    name.textContent = layer.name;
    const kind = row.lastElementChild;
    kind.textContent = `${layer.group ? '组' : layer.text ? 'T' : 'RGBA'}${layer.locked ? ' 锁' : ''}${layer.clipping ? ' 剪' : ''} · ${layer.offset_x},${layer.offset_y}`;
    row.style.paddingLeft = `${8 + layerDepth(layer.id, byId) * 14}px`;
    const thumbnail = layerThumbnails.get(layer.id)?.canvas ?? row.children[1];
    thumbnail.hidden = layer.group || !layer.thumbnail;
    if (!layer.group && layer.thumbnail) updateLayerThumbnail(layer, thumbnail);
    desiredRows.push(row);
  }
  if (list.children.length !== desiredRows.length || desiredRows.some((row, position) => list.children[position] !== row)) {
    const fragment = document.createDocumentFragment();
    desiredRows.forEach((row) => fragment.append(row));
    list.replaceChildren(fragment);
  }
  const layer = state.layers[state.active];
  element('layer-name').value = layer.name;
  const sampleLayer = element('sample-layer');
  const previousSample = sampleLayer.value;
  const sampleSignature = JSON.stringify([...state.layers].reverse().filter((item) => !item.group).map((item) => [item.id, item.name]));
  if (sampleSignature !== layerSampleSignature) {
    sampleLayer.replaceChildren(new Option('当前图层', ''), new Option('合成图像', 'merged'));
    for (const item of [...state.layers].reverse()) if (!item.group) sampleLayer.append(new Option(item.name, `layer:${item.id}`));
    layerSampleSignature = sampleSignature;
  }
  sampleLayer.value = [...sampleLayer.options].some((option) => option.value === previousSample) ? previousSample : '';
  element('layer-blend').value = layer.mode;
  element('layer-opacity').value = layer.opacity;
  element('layer-opacity-value').value = `${Math.round(layer.opacity / 255 * 100)}%`;
  element('layer-lock').checked = layer.locked;
  element('layer-clipping').checked = layer.clipping;
  element('layer-offset-x').value = layer.offset_x;
  element('layer-offset-y').value = layer.offset_y;
  element('edit-text').disabled = !layer.text;
}

const layerRows = new Map();
const layerThumbnails = new Map();
let layerSampleSignature = '';

function updateLayerThumbnail(layer, canvas) {
  let cached = layerThumbnails.get(layer.id);
  if (cached?.data === layer.thumbnail && cached.width === state.width && cached.height === state.height) return;
  const binary = atob(layer.thumbnail);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index);
  const width = Math.max(1, Math.round(32 * state.width / Math.max(state.width, state.height)));
  const height = Math.max(1, Math.round(32 * state.height / Math.max(state.width, state.height)));
  if (bytes.length !== width * height * 4) throw new Error(`图层缩略图尺寸不匹配：${bytes.length} bytes, ${width}×${height}`);
  const pixels = new Uint8ClampedArray(32 * 32 * 4);
  const offsetX = Math.floor((32 - width) / 2);
  const offsetY = Math.floor((32 - height) / 2);
  for (let y = 0; y < height; y++) {
    const source = y * width * 4;
    pixels.set(bytes.subarray(source, source + width * 4), ((offsetY + y) * 32 + offsetX) * 4);
  }
  canvas.getContext('2d').putImageData(new ImageData(pixels, 32, 32), 0, 0);
  layerThumbnails.set(layer.id, { data: layer.thumbnail, width: state.width, height: state.height, canvas });
}

function layerDepth(id, layers) {
  let depth = 0;
  let item = layers.get(id);
  while (item?.parent != null && depth < 32) { item = layers.get(item.parent); depth += 1; }
  return depth;
}

function selectTool(tool) {
  if (disposingExtensionOptions || activatingExtensionTool) return false;
  const extension = toolExtensions.find((item) => item.id === tool);
  if (extension) {
    if (!applyingPreferences) pendingExtensionTool = wasm ? null : tool;
    if (currentTool === tool) {
      let selectionError;
      let selectionFailed = false;
      activatingExtensionTool = true;
      try { extension.select(); } catch (error) { selectionError = error; selectionFailed = true; }
      finally { activatingExtensionTool = false; }
      if (!toolExtensions.includes(extension)) {
        selectTool('stroke');
        if (selectionFailed) status(`无法选择扩展工具：${extensionErrorMessage(selectionError)}`, true);
        return false;
      }
      if (selectionFailed) {
        status(`无法选择扩展工具：${extensionErrorMessage(selectionError)}`, true);
        return false;
      }
      return true;
    }
    const changed = currentTool !== tool;
    const previousExtension = toolExtensions.find((item) => item.id === currentTool);
    const previousMountedOptions = mountedExtensionOptions;
    let activationError;
    let activated = false;
    activatingExtensionTool = true;
    try {
      const content = extensionOptionsContent(extension);
      if (toolExtensions.includes(extension)) {
        extension.select();
        if (toolExtensions.includes(extension)) {
          activated = toolExtensions.includes(extension) && attachExtensionOptions(extension, content) && toolExtensions.includes(extension);
        }
      }
    } catch (error) { activationError = { error }; }
    finally { activatingExtensionTool = false; }
    if (!activated) {
      if (previousExtension && (!toolExtensions.includes(previousExtension) || (previousMountedOptions && mountedExtensionOptions !== previousMountedOptions))) selectTool('stroke');
      if (activationError) status(`无法选择扩展工具：${extensionErrorMessage(activationError.error)}`, true);
      return false;
    }
    if (gesture) endGesture(null, true);
    currentTool = tool;
    for (const button of element('tools').querySelectorAll('[data-tool]')) {
      const selected = button.dataset.tool === tool;
      button.classList.toggle('active', selected);
      button.setAttribute('aria-pressed', String(selected));
    }
    element('tool-name').textContent = extension.label;
    for (const id of builtInOptionIds) element(id).hidden = true;
    overlay.style.cursor = extension.cursor ?? 'crosshair';
    status(extension.status ?? `${extension.label} · 拖动画布使用工具`);
    drawOverlay();
    savePreferences();
    if (changed) emitExtensionEvent('tool-change', { tool });
    return true;
  }
  if (!applyingPreferences) pendingExtensionTool = null;
  const changed = currentTool !== tool;
  if (changed && gesture) endGesture(null, true);
  clearExtensionOptions();
  if (tool !== currentTool && tool !== 'gradient') gradientHandles = null;
  currentTool = tool;
  for (const button of element('tools').querySelectorAll('[data-tool]')) {
    const selected = button.dataset.tool === tool;
    button.classList.toggle('active', selected);
    button.setAttribute('aria-pressed', String(selected));
  }
  for (const id of builtInOptionIds) element(id).hidden = builtInOptionVisibility(id, tool);
  element('tool-name').textContent = tools.find(([value]) => value === tool)?.[1] ?? tool;
  overlay.style.cursor = tool === 'hand' ? 'grab' : tool === 'text' ? 'text' : 'crosshair';
  status(tool === 'clone_stamp' ? 'Alt+点击设置图章采样源' : tool === 'dodge' ? '明暗 · 左键绘制高光，右键绘制暗部（触屏或手写笔可 Alt+左键压暗）' : tool === 'perspective' ? '拖动角点进行四点透视变形 · 释放应用' : tool === 'grid_warp' ? `拖动 ${gridSubdivision}×${gridSubdivision} 网格控制点变形 · 释放应用` : tool === 'liquify' ? '液化 · 拖动画布推挤像素，可切换收缩/膨胀/旋转/平滑' : `${element('tool-name').textContent} · 拖动画布使用工具`);
  drawOverlay();
  savePreferences();
  if (changed) emitExtensionEvent('tool-change', { tool });
  return true;
}

const builtInOptionIds = ['sample-layer-label', 'clone-aligned-label', 'strength-label', 'tone-range-label', 'liquify-mode-label', 'gradient-type-label', 'gradient-repeat-label', 'gradient-stops-label', 'gradient-dither-label', 'gradient-transparency-label', 'gradient-reverse-label', 'grid-controls'];
function builtInOptionVisibility(id, tool) {
  if (id === 'sample-layer-label' || id === 'clone-aligned-label') return tool !== 'clone_stamp';
  if (id === 'strength-label') return !['dodge', 'liquify'].includes(tool);
  if (id === 'tone-range-label') return tool !== 'dodge';
  if (id === 'liquify-mode-label') return tool !== 'liquify';
  if (id.startsWith('gradient-')) return tool !== 'gradient';
  return tool !== 'grid_warp';
}

function selectionHandles({ left, top, right, bottom }) {
  const centerX = (left + right) / 2, centerY = (top + bottom) / 2;
  const corners = [[left, top, right, bottom], [right, top, left, bottom], [left, bottom, right, top], [right, bottom, left, top]];
  return [
    ...corners.map(([horizontal, vertical, anchor_horizontal, anchor_vertical]) => ({ horizontal, vertical, grip: { corner: { horizontal, vertical, anchor_horizontal, anchor_vertical } } })),
    ...[[left, centerY, 'left'], [right, centerY, 'right'], [centerX, top, 'top'], [centerX, bottom, 'bottom']].map(([horizontal, vertical, side]) => ({ horizontal, vertical, grip: { edge: { side, position: horizontal } } })),
    { horizontal: centerX, vertical: top - 24 / zoom, grip: { rotation: { horizontal: centerX, vertical: top - 24 / zoom } } },
  ];
}

function rectangleCorners({ left, top, right, bottom }) {
  return [[left, top], [right, top], [right, bottom], [left, bottom]];
}

function liveMoveCorners(bounds) {
  const initial = rectangleCorners(bounds);
  if (!gesture || !gesture.points?.length) return initial;
  const end = gesture.points.at(-1);
  const start = gesture.points[0];
  if (!transformCorner) {
    const horizontal = Math.round(end.horizontal - start.horizontal);
    const vertical = Math.round(end.vertical - start.vertical);
    return initial.map(([x, y]) => [x + horizontal, y + vertical]);
  }
  const width = bounds.right - bounds.left;
  const height = bounds.bottom - bounds.top;
  const center = { horizontal: bounds.left + width / 2, vertical: bounds.top + height / 2 };
  let scaleX = 1;
  let scaleY = 1;
  let angle = 0;
  let horizontal = 0;
  let vertical = 0;
  if (transformCorner.rotation) {
    angle = (Math.atan2(end.vertical - center.vertical, end.horizontal - center.horizontal) -
      Math.atan2(transformCorner.rotation.vertical - center.vertical, transformCorner.rotation.horizontal - center.horizontal)) * 180 / Math.PI;
  } else if (transformCorner.corner) {
    const grip = transformCorner.corner;
    const spanX = grip.horizontal - grip.anchor_horizontal;
    const spanY = grip.vertical - grip.anchor_vertical;
    scaleX = Math.min(1000, Math.max(0.01, Math.abs(spanX) < 0.001 ? 1 : (end.horizontal - grip.anchor_horizontal) / spanX));
    scaleY = Math.min(1000, Math.max(0.01, Math.abs(spanY) < 0.001 ? 1 : (end.vertical - grip.anchor_vertical) / spanY));
    const centerHorizontal = grip.anchor_horizontal + spanX / 2;
    const centerVertical = grip.anchor_vertical + spanY / 2;
    horizontal = (grip.anchor_horizontal - centerHorizontal) * (1 - scaleX);
    vertical = (grip.anchor_vertical - centerVertical) * (1 - scaleY);
  } else if (transformCorner.edge) {
    const edge = transformCorner.edge;
    if (edge.side === 'left' || edge.side === 'right') {
      const anchor = edge.side === 'left' ? bounds.right : bounds.left;
      scaleX = Math.min(1000, Math.max(0.01, Math.abs(end.horizontal - anchor) / width));
      horizontal = (anchor - (anchor + (edge.side === 'left' ? -width / 2 : width / 2))) * (1 - scaleX);
    } else {
      const anchor = edge.side === 'top' ? bounds.bottom : bounds.top;
      scaleY = Math.min(1000, Math.max(0.01, Math.abs(end.vertical - anchor) / height));
      vertical = (anchor - (anchor + (edge.side === 'top' ? -height / 2 : height / 2))) * (1 - scaleY);
    }
  }
  const radians = angle * Math.PI / 180;
  const cosine = Math.cos(radians);
  const sine = Math.sin(radians);
  const translatedCenter = { horizontal: center.horizontal + horizontal, vertical: center.vertical + vertical };
  return initial.map(([x, y]) => {
    const localX = (x - center.horizontal) * scaleX;
    const localY = (y - center.vertical) * scaleY;
    return [translatedCenter.horizontal + localX * cosine - localY * sine, translatedCenter.vertical + localX * sine + localY * cosine];
  });
}

function liveMoveHandles(bounds, corners) {
  const width = bounds.right - bounds.left;
  const height = bounds.bottom - bounds.top;
  const topLeft = corners[0];
  const horizontalBasis = [corners[1][0] - topLeft[0], corners[1][1] - topLeft[1]];
  const verticalBasis = [corners[3][0] - topLeft[0], corners[3][1] - topLeft[1]];
  return selectionHandles(bounds).map(({ horizontal, vertical }) => {
    const horizontalRatio = width ? (horizontal - bounds.left) / width : 0;
    const verticalRatio = height ? (vertical - bounds.top) / height : 0;
    return {
      horizontal: topLeft[0] + horizontalBasis[0] * horizontalRatio + verticalBasis[0] * verticalRatio,
      vertical: topLeft[1] + horizontalBasis[1] * horizontalRatio + verticalBasis[1] * verticalRatio,
    };
  });
}

function defaultGridPoints() {
  return Array.from({ length: (gridSubdivision + 1) ** 2 }, (_, index) => ({ horizontal: state.width * (index % (gridSubdivision + 1)) / gridSubdivision, vertical: state.height * Math.floor(index / (gridSubdivision + 1)) / gridSubdivision }));
}

function livePerspectiveCorners(bounds) {
  const corners = (gesture?.perspectiveCorners || rectangleCorners(bounds)).map((corner) => [...corner]);
  const end = gesture?.points?.at(-1);
  if (gesture?.perspectiveHandle != null && end) corners[gesture.perspectiveHandle] = [end.horizontal, end.vertical];
  return corners;
}

function liveGridPoints() {
  const points = (gesture?.gridPoints || defaultGridPoints()).map((item) => ({ ...item }));
  const end = gesture?.points?.at(-1);
  if (gesture?.gridHandle != null && end) points[gesture.gridHandle] = { horizontal: end.horizontal, vertical: end.vertical };
  return points;
}

function point(event) {
  const bounds = overlay.getBoundingClientRect();
  return { horizontal: (event.clientX - bounds.left) / zoom, vertical: (event.clientY - bounds.top) / zoom };
}

function brushSettings() {
  return { color: element('color').value, secondary: element('secondary').value, diameter: +element('diameter').value, hardness: +element('hardness').value / 100,
    opacity: Math.round(+element('brush-opacity').value * 2.55), filled: element('filled').checked, tolerance: +element('tolerance').value, contiguous: element('contiguous').checked,
    sample_merged: element('sample-layer').value === 'merged', sample_layer_id: element('sample-layer').value.startsWith('layer:') ? +element('sample-layer').value.slice(6) : null, strength: +element('strength').value / 100, tone_range: element('tone-range').value, liquify_mode: element('liquify-mode').value, gradient_kind: element('gradient-type').value };
}

function parseGradientStops() {
  const source = element('gradient-stops').value.trim();
  if (!source) return [];
  const parsed = source.split(/\s+/).map((entry) => {
    const separator = entry.indexOf(':');
    if (separator < 1) return null;
    const position = Number(entry.slice(0, separator));
    const hex = entry.slice(separator + 1);
    if (!Number.isFinite(position) || position < 0 || position > 1 || !/^#[\da-f]{6}(?:[\da-f]{2})?$/i.test(hex)) return null;
    const channel = (offset) => Number.parseInt(hex.slice(offset, offset + 2), 16);
    return { position, color: { red: channel(1), green: channel(3), blue: channel(5), alpha: hex.length === 9 ? channel(7) : 255 } };
  });
  if (parsed.some((stop) => stop === null)) return [];
  const stops = parsed.sort((left, right) => left.position - right.position);
  if (stops.length < 2 || stops[0].position !== 0 || stops.at(-1).position !== 1) return [];
  if (stops.some((stop, index) => index > 0 && stop.position === stops[index - 1].position)) return [];
  return stops;
}

function gestureCommand() {
  const start = gesture.points[0];
  const end = gesture.points.at(-1);
  const operation = { ...gesture.settings, op: gesture.operation || gesture.tool, points: gesture.points, combine: gesture.combine, pressure: 1 };
  if (gesture.tool === 'gradient') Object.assign(operation, {
    horizontal: Math.round(start.horizontal), vertical: Math.round(start.vertical), right: Math.round(end.horizontal), bottom: Math.round(end.vertical),
    gradient_kind: gesture.gradientOptions?.gradient_kind ?? gesture.settings.gradient_kind,
    gradient_repeat: gesture.gradientOptions?.gradient_repeat ?? element('gradient-repeat').value,
    gradient_stops: gesture.gradientOptions?.gradient_stops ?? parseGradientStops(),
    gradient_dither: gesture.gradientOptions?.gradient_dither ?? element('gradient-dither').checked,
    gradient_transparency: gesture.gradientOptions?.gradient_transparency ?? element('gradient-transparency').checked,
    gradient_reverse: gesture.gradientOptions?.gradient_reverse ?? element('gradient-reverse').checked,
  });
  else if (gesture.tool === 'move_pixels' || gesture.tool === 'move_selection') {
    Object.assign(operation, { horizontal: Math.round(end.horizontal - start.horizontal), vertical: Math.round(end.vertical - start.vertical) });
    if (transformCorner && gesture.bounds) {
      Object.assign(operation, { grip: transformCorner, drag: end });
    }
  }
  else if (gesture.tool === 'perspective') {
    operation.perspective_corners = livePerspectiveCorners(gesture.bounds || { left: 0, top: 0, right: state.width, bottom: state.height })
      .map(([horizontal, vertical]) => ({ horizontal, vertical }));
  } else if (gesture.tool === 'grid_warp') Object.assign(operation, { grid_points: liveGridPoints(), grid_columns: gesture.gridColumns, grid_rows: gesture.gridRows });
  else if (gesture.tool === 'clone_stamp') Object.assign(operation, cloneOffset);
  else if (gesture.tool === 'heal') Object.assign(operation, { horizontal: Math.round(cloneSource.horizontal - start.horizontal), vertical: Math.round(cloneSource.vertical - start.vertical) });
  else Object.assign(operation, { horizontal: Math.floor(Math.min(start.horizontal, end.horizontal)), vertical: Math.floor(Math.min(start.vertical, end.vertical)), right: Math.ceil(Math.max(start.horizontal, end.horizontal)) + 1, bottom: Math.ceil(Math.max(start.vertical, end.vertical)) + 1 });
  if (gesture.tool === 'line') operation.points = [start, end];
  return operation;
}

function queuePreview() {
  if (frame) return;
  frame = requestAnimationFrame(() => {
    frame = 0;
    if (!gesture || gesture.pan) return;
    if (!gesture.tool.startsWith('select_')) preview(gestureCommand());
    drawOverlay();
  });
}

overlay.addEventListener('pointerdown', (event) => {
  if (event.button === 1) {
    event.preventDefault();
    if (!wasm || gesture) return;
    if (spaceDown) spacePanStarted = true;
    overlay.setPointerCapture(event.pointerId);
    gesture = { pan: true, pointer: event.pointerId, pointerType: event.pointerType, button: event.button, x: event.clientX, y: event.clientY, left: viewport.scrollLeft, top: viewport.scrollTop };
    overlay.style.cursor = 'grabbing';
    return;
  }
  const tonalDirection = currentTool === 'dodge' && (event.button === 0 || event.button === 2 || event.button === 5);
  if (!wasm || (event.button !== 0 && !tonalDirection) || gesture) return;
  if (tonalDirection) event.preventDefault();
  const tonalBurn = tonalDirection && (event.button === 2 || event.button === 5 || (event.button === 0 && event.altKey));
  const start = point(event);
  if (spaceDown || currentTool === 'hand') {
    if (spaceDown) spacePanStarted = true;
    overlay.setPointerCapture(event.pointerId);
    gesture = { pan: true, pointer: event.pointerId, pointerType: event.pointerType, button: event.button, x: event.clientX, y: event.clientY, left: viewport.scrollLeft, top: viewport.scrollTop };
    overlay.style.cursor = 'grabbing';
    return;
  }
  if (['move_pixels', 'move_selection'].includes(currentTool) && state.bounds) {
    const reach = 6 / zoom;
    transformCorner = selectionHandles(state.bounds).find(({ horizontal, vertical }) => Math.abs(start.horizontal - horizontal) <= reach && Math.abs(start.vertical - vertical) <= reach)?.grip || null;
  } else transformCorner = null;
  let perspectiveHandle = null;
  let gridHandle = null;
  let gridPoints = defaultGridPoints();
  let gradientHandle = null;
  if (currentTool === 'gradient' && gradientHandles) {
    const reach = 8 / zoom;
    const handles = [gradientHandles.start, gradientHandles.end];
    const hit = handles.findIndex(({ horizontal, vertical }) => Math.hypot(start.horizontal - horizontal, start.vertical - vertical) <= reach);
    if (hit >= 0) gradientHandle = hit === 0 ? 'start' : 'end';
  }
  const transformBounds = state.bounds || { left: 0, top: 0, right: state.width, bottom: state.height };
  if (currentTool === 'perspective') {
    const reach = 7 / zoom;
    perspectiveHandle = rectangleCorners(transformBounds).findIndex(([horizontal, vertical]) => Math.abs(start.horizontal - horizontal) <= reach && Math.abs(start.vertical - vertical) <= reach);
    if (perspectiveHandle < 0) perspectiveHandle = null;
    if (perspectiveHandle == null) { status('拖动透视框的角点进行变形'); return; }
  }
  if (currentTool === 'grid_warp') {
    const reach = 9 / zoom;
    gridHandle = gridPoints.findIndex(({ horizontal, vertical }) => Math.abs(start.horizontal - horizontal) <= reach && Math.abs(start.vertical - vertical) <= reach);
    if (gridHandle < 0) { status('拖动网格控制点进行变形'); return; }
  }
  if (currentTool === 'picker') {
    const horizontal = Math.floor(start.horizontal);
    const vertical = Math.floor(start.vertical);
    const offset = (vertical * state.width + horizontal) * 4;
    if (horizontal < 0 || vertical < 0 || horizontal >= state.width || vertical >= state.height) return;
    const pixels = committedImage.data;
    element('color').value = `#${Array.from(pixels.subarray(offset, offset + 3), (value) => value.toString(16).padStart(2, '0')).join('')}`;
    element('brush-opacity').value = Math.round(pixels[offset + 3] / 255 * 100);
    status(`取色 ${element('color').value} · Alpha ${pixels[offset + 3]}`);
    return;
  }
  if (currentTool === 'text') { openText(start, true); return; }
  if (currentTool === 'clone_stamp' || currentTool === 'heal') {
    if (event.altKey) { cloneSource = start; cloneOffset = null; drawOverlay(); status('采样源已设置 · 拖动绘画'); return; }
    if (!cloneSource) { status('先 Alt+点击设置采样源', true); return; }
    if (element('clone-aligned').checked) cloneOffset ||= { horizontal: Math.round(cloneSource.horizontal - start.horizontal), vertical: Math.round(cloneSource.vertical - start.vertical) };
    else cloneOffset = { horizontal: Math.round(cloneSource.horizontal - start.horizontal), vertical: Math.round(cloneSource.vertical - start.vertical) };
  }
  if (currentTool === 'flood' || currentTool === 'select_wand') {
    command({ op: currentTool, ...brushSettings(), horizontal: Math.floor(start.horizontal), vertical: Math.floor(start.vertical), combine: element('combine').value });
    return;
  }
  overlay.setPointerCapture(event.pointerId);
  start.pressure = event.pointerType === 'pen' ? event.pressure : 1;
  const points = gradientHandle ? [gradientHandles.start, gradientHandles.end].map((item) => ({ ...item })) : [start];
  if (gradientHandle === 'start') points[0] = start;
  if (gradientHandle === 'end') points[1] = start;
  const gradientOptions = gradientHandle ? gradientHandles.options : null;
  const settings = brushSettings();
  if (gradientOptions) Object.assign(settings, { color: gradientOptions.color, secondary: gradientOptions.secondary, gradient_kind: gradientOptions.gradient_kind });
  const overlayPath = brushPathTools.has(currentTool) || currentTool === 'select_lasso' ? new Path2D() : null;
  overlayPath?.moveTo(start.horizontal, start.vertical);
  gesture = { pointer: event.pointerId, pointerType: event.pointerType, button: event.button, tool: currentTool, operation: tonalBurn ? 'burn' : currentTool, points, overlayPath, settings, gradientHandle, gradientOptions, bounds: state.bounds, perspectiveHandle, perspectiveCorners: rectangleCorners(transformBounds), gridHandle, gridPoints, gridColumns: gridSubdivision, gridRows: gridSubdivision, combine: event.shiftKey && event.altKey ? 'intersect' : event.altKey && !tonalDirection ? 'subtract' : event.shiftKey ? 'add' : element('combine').value, previewSession: ++previewSession, previewPointCount: 0 };
  queuePreview();
});

overlay.addEventListener('pointermove', (event) => {
  if (!state) return;
  const position = point(event);
  element('position').textContent = `X ${Math.floor(position.horizontal)}　Y ${Math.floor(position.vertical)}`;
  if (!gesture) {
    hoverPosition = position;
    queueOverlayDraw();
    return;
  }
  if (gesture.pointer !== event.pointerId) return;
  if (gesture.pan) { viewport.scrollLeft = gesture.left - (event.clientX - gesture.x); viewport.scrollTop = gesture.top - (event.clientY - gesture.y); return; }
  const events = event.getCoalescedEvents?.() || [event];
  let changed = false;
  for (const sample of events.length ? events : [event]) {
    const next = point(sample);
    next.pressure = sample.pointerType === 'pen' ? sample.pressure : 1;
    const previous = gesture.points.at(-1);
    if (gesture.gradientHandle) {
      const handle = gesture.points[gesture.gradientHandle === 'start' ? 0 : 1];
      if (next.horizontal === handle.horizontal && next.vertical === handle.vertical) continue;
    } else if (Math.hypot(next.horizontal - previous.horizontal, next.vertical - previous.vertical) < 0.5) continue;
    changed = true;
    if (gesture.gradientHandle === 'start') gesture.points[0] = next;
    else if (gesture.gradientHandle === 'end') gesture.points[1] = next;
    else if (gesture.overlayPath) {
      gesture.points.push(next);
      gesture.overlayPath.lineTo(next.horizontal, next.vertical);
    }
    else gesture.points = [gesture.points[0], next];
  }
  if (changed) queuePreview();
});
overlay.addEventListener('pointerleave', () => { hoverPosition = null; queueOverlayDraw(); });

function endGesture(event, cancel = false) {
  if (!gesture || (event && event.pointerId !== gesture.pointer)) return;
  const initiatingButtonMask = pointerButtonMask(gesture.button);
  if (event?.type === 'pointerup' && event.button !== gesture.button && (event.buttons & initiatingButtonMask)) return;
  if (event?.type === 'lostpointercapture' && (event.buttons & initiatingButtonMask)) {
    overlay.setPointerCapture(gesture.pointer);
    return;
  }
  if (frame) { cancelAnimationFrame(frame); frame = 0; }
  const operation = gesture.pan ? null : gestureCommand();
  const completedGesture = gesture;
  if (overlay.hasPointerCapture(gesture.pointer)) overlay.releasePointerCapture(gesture.pointer);
  gesture = null;
  invalidatePreview();
  transformCorner = null;
  const extension = toolExtensions.find((item) => item.id === currentTool);
  overlay.style.cursor = extension ? (extension.cursor ?? 'crosshair') : currentTool === 'hand' ? 'grab' : currentTool === 'text' ? 'text' : 'crosshair';
  if (operation && !cancel) {
    const previousGradientHandles = gradientHandles;
    if (completedGesture.tool === 'gradient') gradientHandles = {
      start: { horizontal: operation.horizontal, vertical: operation.vertical },
      end: { horizontal: operation.right, vertical: operation.bottom },
      options: { color: operation.color, secondary: operation.secondary, gradient_kind: operation.gradient_kind, gradient_repeat: operation.gradient_repeat, gradient_stops: operation.gradient_stops, gradient_dither: operation.gradient_dither, gradient_transparency: operation.gradient_transparency, gradient_reverse: operation.gradient_reverse },
    };
    const committed = command(operation);
    if (!committed) {
      if (completedGesture.tool === 'gradient') gradientHandles = previousGradientHandles;
      drawOverlay();
    }
  }
  else {
    if (!completedGesture.pan || displayedPreviewRegion) restoreImage();
    drawOverlay();
  }
}

function pointerButtonMask(button) {
  if (button === 0) return 1;
  if (button === 1) return 4;
  if (button === 2) return 2;
  return 1 << button;
}

overlay.addEventListener('pointerup', (event) => endGesture(event));
window.addEventListener('mouseup', (event) => {
  if (!gesture || gesture.pointerType !== 'mouse' || event.button !== gesture.button) return;
  endGesture({ pointerId: gesture.pointer, type: 'pointerup', button: event.button, buttons: event.buttons });
});
overlay.addEventListener('pointercancel', (event) => endGesture(event, true));
overlay.addEventListener('lostpointercapture', (event) => endGesture(event, true));
overlay.addEventListener('auxclick', (event) => { if (event.button === 1) event.preventDefault(); });
overlay.addEventListener('contextmenu', (event) => { if (currentTool === 'dodge') event.preventDefault(); });

function openSize(operation) {
  sizeOperation = operation;
  element('size-title').textContent = operation === 'new' ? '新建图像' : '调整图像尺寸';
  element('new-width').value = state.width;
  element('new-height').value = state.height;
  element('filter-label').hidden = operation === 'new';
  element('size-error').textContent = '';
  element('new-dialog').showModal();
}

function openText(position, create) {
  const text = state.layers[state.active].text;
  textIsNew = create;
  element('text-content').value = create ? '' : text.content;
  element('text-size').value = create ? 28 : text.size;
  element('text-font').value = create ? 'sans_serif' : text.font_family;
  element('text-bold').checked = !create && text.bold;
  element('text-italic').checked = !create && text.italic;
  element('text-alignment').value = create ? 'left' : text.alignment;
  element('text-x').value = create ? Math.round(position.horizontal) : text.horizontal;
  element('text-y').value = create ? Math.round(position.vertical) : text.vertical;
  if (!create) element('color').value = `#${[text.color.red, text.color.green, text.color.blue].map((value) => value.toString(16).padStart(2, '0')).join('')}`;
  element('text-dialog').showModal();
  element('text-content').focus();
}

function textRgba(operation) {
  const buffer = document.createElement('canvas');
  buffer.width = state.width; buffer.height = state.height;
  const brush = buffer.getContext('2d');
  const family = { sans_serif: 'sans-serif', serif: 'serif', monospace: 'monospace' }[operation.font_family];
  brush.font = `${operation.italic ? 'italic ' : ''}${operation.bold ? 'bold ' : ''}${operation.size}px ${family}`;
  brush.textBaseline = 'top';
  brush.textAlign = operation.alignment;
  brush.fillStyle = operation.color;
  operation.content.split('\n').forEach((line, index) => brush.fillText(line, operation.horizontal, operation.vertical + index * operation.size * 1.25));
  return brush.getImageData(0, 0, buffer.width, buffer.height).data;
}

function effectCommand() {
  if (!element('curve-editor').hidden) return curveEditor.command();
  return { op: 'effect', effect: element('effect-kind').value, amount: +element('effect-amount').value, radius: +element('effect-radius').value, seed: +element('effect-seed').value };
}

function effectsPreview() {
  clearTimeout(previewTimer);
  const operation = effectCommand();
  if (!operation || element('effects-dialog').querySelector('button[value="ok"]').disabled) {
    restoreImage();
    if (histogramBins) paintHistogram(element('adjustment-histogram'), histogramBins);
    return;
  }
  previewTimer = setTimeout(() => {
    if (!element('effects-dialog').open) return;
    preview(operation);
  }, 120);
}

function download(bytes, name, type = 'application/octet-stream') {
  const url = URL.createObjectURL(new Blob([bytes], { type }));
  const anchor = document.createElement('a'); anchor.href = url; anchor.download = name; anchor.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function save() {
  try {
    check(wasm.pz_encode(0));
    download(resultBytes(), `${documentName}.pzdoc`);
    dirty = false; documents[activeDocument].dirty = false; element('filename').textContent = `${documentName}.pzdoc`;
    renderTabs();
    scheduleSessionSave();
    status('工程已下载 · 图层、文字和选区已保存（不含撤销历史）');
  } catch (error) { status(error.message, true); }
}

function markEdited() {
  const item = documents[activeDocument];
  item.project = null;
  item.dirty = true;
  if (!dirty) {
    dirty = true;
    renderTabs();
  }
}

function recoverySnapshot(item) {
  if (!item.project) {
    check(wasm.pz_snapshot(item.slot));
    item.project = resultBytes();
  }
  return { name: item.name, dirty: item.dirty, project: item.project };
}

function openSessionDatabase() {
  if (!('indexedDB' in window)) return Promise.resolve(null);
  return new Promise((resolve) => {
    const request = indexedDB.open('paint-z-session', 1);
    request.onupgradeneeded = () => request.result.createObjectStore('sessions');
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => resolve(null);
    request.onblocked = () => resolve(null);
  });
}

function readSession() {
  if (!sessionDatabase) return Promise.resolve(null);
  return new Promise((resolve) => {
    const request = sessionDatabase.transaction('sessions', 'readonly').objectStore('sessions').get('latest');
    request.onsuccess = () => resolve(request.result ?? null);
    request.onerror = () => resolve(null);
  });
}

function writeSession(session) {
  if (!sessionDatabase) return Promise.resolve();
  return new Promise((resolve) => {
    const transaction = sessionDatabase.transaction('sessions', 'readwrite');
    transaction.objectStore('sessions').put(session, 'latest');
    transaction.oncomplete = resolve;
    transaction.onerror = resolve;
    transaction.onabort = resolve;
  });
}

async function persistSession() {
  if (!wasm || !sessionDatabase) return;
  const revision = ++sessionRevision;
  try {
    const sessionDocuments = documents.map(recoverySnapshot);
    const session = { version: 1, savedAt: Date.now(), activeDocument, documents: sessionDocuments };
    await writeSession(session);
    if (revision !== sessionRevision) scheduleSessionSave();
  } catch { /* Recovery is best-effort and must never interrupt editing. */ }
}

function scheduleSessionSave() {
  if (!sessionDatabase) return;
  clearTimeout(sessionSaveTimer);
  sessionSaveTimer = setTimeout(persistSession, 350);
}

async function restoreSession() {
  const session = await readSession();
  if (!session || session.version !== 1 || !Array.isArray(session.documents) || !session.documents.length || session.documents.length > wasm.pz_document_limit()) return false;
  if (!Number.isInteger(session.activeDocument) || session.activeDocument < 0 || session.activeDocument >= session.documents.length) return false;
  if (session.documents.some((item) => typeof item?.name !== 'string' || !(item.project instanceof Uint8Array || item.project instanceof ArrayBuffer) || !item.project.byteLength)) return false;
  const restored = session.documents.map((item, slot) => ({ name: item.name, slot, live: false, dirty: Boolean(item.dirty), project: item.project instanceof Uint8Array ? item.project : new Uint8Array(item.project) }));
  const active = restored[session.activeDocument];
  try { selectSession(active); } catch { return false; }
  documents = restored;
  activeDocument = session.activeDocument;
  documentName = active.name;
  dirty = active.dirty;
  return true;
}

function selectSession(item) {
  withInput(item.live ? null : item.project, (pointer, length) => check(wasm.pz_select(item.slot, pointer, length)));
  item.live = true;
  histogramDirty = true;
}

function showDocument(index) {
  endGesture(null, true);
  clearTimeout(previewTimer);
  invalidatePreview();
  histogramDirty = true;
  activeDocument = index;
  documentName = documents[index].name;
  dirty = documents[index].dirty;
  if (element('sample-layer').value.startsWith('layer:')) element('sample-layer').value = '';
  clearHistoryCache();
  cloneSource = cloneOffset = null;
  gradientHandles = null;
  refresh();
  renderTabs();
  scheduleSessionSave();
  emitExtensionEvent('document-change', { index, name: documentName });
}

function renderTabs() {
  const tabs = element('tabs');
  tabs.replaceChildren();
  documents.forEach((item, index) => {
    const container = document.createElement('div');
    container.className = 'tab-item';
    const tab = document.createElement('button');
    tab.setAttribute('role', 'tab');
    tab.setAttribute('aria-selected', index === activeDocument);
    tab.tabIndex = index === activeDocument ? 0 : -1;
    tab.className = index === activeDocument ? 'active' : '';
    const title = document.createElement('span');
    title.className = 'tab-title';
    title.textContent = `${(index === activeDocument ? dirty : item.dirty) ? '● ' : ''}${index === activeDocument ? documentName : item.name}`;
    tab.append(title);
    tab.onclick = () => {
      switchDocument(index);
      element('tabs').querySelector('[role="tab"][aria-selected="true"]')?.focus();
    };
    tab.onkeydown = (event) => {
      const count = documents.length;
      const targetIndex = event.key === 'ArrowRight' ? (index + 1) % count
        : event.key === 'ArrowLeft' ? (index + count - 1) % count
          : event.key === 'Home' ? 0
            : event.key === 'End' ? count - 1 : -1;
      if (targetIndex < 0) return;
      event.preventDefault();
      switchDocument(targetIndex);
      element('tabs').querySelector('[role="tab"][aria-selected="true"]')?.focus();
    };
    const close = document.createElement('button');
    close.className = 'tab-close';
    close.title = '关闭文档';
    close.setAttribute('aria-label', `关闭 ${item.name}`);
    close.textContent = '×';
    close.onclick = (event) => {
      event.stopPropagation();
      closeDocument(index);
      element('tabs').querySelector('[role="tab"][aria-selected="true"]')?.focus();
    };
    container.append(tab, close);
    tabs.append(container);
  });
}

function switchDocument(index) {
  if (index === activeDocument || !documents[index]) return;
  try {
    selectSession(documents[index]);
    showDocument(index);
  } catch (error) { status(error.message, true); }
}

function closeDocument(index) {
  const item = documents[index];
  const unsaved = index === activeDocument ? dirty : item.dirty;
  if (unsaved && !confirm(`「${index === activeDocument ? documentName : item.name}」尚未保存，仍要关闭吗？`)) return;
  try {
    if (documents.length === 1) {
      send({ op: 'new', width: state.width, height: state.height });
      documents[0] = { name: '未命名', dirty: false, slot: item.slot, live: true };
      return showDocument(0);
    }
    const closingActive = index === activeDocument;
    if (closingActive) selectSession(documents[index + 1] ?? documents[index - 1]);
    check(wasm.pz_close(item.slot));
    documents.splice(index, 1);
    if (closingActive) return showDocument(Math.min(index, documents.length - 1));
    if (index < activeDocument) activeDocument -= 1;
    renderTabs();
    scheduleSessionSave();
  } catch (error) { status(error.message, true); }
}

function addDocument(name, initialize) {
  if (documents.length >= wasm.pz_document_limit()) throw new Error(documentMessages.full);
  let slot = 0;
  while (documents.some((item) => item.slot === slot)) slot++;
  const item = { name, slot, dirty: false, live: false };
  selectSession(item);
  try { initialize(); } catch (error) {
    selectSession(documents[activeDocument]);
    check(wasm.pz_close(slot));
    throw error;
  }
  documents.push(item);
  showDocument(documents.length - 1);
}

function newDocument(width, height) {
  try { addDocument('未命名', () => send({ op: 'new', width, height })); }
  catch (error) { status(error.message, true); }
}

function updateExportOptions() {
  const format = element('export-format').value;
  const grouped = format === 'pdn' && state.layers.some(layer => layer.group);
  const consent = element('rasterize-groups');
  element('export-groups').hidden = !grouped;
  consent.checked = false;
  consent.required = grouped;
  element('export-note').textContent = grouped
    ? 'PDN 副本会合并组内可见内容，子层无法单独编辑。要保留组结构，请选 PSD 或 OpenRaster。'
    : ['ora', 'pdn', 'psd'].includes(format)
      ? '保留图层、名称和透明度。文字转为像素，选区与锁定状态不保留。不支持的混合模式会阻止导出。'
      : '导出可见图层的合成图像。使用“保存工程”保留可编辑图层。';
}

function exportImage() {
  const format = element('export-format').value;
  const name = element('export-name').value.replace(/[<>:"/\\|?*]/g, '_') || 'painting';
  try {
    const rasterize = format === 'pdn' && element('rasterize-groups').checked;
    check(wasm.pz_encode({ png: 1, bmp: 2, tga: 3, ppm: 4, ora: 5, jpeg: 6, gif: 7, webp: 8, pdn: rasterize ? 11 : 9, psd: 10, dds: 12, tiff: 13 }[format]));
    const type = { ora: 'image/openraster', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', dds: 'image/vnd-ms.dds', tiff: 'image/tiff' }[format];
    download(resultBytes(), `${name}.${format === 'jpeg' ? 'jpg' : format}`, type);
    const layered = { ora: 'OpenRaster', pdn: 'PDN', psd: 'PSD' }[format];
    status(layered ? `已导出 ${layered} 图层${rasterize ? '，每个顶层组已合并为一层' : '，文字转为像素'}` : `已导出 ${format.toUpperCase()} 合成图像`);
  } catch (error) {
    status(/^Unsupported(Pdn|Psd)BlendMode$/.test(error.message) ? '此格式不支持当前混合模式，请改用保存工程。' : error.message, true);
  }
}

async function openFile(file) {
  if (!file) return;
  const target = importAsLayer ? documents[activeDocument] : null;
  try {
    if (!file.size) throw new Error(documentMessages.empty);
    if (file.size > 256 * 1024 * 1024) throw new Error('文件超过 256 MB 限制');
    if (target) {
      if (/\.(pzdoc|pdn|psd|ora|dds|tiff|tif|ppm|tga)$/i.test(file.name)) {
        const bytes = new Uint8Array(await file.arrayBuffer());
        if (target !== documents[activeDocument]) throw new Error(documentMessages.changed);
        const previousCount = state.layers.length;
        withInput(bytes, (pointer, length) => check(wasm.pz_import_layers(pointer, length)));
        histogramDirty = true;
        markEdited();
        refresh();
        scheduleSessionSave();
        status(`已从 ${file.name} 导入 ${state.layers.length - previousCount} 个图层，可一次撤销`);
        return;
      }
      const { image, pixels } = await browserImage(file);
      if (target !== documents[activeDocument]) throw new Error(documentMessages.changed);
      if (!command({ ...image, as_layer: true }, pixels)) return;
    } else await openImage(file);
    status(`已${target ? '导入图层' : '打开'} ${file.name}`);
  } catch (error) { status(error.message, true); }
}

async function openImage(file) {
  const name = file.name.replace(/\.[^.]+$/, '');
  if (/\.(pzdoc|pdn|psd|ora|png|bmp|tga|ppm|jpg|jpeg|gif|webp|dds|tiff|tif)$/i.test(file.name)) {
    const bytes = new Uint8Array(await file.arrayBuffer());
    try {
      return addDocument(name, () => withInput(bytes, (pointer, length) => check(wasm.pz_open(pointer, length))));
    } catch (error) {
      const fallback = /\.(png|bmp)$/i.test(file.name) || ['UnsupportedWebpLossy', 'UnsupportedWebpAnimation'].includes(error.message);
      if (!fallback) throw error;
    }
  }
  const { image, pixels } = await browserImage(file);
  addDocument(name, () => send(image, pixels));
}

async function browserImage(file) {
  if (/\.(tga|ppm|pzdoc|psd|ora)$/i.test(file.name)) throw new Error('导入图层暂不支持此格式；请打开文件或使用 CLI 转换为 PNG');
  const bitmap = await createImageBitmap(file);
  try {
    if (bitmap.width > 32768 || bitmap.height > 32768 || bitmap.width * bitmap.height > 64 * 1024 * 1024) throw new Error('图像尺寸过大');
    const buffer = document.createElement('canvas'); buffer.width = bitmap.width; buffer.height = bitmap.height;
    const brush = buffer.getContext('2d'); brush.drawImage(bitmap, 0, 0);
    const image = { op: 'image', width: bitmap.width, height: bitmap.height, as_layer: false, name: file.name };
    return { image, pixels: brush.getImageData(0, 0, bitmap.width, bitmap.height).data };
  } finally { bitmap.close(); }
}

function setZoom(value) {
  zoom = Math.min(16, Math.max(0.125, value));
  overlayStaticKey = null;
  const select = element('zoom');
  const custom = [...select.options].filter((option) => option.dataset.custom === 'true');
  const matchingPreset = [...select.options].some((option) => option.dataset.custom !== 'true' && +option.value === zoom);
  if (matchingPreset) {
    for (const option of custom) option.remove();
  } else if (custom.length !== 1 || +custom[0].value !== zoom) {
    for (const option of custom) option.remove();
    const added = new Option(`${Math.round(zoom * 100)}%`, zoom);
    added.dataset.custom = 'true';
    select.add(added);
  }
  select.value = zoom;
  layoutCanvas(); drawOverlay();
  savePreferences();
}

const preferenceKey = 'paint-z.preferences';
const preferenceFields = ['color', 'secondary', 'diameter', 'hardness', 'brush-opacity', 'tolerance', 'filled', 'contiguous', 'clone-aligned', 'strength', 'tone-range', 'liquify-mode', 'gradient-type', 'gradient-repeat', 'gradient-stops', 'gradient-dither', 'gradient-transparency', 'gradient-reverse', 'combine'];
element('gradient-stops').addEventListener('change', () => {
  element('gradient-stops').setAttribute('aria-invalid', String(element('gradient-stops').value.trim() !== '' && parseGradientStops().length === 0));
});

function readPreferences() {
  try {
    const stored = JSON.parse(localStorage.getItem(preferenceKey));
    return stored && typeof stored === 'object' ? stored : {};
  } catch { return {}; }
}

function savePreferences() {
  if (!wasm) return;
  const fields = {};
  for (const id of preferenceFields) {
    const input = element(id);
    fields[id] = input.type === 'checkbox' ? input.checked : input.value;
  }
  try {
    localStorage.setItem(preferenceKey, JSON.stringify({ fields, tool: pendingExtensionTool ?? currentTool, zoom, grid: element('grid').checked, gridSubdivision, inspectorCollapsed: element('inspector-toggle').checked }));
  } catch { /* Storage can be disabled or full; painting must keep working. */ }
}

function applyPreferences() {
  const stored = readPreferences();
  for (const [id, value] of Object.entries(stored.fields ?? {})) {
    const input = element(id);
    if (!input) continue;
    if (input.type === 'checkbox') input.checked = Boolean(value);
    else if (value != null) input.value = String(value);
  }
  element('grid').checked = Boolean(stored.grid);
  element('inspector-toggle').checked = Boolean(stored.inspectorCollapsed);
  if (Number.isInteger(stored.gridSubdivision)) {
    gridSubdivision = Math.max(2, Math.min(8, stored.gridSubdivision));
    element('grid-subdivision-value').textContent = `${gridSubdivision} × ${gridSubdivision}`;
  }
  const earlyExtensionTool = toolExtensions.find((extension) => extension.id === pendingExtensionTool);
  const preferredTool = earlyExtensionTool?.id ?? stored.tool;
  const tool = tools.find(([value]) => value === preferredTool);
  pendingExtensionTool = toolExtensions.some((extension) => extension.id === preferredTool) ? preferredTool : (tool ? null : preferredTool);
  if (Number.isFinite(stored.zoom)) setZoom(stored.zoom);
  applyingPreferences = true;
  try {
    const selected = selectTool(tool ? tool[0] : 'stroke');
    if (tool && currentTool === tool[0]) pendingExtensionTool = null;
    return selected !== false;
  }
  finally { applyingPreferences = false; }
}

function addToolButton(parent, [tool, name, shortcut, icon], tonal = false) {
  const button = document.createElement('button');
  button.dataset.tool = tool;
  const shortcutKeys = advertisedShortcutTokens(tool, shortcut);
  const shortcutLabel = shortcutKeys.join(' ');
  button.title = `${name}${shortcutLabel ? ` (${shortcutLabel})` : ''}`;
  button.setAttribute('aria-label', name);
  if (shortcutKeys.length) button.setAttribute('aria-keyshortcuts', shortcutKeys.join(' '));
  if (tonal) {
    const symbol = document.createElement('span');
    symbol.className = 'tool-symbol';
    symbol.setAttribute('aria-hidden', 'true');
    symbol.textContent = icon;
    const label = document.createElement('span');
    label.className = 'tool-label';
    label.textContent = name;
    button.append(symbol, label);
  } else button.textContent = icon;
  button.onclick = () => selectTool(tool);
  try { parent.append(button); }
  catch (error) {
    button.remove();
    throw error;
  }
}

const toolsElement = element('tools');
const tonalTools = document.createElement('section');
tonalTools.className = 'tonal-tools';
tonalTools.setAttribute('aria-label', '明暗工具');
const tonalHeading = document.createElement('h2');
tonalHeading.textContent = '明暗';
tonalTools.append(tonalHeading);
for (const entry of tools.filter(([tool]) => tool === 'dodge')) addToolButton(tonalTools, entry, true);
for (const entry of tools) {
  if (entry[0] === 'dodge') continue;
  if (entry[0] === 'move_pixels') toolsElement.append(tonalTools);
  addToolButton(toolsElement, entry);
  if (entry[0] === 'grid_warp') {
    const controls = document.createElement('section');
    controls.id = 'grid-controls';
    controls.className = 'grid-warp-controls';
    controls.hidden = true;
    const heading = document.createElement('h2');
    heading.textContent = '网格细分';
    const description = document.createElement('p');
    description.textContent = '增加控制点，让局部变形更精细';
    const actions = document.createElement('div');
    actions.className = 'action-grid';
    const reduce = document.createElement('button');
    reduce.textContent = '− 减少';
    reduce.onclick = () => setGridSubdivision(gridSubdivision - 1);
    const increase = document.createElement('button');
    increase.textContent = '+ 细分';
    increase.onclick = () => setGridSubdivision(gridSubdivision + 1);
    const value = document.createElement('output');
    value.id = 'grid-subdivision-value';
    value.textContent = `${gridSubdivision} × ${gridSubdivision}`;
    actions.append(reduce, increase);
    controls.append(heading, description, actions, value);
    toolsElement.append(controls);
  }
}
function setGridSubdivision(value) {
  gridSubdivision = Math.max(2, Math.min(8, value));
  element('grid-subdivision-value').textContent = `${gridSubdivision} × ${gridSubdivision}`;
  savePreferences();
  if (currentTool === 'grid_warp') selectTool(currentTool);
}
for (const [value, name] of Object.entries(blendNames)) element('layer-blend').add(new Option(name, value));
for (const [value, name] of Object.entries(effectNames)) element('effect-kind').add(new Option(name, value));
for (const button of document.querySelectorAll('[data-action]')) button.onclick = () => command({ op: button.dataset.action });
for (const button of document.querySelectorAll('[data-select]')) button.onclick = () => command({ op: `select_${button.dataset.select}`, radius: 2 });
element('new').onclick = () => openSize('new');
element('resize').onclick = () => openSize('resize');
element('size-confirm').addEventListener('click', () => {
  if (!element('size-form').reportValidity()) return;
  const width = +element('new-width').value;
  const height = +element('new-height').value;
  if (width * height <= wasm.pz_max_pixels()) {
    element('new-dialog').close('ok');
    return;
  }
  element('size-error').textContent = `画布最多 ${wasm.pz_max_pixels().toLocaleString('en-US')} 像素，请减小宽度或高度。`;
  element('new-width').focus();
});
element('new-dialog').addEventListener('close', () => {
  if (element('new-dialog').returnValue !== 'ok') return;
  const width = +element('new-width').value;
  const height = +element('new-height').value;
  if (sizeOperation === 'new') { newDocument(width, height); return; }
  if (width === state.width && height === state.height) return;
  command({ op: 'resize', width, height, filter: element('filter').value });
});
element('open').onclick = () => { importAsLayer = false; element('file-input').click(); };
element('import').onclick = () => { importAsLayer = true; element('file-input').click(); };
element('file-input').onchange = async () => { await openFile(element('file-input').files[0]); element('file-input').value = ''; };
element('save').onclick = save;
element('export-format').onchange = updateExportOptions;
element('export').onclick = () => {
  updateExportOptions();
  element('export-name').value = documentName;
  const dialog = element('export-dialog');
  dialog.returnValue = '';
  dialog.showModal();
};
element('export-dialog').addEventListener('close', () => { if (element('export-dialog').returnValue === 'ok') exportImage(); });
element('undo').onclick = () => command({ op: 'undo' });
element('redo').onclick = () => command({ op: 'redo' });
element('help').onclick = () => element('help-dialog').showModal();
element('crop').onclick = () => command({ op: 'crop_selection' });
element('transform-selection').onclick = () => {
  if (!state.selection) { status('先建立选区', true); return; }
  element('transform-scale-x').value = 100;
  element('transform-scale-y').value = 100;
  element('transform-angle').value = 0;
  element('transform-mask-only').checked = false;
  element('transform-dialog').showModal();
};
element('transform-dialog').addEventListener('close', () => {
  if (element('transform-dialog').returnValue !== 'ok') return;
  command({
    op: element('transform-mask-only').checked ? 'move_selection' : 'move_pixels',
    scale_x: +element('transform-scale-x').value / 100, scale_y: +element('transform-scale-y').value / 100,
    angle: +element('transform-angle').value, filter: element('transform-filter').value,
  });
});
element('layer-up').onclick = () => command({ op: 'move_layer', destination: Math.min(state.layers.length - 1, state.active + 1) });
element('layer-down').onclick = () => command({ op: 'move_layer', destination: Math.max(0, state.active - 1) });
element('layer-name').onchange = () => command({ op: 'layer', name: element('layer-name').value });
element('layer-blend').onchange = () => command({ op: 'layer', mode: element('layer-blend').value });
element('layer-opacity').oninput = () => { element('layer-opacity-value').value = `${Math.round(+element('layer-opacity').value / 255 * 100)}%`; };
element('layer-opacity').onchange = () => command({ op: 'layer', opacity: +element('layer-opacity').value });
element('layer-lock').onchange = () => command({ op: 'layer', locked: element('layer-lock').checked });
element('layer-clipping').onchange = () => command({ op: 'layer', clipping: element('layer-clipping').checked });
element('edit-text').onclick = () => openText(null, false);
element('text-dialog').addEventListener('close', () => {
  if (element('text-dialog').returnValue !== 'ok') return;
  const operation = { op: 'text', as_layer: textIsNew, name: '文字', content: element('text-content').value, size: +element('text-size').value, font_family: element('text-font').value, bold: element('text-bold').checked, italic: element('text-italic').checked, alignment: element('text-alignment').value, horizontal: +element('text-x').value, vertical: +element('text-y').value, color: element('color').value };
  command(operation, textRgba(operation));
});
let freshAdjustment = true;
function showEffectSettings() {
  const adjustment = ['curves', 'levels'].includes(element('effect-kind').value);
  element('curve-editor').hidden = !adjustment;
  element('effect-settings').hidden = adjustment;
  for (const input of element('effect-settings').querySelectorAll('input')) input.disabled = adjustment;
  element('levels-settings').disabled = element('levels-settings').hidden = !adjustment;
  element('curve-points').disabled = !adjustment;
  element('effects-dialog').querySelector('button[value="ok"]').disabled = false;
  if (adjustment) {
    curveEditor.sync(freshAdjustment);
    freshAdjustment = false;
  } else effectsPreview();
}
element('effects').onclick = () => {
  invalidatePreview();
  element('effects-dialog').returnValue = '';
  element('effects-dialog').showModal();
  freshAdjustment = true;
  showEffectSettings();
};
element('effect-kind').onchange = () => {
  const defaults = { gamma: 1, levels: 0, posterize: 6, threshold: 128, saturation: 1, brightness: 20, contrast: 0.25, noise: 20, vignette: 0.5, sharpen: 0.3, hue: 45 };
  element('effect-amount').value = defaults[element('effect-kind').value] ?? 0;
  showEffectSettings();
};
for (const id of ['effect-amount', 'effect-radius', 'effect-seed']) element(id).oninput = effectsPreview;
element('levels-settings').oninput = () => { curveEditor.draw(); effectsPreview(); };
element('layer-offset-x').onchange = () => command({ op: 'layer', offset_x: +element('layer-offset-x').value });
element('layer-offset-y').onchange = () => command({ op: 'layer', offset_y: +element('layer-offset-y').value });
element('histogram-channel').onchange = drawHistogram;
element('color-profile').onchange = () => command({ op: 'color_profile', profile: element('color-profile').value });
element('convert-profile').onclick = () => command({ op: 'color_profile', profile: element('color-profile').value, convert: true });
element('assign-profile').onclick = () => element('icc-input').click();
element('icc-input').onchange = async () => {
  const file = element('icc-input').files[0];
  if (file) command({ op: 'color_profile' }, new Uint8Array(await file.arrayBuffer()), 'ICC 配置已指定');
  element('icc-input').value = '';
};
element('layer-nest').onclick = () => {
  const group = [...state.layers.slice(0, state.active)].reverse().find((layer) => layer.group);
  if (!group) return status('请在当前层下方先建立图层组', true);
  command({ op: 'layer', index: state.active, parent: group.id });
};
element('layer-unnest').onclick = () => command({ op: 'layer', index: state.active, ungroup: true });
element('effects-dialog').addEventListener('close', () => {
  clearTimeout(previewTimer); invalidatePreview(); restoreImage();
  if (element('effects-dialog').returnValue === 'ok') {
    const operation = effectCommand();
    if (operation) command(operation);
  }
});
element('swap').onclick = () => { const previous = element('color').value; element('color').value = element('secondary').value; element('secondary').value = previous; savePreferences(); };
element('zoom').onchange = () => setZoom(+element('zoom').value);
element('zoom-in').onclick = () => setZoom(zoom * 1.25);
element('zoom-out').onclick = () => setZoom(zoom / 1.25);
for (const id of preferenceFields) {
  element(id).addEventListener('input', savePreferences);
  element(id).addEventListener('change', savePreferences);
}
element('diameter').addEventListener('input', queueOverlayDraw);
const brushPresetKey = 'paint-z.brush-presets';
function brushPresets() {
  try { return JSON.parse(localStorage.getItem(brushPresetKey)) ?? []; } catch { return []; }
}
function renderBrushPresets(selected = element('brush-preset').value) {
  const select = element('brush-preset');
  select.replaceChildren(new Option('自定义', ''));
  for (const preset of brushPresets()) select.append(new Option(preset.name, preset.name));
  select.value = brushPresets().some((preset) => preset.name === selected) ? selected : '';
  element('brush-preset-delete').disabled = select.value === '';
}
element('brush-preset').onchange = () => {
  const preset = brushPresets().find((item) => item.name === element('brush-preset').value);
  element('brush-preset-delete').disabled = !preset;
  if (!preset) return;
  element('diameter').value = preset.diameter;
  element('hardness').value = preset.hardness;
  element('brush-opacity').value = preset.opacity;
  element('brush-preset-name').value = preset.name;
  queueOverlayDraw();
  status(`已载入笔刷预设「${preset.name}」`);
  savePreferences();
};
element('brush-preset-save').onclick = () => {
  const name = element('brush-preset-name').value.trim();
  if (!name) { status('先输入预设名称', true); return; }
  const presets = brushPresets().filter((item) => item.name !== name);
  presets.push({ name, diameter: +element('diameter').value, hardness: +element('hardness').value, opacity: +element('brush-opacity').value });
  localStorage.setItem(brushPresetKey, JSON.stringify(presets));
  renderBrushPresets(name);
  element('brush-preset-delete').disabled = false;
  status(`已保存笔刷预设「${name}」`);
};
element('brush-preset-delete').onclick = () => {
  const name = element('brush-preset').value;
  if (!name) return;
  localStorage.setItem(brushPresetKey, JSON.stringify(brushPresets().filter((item) => item.name !== name)));
  element('brush-preset-name').value = '';
  renderBrushPresets('');
  status(`已删除笔刷预设「${name}」`);
};
renderBrushPresets();
element('grid').onchange = () => { overlayStaticKey = null; drawOverlay(); savePreferences(); };
element('inspector-toggle').addEventListener('change', savePreferences);
element('fit').onclick = () => setZoom(Math.min((viewport.clientWidth - 120) / state.width, (viewport.clientHeight - 120) / state.height, 1));
viewport.addEventListener('wheel', (event) => {
  if (!event.ctrlKey || !state || !event.deltaY) return;
  event.preventDefault();
  const anchor = point(event);
  const previousZoom = zoom;
  setZoom(zoom * (event.deltaY < 0 ? 1.25 : 0.8));
  if (zoom === previousZoom || anchor.horizontal < 0 || anchor.vertical < 0 || anchor.horizontal >= state.width || anchor.vertical >= state.height) return;
  const bounds = overlay.getBoundingClientRect();
  viewport.scrollLeft += bounds.left + anchor.horizontal * zoom - event.clientX;
  viewport.scrollTop += bounds.top + anchor.vertical * zoom - event.clientY;
}, { passive: false });
viewport.addEventListener('dragover', (event) => event.preventDefault());
viewport.addEventListener('drop', (event) => { event.preventDefault(); importAsLayer = event.shiftKey; openFile(event.dataTransfer.files[0]); });
window.addEventListener('beforeunload', (event) => { if (dirty || documents.some((item) => item.dirty)) { event.preventDefault(); event.returnValue = ''; } });
document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') persistSession(); });
window.addEventListener('blur', () => { spaceDown = false; spacePanStarted = false; endGesture(null, true); emitExtensionEvent('blur'); });
window.addEventListener('keydown', (event) => {
  if (!wasm || ['INPUT', 'TEXTAREA', 'SELECT'].includes(event.target.tagName) || document.querySelector('dialog[open]')) return;
  if (event.target.isContentEditable || event.target.closest?.('[tabindex]')) return;
  if (event.key === 'Escape') { endGesture(null, true); return; }
  if (event.code === 'Space') {
    spaceDown = true;
    if (gesture?.pan) spacePanStarted = true;
    if (spacePanStarted || !event.target.matches?.('button, a, summary, [role="button"]')) event.preventDefault();
    return;
  }
  const key = event.key.toLowerCase();
  if (event.ctrlKey || event.metaKey) {
    const actions = { z: () => command({ op: event.shiftKey ? 'redo' : 'undo' }), y: () => command({ op: 'redo' }), a: () => command({ op: 'select_all' }), d: () => command({ op: 'select_none' }), i: () => command({ op: 'select_invert' }), c: () => command({ op: 'copy' }), x: () => command({ op: 'cut' }), v: () => command({ op: 'paste' }), s: save, o: () => element('open').click(), n: () => openSize('new') };
    if (actions[key]) { event.preventDefault(); actions[key](); }
    return;
  }
  if (key === 'delete' || key === 'backspace') { event.preventDefault(); command({ op: 'clear' }); }
  else if (key === 'x') element('swap').click();
  else if (key === '[' || key === ']') { element('diameter').value = Math.min(1024, Math.max(1, +element('diameter').value + (key === '[' ? -1 : 1))); queueOverlayDraw(); savePreferences(); }
  else if (key === '+' || key === '=') setZoom(zoom * 1.25);
  else if (key === '-') setZoom(zoom / 1.25);
  else if (key === '0') element('fit').click();
  else if (toolShortcutKeys.has(key)) selectTool(toolShortcutKeys.get(key));
});
window.addEventListener('keyup', (event) => {
  if (event.code !== 'Space') return;
  if (spacePanStarted) event.preventDefault();
  spaceDown = false;
  spacePanStarted = false;
}, true);

try {
  const response = await fetch('paint-z.wasm');
  if (!response.ok) throw new Error(`无法加载 paint-z.wasm (${response.status})；先运行 zig build web`);
  const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
  wasm = instance.exports;
  curveEditor = createCurveEditor({ element, wasm, resultBytes, check, withInput, onInput: effectsPreview, histogram: () => histogramBins });
  sessionDatabase = await openSessionDatabase();
  const recovered = await restoreSession();
  Object.assign(window.paintZ, { command, getState: () => structuredClone(state), getTool: () => currentTool });
  refresh(); renderTabs();
  const preferencesApplied = applyPreferences();
  if (recovered && preferencesApplied) status('已恢复上次编辑会话');
  else scheduleSessionSave();
} catch (error) { status(`${error.message} · 请通过 HTTP 打开，而不是双击 HTML`, true); }
