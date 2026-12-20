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
function previewStrokePatch(command) {
  input(new TextEncoder().encode(JSON.stringify(command)), (pointer, length) => check(wasm.pz_preview_stroke_patch(pointer, length)));
  return readStrokePatch();
}
function readStrokePatch() {
  const bytes = result();
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const region = { left: view.getUint32(0, true), top: view.getUint32(4, true), width: view.getUint32(8, true), height: view.getUint32(12, true) };
  return { region, pixels: bytes.slice(16) };
}
function state() { check(wasm.pz_state()); return JSON.parse(new TextDecoder().decode(result())); }
function render() { check(wasm.pz_render()); return result(); }

command({ op: 'new', width: 32, height: 24 });
const previewSource = render();
const previewHistory = state().undo;
const previewStroke = { op: 'stroke', points: [{ horizontal: 4, vertical: 5 }, { horizontal: 12, vertical: 9 }], diameter: 8, color: '#ffffff' };
command(previewStroke, true);
const fullStrokePreview = result();
const strokePatch = previewStrokePatch(previewStroke);
assert.ok(strokePatch.region.width > 0 && strokePatch.region.height > 0, 'stroke preview returns a changed region');
assert.equal(strokePatch.pixels.length, strokePatch.region.width * strokePatch.region.height * 4, 'stroke preview region has packed RGBA bytes');
for (let row = 0; row < strokePatch.region.height; row += 1) {
  const sourceStart = ((strokePatch.region.top + row) * 32 + strokePatch.region.left) * 4;
  const patchStart = row * strokePatch.region.width * 4;
  assert.deepEqual(strokePatch.pixels.slice(patchStart, patchStart + strokePatch.region.width * 4), fullStrokePreview.slice(sourceStart, sourceStart + strokePatch.region.width * 4), 'stroke preview region matches full preview');
}
assert.deepEqual(render(), previewSource, 'stroke patch preview does not modify the source document');
assert.equal(state().undo, previewHistory, 'stroke patch preview does not append a history node');
const emptyPatch = previewStrokePatch({ op: 'stroke', points: [], diameter: 8, color: '#ffffff' });
assert.deepEqual(emptyPatch.region, { left: 0, top: 0, width: 0, height: 0 }, 'unchanged stroke preview returns an empty region');
assert.equal(emptyPatch.pixels.length, 0, 'unchanged stroke preview returns no pixel payload');
for (const [label, edgeStroke] of Object.entries({
  'canvas edge': { op: 'stroke', points: [{ horizontal: 30, vertical: 22 }], diameter: 10, color: '#00ff00' },
  'outside canvas': { op: 'stroke', points: [{ horizontal: -40, vertical: -40 }], diameter: 6, color: '#00ff00' },
})) {
  command(edgeStroke, true);
  const fullEdgePreview = result();
  const edgePatch = previewStrokePatch(edgeStroke);
  assert.ok(edgePatch.region.left + edgePatch.region.width <= 32 && edgePatch.region.top + edgePatch.region.height <= 24, `${label} patch stays inside the canvas`);
  for (let row = 0; row < edgePatch.region.height; row += 1) {
    const sourceStart = ((edgePatch.region.top + row) * 32 + edgePatch.region.left) * 4;
    const patchStart = row * edgePatch.region.width * 4;
    assert.deepEqual(edgePatch.pixels.slice(patchStart, patchStart + edgePatch.region.width * 4), fullEdgePreview.slice(sourceStart, sourceStart + edgePatch.region.width * 4), `${label} patch matches the full preview`);
  }
}
input(new TextEncoder().encode(JSON.stringify({ op: 'gradient', horizontal: 0, vertical: 0, right: 8, bottom: 8 })), (pointer, length) => {
  assert.equal(wasm.pz_preview_stroke_patch(pointer, length), 0, 'non-stroke operations are rejected by the region preview');
});

