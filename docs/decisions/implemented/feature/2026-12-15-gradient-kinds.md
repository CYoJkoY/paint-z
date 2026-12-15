# Agent Note: Paint.NET 四种渐变几何与羽化选区

Status: implemented; awaiting the `0.7.19` GitHub Actions run.

## Problem

对比分析指出渐变只有线性一种。Paint.NET 的渐变工具提供线性、径向、
反射与角度四种几何，这是日常绘图的高频功能，也是与 paint.rs 差距中
最容易被用户直接感知的一项。

实现时又发现一个既有缺陷：`gradientMasked` 接收选区，却只在调用
`apply` 时传入矩形 `selection`，从未把选区蒙版作为覆盖率使用。结果是
羽化或套索选区在渐变上表现为硬边或完全不生效，与其他笔刷的行为不一致。

约束：保持 JSON/CLI 兼容，默认仍为线性；不引入新的 UI 光效或复杂控件，
只在工具栏加一个下拉；几何定义必须可测试。

## Decision

`src/tools.zig` 新增 `GradientKind = enum { linear, radial, reflected, conic }`
与 `gradientMaskedKind`，原有 `gradient`/`gradientMasked` 保留为线性快捷入口。
以起点 `start`、终点 `end` 定义轴长 `length` 与方向角：

- `linear`：投影距离 / 轴长。
- `radial`：到起点的距离 / 轴长。
- `reflected`：`min(1, |投影| / 轴长)`，以起点为中心镜像，起点为第一种颜色并向两侧对称衰减。
- `conic`：`atan2` 相对方向角的差归一化到 `[0, 1)`。

所有类型继续在预乘空间插值。选区蒙版改为逐像素覆盖率（`mask.coverage`）
作为 `apply` 的 coverage 参数；矩形选区仍由 `Brush.selection` 裁剪。

`Command` 新增 `gradient_kind`（默认 `linear`），CLI 增加可选的第七个参数
（`linear|radial|reflected|conic`，非法值返回 `InvalidGradientKind`）；
浏览器工具栏在渐变工具下显示类型下拉，并纳入偏好持久化。

## Alternatives considered

- 在 Web 端用 Canvas 原生渐变绘制：会离开 Zig 核心，CLI/Wasm 与浏览器
  结果不一致，也无法进入同一套历史与测试。
- 引入多色停靠点：需要新的渐变色标数据模型与 UI，超出本阶段最小正确
  增量，先落地几何。
- 只修几何、不动选区：会把既有缺陷留给后续，且新增的径向/角度渐变
  在羽化选区下同样错误，修在同一个函数里成本最低。

## Consequences

收益：四种渐变在 CLI、JSON/Wasm 与浏览器一致；羽化、套索与魔棒选区在
渐变上表现为软边，与其他绘制工具一致。代价：仍只有两个颜色端点，
无多色停靠点、抖动或逐色带预设；角度渐变的接缝在起点方向，与
Paint.NET 的方向约定以测试固定。

验证证据：`src/tools.zig` 覆盖四种几何的相对亮度顺序、反射对称、
角度非透明、软选区覆盖率与零长度轴错误；`src/frontend.zig` 覆盖命令
参数透传与默认线性；`tests/wasm.mjs` 覆盖 ABI 上的径向/反射结果、非法
枚举拒绝与羽化选区；`tests/browser.mjs` 覆盖下拉仅对渐变工具可见、
径向手势的实际像素梯度。`0.7.19` GitHub Actions run 是最终验证关卡；
本地不编译、不测试。
