# Baseline TIFF import

Status: implemented; awaiting the `0.7.15` GitHub Actions run.

## Decision

Add TIFF as a read-only raster decoder in the existing Zig codec path. Decode
the first IFD into the regular sparse `Surface`, so CLI, Wasm and browser
opening share one parser, one set of bounds checks and one dispatch point in
`src/codec.zig`. TIFF is import-only; no TIFF encoder or document-model change
is introduced.

Support baseline single-IFD strips only: uncompressed, LZW and PackBits
compression, horizontal predictor 2, 1/2/4-bit grayscale or palette, 8/16-bit
grayscale/RGB/RGBA/palette samples, and orientations 1-8. LZW reuses the
existing GIF decoder by exposing `Lzw` and `decode` from `src/gif.zig` instead
of duplicating the dictionary logic.

Reject tiled images, planar configurations, multiple pages, non-integer sample
formats, mismatched strip tables and truncated payloads. 16-bit samples are
scaled to 8-bit.

## Safety and ownership

Validate the header, IFD entry count and dimension limits before allocating;
compute row, strip and file sizes with checked arithmetic; verify each strip
lies inside the buffer; and release every owned allocation (palette, strip and
tile tables) on success or error. Palette values are validated against the
declared bit depth.

## Verification

Unit coverage builds TIFFs in-test: predicted RGB strips, PackBits RGBA with a
non-default orientation, an MSB-first LZW strip, and rejection of truncated or
unsupported compression. The `0.7.15` GitHub Actions run is the verification
gate; local builds and tests are intentionally not run.