function testIncrementalStrokes() {
  const width = 139;
  const height = 74;
  command({ op: 'new', width, height });
  command({ op: 'rectangle', horizontal: 0, vertical: 0, right: width, bottom: height, filled: true, color: '#406080' });
  command({ op: 'add_layer', name: 'Offset preview target' });
  command({ op: 'rectangle', horizontal: 0, vertical: 0, right: width, bottom: height, filled: true, color: '#a032507a' });
  command({ op: 'layer', index: 1, offset_x: 7, offset_y: -4, mode: 'multiply', opacity: 169 });
  command({ op: 'select_rectangle', horizontal: 9, vertical: 4, right: 130, bottom: 66 });
  command({ op: 'select_feather', radius: 4 });
  const source = render();
  const history = state().undo;
  const points = [
    { horizontal: 124.25, vertical: 44, pressure: 1 },
    { horizontal: 124.625, vertical: 44, pressure: 0.05 },
    { horizontal: 108, vertical: 35, pressure: 0.6 },
    { horizontal: 28, vertical: 32, pressure: 0.45 },
    { horizontal: 123, vertical: 43, pressure: 0.8 },
    { horizontal: -20, vertical: 62, pressure: 0.9 },
    { horizontal: -60, vertical: 84, pressure: 0.6 },
  ];
  function incremental(value, start) {
    input(new TextEncoder().encode(JSON.stringify(value)), (pointer, length) => check(wasm.pz_preview_stroke_append(pointer, length, start)));
    return readStrokePatch();
  }
  for (const op of ['stroke', 'pencil', 'erase']) {
    const settings = { op, color: '#bbd020a0', diameter: 25, hardness: 0.31, opacity: 151 };
    const image = source.slice();
    let previous = 0;
    for (const end of [1, 2, 4, 4, 6, 7]) {
      const added = points.slice(previous, end);
      const { region, pixels } = incremental(previous ? added : { ...settings, points: added }, previous ? 0 : 1);
      if (end === previous) assert.equal(pixels.length, 0, 'an empty append leaves the previous preview intact');
      for (let row = 0; row < region.height; row++) {
        image.set(pixels.subarray(row * region.width * 4, (row + 1) * region.width * 4), ((region.top + row) * width + region.left) * 4);
      }
      command({ ...settings, points: points.slice(0, end) }, true);
      assert.deepEqual(image, result(), `${op} preview at ${end} points matches a fresh full-prefix render`);
      previous = end;
    }
  }
  assert.deepEqual(render(), source, 'incremental previews do not mutate the source document');
  assert.equal(state().undo, history, 'incremental previews do not append history nodes');
  assert.throws(() => incremental([{ ...points[0], pressure: 2 }], 0), /InvalidPressure/);
  assert.throws(() => incremental([points[0]], 0), /NoLiveStroke/, 'a failed append discards the invalid draft');
  incremental({ op: 'stroke', points: points.slice(0, 2) }, 1);
  command({ op: 'layer', index: 1, locked: true });
  assert.throws(() => incremental([points[2]], 0), /NoLiveStroke/, 'document edits invalidate the live draft');
  assert.throws(() => incremental({ op: 'stroke', points: [points[0]] }, 1), /LayerLocked/);
}
testIncrementalStrokes();
command({ op: 'new', width: 32, height: 24 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 32, bottom: 24, filled: true, color: '#ff0000' });
command({ op: 'add_layer', name: 'Stamp target' });
command({ op: 'clone_stamp', points: [{ horizontal: 20, vertical: 20 }], horizontal: -20, vertical: -20, diameter: 1, sample_merged: true });
assert.equal(render()[(20 * 32 + 20) * 4], 255, 'clone stamp can sample the visible composite');
command({ op: 'undo' });
command({ op: 'add_layer', name: 'Stamp reference' });
command({ op: 'rectangle', horizontal: 4, vertical: 4, right: 8, bottom: 8, filled: true, color: '#00ff00' });
const reference = state().layers[state().active].id;
command({ op: 'layer', index: 2, visible: false, locked: true });
command({ op: 'layer', index: 1 });
const beforeReference = state().undo;
command({ op: 'clone_stamp', points: [{ horizontal: 10.5, vertical: 10.5 }], horizontal: -6, vertical: -6, diameter: 1, sample_layer_id: reference }, true);
assert.equal(render()[(10 * 32 + 10) * 4 + 1], 0, 'a preview does not commit the reference sample');
command({ op: 'clone_stamp', points: [{ horizontal: 10.5, vertical: 10.5 }], horizontal: -6, vertical: -6, diameter: 1, sample_layer_id: reference });
assert.deepEqual([...render().slice((10 * 32 + 10) * 4, (10 * 32 + 10) * 4 + 3)], [0, 255, 0], 'clone stamp samples a hidden reference layer by ID');
assert.equal(state().undo, beforeReference + 1);
command({ op: 'undo' });
assert.equal(render()[(10 * 32 + 10) * 4 + 1], 0);
assert.throws(() => command({ op: 'clone_stamp', points: [{ horizontal: 10, vertical: 10 }], diameter: 1, sample_layer_id: reference, sample_merged: true }), /ConflictingSampleSources/);
assert.throws(() => command({ op: 'clone_stamp', points: [{ horizontal: 10, vertical: 10 }], diameter: 1, sample_layer_id: 99 }), /InvalidLayer/);
assert.equal(state().undo, beforeReference, 'failed stamps leave no history entry');
command({ op: 'layer', index: 2, visible: true, locked: false });
command({ op: 'delete_layer', index: 2 });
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
check(wasm.pz_render_refresh());
const refreshPixels = result();
check(wasm.pz_histogram());
const bins = JSON.parse(new TextDecoder().decode(result()));
assert.ok(bins.red[255] > 0);
assert.equal(bins.total_weight, 32 * 24 * 255);
check(wasm.pz_render_refresh_mode(1));
check(wasm.pz_histogram());
assert.deepEqual(JSON.parse(new TextDecoder().decode(result())), bins);
check(wasm.pz_render_refresh_rgb());
assert.deepEqual(result(), refreshPixels);
check(wasm.pz_histogram_rgb());
const rgbBins = JSON.parse(new TextDecoder().decode(result()));
for (const channel of ['red', 'green', 'blue']) {
  assert.equal(rgbBins[channel].length, 256);
  assert.deepEqual(rgbBins[channel], bins[channel]);
  assert.equal(rgbBins[channel].reduce((sum, count) => sum + count, 0), bins.total_weight);
}
assert.equal(rgbBins.total_weight, bins.total_weight);
assert.deepEqual(rgbBins.luminance, Array(256).fill(0));
assert.equal(bins.luminance.reduce((sum, count) => sum + count, 0), bins.total_weight);
check(wasm.pz_histogram());
assert.deepEqual(JSON.parse(new TextDecoder().decode(result())), bins, 'recompute full bins after RGB refresh');
assert.deepEqual(render(), refreshPixels, 'combined refresh produces the same pixels as a normal render');
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 32, bottom: 24, filled: true, color: '#000e4c' });
for (const read of [wasm.pz_histogram_rgb, wasm.pz_histogram]) {
  check(read());
  const edited = JSON.parse(new TextDecoder().decode(result()));
  assert.equal(edited.red[0], bins.total_weight);
  assert.equal(edited.green[14], bins.total_weight);
  assert.equal(edited.blue[76], bins.total_weight);
  assert.equal(edited.luminance[15], read === wasm.pz_histogram ? bins.total_weight : 0);
}
const curvePoints = new Uint8Array([0, 0, 128, 192, 255, 255]);
input(curvePoints, (pointer, length) => check(wasm.pz_curve_table(pointer, length)));
const curveLookup = result();
assert.equal(curveLookup[0], 0);
assert.equal(curveLookup[128], 192);
assert.equal(curveLookup[255], 255);
input(new Uint8Array([0, 0, 128, 192, 128, 200]), (pointer, length) => {
  assert.equal(wasm.pz_curve_table(pointer, length), 0, 'curve table rejects unordered input points');
});
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 32, bottom: 24, filled: true, color: '#808080' });
check(wasm.pz_render_refresh_mode(0));
check(wasm.pz_histogram());
const uncachedBins = JSON.parse(new TextDecoder().decode(result()));
assert.equal(uncachedBins.red[128], 32 * 24 * 255, 'histogram after composite-only refresh is not stale');
check(wasm.pz_histogram_rgb());
const uncachedRgbBins = JSON.parse(new TextDecoder().decode(result()));
assert.equal(uncachedRgbBins.red[128], 32 * 24 * 255, 'RGB histogram after composite-only refresh is not stale');
assert.deepEqual(uncachedRgbBins.luminance, Array(256).fill(0));
check(wasm.pz_levels_table(64, 192, 2));
const levelsLookup = result();
assert.equal(levelsLookup.length, 256);
assert.equal(levelsLookup[128], 180);
assert.equal(wasm.pz_levels_table(256, 255, 1), 0);
assert.equal(wasm.pz_levels_table(96, 96, 1), 0);
const adjustmentHistory = state().undo;
const curveStage = (channel, input, output) => ({ kind: 'curves', options: { channel, curve: [
  { input: 0, output: 0 }, { input, output }, { input: 255, output: 255 },
] } });
const adjustments = { op: 'effect', stages: [
  { kind: 'levels', options: { black: 64, white: 192, gamma: 2 } },
  curveStage('rgb', levelsLookup[128], 100), curveStage('red', 100, 120),
  curveStage('green', 100, 90), curveStage('blue', 100, 210),
] };
command(adjustments, true);
const adjustedPreview = result();
assert.deepEqual([...adjustedPreview.slice(0, 4)], [120, 90, 210, 255]);
assert.equal(state().undo, adjustmentHistory);
const repeatedPreview = (() => { command(adjustments, true); return result(); })();
assert.deepEqual(repeatedPreview, adjustedPreview, 'repeated previews start from the unchanged source document');
assert.equal(state().undo, adjustmentHistory, 'preview rendering does not append a history node');
command(adjustments);
assert.deepEqual(render(), adjustedPreview);
assert.equal(state().undo, adjustmentHistory + 1);
command({ op: 'undo' });
assert.deepEqual([...render().slice(0, 4)], [128, 128, 128, 255]);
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
assert.equal(wasm.pz_encode(9), 0, 'PDN export rejects groups unless they are rasterized');
assert.match(new TextDecoder().decode(result()), /UnsupportedPdnGroups/);
check(wasm.pz_encode(10));
input(result(), (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().layers.some((layer) => layer.group), true, 'PSD keeps the group structure');
input(project, (pointer, length) => check(wasm.pz_open(pointer, length)));
check(wasm.pz_encode(11));
input(result(), (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().layers.length, 3, 'the group is merged into one bitmap layer');
assert.equal(state().layers.some((layer) => layer.group), false);
input(project, (pointer, length) => check(wasm.pz_open(pointer, length)));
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
input(jpeg, (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().width, 32);
assert.equal(state().height, 24);
check(wasm.pz_encode(7));
const gif = result();
assert.equal(new TextDecoder().decode(gif.slice(0, 6)), 'GIF89a');
input(gif, (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.equal(state().width, 32);
assert.equal(state().height, 24);
const beforeWebp = render();
check(wasm.pz_encode(8));
const webp = result();
assert.equal(new TextDecoder().decode(webp.slice(8, 16)), 'WEBPVP8L');
input(webp, (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.deepEqual(render(), beforeWebp);
input(webp.slice(0, -1), (pointer, length) => assert.equal(wasm.pz_open(pointer, length), 0));
assert.deepEqual(render(), beforeWebp);
input(new TextEncoder().encode('8BPS'), (pointer, length) => assert.equal(wasm.pz_open(pointer, length), 0));
assert.equal(state().width, 32);
command({ op: 'new', width: 70, height: 40 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 70, bottom: 40, filled: true, color: '#3a7bd5' });
command({ op: 'select_rectangle', horizontal: 33, vertical: 5, right: 69, bottom: 38 });
command({ op: 'select_feather', radius: 3 });
check(wasm.pz_mask());
const featherMask = result();
assert.ok(featherMask.some((alpha) => alpha > 0 && alpha < 255));
const featherWeight = featherMask.reduce((sum, alpha) => sum + alpha, 0);
check(wasm.pz_render_refresh_rgb());
check(wasm.pz_histogram_rgb());
const featherRgb = JSON.parse(new TextDecoder().decode(result()));
assert.equal(featherRgb.total_weight, featherWeight);
assert.equal(featherRgb.red[0x3a], featherWeight);
assert.deepEqual(featherRgb.luminance, Array(256).fill(0));
check(wasm.pz_histogram());
const featherFull = JSON.parse(new TextDecoder().decode(result()));
assert.equal(featherFull.luminance.reduce((sum, count) => sum + count, 0), featherWeight);
assert.deepEqual({ ...featherFull, luminance: featherRgb.luminance }, featherRgb);
check(wasm.pz_histogram_rgb());
assert.deepEqual(JSON.parse(new TextDecoder().decode(result())), featherRgb);
const roundTripState = state();
const roundTripRender = render();
check(wasm.pz_encode(0));
input(result(), (pointer, length) => check(wasm.pz_open(pointer, length)));
assert.deepEqual(state().bounds, roundTripState.bounds, 'project round trip keeps the selection bounds');
assert.deepEqual(state().layers.map((layer) => layer.thumbnail), roundTripState.layers.map((layer) => layer.thumbnail));
assert.deepEqual(render(), roundTripRender, 'project round trip keeps every pixel including partial tile edges');
command({ op: 'new', width: 32, height: 24 });
command({ op: 'rectangle', right: 32, bottom: 24, filled: true, color: '#225588' });
check(wasm.pz_history_thumbnail(state().history_id));
assert.ok(result().length > 0, 'history thumbnails are exposed over the Wasm ABI');
input(new TextEncoder().encode('{"op":"unknown"}'), (pointer, length) => assert.equal(wasm.pz_apply(pointer, length, 0, 0), 0));
assert.equal(state().width, 32);
command({ op: 'new', width: 4, height: 4 });
command({ op: 'rectangle', right: 4, bottom: 4, filled: true, color: '#225588' });
command({ op: 'copy' });
const blueDocument = render();
const blueBranch = state().history_id;
command({ op: 'undo' });
command({ op: 'rectangle', right: 4, bottom: 4, filled: true, color: '#dd6644' });
const redHistory = state().history_nodes;
assert.equal(wasm.pz_select(wasm.pz_document_limit(), 0, 0), 0);
assert.equal(wasm.pz_max_pixels(), 64 * 1024 * 1024, 'the canvas pixel limit is exported for the web UI');
input(new TextEncoder().encode('{"op":"new","width":8192,"height":8193}'), (pointer, length) => assert.equal(wasm.pz_apply(pointer, length, 0, 0), 0));
assert.match(new TextDecoder().decode(result()), /InvalidDimensions/, 'one pixel over the exported limit is rejected');
input(new TextEncoder().encode('8BPS'), (pointer, length) => assert.equal(wasm.pz_select(5, pointer, length), 0));
assert.equal(wasm.pz_snapshot(5), 0, 'failed open leaves no session behind');
assert.deepEqual(state().history_nodes, redHistory);
check(wasm.pz_select(5, 0, 0));
command({ op: 'new', width: 4, height: 4 });
command({ op: 'paste' });
assert.deepEqual(render(), blueDocument, 'clipboard follows the active tab');
command({ op: 'undo' });
check(wasm.pz_snapshot(0));
const redSnapshot = result();
assert.equal(state().redo, 1, 'saving another tab does not switch documents');
check(wasm.pz_select(0, 0, 0));
input(redSnapshot, (pointer, length) => assert.equal(wasm.pz_select(0, pointer, length), 0));
assert.deepEqual(state().history_nodes, redHistory);
command({ op: 'history_jump', history_id: blueBranch });
assert.deepEqual(render(), blueDocument);
assert.equal(wasm.pz_close(0), 0, 'must select a successor before closing');
check(wasm.pz_select(5, 0, 0));
check(wasm.pz_close(0));
command({ op: 'redo' });
assert.deepEqual(render(), blueDocument);
input(redSnapshot, (pointer, length) => check(wasm.pz_select(0, pointer, length)));
assert.equal(state().undo, 0, 'a reused slot starts a fresh tree');
assert.deepEqual([...render().slice(0, 4)], [221, 102, 68, 255]);
command({ op: 'new', width: 3, height: 2 });
command({ op: 'add_layer', name: 'Imported source' });
command({ op: 'rectangle', right: 3, bottom: 2, filled: true, color: '#44aa66' });
check(wasm.pz_encode(5));
const layeredImport = result();
command({ op: 'new', width: 2, height: 2 });
const beforeLayerImport = state();
input(layeredImport, (pointer, length) => check(wasm.pz_import_layers(pointer, length)));
assert.equal(state().layers.length, 3);
assert.equal(state().layers[2].name, 'Imported source');
assert.deepEqual([...render().slice((1 * 2 + 1) * 4, (1 * 2 + 1) * 4 + 3)], [68, 170, 102], 'layer import clips to the target canvas');
assert.equal(state().undo, beforeLayerImport.undo + 1, 'all imported layers share one history step');
const beforeBadLayerImport = state();
const beforeBadLayerPixels = render();
input(layeredImport.subarray(0, layeredImport.length - 1), (pointer, length) => assert.equal(wasm.pz_import_layers(pointer, length), 0));
assert.deepEqual(state(), beforeBadLayerImport, 'failed layer import leaves state and history intact');
assert.deepEqual(render(), beforeBadLayerPixels);
command({ op: 'undo' });
assert.equal(state().layers.length, 1, 'imported stack is undone as one edit');
command({ op: 'new', width: 4, height: 2 });
command({ op: 'rectangle', right: 2, bottom: 2, filled: true, color: '#ffffff' });
command({ op: 'add_layer', name: 'Clipped ink' });
command({ op: 'rectangle', right: 4, bottom: 2, filled: true, color: '#cc4411' });
command({ op: 'layer', clipping: true });
const clippedStack = render();
assert.deepEqual([...clippedStack.slice(0, 4)], [204, 68, 17, 255]);
assert.equal(clippedStack[15], 0);
check(wasm.pz_encode(10));
const clippedPsd = result();
command({ op: 'new', width: 4, height: 2 });
input(clippedPsd, (pointer, length) => check(wasm.pz_import_layers(pointer, length)));
assert.equal(state().layers[2].clipping, true);
assert.deepEqual(render(), clippedStack, 'PSD import preserves the clipping base');
command({ op: 'layer', index: 2, clipping: false });
assert.equal(render()[15], 255, 'the original ink outside the base remains editable');
command({ op: 'undo' });
assert.deepEqual(render(), clippedStack);
command({ op: 'new', width: 40, height: 6 });
command({ op: 'add_group', name: 'Negative offset group' });
const negativeGroup = state().layers[1].id;
command({ op: 'layer', index: 1, offset_x: -16 });
command({ op: 'add_layer', name: 'Visible pixel' });
command({ op: 'rectangle', horizontal: 32, vertical: 0, right: 33, bottom: 1, filled: true, color: '#e64628' });
command({ op: 'layer', index: 2, parent: negativeGroup, offset_x: -16 });
command({ op: 'text', as_layer: true, content: 'Visible', horizontal: 32, vertical: 1, size: 7, font_family: 'monospace', bold: true });
command({ op: 'layer', index: 3, parent: negativeGroup, offset_x: -16 });
const sourceComposite = render();
assert.deepEqual([...sourceComposite.slice(0, 4)], [230, 70, 40, 255], 'the reference pixel sits above the text');
assert.deepEqual([...sourceComposite.slice(40 * 4, 41 * 4)], [32, 32, 32, 255], 'the first glyph is visible');
check(wasm.pz_encode(0));
const negativelyOffset = result();
command({ op: 'new', width: 8, height: 6 });
input(negativelyOffset, (pointer, length) => check(wasm.pz_import_layers(pointer, length)));
const importedComposite = render();
for (let row = 0; row < 6; row++) {
  assert.deepEqual(importedComposite.slice(row * 32, (row + 1) * 32), sourceComposite.slice(row * 160, row * 160 + 32), `visible row ${row} after import`);
}
assert.equal(state().layers[2].group, true);
assert.equal(state().layers[3].offset_x, 16);
assert.equal(state().layers[4].offset_x, 16);
assert.equal(state().layers[4].text.horizontal, 0, 'editable text anchor follows the cropped pixel window');
assert.equal(state().undo, 1);
command({ op: 'undo' });
assert.equal(state().layers.length, 1, 'negative offset import is one undoable transaction');
command({ op: 'redo' });
assert.deepEqual(render(), importedComposite, 'redo restores all imported pixels and group offsets');
command({ op: 'new', width: 17, height: 17 });
command({ op: 'gradient', horizontal: 8, vertical: 8, right: 16, bottom: 8, color: '#ffffff', secondary: '#000000', gradient_kind: 'radial' });
const radial = render();
assert.ok(radial[(8 * 17 + 8) * 4] > radial[(8 * 17 + 12) * 4], 'radial gradient brightens toward its start point');
assert.ok(radial[(8 * 17 + 12) * 4] > radial[(8 * 17 + 16) * 4], 'radial gradient keeps falling outward');
command({ op: 'new', width: 16, height: 1 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 16, bottom: 1, filled: true, color: '#3677c8' });
command({ op: 'gradient', horizontal: 0, vertical: 0, right: 16, bottom: 0, color: '#ffffff', secondary: '#000000' });
const opaqueGradient = render();
assert.deepEqual([...opaqueGradient.slice(0, 4)], [247, 247, 247, 255], 'opaque gradient writes the interpolated colour at the first pixel centre');
assert.deepEqual([...opaqueGradient.slice(15 * 4, 16 * 4)], [8, 8, 8, 255], 'opaque gradient writes the interpolated colour at the last pixel centre');
command({ op: 'new', width: 17, height: 17 });
command({ op: 'gradient', horizontal: 8, vertical: 8, right: 16, bottom: 8, color: '#ffffff', secondary: '#000000', gradient_kind: 'reflected' });
const reflected = render();
assert.equal(reflected[(8 * 17 + 4) * 4], reflected[(8 * 17 + 11) * 4], 'reflected gradient mirrors around the start point');
assert.ok(reflected[(8 * 17 + 8) * 4] >= reflected[(8 * 17 + 4) * 4], 'reflected gradient peaks at the start point');
assert.throws(() => command({ op: 'gradient', horizontal: 0, vertical: 0, right: 16, bottom: 0, gradient_kind: 'spiral' }), /enum|Unknown field|tag/i);
const diamondRamp = { op: 'gradient', horizontal: 0, vertical: 0, right: 4, bottom: 0, gradient_kind: 'diamond', color: '#000000', secondary: '#ffffff' };
command({ ...diamondRamp, gradient_repeat: 'wrap' });
assert.equal(render()[3 * 4], 0, 'diamond wraps at the first boundary');
command({ ...diamondRamp, gradient_repeat: 'mirror' });
assert.equal(render()[3 * 4], 255, 'mirrored diamond reaches the last stop at the boundary');
assert.equal(render()[7 * 4], 0, 'mirrored diamond returns to the first stop');
assert.throws(() => command({ ...diamondRamp, gradient_repeat: 'unknown' }), /enum|Unknown field|tag/i);
command({ op: 'new', width: 16, height: 1 });
command({ op: 'gradient', horizontal: 0, vertical: 0, right: 16, bottom: 0, gradient_stops: [
  { position: 0, color: { red: 0, green: 0, blue: 0, alpha: 255 } },
  { position: 0.5, color: { red: 255, green: 0, blue: 0, alpha: 255 } },
  { position: 1, color: { red: 255, green: 255, blue: 255, alpha: 255 } },
], gradient_dither: true });
const stopRamp = render();
assert.equal(stopRamp[(8) * 4], 255, 'middle colour stop is reached at its position');
assert.ok(stopRamp[(8) * 4 + 1] < stopRamp[(15) * 4 + 1], 'ramp continues through later stops');
assert.throws(() => command({ op: 'gradient', horizontal: 0, vertical: 0, right: 16, bottom: 0, gradient_stops: [{ position: 0, color: { red: 0, green: 0, blue: 0, alpha: 255 } }] }), /InvalidGradientStops/);
command({ op: 'new', width: 16, height: 1 });
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 16, bottom: 1, filled: true, color: '#785a3c' });
command({ op: 'gradient', horizontal: 0, vertical: 0, right: 16, bottom: 0, color: '#ff0000ff', secondary: '#ff0000ff', gradient_transparency: true });
const faded = render();
assert.deepEqual([...faded.slice(0, 3)], [120, 90, 60], 'transparency gradient keeps the layer colour at the opaque end');
assert.ok(faded[3] >= 240, 'transparency gradient keeps alpha near the opaque end');
assert.ok(faded[15 * 4 + 3] <= 16, 'transparency gradient clears alpha at the transparent end');
assert.deepEqual([...faded.slice(8 * 4, 8 * 4 + 3)], [120, 90, 60], 'transparency gradient never recolours pixels');
assert.ok(faded[8 * 4 + 3] > 0 && faded[8 * 4 + 3] < 255, 'transparency gradient ramps alpha in between');
command({ op: 'rectangle', horizontal: 0, vertical: 0, right: 16, bottom: 1, filled: true, color: '#785a3c' });
command({ op: 'gradient', horizontal: 0, vertical: 0, right: 16, bottom: 0, color: '#ff0000ff', secondary: '#ff0000ff', gradient_transparency: true, gradient_reverse: true });
const reversed = render();
assert.ok(reversed[0 * 4 + 3] <= 16, 'reverse fades to transparent at the start');
assert.ok(reversed[15 * 4 + 3] >= 240, 'reverse keeps full alpha at the far end');
command({ op: 'new', width: 8, height: 8 });
command({ op: 'select_rectangle', horizontal: 2, vertical: 2, right: 6, bottom: 6 });
command({ op: 'select_feather', radius: 2 });
command({ op: 'gradient', horizontal: 0, vertical: 0, right: 8, bottom: 0, color: '#ffffff', secondary: '#ffffff' });
assert.ok(render()[(4 * 8 + 4) * 4 + 3] > 0, 'gradient fills the feathered selection core');
assert.ok(render()[(4 * 8 + 2) * 4 + 3] > render()[(4 * 8 + 0) * 4 + 3], 'gradient follows the feathered selection ramp');
assert.ok(render()[(0 * 8 + 0) * 4 + 3] < 32, 'gradient fades to near-nothing outside the feathered selection');
wasm.pz_dispose();
assert.equal(wasm.pz_length(), 0);
console.log('PASS: WebAssembly ABI, layered import/rollback, OpenRaster rendering, rasterized text, preview, histogram, levels, clipboard, project, codecs, JPEG/GIF round trips and disposal');
