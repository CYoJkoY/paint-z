const encoder = new TextEncoder();
const decoder = new TextDecoder();
const response = await fetch('paint-z.wasm');
const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
const wasm = instance.exports;
let inputPointer = 0;
let inputLength = 0;

function resultBytes() {
  return new Uint8Array(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length()).slice();
}

self.onmessage = ({ data }) => {
  try {
    const projectPointer = wasm.pz_alloc(data.project.byteLength);
    if (!projectPointer) throw new Error('预览内存不足');
    new Uint8Array(wasm.memory.buffer, projectPointer, data.project.byteLength).set(new Uint8Array(data.project));
    const opened = wasm.pz_open_preview_snapshot(projectPointer, data.project.byteLength);
    wasm.pz_free(projectPointer, data.project.byteLength);
    if (!opened) throw new Error(decoder.decode(resultBytes()));
    const bytes = encoder.encode(JSON.stringify(data.command));
    inputPointer = wasm.pz_alloc(bytes.length);
    inputLength = bytes.length;
    if (!inputPointer) throw new Error('预览内存不足');
    new Uint8Array(wasm.memory.buffer, inputPointer, inputLength).set(bytes);
    if (!wasm.pz_apply(inputPointer, inputLength, 0, 0) || !wasm.pz_render()) throw new Error(decoder.decode(resultBytes()));
    const pixels = resultBytes();
    let histogram;
    if (data.command.stages) {
      if (!wasm.pz_histogram()) throw new Error(decoder.decode(resultBytes()));
      histogram = JSON.parse(decoder.decode(resultBytes()));
    }
    self.postMessage({ width: data.width, height: data.height, pixels, histogram }, [pixels.buffer]);
  } catch (error) {
    self.postMessage({ error: error.message });
  } finally {
    if (inputPointer) wasm.pz_free(inputPointer, inputLength);
    inputPointer = inputLength = 0;
    wasm.pz_dispose();
  }
};
