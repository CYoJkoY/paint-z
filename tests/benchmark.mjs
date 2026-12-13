import { readFile } from 'node:fs/promises';
import { performance } from 'node:perf_hooks';

const { instance } = await WebAssembly.instantiate(await readFile('zig-out/web/paint-z.wasm'), {});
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
function measure(name, run, iterations = 15) {
  for (let index = 0; index < 3; index += 1) run();
  const values = [];
  for (let index = 0; index < iterations; index += 1) {
    const start = performance.now();
    run();
    values.push(performance.now() - start);
  }
  values.sort((left, right) => left - right);
  const median = values[Math.floor(values.length / 2)];
  const p95 = values[Math.min(values.length - 1, Math.ceil(values.length * 0.95) - 1)];
  console.log(`${name}: median=${median.toFixed(2)}ms p95=${p95.toFixed(2)}ms n=${iterations}`);
}

command({ op: 'new', width: 512, height: 512 });
command({ op: 'rectangle', horizontal: 32, vertical: 32, right: 480, bottom: 480, filled: true, color: '#3677c8' });
measure('composite 512x512', () => check(wasm.pz_render()));
measure('project encode 512x512', () => check(wasm.pz_encode(0)), 10);
wasm.pz_dispose();
