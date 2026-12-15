# 渐变仅透明度模式

`0.7.25` 按 [Paint.NET 渐变工具](https://www.getpaint.net/doc/latest/GradientTool.html) 的透明度模式实现：只改活动图层的 alpha，RGB 保持不变，常用于淡化图层或混合两张图片。

## 语义

- 起点淡出量取主色 alpha，终点淡出量取次色 alpha 的反值（`255 - alpha`）。两者都为 255 时从完全不透明渐变到完全透明；两个部分透明值之间也可以过渡。
- 右键拖动在 Paint.NET 中反向，这里由 `GradientOptions.reverse` 表示，交换起点与终点的淡出量。
- 选区蒙版与羽化覆盖率作为权重：蒙版为 0 的像素完全不变，中间覆盖率在原始 alpha 与渐变结果之间线性插值。
- 多色标时只使用首尾色标的 alpha；几何、重复与抖动与颜色模式共用同一条位置计算路径。

## 入口

- 核心：`GradientOptions.transparency` 与 `.reverse`。
- 命令：`gradient_transparency`、`gradient_reverse`。
- CLI：`transparency`、`reverse` 修饰词，可与 `stops:`、`repeat:`、`dither` 组合，重复出现会报 `InvalidGradientOption`。
- 浏览器：渐变工具下的「仅透明度」勾选框，随偏好保存。

核心测试覆盖完全不透明到完全透明的端点、RGB 不变、中间 alpha，以及部分透明端点；CLI 测试覆盖解析与重复参数拒绝；Wasm 测试覆盖命令字段。
