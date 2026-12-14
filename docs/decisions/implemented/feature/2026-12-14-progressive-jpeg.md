# Agent Note: 渐进式 JPEG 解码

Status: implemented

## Problem

JPEG 是 `docs/COMPARISON.md` 中文件能力的一条 P1 缺口：原生 Zig 解码器
此前只接受基线 Huffman 扫描，遇到渐进式（SOF2）文件直接返回
`UnsupportedProgressiveJpeg`。多数相册、截图与网页导出的 JPEG 都是渐进式，
浏览器外部的 CLI 与 Wasm 核心因此无法打开它们。目标仍是纯 Zig 核心
（CLI 与 Wasm 共用），并保持与 paint.rs / paint.c 相同量级的格式覆盖。

## Decision

在 `src/jpeg.zig` 中把解码器从“逐 MCU 立即反变换”改为“先累积系数、最后
重建”：

- 渐进式帧为每个分量分配 64 个 i32 系数块（按分量自身的块尺寸），扫描只
  更新系数，遇到 EOI 时统一反量化、反 DCT 并完成 YCbCr 转换。
- 实现 DC 首次扫描、DC 细化扫描、AC 首次扫描与 AC 细化扫描，严格按
  `Ss/Se/Ah/Al` 校验扫描参数，并维护 `EOBRUN` 跨块状态。
- 非交错扫描按分量自身的块数遍历（`blocks_wide × blocks_high`），交错扫描
  按 MCU 遍历；每个扫描的 DC 预测器独立，重启间隔处按 RST 序列重置。
- 扫描位流与基线共用 `BitReader`，`0xFF00` 字节填充被吞掉，遇到标记时
  退回标记前，外层继续解析下一个 SOS 或 EOI。
- 12-bit 精度仍返回 `UnsupportedJpegPrecision`。

## Evidence

- 单元测试使用 Zig 源码自带的渐进式样本（16×8，7 次扫描，含 DC/AC 首次与
  细化扫描），断言尺寸并对全部 128 个像素与 Pillow 13.0 的独立解码结果
  逐通道比对（容差 20，差异来自当前最近邻色度上采样与 IDCT 精度）。
- 同一测试保留 DRI 重启间隔样本：RST 标记存在时逐像素对照独立参考，
  篡改 RST 序号必须返回 `InvalidJpegRestart`。
- `zig build test`、`zig build web`、`node tests/wasm.mjs` 与浏览器套件
  （`tests/browser.mjs`，原生 JPEG 解码路径）全部通过。

## Alternatives considered

- 由浏览器 `createImageBitmap` 兜底：Wasm 测试明确禁用该路径，CLI 也没有
  浏览器；核心必须自己解码。
- 只支持“渐进式但仅 DC 扫描”的简化文件：真实样本普遍含 AC 首次与细化扫描，
  没有实际收益。
- 每扫描结束就反变换：需要为每次扫描重建整帧，且细化扫描依赖累计系数，
  最终仍要保留系数块，因此没有采用。

## Consequences

- 渐进式与基线共用同一套量化和颜色转换，两条路径的输出一致性依赖
  `renderProgressiveComponents` 的逐块反变换。
- 色度上采样仍是最近邻；三角滤波等更平滑的上采样会在之后单独评估。
- 解码器的系数存储比基线多一份 `[64]i32` 内存，渐进式完成后即释放。
