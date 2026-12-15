# Agent Note: 渐变仅透明度模式

Status: implemented

## Problem

渐变此前只修改颜色。Paint.NET 的渐变工具提供透明度模式，只改活动图层的
alpha 而保留 RGB，常用于淡化图层或混合两张图片；paint.rs 的渐变也有
alpha 输出。约束是复用既有的几何、重复、抖动与选区路径，只在最终写入
时区分颜色与透明度，并保持 CLI、Wasm 与浏览器一致。

## Decision

`0.7.25` 按 [Paint.NET 渐变工具](https://www.getpaint.net/doc/latest/GradientTool.html)
的透明度模式实现。

- 起点淡出量取主色 alpha，终点淡出量取次色 alpha 的反值（`255 - alpha`）。两者都为 255 时从完全不透明渐变到完全透明；两个部分透明值之间也可以过渡。
- 右键拖动在 Paint.NET 中反向，这里由 `GradientOptions.reverse` 表示，交换起点与终点的淡出量。
- 选区蒙版与羽化覆盖率作为权重：蒙版为 0 的像素完全不变，中间覆盖率在原始 alpha 与渐变结果之间线性插值。
- 多色标时只使用首尾色标的 alpha；几何、重复与抖动与颜色模式共用同一条位置计算路径。

- 核心：`GradientOptions.transparency` 与 `.reverse`。
- 命令：`gradient_transparency`、`gradient_reverse`。
- CLI：`transparency`、`reverse` 修饰词，可与 `stops:`、`repeat:`、`dither` 组合，重复出现会报 `InvalidGradientOption`。
- 浏览器：渐变工具下的「仅透明度」勾选框，随偏好保存。

## Alternatives considered

- 在浏览器端单独实现透明度渐变：会与 CLI/Wasm 结果不一致，也无法进入
  同一套历史与测试。
- 把透明度模式做成独立工具：几何与重复逻辑需要重复实现，而它本质是
  同一渐变的不同输出通道。
- 用 RGB 乘 alpha 的方式近似：会改变颜色，违反「RGB 保持不变」的语义。

## Consequences

核心测试覆盖完全不透明到完全透明的端点、RGB 不变、中间 alpha，以及部分透明端点；CLI 测试覆盖解析与重复参数拒绝；Wasm 测试覆盖命令字段。
