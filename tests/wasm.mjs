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
command({ op: 'add_layer', name: 'Stamp target' });
command({ op: 'clone_stamp', points: [{ horizontal: 20, vertical: 20 }], horizontal: -20, vertical: -20, diameter: 1, sample_merged: true });
assert.equal(render()[(20 * 32 + 20) * 4], 255, 'clone stamp can sample the visible composite');
command({ op: 'undo' });
command({ op: 'delete_layer', index: 1 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 32, bottom: 24, filled: true, color: '#404040' });
command({ op: 'dodge', points: [{ horizontal: 10, vertical: 10 }], diameter: 5, strength: 1, tone_range: 'midtones' });
assert.ok(render()[(10 * 32 + 10) * 4] > 64, 'dodge lightens painted pixels');
command({ op: 'burn', points: [{ horizontal: 10, vertical: 10 }], diameter: 5, strength: 1, tone_range: 'midtones' });
assert.ok(render()[(10 * 32 + 10) * 4] < 255, 'burn darkens painted pixels');
command({ op: 'rectangle', horizontal: 8, vertical: 9, right: 11, bottom: 11, filled: true, color: '#ffffff' });
const beforeLiquify = render();
command({ op: 'liquify', points: [{ horizontal: 10, vertical: 10 }], diameter: 9, strength: 1, liquify_mode: 'twirl' });
const afterLiquify = render();
assert.ok(afterLiquify.some((value, index) => value !== beforeLiquify[index]), 'liquify warps pixels inside the dab');
assert.equal(afterLiquify[(0 * 32 + 31) * 4], beforeLiquify[(0 * 32 + 31) * 4], 'liquify leaves pixels outside the dab intact');
command({ op: 'undo' });
command({ op: 'undo' });
command({ op: 'undo' });
command({ op: 'undo' });
command({ op: 'undo' });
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
command({ op: 'effect', effect: 'curves', channel: 'red', curve: [{ input: 0, output: 0 }, { input: 128, output: 160 }, { input: 255, output: 255 }] });
assert.equal(render()[0], 160);
command({ op: 'perspective', filter: 'nearest', perspective_corners: [
  { horizontal: 1, vertical: 0 }, { horizontal: 33, vertical: 0 },
  { horizontal: 33, vertical: 24 }, { horizontal: 1, vertical: 24 },
] });
assert.equal(render()[3], 0, 'perspective moves pixels beyond the source edge transparently');
assert.equal(render()[7], 255, 'Wasm perspective command applies the quadrilateral mapping');
command({ op: 'undo' });
command({ op: 'add_group', name: 'Group' });
const group = state().layers.at(-1);
assert.equal(group.group, true);
command({ op: 'layer', index: 0, parent: group.id, offset_x: 2 });
assert.equal(state().layers[0].parent, group.id);
assert.equal(state().layers[0].offset_x, 2);
command({ op: 'layer', index: 0, ungroup: true, offset_x: 0 });
command({ op: 'delete_layer', index: state().layers.length - 1 });
command({ op: 'color_profile', profile: 'display_p3' });
assert.equal(state().profile, 'display_p3');
command({ op: 'color_profile', profile: 'srgb', convert: true });
assert.equal(state().profile, 'srgb');
command({ op: 'select_rectangle', horizontal: 4, vertical: 4, right: 8, bottom: 8 });
command({ op: 'cut' });
assert.equal(render()[(5 * 32 + 5) * 4 + 3], 0);
command({ op: 'paste', horizontal: 12, vertical: 8 });
assert.equal(state().layers.length, 2);
command({ op: 'text', as_layer: true, content: 'ZIG', size: 7, font_family: 'monospace', bold: true, italic: true, alignment: 'right' });
assert.equal(state().layers[2].text.content, 'ZIG');
assert.equal(state().layers[2].text.font_family, 'monospace');
assert.equal(state().layers[2].text.bold, true);
assert.equal(state().layers[2].text.italic, true);
assert.equal(state().layers[2].text.alignment, 'right');
command({ op: 'add_group', name: 'Parent' });
const parent = state().layers.at(-1);
command({ op: 'layer', index: 2, parent: parent.id });
command({ op: 'layer', index: 2, locked: true });
check(wasm.pz_encode(0));
const project = result();
input(project, (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().layers[2].text.content, 'ZIG');
assert.equal(state().layers[2].text.font_family, 'monospace');
assert.equal(state().layers[2].text.bold, true);
assert.equal(state().layers[2].text.italic, true);
assert.equal(state().layers[2].text.alignment, 'right');
assert.equal(state().layers[2].locked, true);
assert.equal(state().layers[2].parent, parent.id);
assert.equal(state().layers.at(-1).group, true);
assert.equal(state().undo, 0);
command({ op: 'layer', index: 2, ungroup: true });
command({ op: 'delete_layer', index: state().layers.length - 1 });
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
const historyParent = state().history_id;
command({ op: 'rectangle', horizontal: 1, vertical: 1, right: 2, bottom: 2, filled: true });
const branchedHistory = state().history_nodes;
assert.ok(branchedHistory.filter((node) => node.parent === historyParent).length >= 2, 'new edit retains the abandoned redo branch');
assert.ok(branchedHistory.some((node) => node.tiles > 0), 'history records changed tiles');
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
check(wasm.pz_encode(6));
const jpeg = result();
assert.deepEqual([...jpeg.slice(0, 2)], [0xff, 0xd8]);
assert.deepEqual([...jpeg.slice(-2)], [0xff, 0xd9]);
input(jpeg, (pointer, length) => assert.equal(wasm.pz_open(pointer, length), 0));
assert.match(new TextDecoder().decode(result()), /UnsupportedJpeg/);
assert.equal(state().width, 32);
input(new TextEncoder().encode('8BPS'), (pointer, length) => assert.equal(wasm.pz_open(pointer, length), 0));
assert.equal(state().width, 32);
check(wasm.pz_history_thumbnail(state().history_id));
assert.ok(result().length > 0, 'history thumbnails are exposed over the Wasm ABI');
input(new TextEncoder().encode('{"op":"unknown"}'), (pointer, length) => assert.equal(wasm.pz_apply(pointer, length, 0, 0), 0));
assert.equal(state().width, 32);
wasm.pz_dispose();
assert.equal(wasm.pz_length(), 0);
console.log('PASS: WebAssembly ABI, OpenRaster layers/rendering/rasterized text, atomic import errors, preview, histogram, levels, clipboard, project, four round-trip codecs, JPEG export and disposal');
