# Agent Note: 四角透视变形

Status: implemented

## Problem

对比分析（`docs/COMPARISON.md`）指出 paint-z 的选区变换只有仿射能力
（平移、缩放、旋转、镜像），缺少 paint.rs 一类的透视角点变形。用户要求
至少达到 paint.rs 的水平，并保持 Paint.NET 式克制的单工具交互。约束是
像素与选区蒙版必须同步变换、错误不能污染文档、活动图层的偏移必须正确
处理，且现有仿射路径不能被破坏。

## Decision

`src/transform.zig` 新增 `Perspective`（四个目标角点 + 重采样滤波器）与
内部 `Mapping`（3×3 单应矩阵）。`Perspective.inverse()` 以单位正方形为源，
解 8 元线性方程组求出目标四边形到单位正方形的逆映射；角点必须有限、
数值不过大，四边形必须凸且非退化，分母在单位正方形内必须为正。

仿射与透视共用一条逆向采样路径 `selectedMapped`：它按
`document.offset(active)` 读写活动图层像素，选区蒙版保持画布坐标，并在
替换文档前完成全部工作，因此失败时原文档不变。`perspective` 入口支持
整图或仅变换选区（无选区时返回 `NoSelection`）。

对外暴露为 `Operation.perspective` / `perspective_selection` 与
`Command.perspective_corners`，CLI 增加
`perspective x1 y1 x2 y2 x3 y3 x4 y4 [filter]`。浏览器工具栏新增独立的
「透视变形」工具：在移动工具的边界上显示四个角点，拖动角点时实时预览，
未点中角点则不开始手势，释放后作为一次可撤销操作提交。

## Alternatives considered

- 先做任意网格变形：需要可增删的控制点、网格插值和更复杂的 UI 状态，
  在没有基准样本时风险更高。四角透视是网格变形的子集，先落地更小的
  正确内核。
- 在 JavaScript 中做映射：会离开 `zig build test` 覆盖的 Zig 路径，且
  预览与最终结果可能不一致。
- 复刻 paint.rs 的整个变形工作流：其交互与历史模型不同，直接照搬会
  破坏现有的仿射手柄与单操作历史语义。

## Consequences

收益：支持常用四点透视，像素与蒙版使用同一映射，CLI、Wasm 与 Web 一致，
并复用仿射的采样与事务路径。代价：只处理凸四边形，不提供任意网格控制点
或透视参数持久化；角点手柄目前只在移动工具边界上操作。液化另由独立画笔
工具提供，见[液化笔刷决策](2026-12-14-liquify-brush.md)。

验证证据：Zig 测试覆盖矩形透视映射、折叠四边形拒绝、仅变换选区及
无选区错误；`tests/wasm.mjs` 校验透视命令的边缘透明与内部像素保留并可撤销；
`tests/browser.mjs` 通过 Playwright 检查工具可见、可拖动且只提交一次撤销。
`zig fmt --check`、`zig build`、`zig build test`、`zig build web`、
`node tests/wasm.mjs` 与浏览器套件均通过。
