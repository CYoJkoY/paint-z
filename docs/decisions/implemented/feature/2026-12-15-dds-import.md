# Agent Note: DDS 纹理导入

Status: implemented

## Problem

paint-z 没有 DDS 纹理读取能力，而游戏贴图与纹理检查是常见需求，
paint.rs 与 paint.c 也支持纹理格式。需要在不改变文档模型的前提下，
让 CLI、Wasm 与浏览器打开 DDS 时走同一解析器，并保持与既有编解码一致
的越界检查与内存所有权。

## Decision

Add DDS as a read-only raster decoder in the existing Zig codec path. Decode
the first 2D image into the regular sparse `Surface`, so CLI, Wasm and browser
opening share the same parser and bounds checks. Do not add a second texture
representation to the document model.

Support legacy masked 24/32-bit RGB and block-compressed DXT1, DXT3 and DXT5.
Reject DX10 headers and unsupported FourCC values, cubemaps, volume textures,
invalid dimensions, undersized row pitch and truncated payloads. Export, mipmap
selection, arrays, and GPU texture metadata remain outside this slice.

## Alternatives considered

- 新增独立的纹理文档类型：会分裂图层、历史与导出路径，而绝大多数用途
  只是把第一张 2D 图像当作普通位图编辑。
- 只支持未压缩格式：DXT1/3/5 是实际最常见的贴图编码，缺少它们导入
  几乎没有用处。
- 在 JavaScript 端解码：无法进入 `zig build test` 覆盖的 Zig 核心，
  也会与 CLI/Wasm 结果不一致。

## Consequences

Validate the fixed DDS and pixel-format header sizes before reading fields,
validate dimensions through `surface.validateDimensions`, calculate payload
sizes with checked arithmetic, and verify bytes are present before creating
pixels. The decoder owns its returned `Surface`; partial surfaces are released
on any decode error. Compressed edge blocks are clipped to the declared image
dimensions.

Unit coverage includes masked BGRA channel ordering and alpha, codec signature
dispatch, DXT1/DXT3/DXT5 edge-block decoding, truncated payload rejection, and
invalid headers. The `0.7.13` GitHub Actions run is the required verification
gate; local builds and tests are intentionally not run.
