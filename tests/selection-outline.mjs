import assert from 'node:assert/strict';
import { buildSelectionOutline } from '../web/selection-outline.js';

function createPath() {
  const segments = [];
  return { segments, moveTo: (...point) => segments.push(['M', ...point]), lineTo: (...point) => segments.push(['L', ...point]) };
}

function reference(mask, width, height) {
  const path = createPath();
  const contains = (horizontal, vertical) => horizontal >= 0 && vertical >= 0 && horizontal < width && vertical < height && mask[vertical * width + horizontal] > 0;
  for (let row = 0; row < height; row += 1) for (let column = 0; column < width; column += 1) {
    if (!contains(column, row)) continue;
    if (!contains(column, row - 1)) { path.moveTo(column, row); path.lineTo(column + 1, row); }
    if (!contains(column, row + 1)) { path.moveTo(column, row + 1); path.lineTo(column + 1, row + 1); }
    if (!contains(column - 1, row)) { path.moveTo(column, row); path.lineTo(column, row + 1); }
    if (!contains(column + 1, row)) { path.moveTo(column + 1, row); path.lineTo(column + 1, row + 1); }
  }
  return path;
}

function fillRectangle(mask, width, left, top, right, bottom) {
  for (let row = top; row < bottom; row += 1) mask.fill(255, row * width + left, row * width + right);
}

const width = 19;
const height = 13;
const cases = [
  { mask: new Uint8Array(width * height), bounds: null },
  { mask: new Uint8Array(width * height), bounds: { left: 0, top: 0, right: width, bottom: height }, fill: (mask) => fillRectangle(mask, width, 0, 0, width, height) },
  { mask: new Uint8Array(width * height), bounds: { left: 2, top: 1, right: 16, bottom: 12 }, fill: (mask) => {
    fillRectangle(mask, width, 2, 1, 12, 10);
    mask[5 * width + 6] = 0;
    mask[11 * width + 15] = 255;
  } },
];

for (const { mask, bounds, fill } of cases) {
  fill?.(mask);
  const actual = buildSelectionOutline(mask, width, height, bounds, createPath);
  assert.deepEqual(actual.segments, reference(mask, width, height).segments);
}

const largeWidth = 4096;
const largeHeight = 4096;
const largeMask = new Uint8Array(largeWidth * largeHeight);
fillRectangle(largeMask, largeWidth, 2016, 2016, 2080, 2080);
let reads = 0;
const countedMask = new Proxy(largeMask, {
  get(target, property) {
    if (typeof property === 'string' && /^\d+$/.test(property)) reads += 1;
    return Reflect.get(target, property, target);
  },
});
const outline = buildSelectionOutline(countedMask, largeWidth, largeHeight, { left: 2016, top: 2016, right: 2080, bottom: 2080 }, createPath);
assert.equal(outline.segments.length, 64 * 4 * 2);
assert.ok(reads <= 64 * 64 * 5, `Selection outline read ${reads} mask pixels`);
assert.ok(reads < largeWidth * largeHeight / 100, `Selection outline scanned too much of the ${largeWidth}×${largeHeight} canvas`);
console.log(`PASS: selection outline matches full-scan reference; ${reads} mask reads for a 64×64 selection on ${largeWidth}×${largeHeight}`);
