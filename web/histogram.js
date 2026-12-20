function luminance(red, green, blue) {
  // Keep Math.round behavior when the exact weighted sum falls halfway between bins.
  const scale = 10000;
  const weighted = 2126 * red + 7152 * green + 722 * blue;
  if (weighted % scale === scale / 2) return Math.round(0.2126 * red + 0.7152 * green + 0.0722 * blue);
  return Math.floor((weighted + scale / 2) / scale);
}

export function histogram(pixels, includeLuminance = true) {
  const bins = { red: Array(256).fill(0), green: Array(256).fill(0), blue: Array(256).fill(0), luminance: Array(256).fill(0), total_weight: 0 };
  const littleEndian = new Uint8Array(new Uint32Array([1]).buffer)[0] === 1;
  const aligned = littleEndian && (pixels.byteOffset & 3) === 0 && (pixels.length & 3) === 0;
  if (aligned) {
    const words = new Uint32Array(pixels.buffer, pixels.byteOffset, pixels.length >>> 2);
    for (let index = 0; index < words.length; index += 1) {
      const word = words[index];
      const red = word & 255;
      const green = (word >>> 8) & 255;
      const blue = (word >>> 16) & 255;
      const alpha = word >>> 24;
      const luminanceValue = includeLuminance ? luminance(red, green, blue) : 0;
      bins.red[red] += alpha;
      bins.green[green] += alpha;
      bins.blue[blue] += alpha;
      if (includeLuminance) bins.luminance[luminanceValue] += alpha;
      bins.total_weight += alpha;
    }
  } else {
    for (let offset = 0; offset + 3 < pixels.length; offset += 4) {
      const red = pixels[offset];
      const green = pixels[offset + 1];
      const blue = pixels[offset + 2];
      const alpha = pixels[offset + 3];
      const luminanceValue = includeLuminance ? luminance(red, green, blue) : 0;
      bins.red[red] += alpha;
      bins.green[green] += alpha;
      bins.blue[blue] += alpha;
      if (includeLuminance) bins.luminance[luminanceValue] += alpha;
      bins.total_weight += alpha;
    }
  }
  return bins;
}
