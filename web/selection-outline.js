export function buildSelectionOutline(mask, width, height, bounds, createPath = () => new Path2D()) {
  const path = createPath();
  if (!bounds) return path;
  const contains = (horizontal, vertical) => horizontal >= 0 && vertical >= 0 && horizontal < width && vertical < height && mask[vertical * width + horizontal] > 0;
  for (let row = bounds.top; row < bounds.bottom; row += 1) for (let column = bounds.left; column < bounds.right; column += 1) {
    if (!contains(column, row)) continue;
    if (!contains(column, row - 1)) { path.moveTo(column, row); path.lineTo(column + 1, row); }
    if (!contains(column, row + 1)) { path.moveTo(column, row + 1); path.lineTo(column + 1, row + 1); }
    if (!contains(column - 1, row)) { path.moveTo(column, row); path.lineTo(column, row + 1); }
    if (!contains(column + 1, row)) { path.moveTo(column + 1, row); path.lineTo(column + 1, row + 1); }
  }
  return path;
}
