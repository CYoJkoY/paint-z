# Agent Note: 原生无损 WebP 编解码

Status: implemented

## Problem

浏览器以前使用 Canvas 处理 WebP 导入与导出，命令行无法转换该格式。绘画交换文件需要保留像素与透明度，并应能在命令行和 Wasm 中使用。

## Decision

在 Zig 中实现 [RFC 9649](https://www.rfc-editor.org/rfc/rfc9649.html) 的静态 VP8L 格式。解码处理 RIFF 分块、全部四种逆变换、局部 Huffman 组、LZ77 距离映射及颜色缓存，并复用项目的画布尺寸限制。编码使用逐通道前缀码及连续相同像素的向后引用，在遍历稀疏图层合成结果时无需另建全图缓冲。CLI 和浏览器经由同一个 `codec` 分发。

## Alternatives considered

- 继续由 Canvas 编解码，工程成本最低，命令行仍缺少 WebP。浏览器保留有损及动画 WebP 打开的回退路径。
- 引入 libwebp 可复用成熟的有损、无损与动画实现，同时需要为原生目标和 Wasm 维护 C 依赖与构建配置。

## Consequences

编码优先保留精确的 RGBA 和简单的资源管理，压缩率随素材而异。导出为静态合成图，原生有损、动画、ICC 与 EXIF 元数据尚未覆盖。浏览器打开动画 WebP 时显示静帧。

## Verification

Zig 单元测试用 Pillow/libwebp 生成的三色调色板和 RGBA 渐变复核每个像素，并覆盖超过 4,096 像素的笔画空白区域及截断输入。CLI 实测七组双向转换，覆盖窄图、调色板、渐变、重复区域、透明像素和噪声。Wasm 测试确认 VP8L 往返及打开失败时的原有文档像素。Playwright 禁用浏览器图像导入 API 后打开外部 VP8L，再用 Chromium 图像解码器验证 Wasm 导出。
