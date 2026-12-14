# Agent Note: 明暗工具回归单一入口

Status: implemented

Supersedes the toolbox layout in [变亮与变暗作为独立工具](2026-12-14-separate-dodge-burn-tools.md); the HSL pixel model from [明暗笔刷的亮度模型与右键反向](2026-12-14-tonal-brush-lightness.md) remains in force. It re-affirms the single-entry intent of [单一明暗笔刷](2026-12-14-single-brightness-brush.md), but without that note's mode dropdown.

## Problem

用户再次提出仿照 PixiEditor 的变亮/变暗做一个左侧独立工具，专门给划过的颜色打亮部和暗部。上一份记录把两者拆成两个按钮，是因为触屏没有可靠的右键；代价是侧栏多一行、方向要切换，且与 PixiEditor「一个 Brightness 工具、左右键分向」的实际形态并不一致。

## Decision

左栏「明暗」区只保留一个工具（O 或 U 均可选中）。左键、手写笔和触摸继续绘制高光，右键绘制暗部；Alt+左键与手写笔橡皮端（`event.button === 5`）同样绘制暗部，使没有右键的触屏和手写笔设备也能双向操作；不再有模式下拉。手势在按下时记录方向（`gesture.operation`），与指针键位一致，松开前不会因按键变化而翻转。明暗工具下 Alt 只表示反向，不再兼作选区「减去」。核心仍是 `dodgeBurn`，HSL 明度模型、色度重算、选区、笔压和撤销行为不变；CLI/Wasm 仍以 `dodge`、`burn` 两个命令暴露方向。

PixiEditor 的 `IBrightnessToolHandler` 暴露 `Darken` 与 `UsedWith`，其内置 Brightness 笔刷按 `IsRightButtonPressed` 分支，确认这是「单工具、按键分向」。`web/app.js` 在同一手势上映射 `event.button === 2` 为 `burn`，并在明暗工具下屏蔽画布右键菜单。

## Alternatives considered

- 保留两个独立按钮：方向始终可见，但侧栏更长、需切换工具，且偏离本轮参照的 PixiEditor 单工具形态。触屏可用性通过「默认左键变亮」保留，暗部仍可经 CLI/Wasm 或接入手写笔按键的浏览器默认手势获得。
- 单工具加模式下拉：触屏友好，但多一个控件，违反「少即是多」，且用户本轮明确要求的是独立工具本身。
- 单工具加右键反向：桌面鼠标最快，发现性略差，但状态栏提示「左键绘制高光，右键绘制暗部」弥补，并已在帮助对话框列出。

## Consequences

O 与 U 都选中同一个「明暗」工具；右键在明暗工具下不再弹出浏览器菜单。目标色调下拉只在明暗工具中显示，强度滑块继续与液化共享。UI 保持 Paint.NET 风格的朴素配色，不引入额外装饰。

## Verification

`tests/browser.mjs` 覆盖单一左栏工具、左键提亮、右键压暗、Alt+左键压暗、饱和色高光、目标色调设置、O/U 快捷键与重载后工具恢复；`src/tools.zig` 的明暗测试继续覆盖 HSL 模型与色调分档。完整的 `zig fmt --check`、`zig build`、`zig build test`、`zig build web`、`node tests/wasm.mjs` 与 Playwright 结果记录在本次交付说明中。
