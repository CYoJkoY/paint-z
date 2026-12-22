import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { performance } from 'node:perf_hooks';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { histogram } from '../web/histogram.js';
import { deriveHistoryLayout } from '../web/history-layout.js';

const defaultWasmPath = fileURLToPath(new URL('../zig-out/web/paint-z.wasm', import.meta.url));
const wasmPath = process.env.PAINTZ_BENCHMARK_WASM || defaultWasmPath;
const wasmBytes = await readFile(wasmPath);
const wasmModule = await WebAssembly.compile(wasmBytes);
const instance = await WebAssembly.instantiate(wasmModule, {});
const wasm = instance.exports;
const decoder = new TextDecoder();
function result() {
  return new Uint8Array(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length()).slice();
}
function check(value) {
  if (!value) throw new Error(decoder.decode(result()));
}
function command(value) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const pointer = wasm.pz_alloc(bytes.length);
  if (!pointer) throw new Error('Wasm allocation failed');
  try {
    new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
    check(wasm.pz_apply(pointer, bytes.length, 0, 0));
  } finally {
    wasm.pz_free(pointer, bytes.length);
  }
}
function previewCommand(value) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const pointer = wasm.pz_alloc(bytes.length);
  if (!pointer) throw new Error('Wasm allocation failed');
  try {
    new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
    check(wasm.pz_preview(pointer, bytes.length, 0, 0));
  } finally {
    wasm.pz_free(pointer, bytes.length);
  }
}
function previewStrokePatchCommand(value) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const pointer = wasm.pz_alloc(bytes.length);
  if (!pointer) throw new Error('Wasm allocation failed');
  try {
    new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
    check(wasm.pz_preview_stroke_patch(pointer, bytes.length));
  } finally {
    wasm.pz_free(pointer, bytes.length);
  }
}
function appendStrokePreview(value, start) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const pointer = wasm.pz_alloc(bytes.length);
  if (!pointer) throw new Error('Wasm allocation failed');
  try {
    new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
    check(wasm.pz_preview_stroke_append(pointer, bytes.length, start));
  } finally {
    wasm.pz_free(pointer, bytes.length);
  }
}
function measure(name, run, iterations = 15, prepare) {
  for (let index = 0; index < 3; index += 1) {
    prepare?.();
    run();
  }
  const values = [];
  for (let index = 0; index < iterations; index += 1) {
    prepare?.();
    const start = performance.now();
    run();
    values.push(performance.now() - start);
  }
  report(name, values);
}
function report(name, values) {
  const iterations = values.length;
  values.sort((left, right) => left - right);
  const middle = Math.floor(iterations / 2);
  const median = iterations % 2 ? values[middle] : (values[middle - 1] + values[middle]) / 2;
  const p95 = values[Math.min(values.length - 1, Math.ceil(values.length * 0.95) - 1)];
  console.log(`${name}: median=${median.toFixed(4)}ms p95=${p95.toFixed(4)}ms n=${iterations}`);
}

async function measureFresh(name, side, operation, iterations, prepareExtra = () => {}) {
  const isolated = await WebAssembly.instantiate(wasmModule, {});
  const isolatedWasm = isolated.exports;
  const commandIsolated = (value) => {
    const bytes = new TextEncoder().encode(JSON.stringify(value));
    const pointer = isolatedWasm.pz_alloc(bytes.length);
    if (!pointer) throw new Error('Wasm allocation failed');
    try {
      new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
      if (!isolatedWasm.pz_apply(pointer, bytes.length, 0, 0)) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
    } finally {
      isolatedWasm.pz_free(pointer, bytes.length);
    }
  };
  const prepare = () => {
    commandIsolated({ op: 'new', width: side, height: side });
    commandIsolated({ op: 'rectangle', horizontal: 0, vertical: 0, right: side, bottom: side, filled: true, color: '#3677c8' });
    prepareExtra(commandIsolated);
  };
  prepare();
  const warmup = typeof operation === 'function' ? operation : (run) => run(operation);
  warmup(commandIsolated);
  prepare();

  const values = [];
  for (let index = 0; index < iterations; index += 1) {
    prepare();
    const start = performance.now();
    warmup(commandIsolated);
    values.push(performance.now() - start);
  }
  report(name, values);
}

