# Agent Note: Paint.NET PDN 文档导出

Status: implemented

## Problem

PDN 导入已实现后，`docs/COMPARISON.md` 仍把“PDN 只能读不能写”列为文件互
操作缺口。paint.c 与 paintdotjs 都自述可直接读写 PDN；用户以它们为目标，
并要求保持 Paint.NET 兼容。约束：纯 Zig 核心（CLI、Wasm、浏览器共用）、
导出失败不能产生半截文件或改变当前文档、只写 Paint.NET 真正能打开的
结构，无法表达的内容必须报错而不是悄悄丢失。

## Decision

在 `src/pdn_format.zig` 中复用导入器的混合模式映射，新增 NRBF 写入器子集
与 `encode`：

- 输出 `PDN3` + 3 字节小端头长度 + UTF-8 XML 头
  （`savedWithVersion="4.21.6589.7045"`）+ `00 01` 指示字节，随后是
  NRBF 流与逐层像素块，与导入器解析的真实 Paint.NET 4 布局一致。
- NRBF 只写必要记录：序列化头、`BinaryLibrary`
  （`PaintDotNet.Data`、`PaintDotNet.Core`）、带类型成员的类记录、
  对象数组、原始类型成员、对象字符串、成员引用与消息结束。
- 图层像素块不压缩（格式字节 1），1 MiB 大端分块，块号与长度大端，
  像素 BGRA。Paint.NET 读取时也接受 gzip；未压缩让导出保持简单且无需
  额外压缩实现。
- 图层名称、可见性、不透明度、混合模式与偏移写入 `Layer+properties`；
  偏移烘焙进整幅文档尺寸的 surface（源坐标 = 目标坐标 − offset，越界为
  透明），因此 Paint.NET 打开时位置正确。
- 混合模式映射到 Paint.NET 4 的 0–13 编码，覆盖其 14 种 `LayerBlendMode`。
  图层组或任何有父级的图层返回
  `UnsupportedPdnGroups`；PDN 4 无法表达的混合模式返回
  `UnsupportedPdnBlendMode`。文字层按当前栅格像素导出。每层像素按 1 MiB
  分块使用 gzip 压缩，保留 PDN3 的分块边界与 Paint.NET 可读格式。

`src/formats.zig` 把 `.pdn` 输出分发到 `pdn.encode`，CLI 的
`export/convert/open/save/info` 均接受 `pdn`。

## Evidence

- `src/pdn_format.zig` 单元测试：8×6 文档导出后由本项目的导入器读回，
  图层数、名称、混合模式、可见性、不透明度与像素坐标一致；偏移 (2,1)
  的图层源像素 (3,2) 解码后在 (5,3)，原位置透明。
- 单独的完整枚举往返测试验证 14 种 Paint.NET 4 混合模式全部保留；Paint.NET
  自身 `LayerBlendMode` 只有值 0–13，因此 paint-z 的 `hard_light`、`soft_light`、
  `exclusion`、`subtract`、`divide` 与 `linear_burn` 无对应 PDN 编码，会拒绝写出。
- 同一测试确认导出分块含 gzip 数据，组层与 `soft_light` 被显式拒绝。
- `src/formats.zig` 测试按扩展名（大小写不敏感）导出并读回 2 层文档。
- `zig build test` 全部通过。

## Alternatives considered

- 只做 PDN 导入：Paint.NET 用户需要能带着工程往返，paint.c 与 paintdotjs
  都支持写出。
- 写出后静默扁平化图层组或近似混合模式：会悄悄改变画面，违背导入器
  已有的“失败而非改变”原则。
- 保持未压缩像素块：实现简单，但会让常见绘画图层产生很大的工程文件；
  改用 PDN 已支持的 gzip 分块，并用真实 Paint.NET 打开验证仍是独立互操作门禁。

## Consequences

- 导出目前不支持图层组，且只能表达 Paint.NET 4 定义的 14 种混合模式；文字层不再
  可编辑。
- 压缩逐块进行，减少峰值临时内存；随机噪声图像压缩收益较低，gzip 头部会有少量开销。
- PSD 文件格式仍是未覆盖的互操作缺口。
