# Agent Note: PDN 图层组合并导出

Status: implemented

## Problem

PDN 导出此前对任何图层组或带父级的图层返回 `UnsupportedPdnGroups`，因此
含组的文档无法经 Paint.NET 交换。Paint.NET 的 NRBF 图层模型也能表达组，
但本项目文档的组语义是 pass-through 且带偏移，完整映射需要额外建模
Paint.NET 的组属性，超出本轮范围。

## Decision

保留默认拒绝语义，新增显式的 `encodeRasterizedGroups`：

- 只写顶层图层（`parent == null`），子层不单独写出。
- 每个顶层组用 `Document.compositeGroupContents` 合成其可见子内容，并以组
  自身的偏移和混合语义作为该位图层的不透明度与混合模式。
- 组的合成结果偏移归零，因为它已经是画布坐标下的完整表面。
- 写入前校验父链必须都指向组且深度不超过 32，否则返回
  `InvalidParent`。

该入口通过 CLI 的 `convert <in> <out.pdn> --rasterize-groups`、浏览器导出
对话框的 PDN 组合并复选框（Wasm 格式 11），以及 `save *.pdn` 暴露。
浏览器同时新增 PDN（格式 9）与 PSD（格式 10）导出选项。

## Alternatives considered

- 继续只拒绝组：安全，但用户无法把含组文档交给 Paint.NET。
- 静默扁平化：会悄悄丢失结构，用户无法察觉，违反显式选择原则。
- 完整写出 Paint.NET 组对象：需要对齐组的混合与偏移语义，工作量更大，
  留待后续。

## Consequences

- 含组文档可显式导出为可打开的 Paint.NET 文件；子层合并后不再可单独编辑，
  UI 提示这一点并要求勾选确认。
- 默认导出行为不变，现有拒绝测试仍然有效。
- 新增单元测试覆盖：默认拒绝、合并后顶层图层数量、组内容与组偏移的合成
  像素。PDN 导入组结构仍不支持。
