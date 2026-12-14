# Agent Note: Paint.NET PDN 文档导入

Status: implemented

## Problem

`docs/COMPARISON.md` 把 PDN/PSD 文件格式列为 P1 缺口。用户以 paint.rs、
paint.c 和 paintdotjs 为目标，其中 paint.c 与 paintdotjs 自述可直接读取
PDN；本项目此前只能读取 PZDOC 与 OpenRaster。PDN 是 Paint.NET 的原生
工程格式，也是本项目“保持 Paint.NET 样式与兼容性”目标的直接一环。
约束：纯 Zig 核心（CLI 与 Wasm 共用）、导入失败不能破坏当前文档、必须
用真实 Paint.NET 生成的文件验证，而不只是自身构造的样本。

## Decision

新增 `src/pdn_format.zig`，在纯 Zig 中解析 PDN 3 文件：

- 文件头为 `PDN3` + 3 字节小端头长度 + UTF-8 头 + `00 01` 指示字节，
  随后是 .NET 的 NRBF 二进制序列化流。
- NRBF 解析覆盖 PDN 实际使用的记录：序列化头、类与带类型成员的类、
  对象字符串、原始类型、成员引用、空值/空值批量、单维对象/字符串/
  原始数组、`BinaryArray` 与 `BinaryLibrary`。解析器有记录数、对象数、
  字符串与数组长度上限，并拒绝截断数据。
- 成员名直接来自 .NET 元数据，嵌套类型用 `+`（`Layer+properties`、
  `ArrayList+_items`）。查询时同时接受 pypdn 文档中的 `_` 写法与真实的
  `+` 写法。
- 图层像素块使用 Paint.NET 的 `MemoryBlock` 布局：格式字节（0 gzip，
  1 未压缩）、大端 `chunk_size`、随后每块的大端块号与数据长度；块可能
  乱序，必须恰好覆盖全部数据。像素为 BGRA，按行 stride 读取。
- 图层名称、可见性、不透明度与混合模式映射到 `Document`；PDN 中
  paint-z 尚未实现的混合模式会让导入返回 `UnsupportedPdnBlendMode`，
  而不是悄悄改变画面。
- 整个文档构建成功后才返回，错误时由 `errdefer` 释放，调用方保持原
  文档不变。

## Evidence

- 真实样本：pypdn 测试数据 `FlattenBlendTest.pdn`（Paint.NET 4.21，
  800×600，14 层，覆盖 14 种混合模式），固化为
  `src/pdn_42_fixture.pdn` 并用 `@embedFile` 进入单元测试。
- 与 pypdn 对照：扁平化结果逐像素一致（maxdiff 0），图层名称、可见性、
  不透明度与混合模式逐一相同；单元测试固定了其中若干像素值。

## Alternatives considered

- 只支持 PZDOC/OpenRaster：PDN 是 Paint.NET 用户的主要工程格式，不能算
  达到 paint.c / paintdotjs 的文件互操作水平。
- 在浏览器端用 JS 解析：核心库与 CLI 也需要 PDN，且 Wasm 打开路径共用
  `formats.decode`，纯 Zig 实现一次即可覆盖全部入口。
- 复用 pypdn：项目没有 Python 运行时，CLI/Wasm 也无法依赖它。

## Consequences

- 目前只读不写 PDN；导入保留图层像素与基本属性，但文字层、选区、
  图层组等 PDN 专有结构会变为普通图层或丢失。
- 包含未支持混合模式的 PDN 目前无法导入；补齐这些模式后才能读取。
