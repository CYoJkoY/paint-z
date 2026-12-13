# Agent Note: 液化笔刷

Status: implemented

## Problem

`docs/COMPARISON.md` 将液化列为 paint.rs 对 paint-z 的重要变形能力差距。
四角透视工具适用于整体单应变换，不适合局部手绘推挤。新工具需要支持
Paint.NET 风格的轻量 UI，在核心、CLI、Wasm 和浏览器保持一致，且遵守
已有笔刷压力、硬度、选区、蒙版、事务撤销与后台预览路径。

## Decision

在 `src/tools.zig` 实现独立 `liquify` 操作，提供推挤、收缩、膨胀、旋转与
平滑五种模式。操作为每次手势克隆源图像，各目标像素均从该稳定快照逆向
采样，避免像素遍历次序导致的拖影差异。几何模式用双线性预乘 alpha 采样；
平滑模式用局部 alpha 加权邻域，并按画笔覆盖率混合。笔压影响局部半径，
硬度控制边缘衰减，选区和笔刷蒙版限制影响范围。编辑仍经共享命令层提交，
因此整条手势作为一项标准历史事务；Web 预览复用现有可取消 Worker。

左侧新增单独「液化」画笔入口和键盘快捷键 Q。现有通用强度滑块在液化时
控制变形幅度，模式下拉选择五种方式。变亮/变暗仍处于独立的左栏「明暗」
组，继续使用各自的强度和阴影/中间调/高光控制。

CLI 新增 `liquify <x1> <y1> [<x2> <y2> ...] <diameter> [strength] [mode]`，
JSON/Wasm 使用 `op: "liquify"`、`liquify_mode` 与已有 brush 字段。

## Alternatives considered

- 将液化并入四角透视：两种工具的操作方式分别为画笔局部变形和角点定义
  的整体映射；混合状态会让简单工具的 UI 与预览更难理解。
- 在 JavaScript 中实现变形：会产生 CLI、Wasm 与 Web 结果不一致，并绕过
  核心库验证，因此在 Zig 核心实现。
- 每访问一个目标像素就读取已修改画布：路径会依赖遍历顺序，导致像素被
  重复拖动；使用稳定快照避免这一问题，代价是每次手势多一份 COW 表面快照。

## Consequences

液化现可从共享编辑命令、CLI 和浏览器调用，且同一操作受选区与笔刷蒙版
约束。算法在整个手势内读取一份源快照，所以重叠笔刷段不会逐段累积，
更适合稳定的单次局部变形；若日后需要多次迭代式液化，需要明确的逐 dab
快照/累积模型。尚无任意网格变形、笔刷形状、边界模式选择和大图性能基准；
工具仅支持圆形覆盖及画布外透明采样。

验证证据：Zig 单测覆盖推挤位移、区域边界、平滑和强度验证，CLI 单测覆盖
液化解析与执行；`tests/wasm.mjs` 覆盖几何变形、范围隔离与撤销；
`tests/browser.mjs` 覆盖左栏入口、模式控件、真实画布手势及撤销。
`zig fmt --check build.zig build.zig.zon src`、`zig build`、`zig build test`、
`zig build web`、`node tests/wasm.mjs` 与 Playwright 浏览器套件均通过。
