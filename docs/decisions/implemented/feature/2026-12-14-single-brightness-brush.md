# Agent Note: 单一明暗笔刷

Status: implemented

Superseded by [变亮与变暗作为独立工具](2026-12-14-separate-dodge-burn-tools.md), which is itself superseded by [明暗工具回归单一入口](2026-12-14-unified-brightness-tool.md): the UI is back to one 明暗 tool (left button brightens, right button darkens) without a mode dropdown.

Supersedes the toolbox choice in [明暗笔刷的亮度模型与右键反向](2026-12-14-tonal-brush-lightness.md); the HSL pixel model and its test evidence remain in force.

## Problem

左侧明暗区此前同时放置「变亮」和「变暗」两个工具，切换方向需要重新选工具。用户希望借鉴 PixiEditor 的亮度笔刷，把明暗处理作为一个独立绘画工具。

## Decision

左侧只显示一个「明暗笔刷」。鼠标左键涂抹提亮，右键涂抹压暗；键盘 O/U 选择工具并分别设置提亮/压暗模式。工具设置栏也提供模式下拉，使触屏和没有右键的输入设备可用。两种操作继续调用 Zig 核心既有的 `dodgeBurn`，保持相同的 HSL 明度模型、选区、画笔、笔压和撤销行为。

PixiEditor 的 `IBrightnessToolHandler` 将提亮/压暗方向与鼠标键分开，内置 Brightness 笔刷图使用右键状态驱动方向。本项目沿用左右键的直接映射，并增加显式模式下拉，以覆盖触屏输入。

## Alternatives considered

- 保留两个独立按钮：方向明确，但要在两个工具之间切换，不符合用户要求的单一明暗工具。
- 只用左键并通过模式下拉选择方向：兼容触屏，但桌面绘画增加操作步骤；保留下拉作为右键之外的输入方式。

## Consequences

明暗操作共享一个侧栏入口，鼠标用户可以直接用不同按键分别打亮部和暗部；触屏用户可以在设置栏切换方向。O 与 U 保持原来的明暗快捷键习惯，并选择同一个工具的不同模式。CLI/Wasm 底层的 `dodge`、`burn` 命令仍为两个明确操作，不改变程序化接口。

## Verification

`tests/browser.mjs` 覆盖单一侧栏按钮、左右键分别涂抹、触屏模式选择和 O/U 快捷键。完整验证命令记录在本次变更交付中。
