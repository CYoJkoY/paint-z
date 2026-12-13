import { readFile } from 'node:fs/promises';
import assert from 'node:assert/strict';

const { instance } = await WebAssembly.instantiate(await readFile('zig-out/web/paint-z.wasm'), {});
const wasm = instance.exports;
const result = () => new Uint8Array(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length()).slice();
const check = (status) => assert.equal(status, 1, new TextDecoder().decode(result()));
function input(bytes, callback) {
  const pointer = wasm.pz_alloc(bytes.length);
  assert.notEqual(pointer, 0);
  try { new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes); return callback(pointer, bytes.length); }
  finally { wasm.pz_free(pointer, bytes.length); }
}
function command(command, preview = false) {
  input(new TextEncoder().encode(JSON.stringify(command)), (pointer, length) => check(preview ? wasm.pz_preview(pointer, length, 0, 0) : wasm.pz_apply(pointer, length, 0, 0)));
}
function state() { check(wasm.pz_state()); return JSON.parse(new TextDecoder().decode(result())); }
function render() { check(wasm.pz_render()); return result(); }

command({ op: 'new', width: 32, height: 24 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 32, bottom: 24, filled: true, color: '#ff0000' });
const before = render();
const history = state().undo;
command({ op: 'effect', effect: 'invert' }, true);
assert.equal(result()[0], 0);
assert.equal(state().undo, history);
assert.deepEqual(render(), before);
check(wasm.pz_histogram());
const bins = JSON.parse(new TextDecoder().decode(result()));
assert.ok(bins.red[255] > 0);
assert.equal(bins.total_weight, 32 * 24 * 255);
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 32, bottom: 24, filled: true, color: '#808080' });
command({ op: 'effect', effect: 'levels', black: 32, white: 224, gamma: 1 });
assert.equal(render()[0], 128);
assert.equal(render()[3], 255);
command({ op: 'select_rectangle', horizontal: 4, vertical: 4, right: 8, bottom: 8 });
command({ op: 'cut' });
assert.equal(render()[(5 * 32 + 5) * 4 + 3], 0);
command({ op: 'paste', horizontal: 12, vertical: 8 });
assert.equal(state().layers.length, 2);
command({ op: 'text', as_layer: true, content: 'ZIG', size: 7 });
assert.equal(state().layers[2].text.content, 'ZIG');
command({ op: 'layer', locked: true });
check(wasm.pz_encode(0));
const project = result();
input(project, (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().layers[2].text.content, 'ZIG');
assert.equal(state().layers[2].locked, true);
assert.equal(state().undo, 0);
const oraState = state();
const oraRender = render();
check(wasm.pz_encode(5));
const ora = result();
assert.deepEqual([...ora.slice(0, 4)], [80, 75, 3, 4]);
input(ora, (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().layers.length, oraState.layers.length);
assert.equal(state().active, oraState.active);
assert.equal(state().layers[2].text, null);
assert.equal(state().layers[2].locked, false);
assert.deepEqual(render(), oraRender);
command({ op: 'layer', mode: 'additive' });
assert.equal(wasm.pz_encode(5), 0);
assert.match(new TextDecoder().decode(result()), /UnsupportedOraBlendMode/);
assert.equal(state().layers[2].mode, 'additive');
command({ op: 'undo' });
command({ op: 'rectangle', horizontal: 1, vertical: 1, right: 2, bottom: 2, filled: true });
const errorState = state();
const errorRender = render();
input(ora.slice(0, ora.length - 1), (pointer, length) => assert.equal(wasm.pz_open(pointer, length), 0));
assert.deepEqual(state(), errorState);
assert.deepEqual(render(), errorRender);
for (const format of [1, 2, 3, 4]) {
  check(wasm.pz_encode(format));
  const bytes = result();
  assert.ok(bytes.length > 20);
  input(bytes, (pointer, length) => check(wasm.pz_open(pointer, length)));
  assert.equal(state().width, 32);
  assert.equal(state().height, 24);
}
input(new TextEncoder().encode('{"op":"unknown"}'), (pointer, length) => assert.equal(wasm.pz_apply(pointer, length, 0, 0), 0));
assert.equal(state().width, 32);
wasm.pz_dispose();
assert.equal(wasm.pz_length(), 0);
console.log('PASS: WebAssembly ABI, OpenRaster layers/rendering/rasterized text, atomic import errors, preview, histogram, levels, clipboard, project, four codecs and disposal');
