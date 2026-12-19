import assert from 'node:assert/strict';
import { histogram } from '../web/histogram.js';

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

let seed = 0x243f6a88;
const pixels = new Uint8Array(4096 * 4);
for (let index = 0; index < pixels.length; index += 1) {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  pixels[index] = seed >>> 24;
}

assert.deepEqual(histogram(pixels), referenceHistogram(pixels));
const rgbHistogram = histogram(pixels, false);
const expectedRgbHistogram = referenceHistogram(pixels);
expectedRgbHistogram.luminance.fill(0);
assert.deepEqual(rgbHistogram, expectedRgbHistogram);
assert.deepEqual(histogram(new Uint8Array()), referenceHistogram(new Uint8Array()));
const transparentHeavy = new Uint8Array([220, 80, 14, 0, 12, 240, 65, 1, 220, 80, 14, 255, 90, 170, 250, 0]);
assert.deepEqual(histogram(transparentHeavy), referenceHistogram(transparentHeavy));
const transparentRgbHistogram = histogram(transparentHeavy, false);
const expectedTransparentRgbHistogram = referenceHistogram(transparentHeavy);
expectedTransparentRgbHistogram.luminance.fill(0);
assert.deepEqual(transparentRgbHistogram, expectedTransparentRgbHistogram);
const unaligned = new Uint8Array(pixels.length + 1);
unaligned.set(pixels, 1);
assert.deepEqual(histogram(unaligned.subarray(1)), referenceHistogram(pixels));
const unalignedRgbHistogram = histogram(unaligned.subarray(1), false);
assert.deepEqual(unalignedRgbHistogram, expectedRgbHistogram);
assert.deepEqual(histogram(pixels.subarray(0, pixels.length - 1)), referenceHistogram(pixels.subarray(0, pixels.length - 1)));
const overUint32Capacity = new Uint8Array(16_843_010 * 4);
for (let offset = 0; offset < overUint32Capacity.length; offset += 4) {
  overUint32Capacity[offset] = 7;
  overUint32Capacity[offset + 1] = 11;
  overUint32Capacity[offset + 2] = 13;
  overUint32Capacity[offset + 3] = 255;
}
const largeHistogram = histogram(overUint32Capacity);
assert.equal(largeHistogram.red[7], 4_294_967_550);
assert.equal(largeHistogram.total_weight, 4_294_967_550);
const largeRgbHistogram = histogram(overUint32Capacity, false);
assert.equal(largeRgbHistogram.red[7], 4_294_967_550);
assert.equal(largeRgbHistogram.total_weight, 4_294_967_550);
assert.equal(largeRgbHistogram.luminance.reduce((sum, count) => sum + count, 0), 0);
console.log('PASS: preview histogram matches the reference for random, transparent-heavy, and large RGBA pixels');
