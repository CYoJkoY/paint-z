# Agent Note: 原生 GIF 编解码

Status: implemented

## Problem

GIF 打开与导出一直依赖浏览器的 `createImageBitmap` 与 `canvas.toBlob`，
CLI 与 Wasm 无法处理 GIF，动画文件打开时也只得到浏览器挑选的一帧。

## Decision

`src/gif.zig` 在 Zig 核心内实现 GIF87a/GIF89a 解析：全局与局部色表、
透明色索引、隔行扫描、帧处置（保留/背景/上一帧）与延迟，`decodeAnimation`
返回全部帧，`decode` 返回首帧。导出为单帧 GIF89a：最多 256 色调色板、
透明索引（alpha < 128 视为透明）与变体 LZW 压缩。`codec.Format.gif` 接入
CLI 与 `pz_encode` 的 format id 7，浏览器打开正则与导出下拉同步添加 GIF。

## Alternatives considered

- 继续交给浏览器：零成本，但 CLI、Wasm 与动画导入都不可用，且无法离线。
- 引入第三方 GIF 库：Zig 0.17.1 标准库没有 GIF 变体 LZW，外部依赖又会
  扩大供应链与版本兼容成本。
- 自写编解码器：需要自己维护 LZW 字典增长规则，但仅约 400 行，可测试、
  无依赖，并与其余手写编解码器保持一致。

## Consequences

导出会量化到 256 色调色板，超出时返回 `TooManyGifColors`，不会悄悄丢色；
GIF 只有 1-bit 透明度。多帧 GIF 打开时每帧成为一层，层名记录帧序号与
延迟（如「帧 2 · 0.20 秒」），超过 256 帧的文件被拒绝。动画播放与延迟
回写尚未实现。LZW 码宽在下一码等于 `1 << code_size` 时增长，编码器与
解码器共用该时序。

## Verification

`src/gif.zig` 覆盖本编解码器往返、截断拒绝，以及内嵌 Pillow 生成的
4×4 两帧动画（延迟 10/20 厘秒、背景处置、透明色）。`src/codec.zig` 覆盖
GIF 经统一编解码入口往返与扩展名分发；`tests/wasm.mjs` 覆盖 `pz_encode(7)`
再打开的 Wasm 往返；`tests/browser.mjs` 覆盖浏览器导出与打开路径。
`src/formats.zig` 用同一内嵌动画证明两帧成为两层并保留各自像素与延迟命名。
