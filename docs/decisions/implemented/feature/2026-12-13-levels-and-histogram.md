# Agent Note: 色阶调整与直方图诊断

Status: implemented

## Problem

对比分析（`docs/COMPARISON.md`）指出 paint-z 只有 18 种固定效果，缺少
专业编辑器必备的色阶（levels）和直方图。用户要求至少达到 paint.rs 的水平，
而曲线编辑器需要一个可验证、可组合的基础；直方图则帮助用户判断裁剪和过曝。
约束是保持现有 JSON/CLI 兼容、效果只能在选区与可见 alpha 上生效，
并且 Web 端要能实时预览而不写入历史。

## Decision

`src/effects.zig` 新增 `levels` 效果：对每个通道先按输入黑场/白场归一化，
再应用 `1/gamma` 的幂曲线。参数复用 `Options`，新增 `black`、`white`、
`gamma` 字段；非法组合（黑场 ≥ 白场、非有限或超出 `(0, 10]` 的伽马）返回
`InvalidEffectOptions`，与既有参数校验一致。`apply` 仍然通过 `mix` 按选区
覆盖率混合，并保留源表面与 alpha。

同一文件新增 `histogram`：按 `alpha × 选区覆盖率` 加权累计 R/G/B 与亮度
（Rec.709 权重）256 桶，只读、不进入历史。它通过 `Session.histogram`
（对合成图计算）和 Wasm 的 `pz_histogram` 暴露给浏览器；`web/app.js`
在每次刷新后绘制 RGB/亮度曲线。CLI 与 JSON 命令增加 `black=…`、
`white=…`、`gamma=…` 选项，效果名列表同步。

## Alternatives considered

- 直接实现每通道曲线编辑器：控制点插值、单调性与 UI 状态都需要单独设计，
  在缺少基准样本时风险更高。色阶是曲线的子集，先落地更小的正确内核。
- 在 JavaScript 中计算直方图：会离开 `zig build test` 覆盖的 Zig 路径，
  且预览与导出可能不一致。
- 把直方图作为效果阶段进入 pipeline：直方图不产生新像素，放入会浪费
  一次表面克隆并误导历史。

## Consequences

收益：用户可在浏览器和脚本中使用色阶，实时预览仍走克隆文档，不会污染
历史；直方图按可见 alpha 与选区加权，与最终合成一致。代价：尚无曲线
控制点、每通道直方图视图或自动色阶；直方图基于合成图，不区分图层。

验证证据：Zig 测试覆盖黑白场映射、伽马端点、选区限制与非法参数，
以及直方图的 alpha/选区加权；`tests/wasm.mjs` 校验 `pz_histogram` 与
色阶在 ABI 上的行为；`tests/browser.mjs` 通过 Playwright 检查直方图绘制、
色阶预览和取消。`zig fmt --check`、`zig build`、`zig build test`、
`zig build web`、两个 Node 测试均通过。