async function benchmarkPointwiseModules(baselineModule, candidateModule, effect, amount) {
  const side = 512;
  const pixels = new Uint8Array(side * side * 4);
  for (let index = 0; index < pixels.length; index += 4) {
    const pixel = index >>> 2;
    pixels[index] = (Math.imul(pixel, 17) + 11) & 255;
    pixels[index + 1] = (Math.imul(pixel, 73) + 29) & 255;
    pixels[index + 2] = (Math.imul(pixel, 151) + 47) & 255;
    pixels[index + 3] = (Math.imul(pixel, 29) + 83) & 255;
  }
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value, rgba = new Uint8Array()) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      const rgbaPointer = rgba.length > 0 ? isolatedWasm.pz_alloc(rgba.length) : 0;
      if (rgba.length > 0 && !rgbaPointer) {
        isolatedWasm.pz_free(pointer, bytes.length);
        throw new Error('Wasm RGBA allocation failed');
      }
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (rgba.length > 0) new Uint8Array(isolatedWasm.memory.buffer, rgbaPointer, rgba.length).set(rgba);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, rgbaPointer, rgba.length)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
        if (rgba.length > 0) isolatedWasm.pz_free(rgbaPointer, rgba.length);
      }
    };
    const prepare = (withSelection = false) => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'image', width: side, height: side }, pixels);
      if (withSelection) {
        run({ op: 'select_rectangle', horizontal: 64, vertical: 64, right: 448, bottom: 448 });
        run({ op: 'select_feather', radius: 8 });
      }
    };
    const measure = () => {
      prepare();
      const start = performance.now();
      run({ op: 'effect', effect, amount });
      return performance.now() - start;
    };
    const renderEffect = (withSelection = false) => {
      prepare(withSelection);
      run({ op: 'effect', effect, amount });
      if (!isolatedWasm.pz_render()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    measure();
    measure();
    return { measure, renderEffect };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  assert.deepEqual(candidate.renderEffect(), baseline.renderEffect(), `${effect} output differs on varied RGBA input`);
  assert.deepEqual(candidate.renderEffect(true), baseline.renderEffect(true), `${effect} output differs with partial selection coverage`);
  const baselineSamples = [];
  const candidateSamples = [];
  let candidateWins = 0;
  for (let round = 0; round < 8; round += 1) {
    const order = round % 2 === 0
      ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
      : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
    const roundMedians = [];
    for (const [measure, samples] of order) {
      const values = Array.from({ length: 7 }, measure);
      const value = median(values);
      samples.push(value);
      roundMedians.push(value);
    }
    const candidateIndex = round % 2 === 0 ? 1 : 0;
    if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
  }
  process.stdout.write(`pointwise ${effect} baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`pointwise ${effect} candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`pointwise ${effect} candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
  return candidateWins;
}

async function benchmarkRetouchModules(baselineModule, candidateModule) {
  const side = 2048;
  const pixels = new Uint8Array(side * side * 4);
  for (let index = 0; index < pixels.length; index += 4) {
    const pixel = index >>> 2;
    pixels[index] = (Math.imul(pixel, 17) + 11) & 255;
    pixels[index + 1] = (Math.imul(pixel, 73) + 29) & 255;
    pixels[index + 2] = (Math.imul(pixel, 151) + 47) & 255;
    pixels[index + 3] = 255;
  }
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value, rgba = new Uint8Array()) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      const rgbaPointer = rgba.length ? isolatedWasm.pz_alloc(rgba.length) : 0;
      if (rgba.length && !rgbaPointer) {
        isolatedWasm.pz_free(pointer, bytes.length);
        throw new Error('Wasm RGBA allocation failed');
      }
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (rgba.length) new Uint8Array(isolatedWasm.memory.buffer, rgbaPointer, rgba.length).set(rgba);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, rgbaPointer, rgba.length)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
        if (rgba.length) isolatedWasm.pz_free(rgbaPointer, rgba.length);
      }
    };
    const brush = {
      points: Array.from({ length: 160 }, (_, index) => ({ horizontal: 384 + index * 0.7, vertical: 512 + Math.sin(index / 11) * 72 })),
      horizontal: 8,
      vertical: 0,
      diameter: 12,
    };
    const prepare = () => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'image', width: side, height: side }, pixels);
    };
    const output = (op) => {
      prepare();
      run({ ...brush, op });
      if (!isolatedWasm.pz_render()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    const measure = (op) => {
      prepare();
      const start = performance.now();
      run({ ...brush, op });
      return performance.now() - start;
    };
    return { output, measure };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  for (const op of ['heal', 'smudge']) {
    assert.deepEqual(candidate.output(op), baseline.output(op), `${op} rendered pixels differ`);
    const baselineSamples = [];
    const candidateSamples = [];
    let candidateWins = 0;
    for (let round = 0; round < 8; round += 1) {
      const order = round % 2 === 0
        ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
        : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
      const values = [];
      for (const [measure, samples] of order) {
        const value = median(Array.from({ length: 5 }, () => measure(op)));
        samples.push(value);
        values.push(value);
      }
      const candidateIndex = round % 2 === 0 ? 1 : 0;
      if (values[candidateIndex] < values[1 - candidateIndex]) candidateWins += 1;
    }
    process.stdout.write(`retouch ${op} baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
    process.stdout.write(`retouch ${op} candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
    process.stdout.write(`retouch ${op} candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
    if (candidateWins < 7) process.exitCode = 1;
  }
}

async function benchmarkPixelateModules(baselineModule, candidateModule) {
  const side = 512;
  const pixels = new Uint8Array(side * side * 4);
  for (let index = 0; index < pixels.length; index += 4) {
    const pixel = index >>> 2;
    pixels[index] = (Math.imul(pixel, 17) + 11) & 255;
    pixels[index + 1] = (Math.imul(pixel, 73) + 29) & 255;
    pixels[index + 2] = (Math.imul(pixel, 151) + 47) & 255;
    pixels[index + 3] = (Math.imul(pixel, 29) + 83) & 255;
  }
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value, rgba = new Uint8Array()) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      const rgbaPointer = rgba.length > 0 ? isolatedWasm.pz_alloc(rgba.length) : 0;
      if (rgba.length > 0 && !rgbaPointer) {
        isolatedWasm.pz_free(pointer, bytes.length);
        throw new Error('Wasm RGBA allocation failed');
      }
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (rgba.length > 0) new Uint8Array(isolatedWasm.memory.buffer, rgbaPointer, rgba.length).set(rgba);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, rgbaPointer, rgba.length)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
        if (rgba.length > 0) isolatedWasm.pz_free(rgbaPointer, rgba.length);
      }
    };
    const prepare = (withSelection = false) => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'image', width: side, height: side }, pixels);
      if (withSelection) {
        run({ op: 'select_rectangle', horizontal: 64, vertical: 64, right: 448, bottom: 448 });
        run({ op: 'select_feather', radius: 8 });
      }
    };
    const effect = () => run({ op: 'effect', effect: 'pixelate', radius: 8 });
    const measure = () => {
      prepare();
      const start = performance.now();
      effect();
      return performance.now() - start;
    };
    const renderEffect = (withSelection = false) => {
      prepare(withSelection);
      effect();
      if (!isolatedWasm.pz_render()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    measure();
    measure();
    return { measure, renderEffect };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  assert.deepEqual(candidate.renderEffect(), baseline.renderEffect(), 'pixelate output differs on varied RGBA input');
  assert.deepEqual(candidate.renderEffect(true), baseline.renderEffect(true), 'pixelate output differs with partial selection coverage');
  const baselineSamples = [];
  const candidateSamples = [];
  let candidateWins = 0;
  for (let round = 0; round < 8; round += 1) {
    const order = round % 2 === 0
      ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
      : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
    const roundMedians = [];
    for (const [measure, samples] of order) {
      const value = median(Array.from({ length: 7 }, measure));
      samples.push(value);
      roundMedians.push(value);
    }
    const candidateIndex = round % 2 === 0 ? 1 : 0;
    if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
  }
  process.stdout.write(`pixelate baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`pixelate candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`pixelate candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
  return candidateWins;
}

async function benchmarkGridWarpModules(baselineModule, candidateModule) {
  const side = 512;
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, 0, 0)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
      }
    };
    const prepare = () => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'gradient', horizontal: 0, vertical: 0, right: side, bottom: side, color: '#ff8844', secondary: '#223388' });
      run({ op: 'stroke', diameter: 24, color: '#ffffff', points: [{ horizontal: 8, vertical: 8 }, { horizontal: side - 8, vertical: side - 8 }] });
    };
    const measure = (operation) => {
      prepare();
      const start = performance.now();
      run(operation);
      return performance.now() - start;
    };
    const render = (operation) => {
      prepare();
      run(operation);
      if (!isolatedWasm.pz_render()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    return { measure, render, dispose: () => isolatedWasm.pz_dispose() };
  };
  const baseline = await createRunner(baselineModule);
  let candidate;
  const cases = [
    ['grid warp 2x2', { op: 'grid_warp', grid_columns: 2, grid_rows: 2, grid_points: [
      { horizontal: 0, vertical: 0 }, { horizontal: 256, vertical: 0 }, { horizontal: 512, vertical: 0 },
      { horizontal: 0, vertical: 256 }, { horizontal: 270, vertical: 270 }, { horizontal: 512, vertical: 256 },
      { horizontal: 0, vertical: 512 }, { horizontal: 256, vertical: 512 }, { horizontal: 512, vertical: 512 },
    ] }],
    ['grid warp 4x4 identity', { op: 'grid_warp', grid_columns: 4, grid_rows: 4, grid_points: Array.from({ length: 25 }, (_, index) => ({ horizontal: (index % 5) * (side / 4), vertical: Math.floor(index / 5) * (side / 4) })) }],
  ];
  try {
    candidate = await createRunner(candidateModule);
    const parityCases = [
      ...cases,
      ['grid warp overlapping rows', { op: 'grid_warp', grid_columns: 1, grid_rows: 2, grid_points: [
        { horizontal: 0, vertical: 0 }, { horizontal: side, vertical: 0 },
        { horizontal: 0, vertical: side }, { horizontal: side, vertical: side },
        { horizontal: 0, vertical: 0 }, { horizontal: side, vertical: 0 },
      ] }],
      ['grid warp pixel-center boundaries', { op: 'grid_warp', grid_columns: 1, grid_rows: 1, grid_points: [
        { horizontal: 0.5, vertical: 0.5 }, { horizontal: side - 0.5, vertical: 0.5 },
        { horizontal: 0.5, vertical: side - 0.5 }, { horizontal: side - 0.5, vertical: side - 0.5 },
      ] }],
    ];
    for (const [name, operation] of parityCases) {
      for (const filter of ['nearest', 'bilinear', 'bicubic']) {
        const filtered = { ...operation, filter };
        assert.deepEqual(candidate.render(filtered), baseline.render(filtered), `${name} ${filter} output differs`);
      }
    }
    process.stdout.write('grid warp parity: four meshes across nearest/bilinear/bicubic passed\n');
    let allWins = true;
    for (const [name, operation] of cases) {
      for (let warmup = 0; warmup < 2; warmup += 1) {
        baseline.measure(operation);
        candidate.measure(operation);
      }
      const baselineSamples = [];
      const candidateSamples = [];
      let candidateWins = 0;
      for (let round = 0; round < 8; round += 1) {
        const order = round % 2 === 0
          ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
          : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
        const roundMedians = [];
        for (const [measure, samples] of order) {
          const value = median(Array.from({ length: 5 }, () => measure(operation)));
          samples.push(value);
          roundMedians.push(value);
        }
        const candidateIndex = round % 2 === 0 ? 1 : 0;
        if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
      }
      process.stdout.write(`${name} baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
      process.stdout.write(`${name} candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
      process.stdout.write(`${name} candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
      if (candidateWins < 7) allWins = false;
    }
    return allWins;
  } finally {
    candidate?.dispose();
    baseline.dispose();
  }
}

async function benchmarkSelectionGrowModules(baselineModule, candidateModule) {
  const side = 512;
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, 0, 0)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
      }
    };
    const prepare = () => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'select_rectangle', horizontal: 8, vertical: 8, right: side - 8, bottom: side - 8 });
    };
    const measure = () => {
      prepare();
      const start = performance.now();
      run({ op: 'select_grow', radius: 8 });
      return performance.now() - start;
    };
    const output = () => {
      prepare();
      run({ op: 'select_grow', radius: 8 });
      if (!isolatedWasm.pz_mask()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), side * side).slice();
    };
    measure();
    return { measure, output };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  assert.deepEqual(candidate.output(), baseline.output(), 'selection grow output differs');
  const baselineSamples = [];
  const candidateSamples = [];
  let candidateWins = 0;
  for (let round = 0; round < 8; round += 1) {
    const order = round % 2 === 0
      ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
      : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
    const roundMedians = [];
    for (const [measure, samples] of order) {
      const value = median(Array.from({ length: 7 }, measure));
      samples.push(value);
      roundMedians.push(value);
    }
    const candidateIndex = round % 2 === 0 ? 1 : 0;
    if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
  }
  process.stdout.write(`selection grow baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`selection grow candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`selection grow candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
  return candidateWins;
}

async function benchmarkFullFeatherModules(baselineModule, candidateModule) {
  const side = 1024;
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, 0, 0)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
      }
    };
    const prepare = (radius) => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'select_rectangle', horizontal: 128, vertical: 128, right: 896, bottom: 896 });
      return radius;
    };
    const measure = (radius) => {
      prepare(radius);
      const start = performance.now();
      run({ op: 'select_feather', radius });
      return performance.now() - start;
    };
    const output = (radius) => {
      prepare(radius);
      run({ op: 'select_feather', radius });
      if (!isolatedWasm.pz_mask()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), side * side).slice();
    };
    measure(4);
    return { measure, output };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  const winsByRadius = [];
  for (const radius of [4, 16]) {
    assert.deepEqual(candidate.output(radius), baseline.output(radius), `feather output differs at radius ${radius}`);
    const baselineSamples = [];
    const candidateSamples = [];
    let candidateWins = 0;
    for (let round = 0; round < 16; round += 1) {
      const order = round % 2 === 0
        ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
        : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
      const roundMedians = [];
      for (const [measure, samples] of order) {
        const value = median(Array.from({ length: 7 }, () => measure(radius)));
        samples.push(value);
        roundMedians.push(value);
      }
      const candidateIndex = round % 2 === 0 ? 1 : 0;
      if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
    }
    process.stdout.write(`full feather radius ${radius} baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
    process.stdout.write(`full feather radius ${radius} candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
    process.stdout.write(`full feather radius ${radius} candidateWins=${candidateWins}/16; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
    winsByRadius.push(candidateWins);
  }
  return winsByRadius;
}

