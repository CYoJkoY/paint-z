export function histogram(pixels) {
  const bins = { red: Array(256).fill(0), green: Array(256).fill(0), blue: Array(256).fill(0), luminance: Array(256).fill(0), total_weight: 0 };
  for (let offset = 0; offset < pixels.length; offset += 4) {
    const red = pixels[offset];
    const green = pixels[offset + 1];
    const blue = pixels[offset + 2];
    const alpha = pixels[offset + 3];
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
