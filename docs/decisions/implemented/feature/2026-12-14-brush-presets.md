# Agent Note: 命名笔刷预设

Status: implemented

## Problem

画笔的大小、硬度和不透明度只能逐个调整。频繁在细节笔与大面积软笔之间切换
时，需要反复重设三个控件，与 paint.rs、paintdotjs 等编辑器的笔刷预设体验有差距。

## Decision

工具设置栏增加预设下拉框、名称输入与保存/删除按钮。预设以
`{name, diameter, hardness, opacity}` 形式存放在浏览器
`localStorage` 的 `paint-z.brush-presets` 键下，同名保存会覆盖。
选择预设会回填三个控件；删除会移除当前选中项。

## Alternatives considered

- 将预设存入工程文件：预设是跨文档的个人工具配置，不应随文档传播，
  也会无谓地复杂化 `PZDOC` 格式。
- 在 Zig 核心实现预设管理：核心不持有 UI 工具状态，浏览器存储已足够；
  原生前端如需要可复用同样的数据结构。
- 固定内置若干预设：无法覆盖用户自己的常用组合，灵活性不足。

## Consequences

预设只影响工具参数，不进入文档、历史或撤销栈。存储失败（如隐私模式禁用
`localStorage`）时读取回退为空列表，界面仍可使用默认参数。

验证证据：Playwright 测试保存预设、修改参数、重新载入并核对控件回填值，
另在独立页面重新加载后确认预设仍存在并可删除。
