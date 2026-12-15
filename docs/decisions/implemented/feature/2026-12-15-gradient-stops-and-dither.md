# Agent Note: 多色渐变停靠点与有序抖动

Status: implemented; awaiting the `0.7.20` GitHub Actions run.

## Problem

0.7.19 让渐变具备 Paint.NET 的四种几何，但仍只有两个颜色端点。Paint.NET
的渐变对话框允许多个色标，低色深或大范围渐变还会出现可见色带。对比
paint.rs 时，多色标与抖动是绘制能力上剩余的直接差距。

约束：保持 JSON/CLI 兼容，空色标时回落旧的双颜色路径；色标必须有序、
首尾位于 0 与 1，避免在核心与前端各写一套不同的校验；抖动不能改变
平滑渐变在无量化时的语义，只在量化误差处打散色带。

## Decision

`src/tools.zig` 新增 `GradientStop { position: f64, color: Color }` 与
`gradientMaskedStops(surface, start, end, stops, selection, mask, kind, dither)`。
`gradientMaskedKind` 改为用两个端点的色标委托给它，旧入口行为不变。

- 校验：至少两个色标，位置有限且严格递增，首尾必须为 0 与 1，否则返回
  `InvalidGradientStops`。
- 插值：按位置定位相邻色标后在本地比例上插值，仍在预乘空间进行，
  保持与 Paint.NET 一致的半透明混合。
- 抖动：可选的 8×8 Bayer 矩阵给出 `[-0.5, 0.5)` 的偏移，在量化取整前
  加到每个通道上，从而把色带打散为细密噪点而不改变整体亮度。

`Command` 新增 `gradient_stops`（默认为空）与 `gradient_dither`（默认
`false`）。CLI 的 `gradient` 在几何参数之后接受 `dither` 与
`stops:<position>:<#rrggbb[aa]>,...`，顺序错误或非法值返回
`InvalidGradientOption`/`InvalidGradientStop(s)`。浏览器渐变工具新增
「色标」文本框与「抖动」复选框，空或非法色标时文本框标记 `aria-invalid`
并回落到双颜色，两者纳入偏好持久化。

## Alternatives considered

- 只在前端插值后画到 Canvas：会离开 Zig 核心，CLI/Wasm 与浏览器结果
  不一致，也无法进入同一套历史与测试。
- 用随机噪声抖动：结果不可复现，测试只能断言统计性质；有序矩阵是确定性
  的，可以逐像素断言。
- 让色标自动补齐首尾：会掩盖用户的输入错误；显式报错更符合 Paint.NET
  对话框中色标始终覆盖 0..1 的模型。

## Consequences

收益：CLI、JSON/Wasm 与浏览器共享同一套多色标与抖动实现，半透明与羽化
选区语义保持一致。代价：CLI 参数是位置参数串，UI 仅是文本输入而非可拖动的
色标条；抖动固定为 8×8，尚无色标预设或从图像取色。

验证证据：`src/tools.zig` 覆盖中点色标命中、坡道继续上升、抖动改变量化
结果与单色标拒绝；`src/frontend.zig` 覆盖命令透传；`tests/wasm.mjs`
覆盖 ABI 上的多色标像素与非法色标错误；`tests/browser.mjs` 覆盖运行时控件的
多色标与抖动像素断言。`0.7.20` GitHub Actions run 是最终验证关卡；
本地不编译、不测试。
