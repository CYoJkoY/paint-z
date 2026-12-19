import { histogram } from './histogram.js';

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const response = await fetch('paint-z.wasm');
const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
const wasm = instance.exports;
let inputPointer = 0;
let inputLength = 0;
let opened = false;
const strokePatchOperations = new Set(['stroke', 'pencil', 'erase', 'line']);

function resultBytes() {
  return new Uint8Array(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length()).slice();
}

self.onmessage = ({ data }) => {
  if (data.type === 'dispose') {
    wasm.pz_dispose();
    opened = false;
    return;
  }
  try {
    if (data.project) {
      const projectPointer = wasm.pz_alloc(data.project.byteLength);
      if (!projectPointer) throw new Error('预览内存不足');
      new Uint8Array(wasm.memory.buffer, projectPointer, data.project.byteLength).set(new Uint8Array(data.project));
      const status = wasm.pz_open_preview_snapshot(projectPointer, data.project.byteLength);
      wasm.pz_free(projectPointer, data.project.byteLength);
      if (!status) throw new Error(decoder.decode(resultBytes()));
      opened = true;
    }
    if (!opened) throw new Error('预览文档尚未初始化');
    const append = data.strokeFrame === 'append';
    const bytes = encoder.encode(JSON.stringify(append ? data.command.points : data.command));
    inputPointer = wasm.pz_alloc(bytes.length);
    inputLength = bytes.length;
    if (!inputPointer) throw new Error('预览内存不足');
    new Uint8Array(wasm.memory.buffer, inputPointer, inputLength).set(bytes);
    const patch = strokePatchOperations.has(data.command.op);
    const status = data.strokeFrame
      ? wasm.pz_preview_stroke_append(inputPointer, inputLength, append ? 0 : 1)
      : patch ? wasm.pz_preview_stroke_patch(inputPointer, inputLength) : wasm.pz_preview(inputPointer, inputLength, 0, 0);
    if (!status) throw new Error(decoder.decode(resultBytes()));
    let region;
    let pixels;
    if (patch) {
      const pointer = wasm.pz_result();
      const header = new DataView(wasm.memory.buffer, pointer, 16);
      region = {
        left: header.getUint32(0, true),
        top: header.getUint32(4, true),
        width: header.getUint32(8, true),
        height: header.getUint32(12, true),
      };
      pixels = new Uint8ClampedArray(wasm.memory.buffer, pointer + 16, wasm.pz_length() - 16).slice();
    } else {
      pixels = new Uint8ClampedArray(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length()).slice();
    }
    const bins = !patch && data.command.stages ? histogram(pixels, false) : undefined;
    self.postMessage({ width: data.width, height: data.height, pixels, region, append, histogram: bins, session: data.session, sequence: data.sequence }, [pixels.buffer]);
  } catch (error) {
    self.postMessage({ error: error.message, session: data.session, sequence: data.sequence });
  } finally {
    if (inputPointer) wasm.pz_free(inputPointer, inputLength);
    inputPointer = inputLength = 0;
  }
};
