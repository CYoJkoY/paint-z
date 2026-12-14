# Agent Note: 分层 Photoshop PSD 导入

Status: implemented

## Problem

PSD 是 paint.rs 与 paintdotjs 列出的重要互操作格式。此前 paint-z 完全不
能打开 Photoshop 文件；只依赖浏览器预览无法转换图层，也不适用于 CLI。
目标是用纯 Zig 支持常见分层 RGB 工程，并在无法保留语义时明确失败。

## Decision

新增 `src/psd_format.zig`，通过 `formats.decode` 识别并导入 PSD v1：

- 支持 8-bit RGB、1–256 个图层和 64M 总图层像素上限。
- 读取 PSD layer/mask section 的图层记录与每通道 payload；处理 raw 与
  PackBits RLE（逐行长度表），对每次读取和长度边界做校验。
- PSD 图层记录按顶层优先排列，导入时反转为 paint-z 的底层优先栈。
  映射矩形偏移、不透明度、可见性、名称（优先 `luni` Unicode 名称，缺失时
  退回 Pascal 名称）和 normal/multiply/screen/overlay/
  difference/darken/lighten/hard-light/soft-light/color-burn/color-dodge。
- 解析 `lsct`/`lsdk` section divider：类型 3 建立组，类型 1/2 结束当前组；
  保留嵌套组和普通子层的层序及父级关系，拒绝不平衡或超过 32 层的组结构。
- 对 PSB、非 RGB、非 8-bit、图层蒙版、剪切图层、混合范围和未支持的
  混合模式返回明确错误；导入文档全部成功构建后才返回。
- 当时的范围只有导入；分层导出随后在同一模块补上（见
  `2026-12-14-psd-layered-export.md`）。组导出后来扩展，见
  `2026-12-14-psd-layered-group-export.md`。

## Evidence

- `src/psd_format.zig` 测试在内存中构造分层 RGB PSD v1，验证尺寸、图层名、
  不透明度、RGBA 通道像素、组分隔与父级重建以及 PackBits
  literal/repeat/truncated-run 行为。
- `zig build test` 运行 PSD 解析器单元测试与仓库全部 Zig 测试。

## Alternatives considered

- 仅导入 PSD 合成预览：简单，但会扔掉用户最需要的图层结构，无法形成
  有用的编辑/转换工作流。
- 通过 ImageMagick 等外部命令转换：依赖额外安装、进程和临时文件，不能
  在 Wasm 与纯 Zig 核心复用。
- 一次支持 PSB、16-bit、CMYK、组与全部蒙版：状态/色彩与混合语义面更大，
  在尚无外部样本互操作验证时容易错误接受并改变画面。

## Consequences

- 不保留图层蒙版、剪切、混合范围及 16-bit/CMYK 数据；PSD 分层导入/导出范围
  及其限制见关联的导出记录。
- 不识别 adjustment/smart-object 等 Photoshop 附加图层语义；不支持的模式
  明确失败。需要继续加入真实 Photoshop/GIMP/Krita 文件夹样本并做独立读写
  交叉验证，再扩展 PSD/PSB 导出。
