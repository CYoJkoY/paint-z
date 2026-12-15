# Agent Note: DDS 纹理导出

Status: implemented

## Problem

`src/dds.zig` 此前只能读取 DDS 纹理，无法写出。paint.rs 与 paint.c 都把
纹理格式视为可读写的编解码，用户在检查或转换纹理时需要一个对称的导出
路径。约束是复用已有的解码器与边界校验，保持 CLI、Wasm 与浏览器导出
共用同一实现，并且不引入压缩纹理的复杂度。

## Decision

Add a DDS encoder next to the existing decoder in `src/dds.zig` and register it
as `codec.Format.dds`. Export writes a single uncompressed 2D texture with a
standard 124-byte DDS header and 32-bit BGRA pixels (A8R8G8B8 masks, pitch
flagged, `DDSCAPS_TEXTURE`). CLI `export`, Wasm `pz_encode` (format code 12) and
the browser export dialog share the same path, so every surface gets identical
bytes.

Compressed export (DXT1/3/5), DX10 headers, mipmaps, arrays, cubemaps and
volume textures remain out of scope; import keeps its existing capabilities.

## Alternatives considered

- 直接复用解码结果的内存布局并只写头：DDS 头声明的是 BGRA 掩码与行距，
  必须显式按声明写入，否则不同查看器会解释错通道顺序。
- 支持压缩导出：DXT 编码需要块级质量策略与测试样本，远超本切片，
  且无压缩纹理已能覆盖转换与检查用途。
- 在 JavaScript 端编码：会离开 `zig build test` 覆盖的 Zig 路径，
  且 CLI/Wasm 与浏览器可能产生不同字节。

## Consequences

Validate dimensions through `validateDimensions`, compute pitch and payload
size with checked arithmetic, and free the buffer on any error. The header is
fully initialized before the pixel loop, so a partially written texture can
never be returned.

Unit coverage encodes a 3x2 surface, checks the signature and payload length,
and decodes the result back, comparing set pixels exactly and confirming an
untouched pixel stays transparent. `src/formats.zig` includes `test.DDS` in its
document-format round trip. The `0.7.16` GitHub Actions run is the verification
gate; local builds and tests are intentionally not run.
