const maximumPoints = 32;
const edge = 18;

export function createCurveEditor({ element, wasm, decoder, resultBytes, check, onInput }) {
  const graph = element('curve-graph');
  const context = graph.getContext('2d');
  const output = element('curve-position');
  const error = element('curve-error');
  let points = [{ input: 0, output: 0 }, { input: 128, output: 128 }, { input: 255, output: 255 }];
  let dragging = null;
  let selected = 1;

  const toCanvas = ({ input, output }) => ({
    x: edge + input / 255 * (graph.width - edge * 2),
    y: graph.height - edge - output / 255 * (graph.height - edge * 2),
  });
  const clampByte = (value) => Math.max(0, Math.min(255, Math.round(value)));
  const format = () => points.map(({ input, output }) => `${input}:${output}`).join(' ');

  function table() {
    const bytes = new Uint8Array(points.flatMap(({ input, output }) => [input, output]));
    const pointer = wasm.pz_alloc(bytes.length);
    if (!pointer) throw new Error('无法分配内存');
    try {
      new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
      if (!wasm.pz_curve_table(pointer, bytes.length)) return null;
      return new Uint8Array(resultBytes());
    } finally {
      wasm.pz_free(pointer, bytes.length);
    }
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

    const lookup = table();
    if (lookup) {
      context.strokeStyle = '#e6e2d8';
      context.lineWidth = 1.5;
      context.beginPath();
      lookup.forEach((value, index) => {
        const point = toCanvas({ input: index, output: value });
        if (index === 0) context.moveTo(point.x, point.y); else context.lineTo(point.x, point.y);
      });
      context.stroke();
    }
    error.textContent = lookup ? '' : '控制点必须从 0 到 255 递增';
    element('curve-points').setAttribute('aria-invalid', lookup ? 'false' : 'true');

    for (const [index, point] of points.entries()) {
      const { x, y } = toCanvas(point);
      context.beginPath();
      context.arc(x, y, index === dragging ? 6 : 4.5, 0, Math.PI * 2);
      context.fillStyle = index === 0 || index === points.length - 1 ? '#8f959b' : '#d23e36';
      context.fill();
      context.strokeStyle = '#16191c';
      context.lineWidth = 1.5;
      context.stroke();
    }
  }

  function publish(text = format()) {
    element('curve-points').value = text;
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

  function commit() {
    points.sort((left, right) => left.input - right.input);
    if (points[0].input !== 0) points[0].input = 0;
    if (points.at(-1).input !== 255) points.at(-1).input = 255;
    publish();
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
    points = [{ input: 0, output: 0 }, { input: 128, output: 128 }, { input: 255, output: 255 }];
    publish();
  }

  graph.addEventListener('pointerdown', (event) => {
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
    commit();
  });
  graph.addEventListener('pointercancel', () => {
    dragging = null;
    commit();
  });
  graph.addEventListener('contextmenu', (event) => event.preventDefault());
  graph.addEventListener('keydown', (event) => {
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
      event.preventDefault();
      selected = (selected + (event.shiftKey ? points.length - 1 : 1)) % points.length;
      position(points[selected]);
      draw();
    }
  });

  element('curve-points').addEventListener('change', () => {
    const parsed = element('curve-points').value.trim().split(/\s+/).map((pair) => {
      const [input, output] = pair.split(':').map(Number);
      return { input, output };
    });
    if (parsed.length < 2 || parsed.length > maximumPoints || parsed.some(({ input, output }) => !Number.isInteger(input) || !Number.isInteger(output) || input < 0 || input > 255 || output < 0 || output > 255)) {
      element('curve-error').textContent = '控制点须为 2 至 32 个 0..255 的整数对';
      element('curve-points').setAttribute('aria-invalid', 'true');
      return;
    }
    points = parsed;
    selected = Math.min(selected, points.length - 1);
    commit();
  });
  element('curve-points').addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      element('curve-points').dispatchEvent(new Event('change'));
    }
  });
  element('curve-reset').addEventListener('click', reset);

  return {
    sync(text) {
      const parsed = text?.trim().split(/\s+/).map((pair) => {
        const [input, output] = pair.split(':').map(Number);
        return { input, output };
      });
      if (parsed?.length >= 2) points = parsed;
      selected = Math.min(selected, points.length - 1);
      draw();
    },
    draw,
  };
}
