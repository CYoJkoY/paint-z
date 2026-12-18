const encoder = new TextEncoder();
const decoder = new TextDecoder();
const response = await fetch('paint-z.wasm');
const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
const wasm = instance.exports;
let inputPointer = 0;
let inputLength = 0;
let opened = false;

function resultBytes() {
  return new Uint8Array(wasm.memory.buffer, wasm.pz_result(), wasm.pz_length()).slice();
}

function histogram(pixels) {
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
    const bytes = encoder.encode(JSON.stringify(data.command));
    inputPointer = wasm.pz_alloc(bytes.length);
    inputLength = bytes.length;
    if (!inputPointer) throw new Error('预览内存不足');
    new Uint8Array(wasm.memory.buffer, inputPointer, inputLength).set(bytes);
    if (!wasm.pz_preview(inputPointer, inputLength, 0, 0)) throw new Error(decoder.decode(resultBytes()));
    const pixels = resultBytes();
    const bins = data.command.stages ? histogram(pixels) : undefined;
    self.postMessage({ width: data.width, height: data.height, pixels, histogram: bins, session: data.session, sequence: data.sequence }, [pixels.buffer]);
  } catch (error) {
    self.postMessage({ error: error.message, session: data.session, sequence: data.sequence });
  } finally {
    if (inputPointer) wasm.pz_free(inputPointer, inputLength);
    inputPointer = inputLength = 0;
  }
};
