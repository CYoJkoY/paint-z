# Agent Note: 分层 Photoshop PSD 导出

Status: implemented

## Problem

PSD 导入已打通，但 `formats.encode` 没有 PSD 输出，CLI 只能把分层结果写成
`.ora`/`.pdn`/`.pzdoc`。PSD 是 paint.rs、paintdotjs 与 Photoshop 系工具共同
认可的交换格式，缺少导出使互操作只剩单向。

## Decision

在 `src/psd_format.zig` 增加 `encode`，并由 `formats.encode` 按 `.psd`
扩展名分发：

- 写 PSD v1、8-bit RGB、4 通道（R/G/B/A），每层为 raw 未压缩通道。
- 图层记录按 Photoshop 惯例顶层优先写出，文档内部仍是底层优先栈；每层
  写偏移矩形（偏移 + 文档尺寸）、不透明度、可见性、`8BIM` 混合键与
  `luni` Unicode 名称（旧式 Pascal 名称截断到 255 字节）。
- 末尾写合并图像通道数据，供只读合成预览的读取器使用。
- 只映射 Photoshop 有标准键的混合模式；无键模式（如 reflect/glow/negation/xor）
  返回明确错误，而不是静默改成 normal。图层组扩展见
  `2026-12-14-psd-layered-group-export.md`。

同时修正导入端的坐标与层序语义：通道数据按图层局部坐标写入，再按文件记录
顺序（顶层优先）映射回倒序创建的文档图层，避免偏移图层双重位移和多层串层。

## Alternatives considered

- 只写合并图像：任何 PSD 读取器都能打开，但会丢失用户最需要的图层结构。
- 用 PackBits 压缩图层通道：文件更小，但增加编码复杂度；raw 通道已是 PSD
  合法子集，读取端早已支持。
- 把组展开为平铺图层：信息会有损且用户不会察觉；明确报错更诚实。
- 把不支持的混合模式降级为 normal：会静默改变画面，违背项目一贯的失败策略。

## Consequences

- PSD 仍不保留蒙版、剪切、混合范围、文字可编辑性和 PSB/16-bit/CMYK；
  这些特性在导出时会被拒绝或不被表示。图层组已通过独立记录补充支持。
- 文件体积大于 Photoshop 的 RLE 输出；当前以可验证的正确性优先。
- 需要继续用 Photoshop、GIMP、Krita 等外部读取器交叉验证，而不只依赖
  自身往返测试。

验证证据：`src/psd_format.zig` 测试对含偏移、Unicode 名称、不透明度、
隐藏层与 multiply 模式的双层文档做编码→解码往返，并验证未映射模式被拒绝；
组往返测试见 `2026-12-14-psd-layered-group-export.md`；
`src/formats.zig` 的格式分发测试覆盖 `.psd` 输出；
`zig build test` 运行全部 Zig 测试。
