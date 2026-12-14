# Agent Note: OpenRaster 图层互操作

Status: implemented

## Problem

`docs/COMPARISON.md` 将文件互操作列为 P1：paint-z 只能读写自己的
`PZDOC` 工程与若干单图格式，无法与 GIMP、Krita、MyPaint 等编辑器交换
分层文档。用户要求继续深度完善，至少达到 paint.rs 的水平。约束是
保留 CLI/JSON/Wasm 的既有接口，导入失败不能破坏当前文档，且必须与
外部工具生成的文件互操作，而不只是自身往返。

## Decision

新增 `src/openraster.zig`，按 OpenRaster 0.0.6 基线规范读写 `.ora`：

- `src/ora_zip.zig` 提供严格的 ZIP 读取（仅 stored/deflate、支持 data
  descriptor、校验中央目录与本地头一致、CRC32、路径与大小上限）以及
  stored 条目写出；`mimetype` 固定为第一个、未压缩、无 extra 字段的条目。
- `src/ora_xml.zig` 只解析 `stack.xml` 所需的 XML 子集，解码标准与数字
  实体，拒绝 DTD、重复属性与非法字符；导出时正确转义属性值。
- 导出保留图层名称、可见性、透明度及 OpenRaster 能表达的混合模式，
  写出每层 PNG、`mergedimage.png` 与 `Thumbnails/thumbnail.png`。文字层
  写出已渲染像素，重开为普通图层；选区与锁定状态不属于 OpenRaster。
- 图层按规范从上到下存储，读入后反转为 paint-z 的自下而上顺序；
  `selected="true"` 恢复活动层；有符号偏移保留在图层上，由合成阶段
  统一应用，画布外像素自然裁剪。
- 嵌套组按其树结构递归读写：组自身作为 `<stack>` 保存名称、可见性、
  `opacity`、`composite-op` 与 `x`/`y`，子层按组内顺序排列。
- 非 PNG 图层、未知混合模式、超过 32 层嵌套或 256 个条目等无法正确
  还原的结构返回明确错误。新文档完全构建成功后才替换当前文档，
  因此损坏文件是原子的。
- `src/formats.zig` 按 `PZDOC`、`PK` 与图像签名分派；CLI 的 `info`、
  `export`、`convert`、`open` 和浏览器打开/导出共用此路径。

## Alternatives considered

- 只导出合并图像：实现最简单，但没有图层互操作，不能解决对比指出的缺口。
- 依赖 `std.zip`：其迭代器要求可 seek 的 `Io.File.Reader`，而核心与 Wasm
  处理内存切片；自己实现读取还能强制路径、大小与重叠条目校验。
- 引入完整 XML 库：项目中不存在 XML 依赖，且 `stack.xml` 只需很小的子集；
  手写解析器可以明确拒绝 DTD 和畸形输入。
- 静默把不支持的混合模式改成 normal：会改变画面，因此选择导出失败。

## Consequences

收益：可与外部编辑器交换图层、名称、透明度和常用混合模式，浏览器也能
直接打开 `.ora`。代价：`.ora` 不保留可编辑文字、选区、锁定状态及
paint-z 独有的混合模式；解压与图层像素完全在内存中，
因此文件与文档像素均有上限。PNG 写出仍使用 stored deflate，文件偏大。

验证证据：Zig 测试覆盖分配失败、实体与中文图层名、有符号极端偏移、
成对图层裁剪、错误 mimetype、路径穿越、非法 XML、未知混合模式、
缺失图层、截断 ZIP 与 CRC 错误，以及嵌套组的往返（层级、组偏移、
组不透明度、组混合模式、子层偏移与合成结果一致）；`tests/wasm.mjs` 检查 ABI 导入导出、
合成像素一致性与失败后文档不变；`tests/browser.mjs` 端到端导出/打开
`.ora` 并检查错误回滚；`tests/openraster.py` 用 Python 标准库独立生成
stored/deflate、可 seek 与流式 ZIP，并独立解析导出文件。
`zig fmt --check`、`zig build`、`zig build test`、`zig build web` 与
Node/Playwright 测试均通过。
