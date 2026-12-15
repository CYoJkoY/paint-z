# Agent Note: TIFF 导出

Status: implemented

## Problem

`src/tiff.zig` 此前只能读取 TIFF，无法写出。paint.rs 与 paint.c 都把常见
位图格式视为可读写的编解码，用户需要在检查或转换图像时获得对称的导出
路径。约束是复用已有解码器与边界校验，CLI、Wasm 与浏览器导出共用同一
实现，并且不引入压缩或分块的复杂度。

## Decision

Add a TIFF encoder next to the existing decoder in `src/tiff.zig` and register
it as `codec.Format.tiff`. Export writes one uncompressed 8-bit RGBA image in a
single little-endian IFD: 11 entries, `ExtraSamples=2` (unassociated alpha),
`RowsPerStrip` equal to the image height, one strip, and the four
`BitsPerSample` shorts stored after the IFD. CLI `export`, Wasm `pz_encode`
(format code 13) and the browser export dialog share the same path.

Compressed export, tiles, planar data, multiple pages and floating-point
samples remain out of scope; import keeps its existing capabilities.

## Alternatives considered

- 支持压缩或分块导出：需要选择压缩器并固定条带策略，超出本切片，
  未压缩单条带已能被常见查看器与导入器读取。
- 在 JavaScript 端编码：会离开 `zig build test` 覆盖的 Zig 路径，
  且不同导出入口可能产生不同字节。
- 写多页 TIFF：文档模型只有单页图像，多页没有对应语义。

## Consequences

Validate dimensions through `validateDimensions` and size every offset with
checked arithmetic. The buffer is freed on any error and the pixel payload is
written only after the header and IFD are fully initialized.

Unit coverage encodes a 3x2 image and decodes it back, comparing set pixels
exactly and confirming an untouched pixel stays transparent. `src/formats.zig`
includes `test.TIF` in its document-format round trip. The `0.7.17` GitHub
Actions run is the verification gate; local builds and tests are intentionally
not run.