async function benchmarkContiguousFillModules(baselineModule, candidateModule) {
  const side = 2048;
  const cornerDifference = (run) => run({ op: 'rectangle', horizontal: side - 1, vertical: side - 1, right: side, bottom: side, filled: true, color: '#3677ca' });
  const interiorDifference = (run) => run({ op: 'rectangle', horizontal: side / 2, vertical: side / 2, right: side / 2 + 1, bottom: side / 2 + 1, filled: true, color: '#3677ca' });
  const scenarios = [
    { name: 'wand uniform t1', fill: { op: 'select_wand', horizontal: 0, vertical: 0, tolerance: 1 }, output: 'mask' },
  ];
  const diagnostics = [
    { name: 'wand corner difference t1', fill: { op: 'select_wand', horizontal: 0, vertical: 0, tolerance: 1 }, extra: cornerDifference, output: 'mask' },
    { name: 'wand interior difference t1', fill: { op: 'select_wand', horizontal: 0, vertical: 0, tolerance: 1 }, extra: interiorDifference, output: 'mask' },
  ];
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, 0, 0)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
      }
    };
    const prepare = (extra) => {
      run({ op: 'new', width: side, height: side });
      run({ op: 'rectangle', horizontal: 0, vertical: 0, right: side, bottom: side, filled: true, color: '#3677c8' });
      extra?.(run);
    };
    const measure = (scenario) => {
      prepare(scenario.extra);
      const start = performance.now();
      run(scenario.fill);
      return performance.now() - start;
    };
    const output = (scenario, kind = scenario.output) => {
      prepare(scenario.extra);
      run(scenario.fill);
      if (kind === 'mask') {
        if (!isolatedWasm.pz_mask()) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } else {
        run({ op: 'clear' });
        if (!isolatedWasm.pz_render()) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    return { measure, output };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  const renderedHashes = new Set();
  for (const scenario of [...scenarios, ...diagnostics]) {
    assert.deepEqual(candidate.output(scenario, 'mask'), baseline.output(scenario, 'mask'), `${scenario.name} mask differs`);
    const rendered = candidate.output(scenario, 'render');
    assert.deepEqual(rendered, baseline.output(scenario, 'render'), `${scenario.name} rendered output differs`);
    renderedHashes.add(createHash('sha256').update(rendered).digest('hex'));
  }
  assert.equal(renderedHashes.size, scenarios.length + diagnostics.length, 'rendered outputs must differ between scenarios');
  process.stdout.write(`mask and rendered-output parity verified for ${scenarios.length + diagnostics.length} scenarios\n`);
  let minimumWins = 8;
  for (const scenario of [...scenarios, ...diagnostics]) {
    baseline.measure(scenario);
    candidate.measure(scenario);
    const baselineSamples = [];
    const candidateSamples = [];
    let candidateWins = 0;
    for (let round = 0; round < 8; round += 1) {
      const order = round % 2 === 0
        ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
        : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
      const roundMedians = [];
      for (const [measure, samples] of order) {
        const value = median(Array.from({ length: 5 }, () => measure(scenario)));
        samples.push(value);
        roundMedians.push(value);
      }
      const candidateIndex = round % 2 === 0 ? 1 : 0;
      if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
    }
    process.stdout.write(`${scenario.name} baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
    process.stdout.write(`${scenario.name} candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
    process.stdout.write(`${scenario.name} candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
    if (scenarios.includes(scenario)) minimumWins = Math.min(minimumWins, candidateWins);
  }
  return minimumWins;
}

async function benchmarkSolidRectModules(baselineModule, candidateModule) {
  const width = 512;
  const height = 512;
  const source = new Uint8Array(width * height * 4);
  for (let index = 0; index < source.length; index += 4) {
    const pixel = index >>> 2;
    source[index] = (Math.imul(pixel, 17) + 11) & 255;
    source[index + 1] = (Math.imul(pixel, 73) + 29) & 255;
    source[index + 2] = (Math.imul(pixel, 151) + 47) & 255;
    source[index + 3] = (Math.imul(pixel, 29) + 83) & 255;
  }
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value, rgba = new Uint8Array()) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      const rgbaPointer = rgba.length > 0 ? isolatedWasm.pz_alloc(rgba.length) : 0;
      if (rgba.length > 0 && !rgbaPointer) {
        isolatedWasm.pz_free(pointer, bytes.length);
        throw new Error('Wasm RGBA allocation failed');
      }
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (rgba.length > 0) new Uint8Array(isolatedWasm.memory.buffer, rgbaPointer, rgba.length).set(rgba);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, rgbaPointer, rgba.length)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
        if (rgba.length > 0) isolatedWasm.pz_free(rgbaPointer, rgba.length);
      }
    };
    const prepare = () => {
      run({ op: 'new', width, height });
      run({ op: 'image', width, height }, source);
    };
    const measure = (brush) => {
      prepare();
      const start = performance.now();
      run(brush);
      return performance.now() - start;
    };
    const output = (brush) => {
      prepare();
      run(brush);
      if (!isolatedWasm.pz_render()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    return { measure, output };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  const opaque = { op: 'rectangle', horizontal: 24, vertical: 40, right: 456, bottom: 480, filled: true, color: '#ffffff' };
  const translucent = { ...opaque, color: '#3677c880' };
  const partial = { ...opaque, opacity: 128 };
  const clipped = { ...opaque, horizontal: -40, vertical: -20, right: 540, bottom: 560 };
  // Rectangle erase is not reachable through this command: `erase` dispatches to
  // tools.stroke with no points. The shape regression covers brush.erase directly.
  for (const brush of [opaque, translucent, partial, clipped]) {
    assert.deepEqual(candidate.output(brush), baseline.output(brush), `solid rectangle output differs for ${JSON.stringify(brush)}`);
  }
  const baselineSamples = [];
  const candidateSamples = [];
  let candidateWins = 0;
  for (let round = 0; round < 8; round += 1) {
    const order = round % 2 === 0
      ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
      : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
    const roundMedians = [];
    for (const [measure, samples] of order) {
      const value = median(Array.from({ length: 7 }, () => measure(opaque)));
      samples.push(value);
      roundMedians.push(value);
    }
    const candidateIndex = round % 2 === 0 ? 1 : 0;
    if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
  }
  process.stdout.write(`solid rectangle baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`solid rectangle candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`solid rectangle candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
  return candidateWins;
}

async function benchmarkOpaqueShapeModules(baselineModule, candidateModule) {
  const width = 1024;
  const height = 1024;
  const source = new Uint8Array(width * height * 4);
  for (let index = 0; index < source.length; index += 4) {
    const pixel = index >>> 2;
    source[index] = (Math.imul(pixel, 17) + 11) & 255;
    source[index + 1] = (Math.imul(pixel, 73) + 29) & 255;
    source[index + 2] = (Math.imul(pixel, 151) + 47) & 255;
    source[index + 3] = (Math.imul(pixel, 29) + 83) & 255;
  }
  const operation = { op: 'ellipse', horizontal: 24, vertical: 40, right: 1000, bottom: 984, filled: true, color: '#36c877' };
  const createRunner = async (module) => {
    const { exports: isolatedWasm } = await WebAssembly.instantiate(module, {});
    const run = (value, rgba = new Uint8Array()) => {
      const bytes = new TextEncoder().encode(JSON.stringify(value));
      const pointer = isolatedWasm.pz_alloc(bytes.length);
      if (!pointer) throw new Error('Wasm allocation failed');
      const rgbaPointer = rgba.length > 0 ? isolatedWasm.pz_alloc(rgba.length) : 0;
      if (rgba.length > 0 && !rgbaPointer) {
        isolatedWasm.pz_free(pointer, bytes.length);
        throw new Error('Wasm RGBA allocation failed');
      }
      try {
        new Uint8Array(isolatedWasm.memory.buffer, pointer, bytes.length).set(bytes);
        if (rgba.length > 0) new Uint8Array(isolatedWasm.memory.buffer, rgbaPointer, rgba.length).set(rgba);
        if (!isolatedWasm.pz_apply(pointer, bytes.length, rgbaPointer, rgba.length)) {
          throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
        }
      } finally {
        isolatedWasm.pz_free(pointer, bytes.length);
        if (rgba.length > 0) isolatedWasm.pz_free(rgbaPointer, rgba.length);
      }
    };
    const prepare = () => {
      run({ op: 'new', width, height });
      run({ op: 'image', width, height }, source);
    };
    const measure = () => {
      prepare();
      const start = performance.now();
      run(operation);
      return performance.now() - start;
    };
    const output = () => {
      prepare();
      run(operation);
      if (!isolatedWasm.pz_render()) {
        throw new Error(new TextDecoder().decode(new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length())));
      }
      return new Uint8Array(isolatedWasm.memory.buffer, isolatedWasm.pz_result(), isolatedWasm.pz_length()).slice();
    };
    return { measure, output };
  };
  const baseline = await createRunner(baselineModule);
  const candidate = await createRunner(candidateModule);
  assert.deepEqual(candidate.output(), baseline.output(), 'opaque filled ellipse output differs');
  const baselineSamples = [];
  const candidateSamples = [];
  let candidateWins = 0;
  for (let round = 0; round < 8; round += 1) {
    const order = round % 2 === 0
      ? [[baseline.measure, baselineSamples], [candidate.measure, candidateSamples]]
      : [[candidate.measure, candidateSamples], [baseline.measure, baselineSamples]];
    const roundMedians = [];
    for (const [measure, samples] of order) {
      const value = median(Array.from({ length: 5 }, measure));
      samples.push(value);
      roundMedians.push(value);
    }
    const candidateIndex = round % 2 === 0 ? 1 : 0;
    if (roundMedians[candidateIndex] < roundMedians[1 - candidateIndex]) candidateWins += 1;
  }
  process.stdout.write(`opaque ellipse baseline rounds(ms): ${baselineSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`opaque ellipse candidate rounds(ms): ${candidateSamples.map((value) => value.toFixed(4)).join(', ')}\n`);
  process.stdout.write(`opaque ellipse candidateWins=${candidateWins}/8; baselineMedian=${median(baselineSamples).toFixed(4)}ms candidateMedian=${median(candidateSamples).toFixed(4)}ms\n`);
  return candidateWins;
}

const measureFreshEffect = (name, effect, iterations) => measureFresh(name, 512, (run) => run(effect), iterations);
const measureFreshFill = (name, side, operation, iterations, lateDifference = false) => {
  const fill = operation === 'flood'
    ? { op: operation, horizontal: 0, vertical: 0, tolerance: 0, color: '#ff9944' }
    : { op: operation, horizontal: 0, vertical: 0, tolerance: 0 };
  const prepareExtra = lateDifference
    ? (run) => run({ op: 'rectangle', horizontal: side - 1, vertical: side - 1, right: side, bottom: side, filled: true, color: '#3677c9' })
    : undefined;
  return measureFresh(name, side, (run) => run(fill), iterations, prepareExtra);
};

if (process.argv.includes('--selection-invert')) {
  measureSelectionInversion();
  wasm.pz_dispose();
  process.exit(0);
}

if (process.argv.includes('--contiguous-fill')) {
  for (const side of [2048, 4096]) {
    await measureFreshFill(`contiguous wand ${side}x${side}`, side, 'select_wand', 7);
    await measureFreshFill(`contiguous wand late difference ${side}x${side}`, side, 'select_wand', 7, true);
    await measureFreshFill(`contiguous bucket fill ${side}x${side}`, side, 'flood', 7);
  }
  wasm.pz_dispose();
  process.exit(0);
}

if (process.argv.includes('--pointwise-ab') || process.argv.includes('--pointwise-non-table-ab')) {
  const baselinePath = process.env.PAINTZ_POINTWISE_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_POINTWISE_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  const isNonTableBenchmark = process.argv.includes('--pointwise-non-table-ab');
  const pointwiseEffects = isNonTableBenchmark
    ? [['invert', 0], ['grayscale', 0], ['sepia', 0], ['hue', 45], ['saturation', 1], ['threshold', 128]]
    : [
    ['curves', 0],
    ['levels', 0],
    ['brightness', 20],
    ['contrast', 25],
    ['gamma', 2],
    ['posterize', 6],
  ].filter(([effect]) => !process.env.PAINTZ_POINTWISE_EFFECT || process.env.PAINTZ_POINTWISE_EFFECT === effect);
  if (pointwiseEffects.length === 0) throw new Error(`Unknown pointwise effect: ${process.env.PAINTZ_POINTWISE_EFFECT}`);
  for (const [effect, amount] of pointwiseEffects) {
    const wins = await benchmarkPointwiseModules(baselineModule, wasmModule, effect, amount);
    if (wins < 7 && (!isNonTableBenchmark || ['invert', 'grayscale', 'threshold'].includes(effect))) process.exitCode = 1;
  }
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--selection-grow-ab')) {
  const baselinePath = process.env.PAINTZ_GROW_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_GROW_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  if (await benchmarkSelectionGrowModules(baselineModule, wasmModule) < 7) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--feather-full-ab')) {
  const baselinePath = process.env.PAINTZ_FEATHER_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_FEATHER_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  const winsByRadius = await benchmarkFullFeatherModules(baselineModule, wasmModule);
  if (winsByRadius.some((wins) => wins < 14)) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--contiguous-fill-ab')) {
  const baselineIdentity = {
    commit: 'f6e752d06e0f5cfae9a003ab7228d38366671dd8',
    wasmSha256: '8060402805f81301ba311e230189729526b57dce91c1251df79c369f8b46fd2c',
  };
  const baselinePath = process.env.PAINTZ_CONTIGUOUS_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_CONTIGUOUS_BASELINE_WASM is required');
  const currentCommit = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
  execFileSync('git', ['merge-base', '--is-ancestor', baselineIdentity.commit, currentCommit]);
  const baselineBytes = await readFile(baselinePath);
  const baselineSha256 = createHash('sha256').update(baselineBytes).digest('hex');
  if (baselineSha256 !== baselineIdentity.wasmSha256) {
    throw new Error(`Baseline Wasm SHA-256 mismatch: expected ${baselineIdentity.wasmSha256}, received ${baselineSha256}`);
  }
  process.stdout.write(`baseline source=${baselineIdentity.commit} ancestorOf=${currentCommit} wasmSha256=${baselineSha256}\n`);
  process.stdout.write(`candidate wasm=${wasmPath} wasmSha256=${createHash('sha256').update(wasmBytes).digest('hex')}\n`);
  const baselineModule = await WebAssembly.compile(baselineBytes);
  if (await benchmarkContiguousFillModules(baselineModule, wasmModule) < 7) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--pixelate-ab')) {
  const baselinePath = process.env.PAINTZ_PIXELATE_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_PIXELATE_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  if (await benchmarkPixelateModules(baselineModule, wasmModule) < 7) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--grid-warp-ab')) {
  const baselinePath = process.env.PAINTZ_GRID_WARP_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_GRID_WARP_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  if (!(await benchmarkGridWarpModules(baselineModule, wasmModule))) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--solid-rect-ab')) {
  const baselinePath = process.env.PAINTZ_SOLID_RECT_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_SOLID_RECT_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  if (await benchmarkSolidRectModules(baselineModule, wasmModule) < 7) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--opaque-shape-ab')) {
  const baselinePath = process.env.PAINTZ_SHAPE_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_SHAPE_BASELINE_WASM is required');
  const baselineModule = await WebAssembly.compile(await readFile(baselinePath));
  if (await benchmarkOpaqueShapeModules(baselineModule, wasmModule) < 7) process.exitCode = 1;
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

function referenceHistogram(pixels) {
  const bins = { red: Array(256).fill(0), green: Array(256).fill(0), blue: Array(256).fill(0), luminance: Array(256).fill(0), total_weight: 0 };
  for (let offset = 0; offset < pixels.length; offset += 4) {
    const [red, green, blue, alpha] = pixels.subarray(offset, offset + 4);
    if (!alpha) continue;
    const luminance = Math.round(0.2126 * red + 0.7152 * green + 0.0722 * blue);
    bins.red[red] += alpha;
    bins.green[green] += alpha;
    bins.blue[blue] += alpha;
    bins.luminance[luminance] += alpha;
    bins.total_weight += alpha;
  }
  return bins;
}

function baselineHistogram(pixels) {
  const bins = { red: Array(256).fill(0), green: Array(256).fill(0), blue: Array(256).fill(0), luminance: Array(256).fill(0), total_weight: 0 };
  const littleEndian = new Uint8Array(new Uint32Array([1]).buffer)[0] === 1;
  const aligned = littleEndian && (pixels.byteOffset & 3) === 0 && (pixels.length & 3) === 0;
  if (aligned) {
    const words = new Uint32Array(pixels.buffer, pixels.byteOffset, pixels.length >>> 2);
    for (let index = 0; index < words.length; index += 1) {
      const word = words[index];
      const red = word & 255;
      const green = (word >>> 8) & 255;
      const blue = (word >>> 16) & 255;
      const alpha = word >>> 24;
      const luminance = Math.round(0.2126 * red + 0.7152 * green + 0.0722 * blue);
      bins.red[red] += alpha;
      bins.green[green] += alpha;
      bins.blue[blue] += alpha;
      bins.luminance[luminance] += alpha;
      bins.total_weight += alpha;
    }
  } else {
    for (let offset = 0; offset + 3 < pixels.length; offset += 4) {
      const red = pixels[offset];
      const green = pixels[offset + 1];
      const blue = pixels[offset + 2];
      const alpha = pixels[offset + 3];
      const luminance = Math.round(0.2126 * red + 0.7152 * green + 0.0722 * blue);
      bins.red[red] += alpha;
      bins.green[green] += alpha;
      bins.blue[blue] += alpha;
      bins.luminance[luminance] += alpha;
      bins.total_weight += alpha;
    }
  }
  return bins;
}

function median(values) {
  const sorted = [...values].sort((left, right) => left - right);
  return sorted[Math.floor(sorted.length / 2)];
}

const luminanceRoundingTies = new Uint8Array([0, 14, 76, 255, 0, 41, 44, 255, 0, 42, 228, 255, 0, 68, 12, 255, 0, 69, 196, 255, 0, 96, 164, 255]);

if (process.argv.includes('--retouch-ab')) {
  const baselinePath = process.env.PAINTZ_RETOUCH_BASELINE_WASM;
  if (!baselinePath) throw new Error('PAINTZ_RETOUCH_BASELINE_WASM is required');
  await benchmarkRetouchModules(await WebAssembly.compile(await readFile(baselinePath)), wasmModule);
  wasm.pz_dispose();
  process.exit(process.exitCode || 0);
}

if (process.argv.includes('--histogram-ab')) {
  const pixels = new Uint8Array(2048 * 2048 * 4);
  let seed = 0x243f6a88;
  for (let index = 0; index < pixels.length; index += 1) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    pixels[index] = seed >>> 24;
  }
  assert.deepEqual(histogram(pixels), baselineHistogram(pixels));
  assert.deepEqual(histogram(luminanceRoundingTies), baselineHistogram(luminanceRoundingTies));
  const unalignedTies = new Uint8Array(luminanceRoundingTies.length + 1);
  unalignedTies.set(luminanceRoundingTies, 1);
  assert.deepEqual(histogram(unalignedTies.subarray(1)), baselineHistogram(unalignedTies.subarray(1)));
  const time = (run) => {
    for (let index = 0; index < 2; index += 1) run(pixels);
    const values = [];
    for (let index = 0; index < 7; index += 1) {
      const start = performance.now();
      run(pixels);
      values.push(performance.now() - start);
    }
    return median(values);
  };
  const rounds = [];
  for (let round = 0; round < 8; round += 1) {
    const first = round % 2 ? histogram : baselineHistogram;
    const second = round % 2 ? baselineHistogram : histogram;
    const firstTime = time(first);
    const secondTime = time(second);
    rounds.push(round % 2
      ? { baseline: secondTime, candidate: firstTime }
      : { baseline: firstTime, candidate: secondTime });
  }
  const wins = rounds.filter(({ baseline, candidate }) => candidate < baseline).length;
  process.stdout.write(`histogram alternating A/B: baseline median=${median(rounds.map(({ baseline }) => baseline)).toFixed(4)}ms candidate median=${median(rounds.map(({ candidate }) => candidate)).toFixed(4)}ms candidateWins=${wins}/8\n`);
  process.stdout.write(`${JSON.stringify(rounds)}\n`);
  const allRgb = new Uint8Array(256 * 256 * 256 * 4);
  for (let color = 0; color < 256 * 256 * 256; color += 1) {
    const offset = color * 4;
    allRgb[offset] = color >>> 16;
    allRgb[offset + 1] = (color >>> 8) & 255;
    allRgb[offset + 2] = color & 255;
    allRgb[offset + 3] = 255;
  }
  assert.deepEqual(histogram(allRgb), baselineHistogram(allRgb));
  process.stdout.write('PASS: histogram matches baseline for all 16,777,216 RGB triplets\n');
  wasm.pz_dispose();
  process.exit(0);
}

if (!process.argv.includes('--histogram-refresh')) {
  const historyNodes = Array.from({ length: 20_000 }, (_, id) => ({ id, parent: id ? id - 1 : null }));
  measure('history layout 20000 nodes', () => deriveHistoryLayout(historyNodes, historyNodes.length - 1), 10);
}

function layeredDocument(side) {
  command({ op: 'new', width: side, height: side });
  const colors = ['#3677c8', '#ff9944', '#556622', '#22aa88'];
  for (const [index, color] of colors.entries()) {
    if (index) command({ op: 'add_layer', name: `Patch ${index}` });
    const start = index * (side / colors.length);
    command({ op: 'rectangle', horizontal: start, vertical: start, right: start + 256, bottom: start + 256, filled: true, color });
  }
  check(wasm.pz_render());
  const pixels = result();
  assert.equal(pixels.length, side * side * 4);
  assert.deepEqual([...pixels.slice(0, 4)], [54, 119, 200, 255]);
  const lastPatch = (side * 3 / 4 + 1) * (side + 1) * 4;
  assert.deepEqual([...pixels.slice(lastPatch, lastPatch + 4)], [34, 170, 136, 255]);
  return pixels;
}

if (process.argv.includes('--histogram-refresh')) {
  command({ op: 'new', width: 2048, height: 2048 });
  command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 2048, bottom: 2048, filled: true, color: '#3677c8' });
  const modes = [
    { label: 'RGB', run: wasm.pz_render_refresh_rgb, samples: [] },
    { label: 'full', run: wasm.pz_render_refresh, samples: [] },
  ];
  for (let index = 0; index < 3; index += 1) {
    for (const mode of modes) check(mode.run());
  }
  for (let index = 0; index < 20; index += 1) {
    for (const mode of modes) {
      const start = performance.now();
      check(mode.run());
      mode.samples.push(performance.now() - start);
    }
    modes.reverse();
  }
  for (const mode of modes) {
    report(`refresh composite + ${mode.label} histogram 2048x2048 dense`, mode.samples);
  }
  wasm.pz_dispose();
  process.exit(0);
}

function measureEditing() {
  const side = 2048;
  const pixels = layeredDocument(side);
  for (const count of [25, 100, 400]) {
    const points = Array.from({ length: count }, (_, index) => ({ horizontal: 64 + index % 512, vertical: 64 + (index * 7) % 512 }));
    const stroke = { op: 'stroke', points, diameter: 12, color: '#ffffff' };
    measure(`preview stroke full ${count} points 2048x2048 4 layers`, () => previewCommand(stroke), 10);
    measure(`preview stroke patch ${count} points 2048x2048 4 layers`, () => previewStrokePatchCommand(stroke), 10);
    if (count === 400) {
      const prefixes = Array.from({ length: 30 }, (_, index) => Math.ceil((index + 1) * points.length / 30));
      measure('stroke preview replay 400 points over 30 frames 2048x2048 4 layers', () => {
        for (const prefix of prefixes) previewStrokePatchCommand({ ...stroke, points: points.slice(0, prefix) });
      }, 10);
      measure('incremental stroke preview 400 points over 30 frames 2048x2048 4 layers', () => {
        appendStrokePreview({ ...stroke, points: points.slice(0, prefixes[0]) }, 1);
        for (let frame = 1; frame < prefixes.length; frame++) {
          appendStrokePreview(points.slice(prefixes[frame - 1], prefixes[frame]), 0);
        }
      }, 10);
    }
  }
  measure('brightness full-frame preview 2048x2048 4 layers', () => previewCommand({ op: 'effect', effect: 'brightness', amount: 24 }), 10);
  const opaquePixels = new Uint8Array(side * side * 4);
  for (let offset = 0; offset < opaquePixels.length; offset += 4) {
    opaquePixels[offset] = offset;
    opaquePixels[offset + 1] = offset >>> 8;
    opaquePixels[offset + 2] = offset >>> 16;
    opaquePixels[offset + 3] = 255;
  }
  assert.deepEqual(histogram(opaquePixels), referenceHistogram(opaquePixels));
  measure('preview histogram reference 2048x2048 opaque', () => referenceHistogram(opaquePixels), 10);
  measure('preview histogram full 2048x2048 opaque', () => histogram(opaquePixels), 10);
  measure('preview histogram RGB-only 2048x2048 opaque', () => histogram(opaquePixels, false), 10);
  const randomPixels = new Uint8Array(side * side * 4);
  let randomSeed = 0x243f6a88;
  for (let index = 0; index < randomPixels.length; index += 1) {
    randomSeed = (Math.imul(randomSeed, 1664525) + 1013904223) >>> 0;
    randomPixels[index] = randomSeed >>> 24;
  }
  assert.deepEqual(histogram(randomPixels), referenceHistogram(randomPixels));
  assert.deepEqual(histogram(luminanceRoundingTies), referenceHistogram(luminanceRoundingTies));
  const unalignedRoundingTies = new Uint8Array(luminanceRoundingTies.length + 1);
  unalignedRoundingTies.set(luminanceRoundingTies, 1);
  assert.deepEqual(histogram(unalignedRoundingTies.subarray(1)), referenceHistogram(luminanceRoundingTies));
  measure('preview histogram reference 2048x2048 random RGBA', () => referenceHistogram(randomPixels), 10);
  measure('preview histogram full 2048x2048 random RGBA', () => histogram(randomPixels), 10);
  measure('preview histogram RGB-only 2048x2048 random RGBA', () => histogram(randomPixels, false), 10);
  const translucentPixels = new Uint8Array(randomPixels);
  for (let offset = 3; offset < translucentPixels.length; offset += 4) translucentPixels[offset] &= 0x7f;
  assert.deepEqual(histogram(translucentPixels), referenceHistogram(translucentPixels));
  measure('preview histogram reference 2048x2048 translucent RGBA', () => referenceHistogram(translucentPixels), 10);
  measure('preview histogram full 2048x2048 translucent RGBA', () => histogram(translucentPixels), 10);
  measure('preview histogram RGB-only 2048x2048 translucent RGBA', () => histogram(translucentPixels, false), 10);
  measure('sparse render 2048x2048 4 layers', () => check(wasm.pz_render()), 20);
  measure('refresh composite only 2048x2048 4 layers', () => check(wasm.pz_render_refresh_mode(0)), 20);
  measure('refresh composite + RGB histogram 2048x2048 4 layers', () => check(wasm.pz_render_refresh_rgb()), 20);
  measure('refresh composite + full histogram 2048x2048 4 layers', () => check(wasm.pz_render_refresh()), 20);
  const dab = { op: 'stroke', diameter: 8, points: [{ horizontal: 80, vertical: 80 }], color: '#ffffff' };
  measure('stroke + undo 2048x2048', () => {
    command(dab);
    command({ op: 'undo' });
  }, 30);
  check(wasm.pz_select(1, 0, 0));
  command({ op: 'new', width: 64, height: 64 });
  measure('1000 tab round trips without redraw', () => {
    for (let index = 0; index < 1000; index++) {
      check(wasm.pz_select(0, 0, 0));
      check(wasm.pz_select(1, 0, 0));
    }
  }, 30);
  check(wasm.pz_select(0, 0, 0));
  check(wasm.pz_render());
  assert.deepEqual(result(), pixels, 'undo and tab switches must preserve the entire composite');
}

command({ op: 'new', width: 512, height: 512 });
command({ op: 'rectangle', horizontal: 32, vertical: 32, right: 480, bottom: 480, filled: true, color: '#3677c8' });
measure('composite 512x512', () => check(wasm.pz_render()));
measure('refresh composite only 512x512', () => check(wasm.pz_render_refresh_mode(0)));
measure('refresh composite + RGB histogram 512x512', () => check(wasm.pz_render_refresh_rgb()));
measure('refresh composite + full histogram 512x512', () => check(wasm.pz_render_refresh()));
command({ op: 'select_rectangle', horizontal: 16, vertical: 16, right: 300, bottom: 200 });
measure('selection mask 512x512', () => check(wasm.pz_mask()));
measure('histogram with selection 512x512', () => check(wasm.pz_histogram()), 15, () => check(wasm.pz_render_refresh_mode(0)));
measure('cached histogram with selection 512x512', () => check(wasm.pz_histogram()));
measure('editor state 512x512', () => check(wasm.pz_state()));
command({ op: 'select_none' });
measure('selection mask without selection 512x512', () => check(wasm.pz_mask()));
measure('project encode 512x512', () => check(wasm.pz_encode(0)), 10);
{
  check(wasm.pz_encode(0));
  const project = result();
  const pointer = wasm.pz_alloc(project.length);
  new Uint8Array(wasm.memory.buffer, pointer, project.length).set(project);
  measure('project open 512x512', () => check(wasm.pz_open(pointer, project.length)), 10);
  wasm.pz_free(pointer, project.length);
}
measure('PNG encode 512x512', () => check(wasm.pz_encode(1)), 10);
const longStroke = {
  op: 'stroke', diameter: 12, color: '#ffffff',
  points: Array.from({ length: 400 }, (_, index) => ({ horizontal: 40 + index, vertical: 256 + Math.sin(index / 12) * 160 })),
};
measure('400-point stroke 512x512', () => { command(longStroke); command({ op: 'undo' }); }, 10);
command({ op: 'new', width: 512, height: 512 });
measure('filled rectangle 512x512', () => { command({ op: 'rectangle', horizontal: 32, vertical: 32, right: 480, bottom: 480, filled: true, color: '#3677c8' }); command({ op: 'undo' }); }, 10);
measure('ellipse outline 512x512', () => { command({ op: 'ellipse', horizontal: 32, vertical: 32, right: 480, bottom: 480, filled: false, diameter: 9, color: '#36c877' }); command({ op: 'undo' }); }, 10);
for (const side of [2048, 4096]) {
  const iterations = 3;
  await measureFreshFill(`contiguous wand ${side}x${side}`, side, 'select_wand', iterations);
  await measureFreshFill(`contiguous wand late difference ${side}x${side}`, side, 'select_wand', iterations, true);
  await measureFreshFill(`contiguous bucket fill ${side}x${side}`, side, 'flood', iterations);
}
command({ op: 'new', width: 512, height: 512 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 512, bottom: 512, filled: true, color: '#3677c8' });
await measureFreshEffect('vignette effect 512x512', { op: 'effect', effect: 'vignette', amount: 0.75 }, 10);
measure('brightness effect 512x512', () => { command({ op: 'effect', effect: 'brightness', amount: 20 }); command({ op: 'undo' }); }, 10);
measure('contrast effect 512x512', () => { command({ op: 'effect', effect: 'contrast', amount: 25 }); command({ op: 'undo' }); }, 10);
measure('gamma effect 512x512', () => { command({ op: 'effect', effect: 'gamma', amount: 2 }); command({ op: 'undo' }); }, 10);
measure('posterize effect 512x512', () => { command({ op: 'effect', effect: 'posterize', amount: 6 }); command({ op: 'undo' }); }, 10);
measure('noise effect 512x512', () => { command({ op: 'effect', effect: 'noise', amount: 20, seed: 7 }); command({ op: 'undo' }); }, 10);
measure('pixelate effect radius 8 512x512', () => { command({ op: 'effect', effect: 'pixelate', radius: 8 }); command({ op: 'undo' }); }, 10);
measure('box blur effect radius 4 512x512', () => { command({ op: 'effect', effect: 'box_blur', radius: 4 }); command({ op: 'undo' }); }, 10);
measure('box blur effect radius 16 512x512', () => { command({ op: 'effect', effect: 'box_blur', radius: 16 }); command({ op: 'undo' }); }, 10);
measure('gaussian blur effect radius 8 512x512', () => { command({ op: 'effect', effect: 'gaussian_blur', radius: 8 }); command({ op: 'undo' }); }, 10);
measure('sharpen effect 512x512', () => { command({ op: 'effect', effect: 'sharpen', amount: 1 }); command({ op: 'undo' }); }, 10);
measure('edge effect 512x512', () => { command({ op: 'effect', effect: 'edge', amount: 1 }); command({ op: 'undo' }); }, 10);
measure('emboss effect 512x512', () => { command({ op: 'effect', effect: 'emboss', amount: 1 }); command({ op: 'undo' }); }, 10);
for (const [name, options] of [
  ['linear', {}],
  ['radial', { gradient_kind: 'radial' }],
  ['conic dithered', { gradient_kind: 'conic', gradient_dither: true }],
]) {
  measure(`gradient ${name} 512x512`, () => {
    command({ op: 'gradient', horizontal: 32, vertical: 32, right: 480, bottom: 480, color: '#ffffff', secondary: '#203050', ...options });
    command({ op: 'undo' });
  }, 10);
}
command({ op: 'new', width: 1024, height: 1024 });
const lasso = {
  op: 'select_lasso',
  points: Array.from({ length: 128 }, (_, index) => {
    const angle = index * Math.PI / 64;
    const radius = 320 + Math.sin(angle * 7) * 52;
    return { horizontal: 512 + Math.cos(angle) * radius, vertical: 512 + Math.sin(angle) * radius };
  }),
};
measure('128-point lasso 1024x1024', () => { command(lasso); command({ op: 'undo' }); }, 5);
for (const radius of [4, 16]) {
  measure(`selection feather radius ${radius} 1024x1024`, () => {
    command({ op: 'select_none' });
    command({ op: 'select_rectangle', horizontal: 128, vertical: 128, right: 896, bottom: 896 });
    command({ op: 'select_feather', radius });
  }, 10);
}
for (const size of [64, 256]) {
  for (const radius of [4, 16]) {
    const start = (1024 - size) / 2;
    measure(`selection feather sparse ${size}x${size} radius ${radius}`, () => {
      command({ op: 'select_none' });
      command({ op: 'select_rectangle', horizontal: start, vertical: start, right: start + size, bottom: start + size });
      command({ op: 'select_feather', radius });
    }, 10);
  }
}
measure('selection grow radius 8 1024x1024', () => {
  command({ op: 'select_none' });
  command({ op: 'select_rectangle', horizontal: 128, vertical: 128, right: 896, bottom: 896 });
  command({ op: 'select_grow', radius: 8 });
}, 10);
measure('selection add rectangle 1024x1024', () => {
  command({ op: 'select_none' });
  command({ op: 'select_rectangle', horizontal: 128, vertical: 128, right: 896, bottom: 896 });
  command({ op: 'select_rectangle', horizontal: 256, vertical: 256, right: 768, bottom: 768, combine: 'add' });
}, 10);
command({ op: 'select_none' });
measureEditing();
command({ op: 'new', width: 4096, height: 4096 });
command({ op: 'select_rectangle', horizontal: 32, vertical: 32, right: 96, bottom: 96 });
measure('editor state 4096x4096 with 64x64 selection', () => check(wasm.pz_state()), 20);
assert.deepEqual(JSON.parse(decoder.decode(result())).bounds, { left: 32, top: 32, right: 96, bottom: 96 });
command({ op: 'select_all' });
measure('editor state 4096x4096 with full selection', () => check(wasm.pz_state()), 20);
assert.deepEqual(JSON.parse(decoder.decode(result())).bounds, { left: 0, top: 0, right: 4096, bottom: 4096 });
function measureSelectionInversion() {
  for (const side of [2048, 4096]) {
    for (const [name, prepare] of [
      ['sparse', () => command({ op: 'select_rectangle', horizontal: 32, vertical: 32, right: 96, bottom: 96 })],
      ['full', () => command({ op: 'select_all' })],
    ]) {
      const values = [];
      for (let iteration = -2; iteration < 7; iteration += 1) {
        command({ op: 'new', width: side, height: side });
        prepare();
        const start = performance.now();
        command({ op: 'select_invert' });
        const elapsed = performance.now() - start;
        if (iteration >= 0) values.push(elapsed);
      }
      values.sort((left, right) => left - right);
      console.log(`selection invert ${name} ${side}x${side}: median=${values[3].toFixed(4)}ms min=${values[0].toFixed(4)}ms n=7`);
    }
  }
}
measureSelectionInversion();
wasm.pz_dispose();
