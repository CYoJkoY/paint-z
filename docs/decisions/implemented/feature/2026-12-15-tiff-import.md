# Agent Note: 基线 TIFF 导入

Status: implemented

## Problem

paint-z 没有 TIFF 读取能力，而扫描件、印刷素材与跨平台交换大量使用
TIFF；paint.rs 与 paint.c 也支持该格式。需要在不改变文档模型的前提下，
让 CLI、Wasm 与浏览器打开 TIFF 时走同一解析器，并保持与既有编解码一致
的越界检查与内存所有权。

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

## Alternatives considered

- 引入新的 TIFF 专用文档类型：会分裂图层、历史与导出路径，而多数用途
  只是把第一张图像当作普通位图编辑。
- 复制一份 LZW 实现：GIF 解码器已有同一字典逻辑，复用可避免两套实现
  逐渐不一致。
- 在 JavaScript 端解码：无法进入 `zig build test` 覆盖的 Zig 核心，
  也会与 CLI/Wasm 结果不一致。

## Consequences

Validate the header, IFD entry count and dimension limits before allocating;
compute row, strip and file sizes with checked arithmetic; verify each strip
lies inside the buffer; and release every owned allocation (palette, strip and
tile tables) on success or error. Palette values are validated against the
declared bit depth.

Unit coverage builds TIFFs in-test: predicted RGB strips, PackBits RGBA with a
non-default orientation, an MSB-first LZW strip, and rejection of truncated or
unsupported compression. The `0.7.15` GitHub Actions run is the verification
gate; local builds and tests are intentionally not run.
