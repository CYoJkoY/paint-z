# TIFF export

Status: implemented; awaiting the `0.7.17` GitHub Actions run.

## Decision

Add a TIFF encoder next to the existing decoder in `src/tiff.zig` and register
it as `codec.Format.tiff`. Export writes one uncompressed 8-bit RGBA image in a
single little-endian IFD: 11 entries, `ExtraSamples=2` (unassociated alpha),
`RowsPerStrip` equal to the image height, one strip, and the four
`BitsPerSample` shorts stored after the IFD. CLI `export`, Wasm `pz_encode`
(format code 13) and the browser export dialog share the same path.

Compressed export, tiles, planar data, multiple pages and floating-point
samples remain out of scope; import keeps its existing capabilities.

## Safety and ownership

Validate dimensions through `validateDimensions` and size every offset with
checked arithmetic. The buffer is freed on any error and the pixel payload is
written only after the header and IFD are fully initialized.

## Verification

Unit coverage encodes a 3x2 image and decodes it back, comparing set pixels
exactly and confirming an untouched pixel stays transparent. `src/formats.zig`
includes `test.TIF` in its document-format round trip. The `0.7.17` GitHub
Actions run is the verification gate; local builds and tests are intentionally
not run.
