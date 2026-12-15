# DDS texture export

Status: implemented; awaiting the `0.7.16` GitHub Actions run.

## Decision

Add a DDS encoder next to the existing decoder in `src/dds.zig` and register it
as `codec.Format.dds`. Export writes a single uncompressed 2D texture with a
standard 124-byte DDS header and 32-bit BGRA pixels (A8R8G8B8 masks, pitch
flagged, `DDSCAPS_TEXTURE`). CLI `export`, Wasm `pz_encode` (format code 12) and
the browser export dialog share the same path, so every surface gets identical
bytes.

Compressed export (DXT1/3/5), DX10 headers, mipmaps, arrays, cubemaps and
volume textures remain out of scope; import keeps its existing capabilities.

## Safety and ownership

Validate dimensions through `validateDimensions`, compute pitch and payload
size with checked arithmetic, and free the buffer on any error. The header is
fully initialized before the pixel loop, so a partially written texture can
never be returned.

## Verification

Unit coverage encodes a 3x2 surface, checks the signature and payload length,
and decodes the result back, comparing set pixels exactly and confirming an
untouched pixel stays transparent. `src/formats.zig` includes `test.DDS` in its
document-format round trip. The `0.7.16` GitHub Actions run is the verification
gate; local builds and tests are intentionally not run.
