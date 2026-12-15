const maximumPoints = 32;
const edge = 18;

const presets = {
  linear: '0:0 128:128 255:255',
  lighten: '0:0 128:176 255:255',
  darken: '0:0 128:80 255:255',
  contrast: '0:0 64:42 192:213 255:255',
  negative: '0:255 255:0',
};
const customPresetKey = 'paint-z.curve-presets';

function customPresets() {
  try {
    const stored = JSON.parse(localStorage.getItem(customPresetKey));
    return Array.isArray(stored) ? stored.filter((item) => typeof item?.name === 'string' && parsePoints(item.points ?? '')) : [];
  } catch { return []; }
}

function parsePoints(text) {
  const pairs = text.trim().split(/\s+/);
  if (pairs.length < 2 || pairs.length > maximumPoints || pairs.some((pair) => !/^\d{1,3}:\d{1,3}$/.test(pair))) return null;
  const parsed = pairs.map((pair) => {
    const [input, output] = pair.split(':').map(Number);
    return { input, output };
  });
  if (parsed[0].input !== 0 || parsed.at(-1).input !== 255 || parsed.some(({ input, output }, index) =>
    output > 255 || (index > 0 && input <= parsed[index - 1].input))) return null;
  return parsed;
}

export function createCurveEditor({ element, wasm, resultBytes, check, withInput, onInput, histogram }) {
  const graph = element('curve-graph');
  const context = graph.getContext('2d');
  const output = element('curve-position');
  const error = element('curve-error');
  const channels = ['rgb', 'red', 'green', 'blue'];
  const colors = { rgb: '#e6e2d8', red: '#ff5c56', green: '#65d68a', blue: '#5e9cff' };
  const identity = () => parsePoints(presets.linear);
  const field = element('curve-points');
  const editable = () => element('effect-kind').value === 'curves';
  const levels = () => ({ black: +element('effect-black').value, white: +element('effect-white').value, gamma: +element('effect-gamma').value });
  const curves = Object.fromEntries(channels.map((channel) => [channel, identity()]));
  let activeChannel = 'rgb';
  let points = curves[activeChannel];
  let dragging = null;
  let selected = 1;

  function renderPresets() {
    const select = element('curve-preset');
    for (const option of [...select.options].filter((option) => option.dataset.custom === 'true')) option.remove();
    for (const preset of customPresets()) {
      const option = new Option(preset.name, `custom:${preset.name}`);
      option.dataset.custom = 'true';
      select.append(option);
    }
    const matching = Object.keys(presets).find((key) => presets[key] === field.value);
    const custom = customPresets().find((preset) => preset.points === field.value);
    select.value = matching ?? (custom ? `custom:${custom.name}` : 'custom');
    element('curve-preset-delete').disabled = !select.value.startsWith('custom:');
  }

  function presetPoints(value) {
    if (!value.startsWith('custom:')) return parsePoints(presets[value]);
    return parsePoints(customPresets().find((preset) => preset.name === value.slice(7))?.points ?? '');
  }

  const toCanvas = ({ input, output }) => ({
    x: edge + input / 255 * (graph.width - edge * 2),
    y: graph.height - edge - output / 255 * (graph.height - edge * 2),
  });
  const clampByte = (value) => Math.max(0, Math.min(255, Math.round(value)));
  const format = () => points.map(({ input, output }) => `${input}:${output}`).join(' ');

  function table(curve) {
    const bytes = new Uint8Array(curve.flatMap(({ input, output }) => [input, output]));
    withInput(bytes, (pointer, length) => check(wasm.pz_curve_table(pointer, length)));
    return resultBytes();
  }

  function plot(lookup, color, thickness) {
    context.strokeStyle = color;
    context.lineWidth = thickness;
    context.beginPath();
    lookup.forEach((value, index) => {
      const point = toCanvas({ input: index, output: value });
      if (index === 0) context.moveTo(point.x, point.y); else context.lineTo(point.x, point.y);
    });
    context.stroke();
  }

  function draw() {
    const { width, height } = graph;
    const inner = width - edge * 2;
    context.fillStyle = '#16191c';
    context.fillRect(0, 0, width, height);
    context.strokeStyle = '#2c3136';
    context.lineWidth = 1;
    context.beginPath();
    for (let step = 1; step < 4; step++) {
      const offset = edge + inner * step / 4;
      context.moveTo(offset, edge); context.lineTo(offset, height - edge);
      context.moveTo(edge, offset); context.lineTo(width - edge, offset);
    }
    context.moveTo(edge, height - edge); context.lineTo(width - edge, edge);
    context.stroke();

    const bins = histogram?.();
    if (bins) {
      const maximum = Math.max(1, ...['red', 'green', 'blue'].flatMap((channel) => bins[channel]));
      for (const channel of ['red', 'green', 'blue']) {
        context.beginPath(); context.strokeStyle = colors[channel]; context.globalAlpha = 0.24; context.lineWidth = 1;
        bins[channel].forEach((count, index) => {
          const x = edge + index / 255 * inner;
          const y = height - edge - Math.log1p(count) / Math.log1p(maximum) * (height - edge * 2);
          if (index === 0) context.moveTo(x, y); else context.lineTo(x, y);
        });
        context.stroke();
      }
      context.globalAlpha = 1;
    }
    const { black, white, gamma } = levels();
    const invalidLevels = [...element('levels-settings').elements].some((input) => !input.validity.valid) || black >= white;
    error.textContent = invalidLevels ? '黑场须小于白场，伽马范围为 0.1 至 10' : field.validationMessage;
    element('effects-dialog').querySelector('button[value="ok"]').disabled = !!error.textContent;
    if (!invalidLevels) {
      check(wasm.pz_levels_table(black, white, gamma));
      if (editable()) context.setLineDash([7, 6]);
      plot(resultBytes(), editable() ? '#a8adb2' : colors.rgb, 2.5);
      context.setLineDash([]);
    }
    if (!editable()) return;
    const overlay = element('curve-channel-overlay').checked;
    for (const channel of channels) {
      if (channel !== activeChannel && (overlay || channel === 'rgb')) plot(table(curves[channel]), colors[channel], 2);
    }
    plot(table(points), colors[activeChannel], 3);

    for (const [index, point] of points.entries()) {
      const { x, y } = toCanvas(point);
      context.beginPath();
      context.arc(x, y, index === dragging ? 6 : 4.5, 0, Math.PI * 2);
      context.fillStyle = index === selected ? '#ffffff' : colors[activeChannel];
      context.fill();
      context.strokeStyle = '#16191c';
      context.lineWidth = 1.5;
      context.stroke();
    }
  }

  function publish() {
    curves[activeChannel] = points;
    field.value = format();
    field.setCustomValidity('');
    field.setAttribute('aria-invalid', 'false');
    renderPresets();
    selected = Math.min(selected, points.length - 1);
    position(points[selected]);
    draw();
    onInput();
  }

  function position(point) {
    output.textContent = point ? `${point.input} → ${point.output}` : '';
  }

  function locate(event) {
    const bounds = graph.getBoundingClientRect();
    const x = (event.clientX - bounds.left) * graph.width / bounds.width;
    const y = (event.clientY - bounds.top) * graph.height / bounds.height;
    return {
      input: clampByte((x - edge) / (graph.width - edge * 2) * 255),
      output: clampByte((graph.height - edge - y) / (graph.height - edge * 2) * 255),
    };
  }

  function move(index, target) {
    const point = points[index];
    point.output = clampByte(target.output);
    if (index > 0 && index < points.length - 1) {
      point.input = Math.max(points[index - 1].input + 1, Math.min(points[index + 1].input - 1, target.input));
    }
    selected = index;
    position(point);
    publish();
  }

  function reset() {
    selected = 1;
    points = identity();
    publish();
  }

  function resetAll() {
    for (const input of element('levels-settings').elements) input.value = input.defaultValue;
    for (const channel of channels) curves[channel] = identity();
    activeChannel = element('curve-channel').value = 'rgb';
    reset();
  }

  element('adjustment-reset').addEventListener('click', resetAll);
  element('curve-channel').addEventListener('change', (event) => {
    activeChannel = event.target.value;
    points = curves[activeChannel];
    publish();
  });
  element('curve-preset').addEventListener('change', (event) => {
    const parsed = presetPoints(event.target.value);
    if (!parsed) return;
    points = parsed;
    selected = 1;
    publish();
  });
  element('curve-channel-overlay').addEventListener('change', draw);
  element('curve-preset-save').addEventListener('click', () => {
    const name = element('curve-preset-name').value.trim();
    if (!name) { element('curve-preset-name').focus(); return; }
    const stored = customPresets().filter((preset) => preset.name !== name);
    stored.push({ name, points: format() });
    try { localStorage.setItem(customPresetKey, JSON.stringify(stored)); } catch { return; }
    element('curve-preset-name').value = '';
    renderPresets();
    element('curve-preset').value = `custom:${name}`;
    element('curve-preset-delete').disabled = false;
  });
  element('curve-preset-delete').addEventListener('click', () => {
    const value = element('curve-preset').value;
    if (!value.startsWith('custom:')) return;
    try { localStorage.setItem(customPresetKey, JSON.stringify(customPresets().filter((preset) => preset.name !== value.slice(7)))); } catch { return; }
    publish();
  });

  graph.addEventListener('pointerdown', (event) => {
    if (!editable() || dragging !== null) return;
    const target = locate(event);
    let index = points.findIndex((point) => {
      const { x, y } = toCanvas(point);
      const bounds = graph.getBoundingClientRect();
      return Math.hypot((event.clientX - bounds.left) * graph.width / bounds.width - x, (event.clientY - bounds.top) * graph.height / bounds.height - y) < 14;
    });
    if (event.button === 2) {
      if (index > 0 && index < points.length - 1) {
        points.splice(index, 1);
        selected = Math.min(index, points.length - 2);
        publish();
      }
      return;
    }
    if (event.button !== 0) return;
    if (index === -1) index = points.findIndex((point) => point.input === target.input);
    if (index === -1) {
      if (points.length >= maximumPoints) return;
      index = points.findIndex((point) => point.input > target.input);
      if (index <= 0) return;
      points.splice(index, 0, target);
    }
    selected = index;
    dragging = index;
    graph.setPointerCapture(event.pointerId);
    graph.focus();
    position(points[index]);
    publish();
  });
  graph.addEventListener('pointermove', (event) => {
    if (dragging === null) return;
    move(dragging, locate(event));
  });
  graph.addEventListener('pointerup', () => {
    if (dragging === null) return;
    dragging = null;
    draw();
  });
  graph.addEventListener('pointercancel', () => {
    dragging = null;
    draw();
  });
  graph.addEventListener('contextmenu', (event) => event.preventDefault());
  graph.addEventListener('keydown', (event) => {
    if (!editable() || dragging !== null) return;
    const step = event.shiftKey ? 10 : 1;
    if (event.key === 'Delete' || event.key === 'Backspace') {
      if (selected > 0 && selected < points.length - 1) {
        points.splice(selected, 1);
        selected = Math.min(selected, points.length - 2);
        publish();
      }
      event.preventDefault();
    } else if (['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].includes(event.key)) {
      const delta = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, step], ArrowDown: [0, -step] }[event.key];
      const point = points[selected];
      move(selected, { input: point.input + delta[0], output: point.output + delta[1] });
      event.preventDefault();
    } else if (event.key === 'Tab') {
      const next = selected + (event.shiftKey ? -1 : 1);
      if (next < 0 || next >= points.length) return;
      event.preventDefault();
      selected = next;
      position(points[selected]);
      draw();
    }
  });

  field.addEventListener('input', () => {
    const parsed = parsePoints(field.value);
    field.setCustomValidity(parsed ? '' : '请输入 2 至 32 对整数，输入从 0 严格递增至 255，输出为 0 至 255');
    field.setAttribute('aria-invalid', String(!parsed));
    if (parsed) {
      points = curves[activeChannel] = parsed;
      selected = Math.min(selected, points.length - 1);
      position(points[selected]);
    }
    renderPresets();
    draw();
    onInput();
  });
  field.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      if (field.validity.valid) publish();
    }
  });
  element('curve-reset').addEventListener('click', reset);

  renderPresets();
  return {
    sync(fresh) {
      dragging = null;
      const readOnly = !editable();
      field.disabled = readOnly;
      element('curve-controls').hidden = element('curve-editing').hidden = readOnly;
      graph.tabIndex = readOnly ? -1 : 0;
      graph.setAttribute('aria-readonly', String(readOnly));
      graph.setAttribute('aria-label', readOnly ? '输入直方图与色阶映射' : '输入直方图与曲线控制点');
      if (fresh) resetAll(); else publish();
    },
    command() {
      const options = levels();
      const stages = [];
      if (options.black !== 0 || options.white !== 255 || options.gamma !== 1) stages.push({ kind: 'levels', options });
      if (editable()) {
        for (const channel of channels) {
          const curve = curves[channel];
          if (curve.some(({ input, output }) => input !== output)) stages.push({ kind: 'curves', options: { channel, curve } });
        }
      }
      return stages.length ? { op: 'effect', stages } : null;
    },
    draw,
  };
}
