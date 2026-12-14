# Agent Note: PSD 图层组导出

Status: implemented

## Problem

PSD 组分隔符已能导入，但导出器此前拒绝组和带父级的图层，令含组文档无法
往返交换。相关导入和基础 PSD 输出决策见
[`2026-12-14-psd-layered-import.md`](2026-12-14-psd-layered-import.md) 与
[`2026-12-14-psd-layered-export.md`](2026-12-14-psd-layered-export.md)。

## Decision

导出时从 paint-z 底层优先的父子树生成 Photoshop 顶层优先记录序列。每个组
输出带 `lsct` type 3 的 pass-through 文件夹记录，随后递归输出其子项，最后写
type 1 divider；普通层保持像素通道记录。组名使用 `luni` Unicode 名称，且
保留可见性与不透明度。无法从根节点遍历到的孤立/无效父层结构仍明确失败。

## Alternatives considered

- 把组扁平化为普通图层会破坏层级并让失败不明显。
- 继续拒绝组保持实现简单，但会让已支持的组导入只能单向使用。
- 将组渲染语义展开为合成像素需要建模 Photoshop 的多种组混合模式；当前
  Document 的组语义是 pass-through，因此导出 pass-through 是与本项目状态
  一致的最小映射。

## Consequences

- 嵌套图层组可以通过 PSD 自身读写器往返；组与子层顺序、名称、可见性、
  不透明度和子层像素均有回归覆盖。
- 输出依赖 PSD section divider 记录和 pass-through 混合键。当前证据是本项目
  编码器与解码器之间的测试；尚未用 Photoshop、GIMP、Krita 或独立 PSD 解析器
  验证外部互操作，外部读取验证仍是限制。
- 蒙版、剪切、混合范围、非 pass-through 组模式和其他既有限制不变。

## Testing

`zig build test` 覆盖含 Unicode 名称、组不透明度、子层 RGBA 与底层普通层的
编码→解码往返；`zig fmt --check build.zig build.zig.zon src` 检查 Zig 格式。
