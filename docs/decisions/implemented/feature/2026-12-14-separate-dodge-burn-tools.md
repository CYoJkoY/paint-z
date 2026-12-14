# Agent Note: 变亮与变暗作为独立工具

Status: implemented

Superseded by [明暗工具回归单一入口](2026-12-14-unified-brightness-tool.md): the sidebar now exposes one 明暗 tool with left-button brighten and right-button darken.

Supersedes the toolbox and mouse-button interaction in [单一明暗笔刷](2026-12-14-single-brightness-brush.md); the HSL pixel model from [明暗笔刷的亮度模型与右键反向](2026-12-14-tonal-brush-lightness.md) remains in force.

## Problem

单一「明暗笔刷」把方向藏在鼠标按键和模式下拉里：左键提亮、右键压暗，触屏还要先切换下拉。用户希望像 PixiEditor 的变亮和变暗那样，把两者作为左侧栏的独立工具，拿起哪个就涂哪个。

## Decision

左侧「明暗」区放置两个独立工具：「变亮」（O）和「变暗」（U）。选中哪个工具，左键拖动就执行哪个方向；不再有右键反向，也没有明暗模式下拉。两者共享强度与目标色调设置，继续调用 Zig 核心的 `dodgeBurn`，因此 HSL 明度模型、色度重算、选区、画笔、笔压和撤销行为完全不变。CLI/Wasm 仍以 `dodge`、`burn` 两个命令暴露方向。

PixiEditor 的 `IBrightnessToolHandler` 同样把方向与工具状态绑定，内置 Brightness 笔刷图按方向区分。这里采用两个并列按钮而不是一个按钮加修饰键，是因为在触屏和手写笔上不存在可靠的右键，而两个按钮对所有输入设备一致。

## Alternatives considered

- 保留单一工具加模式下拉：侧栏更短，但每次改方向都要多一步，且右键在触屏上不可用。
- 单一工具加右键反向：桌面鼠标操作快，但发现性差，用户无法从按钮看出当前方向。
- 两个独立按钮：占用两行侧栏，但方向始终可见，快捷键和点击行为一致。

## Consequences

O 选择变亮、U 选择变暗，与各自按钮一一对应；右键菜单恢复为浏览器默认行为。目标色调下拉仅在两个明暗工具中显示，强度滑块继续与液化共享。UI 保持 Paint.NET 风格的朴素配色，不引入额外装饰。

## Verification

`tests/browser.mjs` 覆盖两个独立按钮、各自涂抹方向、饱和色高光、目标色调设置与 O/U 快捷键。完整的 `zig fmt --check`、`zig build`、`zig build test`、`zig build web`、`node tests/wasm.mjs` 与 Playwright 结果记录在本次交付说明中。
