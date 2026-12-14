# Agent Note: 图层面板缩略图

Status: implemented

## Problem

图层面板每行只有名称、类型和偏移文字。多图层文档中难以凭名称辨认内容，
与 Paint.NET、paint.rs 等成熟编辑器的图层面板体验有明显差距。

## Decision

`Session.state` 为每个非组图层附加一个 32 像素等比缩略图：`transform.thumbnail`
以双线性缩放生成 `Surface`，前端转换为 RGBA 并做 Base64 编码随 JSON 返回。
组图层自身没有像素，字段为 `null`。Web 图层面板将缩略图绘制到 32×32 的
`canvas`，按原始宽高比居中放置并关闭平滑，保持像素边界清晰。

## Alternatives considered

- 在 Zig 侧直接编码 PNG 缩略图：可减小传输体积，但需要为每个图层增加一次
  完整 PNG 编码，且前端仍需解码；Base64 RGBA 更直接，32 像素尺寸下体积可接受。
- 由前端按需请求单个图层缩略图：需要额外的 ABI 与请求状态；当前图层数量
  上限 256、缩略图很小，随 `state` 一次性返回更简单。
- 只显示文字或图标占位：无法帮助辨认图层内容，不解决实际问题。

## Consequences

每次 `state` 调用会为每个非组图层做一次小尺寸双线性缩放与 Base64 编码，
代价与图层数成线性关系。缩略图是纯展示数据，不进入工程格式，也不影响
撤销/重做或像素数据。

验证证据：`transform.thumbnail` 单元测试核验宽图、高图与放大时的等比尺寸；
前端 `state` 测试核验 `thumbnail` 字段；Playwright 测试核验每个图层行渲染
一个缩略图画布。
