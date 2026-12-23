# paint-z 与成熟绘图编辑器的能力对比

分析日期为 2026-12-16，目标版本为 `0.7.36`。上游能力按下列固定提交的 README、插件说明和相关源码核对；Paint.NET v5 API 另引用官方 SDK 示例。这里比较公开声明与代码结构，不把上游自报数量当作复测结果。

> **Historical snapshot:** This comparison describes the 0.7.36 browser-era
> architecture and is retained as a dated capability record, not as current
> build guidance. Version 0.7.38 removes the HTML/JavaScript/CSS editor,
> WebAssembly, Electron and web-server paths. The current product uses a Zig
> core, the `paintz` shared library with a C ABI, the `paint-z` CLI and a native
> Zig UI for Windows and Linux. See [the current architecture](ARCHITECTURE.md)
> and [README](../README.md) for supported targets and verification commands.

## 结论

paint-z 已有可复用的栅格编辑核心，但仍**不能称为达到 paint.rs 或 paint.c 的整体水平**。
20 种混合模式、19 种效果和浏览器工具栏不等于完整的编辑工作流。
本轮已补齐分支式历史、选区变换手柄与两种移动模式、曲线/每通道直方图、
ICC 基础、逐采样笔压与修复/涂抹、图层组与偏移、后台可取消预览和性能基线。
0.4.0 补上图章采样活动图层、合成图像或任意指定栅格图层的选项、独立 .NET 效果宿主原型，以及
可拖动四角的透视变形。透视操作使用逆单应映射，同步变换像素和选区蒙版；
四边形必须有限、凸且非退化。另有 .NET 8 自定义 `IPaintZEffect` 宿主，以及
.NET 11 真实 Paint.NET 5.2.1 经典 `Effect` 宿主；GitHub Actions 固定下载并校验
官方便携版和独立的 [BoltBait Pack 611](https://www.boltbait.com/pdn/)，运行 `Flip.dll` 逐字节测试和属性型 `GaussianBlurPlus.dll` 像素测试。
0.5.0 修复了偏移图层的选区坐标，宿主使用插件专用的可回收 `AssemblyLoadContext`，复用 Paint.NET API 程序集以保持 CLR 类型身份。[主分支 Actions](https://github.com/CYoJkoY/paint-z/actions/runs/49352498623) 已通过真实经典插件测试。0.6.0 增加 `pdn-list`，可从一个 DLL 发现多个经典效果，并提供引用真实 API 和独立依赖的示例。Paint.NET 官方 v5 SDK 将 `BitmapEffect` 作为经典 `Effect`
的替代，并提供需要 Direct2D 的 GPU API；paint-z 还未实现这两个新 API 面、设置窗或对不可信插件的
安全隔离。剩余缺口包括完整 Paint.NET API/FileType/GPU 插件兼容（FileType 已有受限的 BGRA32
文档读写桥，仍未转换元数据、ICC、图层组或保存选项）、原生 GUI、原生中文/系统字体渲染与大图性能验证。

0.6.0 的 [Windows CI](https://github.com/CYoJkoY/paint-z/actions/runs/49358165970) 使用 5.1.12 编译经典示例，在 5.2.1 上验证枚举、像素、构造失败和依赖缺失。0.7.0 将标签切换改为切换独立编辑会话，同名文档也能保留各自的撤销分支。0.7.1 的 [Windows CI](https://github.com/CYoJkoY/paint-z/actions/runs/49361520340) 首次在 CI 运行大画布基准，并断言撤销与标签切换后合成结果逐字节不变。0.7.2 将图层合成限制在实际分配的 tile 和非透明像素上；新的 Windows CI 基准会量化改进并运行偏移裁剪回归测试。0.7.3 把属性值转换改为严格校验：布尔只接受 0/1，整数属性必须是范围内的整数值，溢出、非有限浮点与未定义枚举值在渲染前失败，且失败不返回部分输出。0.7.4 核对 PSD 读写实现与用户文档，将分层 RGB 8-bit、嵌套组的既有支持和未支持格式边界明确记录。0.7.5 增加基于共享格式解码器的分层文件导入：浏览器可将 PZDOC、PDN、PSD、ORA 直接追加到当前画布，CLI 也提供脚本与单次命令入口；导入保留图层语义、裁切像素并作为单个历史事务。0.7.6 让经典 Effect 的属性值按声明类型传递：数值、布尔以及枚举成员名或序数都由宿主校验后再渲染，非法成员、错误类型与越界值在产生任何像素前失败。0.7.7 修正分层导入窗口：把负图层/组偏移下被裁掉但仍可见的像素、文字锚点与单步撤销一并保留。0.7.9 扩展经典属性桥，支持字符串属性的发现、JSON 类型校验和真实像素配置；Windows CI 样本同时覆盖数值、布尔、字符串与非连续枚举。

0.7.10 增加标准 8-bit PSD 用户蒙版导入：蒙版默认值、相对位置、禁用与反相标志会影响图层 alpha；蒙版以像素形式烘焙，不支持后续编辑或无损往返。

0.7.11 扩展 PSD 导入到 16-bit 通道：RGB、alpha 与用户蒙版按 `(sample*255+32767)/65535` 舍入为 8-bit，raw 与 PackBits 行均支持；导出仍为 8-bit。0.7.12 增加 RGB、alpha 与用户蒙版的 16-bit PackBits 端到端回归用例。

0.7.13 增加 DDS 2D 纹理导入：掩码 24/32-bit RGB 与 DXT1/DXT3/DXT5 块压缩；不支持 DX10 扩展、数组、立方体贴图、体纹理及导出。DDS 像素解码和异常头边界纳入核心单元测试，实际通过状态以本版本 GitHub Actions 为准。
0.7.14 让 PDN 导出可显式合并顶层图层组：`encodeRasterizedGroups` 只写顶层图层，并把每个组的可见子层按组自身偏移合成为一个位图层；默认导出仍以 `UnsupportedPdnGroups` 拒绝组。CLI 的 `convert --rasterize-groups`、浏览器导出对话框（PDN/PSD 选项与组合并确认）以及 `save` 的 `.pdn`/`.psd` 输出共享同一实现。合并后的组不透明度与混合模式保留在合并层上，子层在 Paint.NET 中不再单独可编辑。
0.7.15 增加基线 TIFF 导入：单 IFD 的 strip 数据，支持无压缩、LZW 与 PackBits、水平预测器 2、1/2/4-bit 灰度或调色板、8/16-bit 灰度/RGB/RGBA/调色板以及 orientation 1-8；tile、planar、多页、浮点样本与 TIFF 导出仍不支持。LZW 复用 GIF 解码器，CLI、Wasm 与浏览器共用同一入口。
0.7.16 增加 DDS 导出：写出未压缩 32-bit BGRA 的 2D 纹理头与逐像素数据，CLI、Wasm 与浏览器导出共用 `codec.encode`，并有编码后解码往返的单元测试。压缩 DDS 导出、DX10 头、数组、立方体与体纹理仍不支持。
0.7.17 增加 TIFF 导出：单个小端 IFD、单 strip、无压缩 8-bit RGBA（`ExtraSamples=2`）、8 个 BitsPerSample 短整数与像素数据按偏移排列，CLI、Wasm（格式码 13）与浏览器导出共用 `codec.encode`，并有编码后解码往返的单元测试。tile、planar、多页、浮点样本与压缩 TIFF 导出仍不支持。
0.7.18 增加 PSD 图层裁剪（clipping mask）：导入读取图层记录的 clipping 字节并保留在文档层上，导出写回该标志；合成时裁剪层的前景 alpha 乘以基层 alpha 与不透明度。工程格式升级为 `PZDOC006`（每层头新增裁剪字节，仍兼容 001–005），浏览器图层面板提供「裁剪到下层」开关，并新增合成与工程往返单元测试。合并上下层时若裁剪标志不同则拒绝，避免静默改变结果。
0.7.19 把渐变扩展为 Paint.NET 的四种几何：线性、径向、反射与角度，围绕起点与终点计算，仍使用预乘 alpha 插值。顺带修正选区蒙版：此前渐变只按矩形选区裁剪，羽化选区会变成硬边；现在选区覆盖率作为逐像素权重参与合成。CLI 增加可选类型参数，浏览器为渐变工具提供类型下拉并随偏好保存，新增核心、前端、Wasm 与 Playwright 测试。
0.7.20 增加多色渐变停靠点（有序、首尾必须位于 0 与 1、仍为预乘插值）与可选 8×8 有序抖动，用于减少低色深下的色带。核心新增 `gradientMaskedStops`，原来的双颜色入口保持兼容；CLI 的 `gradient` 支持 `dither` 与 `stops:<position>:<color>,...` 参数，浏览器渐变工具的「色标」与「抖动」控件随偏好保存，并新增核心、前端、Wasm 与 Playwright 断言。
0.7.21 把曲线效果从分段线性改为单调三次 Hermite 插值（Fritsch–Carlson 切线限制）：控制点之间平滑过渡，局部极值处切线水平，因此不会在相邻控制点间过冲。控制点格式、2 至 32 个点与首尾 0/255 的校验不变，仅两个控制点时仍等价线性；新增单调段、极值段与端点映射的核心测试，浏览器曲线对话框文案同步更新。

0.7.22 参照 [Paint.NET 渐变工具](https://www.getpaint.net/doc/latest/GradientTool.html) 增加菱形、顺逆时针螺旋，以及循环与镜像重复。修正 CLI 把终点纵坐标当成类型、忽略图层偏移及浏览器双色渐变忽略抖动的问题。角度和螺旋本身按周期计算，普通与循环模式相同。尚缺放开鼠标后的端点调整、多色标透明度控制点和与 Paint.NET 的逐像素比对。

0.7.23 新增 [DoubleVectorProperty](https://paintdotnet.github.io/apidocs/api/PaintDotNet.PropertySystem.DoubleVectorProperty.html) 的发现和赋值。经典示例 `VectorOffset` 使用两个轴的不同范围，CI 检查水平与垂直位移的实际像素、非法输入拒绝与输出文件保留。只覆盖这个具体复合类型。`BitmapEffect` 的虚拟化位图和 `GpuEffect` 的 Direct2D 设备仍需独立适配。

0.7.24 修正 PSD 和 PZDOC 追加图层时丢失裁剪标志的问题。导入后可关闭裁剪，重新显示基层范围之外的原始像素。该能力与导入后烘焙进 alpha 的 PSD 用户蒙版不同。

0.7.25 增加渐变的仅透明度模式：只渐隐活动图层的 alpha，RGB 不变，起点取主色 alpha、终点取次色 alpha 的反值，`reverse` 对应 Paint.NET 的右键反向拖动；多色标时取首尾 alpha，选区羽化作为权重。CLI 接受 `transparency` 与 `reverse` 修饰词，浏览器增加「仅透明度」勾选框。0.7.26 在真实 PDN 宿主中加入 `IFileTypeFactory` 发现：运行工厂并报告 FileType 名称和读写扩展名，CI 使用 Paint.NET 5.2.1 和样例插件验证；它不实例化文档服务，也不代表 FileType 加载/保存已兼容。0.7.29 增加协议 3 的 FileType 文档读写桥：使用真实文档工厂与类型化上下文调用插件加载器/保存器，在宿主边界内往返 BGRA32 位图图层和图层属性，并以样例格式断言文件字节与像素往返；元数据、ICC、图层组与用户保存选项仍未实现，浏览器也还没有 FileType 文件对话框；CLI 的 `pdn-filetype-list/load/save` 已在同一 CI 中验证渲染像素往返。

0.7.30 把曲线效果从文本控制点升级为可交互曲线图：画布用与渲染相同的单调三次 Hermite 表绘制，支持点击添加、拖动、方向键微调（Shift 加倍）、Tab 切换选中点、Delete 或右键删除中间点以及重置；新增 `pz_curve_table` Wasm 接口供前端查询，浏览器测试覆盖拖动、键盘调整、取消不写历史与确认只产生一步撤销。

0.7.31 在输入直方图上叠加色阶映射和四条独立曲线。曲线模式按色阶、RGB 总曲线、各分色曲线顺序处理，后台返回合成图的输出直方图。新增 `vx.y.z` 标签构建，涵盖 Windows、Linux、macOS 双架构 CLI 及 WebAssembly 编辑器。

0.7.32 在七个版本化构建包完成后，由 tag 工作流创建或更新对应 GitHub Release，并将 Windows、Linux、macOS 双架构 CLI 及 WebAssembly 编辑器归档作为 Release 资产发布。0.7.33 修正发布任务的仓库上下文，使资产能真正上传。0.7.34 增加 Electron 桌面外壳及 Windows 安装/便携包、macOS DMG 与 Linux AppImage/deb，让用户直接打开绘画界面；为消除 Windows SmartScreen 与 macOS Gatekeeper 首次运行审批，需配置相应签名凭据。0.7.35 在发布前逐平台冒烟测试桌面包（Windows 安装/便携版启动、Linux deb 实际安装与启动），并让 Release 只上传最终资产。0.7.36 让自定义曲线预设持久化到浏览器存储并可保存、载入、删除，同时为调整面板增加分通道叠加开关。

## 依据与边界

- [paint.rs README（提交 `0aecc981a6ae0cd183caf3d7f9afc467f2abd8ec`）](https://github.com/daijro/paint.rs/blob/0aecc981a6ae0cd183caf3d7f9afc467f2abd8ec/README.md)：
  描述跨平台原生/Web、可编辑文字、透视变形、液化、对象选择、内容感知工具、
  多格式及 Paint.NET DLL 插件。其 [PLUGINS.md](https://github.com/daijro/paint.rs/blob/0aecc981a6ae0cd183caf3d7f9afc467f2abd8ec/PLUGINS.md)
  进一步描述嵌入 CoreCLR、替代 Paint.NET API、WinForms/GPU/FileType 支持，并明确
  仍有 API 与平台限制；文档中的插件数量和成功率属于上游自报，未在本项目复测。
- [paint.c README（提交 `d35776d9da210e5e55baf9b9a9c7800d99f10acc`）](https://github.com/vancevoj/paint.c/blob/d35776d9da210e5e55baf9b9a9c7800d99f10acc/README.md)：
  声明 Paint.NET 5.1 工作流、笔压、分支撤销、原生 C 插件及 PNG/JPEG/BMP/GIF/TGA/TIFF/WebP/DDS/ORA/PDN。
  README 明确写明它不加载 Paint.NET .NET 插件，只加载自身 C API 插件。
  [pc_hist.c](https://github.com/vancevoj/paint.c/blob/d35776d9da210e5e55baf9b9a9c7800d99f10acc/src/core/pc_hist.c) 的历史交换路径会调回落盘的 tile，并处理读取失败。paint-z 只保留内存历史，大画布长时间编辑仍有差距。
- [Paint.NET PDNv5 Effect Samples](https://github.com/paintdotnet/PdnV5EffectSamples/tree/4a66792d2cc60e4e84f323e278306a275b7bf499) 的官方示例将
  `BitmapEffect` 定义为经典 `Effect` 的替代 API，支持虚拟化输入/输出、多图层与合成文档访问、
  多像素格式；`GpuEffect` 系列走 Direct2D。项目直接引用 `Paint.NET.Plugin.SDK`，因此不能
  由 paint-z 当前的经典反射宿主替代。
- [Paint.NET API 文档](https://paintdotnet.github.io/apidocs/)：当前 API 类型和成员的官方参考；
  各插件 API 的具体兼容性仍须通过真实程序集验证。
- [StaticListChoiceProperty](https://paintdotnet.github.io/apidocs/api/PaintDotNet.PropertySystem.StaticListChoiceProperty.html) 继承 `Property<object>`。0.7.6 对照 `CreateForEnum` 与 `ValueChoices`，用非连续枚举检查 `pdn-describe` 的候选列表和 `pdn-effect` 的像素结果。枚举数值指底层整数，不能用列表下标。混合类型列表未适配。
- [paintdotjs README（提交 `5193554bacf8233446664b335a4c4d32c47efd17`）](https://github.com/LabyStudio/paintdotjs/blob/5193554bacf8233446664b335a4c4d32c47efd17/README.md)：
  描述 Web/Electron、触控、字体与快捷键设置、JavaScript 插件 API、离线工作流及
  PDN/PSD/多种格式；也明确列出原生 Paint.NET DLL 插件不能加载及性能限制。
- [Paint.NET Move Tools](https://www.getpaint.net/doc/latest/MoveTools.html)、
  [History Window](https://www.getpaint.net/doc/latest/HistoryWindow.html)：
  区分移动选中像素与移动选区，支持缩放、旋转及点击历史条目导航。
- Paint.NET 官方 [Effect](https://paintdotnet.github.io/apidocs/api/PaintDotNet.Effects.Effect.html) 已建议插件作者转向 BitmapEffect。当前宿主调用 [Render 的六参数重载](https://paintdotnet.github.io/apidocs/api/PaintDotNet.Effects.Effect.Render.html)，不会把新版效果列为经典效果。
- paint-z 结论来自实际实现：`src/document.zig`、`src/selection.zig`、
  `src/transform.zig`、`src/history.zig`、`src/frontend.zig`、`src/effects.zig`、
  `src/codec.zig`、`src/main.zig`、`src/web.zig` 与 `web/app.js`。

本对比不是竞品全量源码审计，也不是速度、画质或兼容性的实测排名。矩阵描述 paint-z 当前仓库实现；只有明确标注 CI 或样例的内容才代表运行验证，不从 API 类型可见性推导完整兼容性。
Paint.NET 的当前原生能力与其历史 MIT 开源版本必须区分；不复制参考项目代码。

## 能力矩阵（本轮改进后）

| 领域 | paint-z 实际能力 | 对照及差距 | 优先级 |
| --- | --- | --- | --- |
| 文档/图层 | 稀疏 COW tile；名称、可见性、锁、透明度、20 混合模式；复制/重排/合并；图层组（嵌套≤32 层、继承锁）与有符号图层偏移；图层面板显示等比缩略图 | 最多 32 个独立文档会话，共享剪贴板。向下合并仍受下层混合模式约束 | P1 |
| 选区 | 矩形/椭圆/套索/魔棒、五种组合、反选/扩展/羽化；移动选区与移动像素分离；仿射手柄、独立四角透视与可细分网格变形工具 | 网格为 2×2 至 8×8，双线性正向映射并以牛顿迭代求逆；共享控制点让格线位置连续，切线仍不保证连续；细分设置随浏览器偏好恢复，透视角点不保存 | P1 |
| 变换 | 整图最近邻/双线性/双三次缩放、裁剪/翻转/90°旋转；选区仿射、四角透视与连续网格变形同步处理图层像素和选区蒙版；另有独立液化笔刷 | 液化覆盖推挤、收缩、膨胀、旋转和平滑；网格是分片双线性映射，尚非连续样条或基于能量的自由形变，单次操作遍历画布，仍缺大型画布性能证据 | P1 |
| 历史 | 各标签保留独立分支与当前位置，按稳定 id 跳转，增量记录变化 tile，默认预算为根节点外 64 步，可点击历史缩略图 | 与 paint.c 相比仍缺历史分块落盘。多标签会累加内存占用，关闭和刷新后不保留撤销树 | P1 |
| 绘制 | 软笔刷、逐采样笔压、命名预设、铅笔、橡皮、形状、桶、修复、涂抹。图章可选当前层、合成图或指定层，支持对齐。左栏「明暗」工具左键提亮、右键压暗，可限定色调。七种渐变几何、三种重复设置、多色标、8×8 有序抖动、羽化边缘与仅透明度模式；渐变释放后可拖动端点，沿用原渐变参数，调整为单步撤销 | 明暗采用 HSL 明度调整；仅透明度多色标只取首尾颜色的 alpha；尚无 Paint.NET 逐像素比对 | P1 |
| 色彩/效果 | 20 种效果、选区混合、最多 64 阶段 pipeline、可取消预览、RGB 总曲线与分色叠加（可切换）、五种内置预设与可持久化的自定义曲线预设、色阶和输入输出直方图、ICC 校验与 sRGB/Display P3 转换 | 尚不能使用任意 ICC 配置转换颜色 | P1 |
| 文字 | 浏览器支持可编辑的字体族选择、粗体/斜体、对齐与样式持久化；原文和渲染像素同时保存；CLI 内置 ASCII 位图字体 | 原生渲染仍不支持系统字体及中文，浏览器字体依赖本机安装 | P1 |
| 文件 | Zig PNG/BMP/TGA/PPM/JPEG/GIF、无损 WebP 导入/导出；DDS 掩码 24/32-bit RGB 与 DXT1/3/5 导入、32-bit BGRA 导出；TIFF 导入（基线无压缩/LZW/PackBits、预测器 2、1–16-bit 灰度/RGB/RGBA/调色板、orientation 1–8）与无压缩 8-bit RGBA 导出；CRC 工程 PZDOC001–006；OpenRaster `.ora` 图层导入/导出；Paint.NET `.pdn` 图层导入/导出，导出使用 gzip 分块；PSD v1 分层 RGB 8/16-bit 导入与 8-bit 导出，支持嵌套组、raw/PackBits、`luni` 名称、标准 8/16-bit 用户蒙版(alpha 烘焙)、偏移、不透明度、裁剪层和可映射混合模式；PZDOC/PDN/PSD/ORA 可以追加到现有文档 | WebP 已验证 Pillow/libwebp 双向像素互操作和 Chromium 读取，原生有损/动画 WebP、AVIF 仍缺；TIFF 导出固定单 IFD 与无压缩 8-bit RGBA，不支持 tile、planar、多页、浮点样本或压缩导出；DDS 仅导出未压缩 32-bit BGRA，不支持 DX10、数组、立方体、体纹理或压缩导出；GIF 导出为单帧。PSD 16-bit 导入按比例舍入为 8-bit，导出固定 8-bit；用户蒙版导入后烘焙为 alpha，不能继续编辑或保留导出；扩展蒙版参数、混合范围、PSB、32-bit/CMYK 和主流 GUI 验证仍缺。JPEG 已支持 8-bit Huffman 基线、渐进扫描、DRI 重启标记、Adobe CMYK 与 YCCK，尚缺 12-bit。PDN 导出覆盖 Paint.NET 4 的 14 种混合模式；默认拒绝图层组，显式合并时每个顶层组写为一个位图层。`.ora` 保留嵌套组、偏移与透明度，文字转为像素。导入裁切到目标画布大小，并对负累计偏移补偿源窗口、本地图层偏移和可编辑文字锚点；更广泛的画布外图层像素模型仍未实现 | P1 |
| 性能 | 稀疏存储及 COW 快照；composite 仅处理分配 tile 中的非透明像素；后台可取消预览；`tests/benchmark.mjs` 在 CI 记录 512x512 composite（中位 4.1ms）、工程编码（3.0ms）、四层 2048x2048 稀疏渲染（10.2ms，0.7.1 为 139ms）、8px 笔划+撤销（1.4ms）与 1000 次标签往返（0.04ms），并断言撤销/切标签后整幅合成逐字节不变 | 多数其他算法仍扫描全画布；无局部重绘、GPU；大图基准仅覆盖 Windows runner 的 Wasm 单线程 | P1 |
| 插件 | .NET 8 自定义 `IPaintZEffect` 宿主及 .NET 11 真实经典 `Effect` 宿主。支持效果枚举、属性发现、数值、布尔、字符串、枚举、二维向量、范围校验、局部 ROI、独立依赖与 CLI 回滚；FileType 工厂发现返回名称与扩展名，协议 3 的 `filetype-load`/`filetype-save` 通过真实文档工厂、加载器和保存器往返 BGRA32 位图图层及图层属性。CI 固定 Paint.NET 5.2.1 并验证 `Flip.dll`、`GaussianBlurPlus.dll`、自编经典效果和 FileType 样例往返 | paint.rs 用嵌入式 CLR 和替代 API 支持更多插件。本项目仍缺 `BitmapEffect`、GPU、IndirectUI/WinForms 与设置持久化；FileType 桥依赖 5.2.1 内部具体类型，只接受 BGRA32、同尺寸位图图层，尚不转换元数据、ICC、图层组或用户保存选项，浏览器也还没有插件文件流程；CLI 已提供 `pdn-filetype-list/load/save` 并由 CI 验证像素往返。paint.c 和 paintdotjs 分别使用自身 C/JS API | P0 |
| 交互/交付 | 暗色 Web 多文档标签、标尺/网格/缩放、CLI，以及 Electron 桌面外壳；按 `vx.y.z` 标签在 GitHub Actions 构建并发布 Windows 与 Linux（x86_64/arm64）CLI 归档、Windows 安装/便携包与 Linux AppImage/deb（0.7.38 起不再发布 macOS 与独立网页版）；偏好跨刷新保留；IndexedDB 自动保存全部打开文档的 PZDOC 快照并在启动时恢复活动标签 | 桌面安装包尚无代码签名（Windows SmartScreen 会提示）；浏览器本地存储仍受配额与用户清理影响，撤销历史不进入恢复快照；paintdotjs 是有价值的 Web 工作流参照 | P2 |

## 本轮选择及架构理由

1. **统一重采样与仿射选区变换**：最近邻、双线性、双三次共享预乘透明度采样；
   缩放使用边缘钳制，选区变换使用透明边界，避免把外部颜色带入选区。
   逆向映射支持平移、绕选区中心旋转、非均匀缩放和负缩放镜像。
   像素与蒙版使用同一映射；另提供仅变换选区的路径。
   核心操作先准备替换文档再交换，错误不污染原文档；沿用现有事务而非另建历史系统。
   四点透视继续复用同一逆向采样器：用户拖动四角定义目标四边形，核心求逆
   单应矩阵并回采像素与蒙版。这样 UI 保持单工具、四个明确控制点；代价是只做
   凸四边形的整体透视；液化另用独立左栏画笔工具，不扩展透视手柄状态。
   液化在每个手势开始时保存一份源快照，并对各笔刷覆盖区域逆向采样，
   避免按扫描次序污染相邻像素；支持推挤、收缩、膨胀、旋转和平滑，
   压力、硬度、选区和蒙版控制影响范围。网格变形把控制点划成四边形，
   每格双线性映射后牛顿求逆回采整层，相邻格在公共边上取值一致，并按
   选区覆盖率与原像素混合。
2. **分支式历史树**：提交追加子节点而不丢弃 redo 分支，节点仅保存受影响
   tile 的补丁；按稳定 id 跳转，UI 展示当前路径与其他分支，超出上限时裁剪
   最旧叶子。
3. **贯通交付**：核心、CLI、JSON/Wasm、浏览器入口、测试和文档同时更新。
   浏览器提供角点缩放和参数对话框，旋转/镜像/精确偏移无需手写 JSON。
4. **色阶、曲线与直方图**：色阶按输入黑白场归一化后应用伽马；曲线用 2–32
   个输入严格递增的控制点做单调三次 Hermite 插值，可分通道编辑。直方图按可见 alpha 与选区
   覆盖率加权，只读、不进入历史，浏览器面板可切换各通道或亮度。

不选择先增加几十个效果：那不能修复编辑基础的断层。
**Paint.NET 插件兼容仍是当前最高优先级架构缺口之一。** 官方 FileType API 进一步表明，
加载器接收 `Stream` 并返回可变 `IFileTypeDocument`，保存器接收只读文档并写入 `Stream`；
文档工厂创建文档及图层、元数据对象，并声明可用像素格式。因而真实 FileType
兼容不能停在工厂实例化或扩展名列表，还必须桥接文档工厂、位图像素存取、图层属性、
元数据与保存选项，并以真实格式样本往返验证。
paint.rs 的证据表明，
兼容不是把 DLL 交给 CLR 反射即可：当前宿主按经典 `Effect` 族调用六参数 `Render`，
通过 `PropertyCollection` 应用属性并发现基础元数据。官方 SDK 示例将 `BitmapEffect`
列为经典 `Effect` 的替代品，另有依赖 Direct2D 的 GPU 效果；它们需要独立适配器和
真实运行时契约，旧反射路径不能假定可用。`0.7.29` 的 `filetype-load`/`filetype-save` 已调用真实加载器
与保存器，但目前只在宿主协议内传输 BGRA32 同尺寸位图图层，且依赖 5.2.1 内部具体类型。CI 固定运行
Paint.NET 5.2.1 便携版的经典样本，提供可重复证据，但不声称支持新 SDK、配置 UI、完整 FileType 语义、硬隔离或跨平台。
保留隔离宿主边界，并按 API 族增量实现与验证；PaintDotNet 类型不进入 Zig/Wasm 核心。
paint.c 明确选择自身 C API，paintdotjs 选择 JS API；二者都不能作为 PDN DLL 兼容的替代证明。
不选择一次移植内容感知填充或 SAM：运行时/模型/质量验证成本远高于本轮基础能力收益。

## 验收与后续

本轮验收覆盖：仿射几何、透明边缘、最近邻与高质量采样、部分覆盖率蒙版、
锁/文字层、空选区和非有限/退化参数、重叠移动、撤销重做、分配失败回滚；
历史跳转及分支丢弃；Wasm 预览隔离和真实浏览器操作。

当前仍不能宣称与 paint.rs、paint.c 或 paintdotjs 等价。插件范围仍局限经典 `Effect`。
透视、网格变形、液化、PSD/PDN 互操作、文字样式、多文档、笔刷预设、跨层图章采样、
JPEG/WebP、图层与历史缩略图、以及分层文件作为图层导入已进入代码与版本化决策记录；
完整 Paint.NET API 兼容仍有缺口。
PSD 已支持分层 RGB 8-bit v1 读写、嵌套组、标准用户蒙版（烘焙进 alpha）、裁剪层与 16-bit 导入
（舍入为 8-bit，导出仍为 8-bit），但尚不支持混合范围、PSB、CMYK，也缺少
Photoshop/GIMP/Krita GUI 交叉验证。后续优先实现 PDNv5 CPU
`BitmapEffect` 适配和设置 UI，再评估
GPU/FileType 文档桥接（FileType 工厂发现已完成）；编辑器侧持续补原生字体渲染、局部重绘、大图性能基准与桌面包装。
0.4.0 把图章采样统一为单一来源下拉（当前图层 / 合成图像 / 指定图层），指定图层按稳定 ID
解析，跨重排、组偏移与隐藏状态取样，CLI、JSON 与浏览器共用同一前端路径；同时修正了
采样下拉在每次刷新后被重置的缺陷。
内容感知及高级变形须另设画质样本、算法基准、取消行为和性能门槛。

OpenRaster 互操作已补齐（见
`docs/decisions/implemented/feature/2026-12-13-openraster.md`），Paint.NET PDN
导入也已实现并用真实 4.21 样本对照 pypdn
（`docs/decisions/implemented/feature/2026-12-14-pdn-import.md`），PDN 导出见
`docs/decisions/implemented/feature/2026-12-14-pdn-export.md`；PNG 写出使用
flate 压缩；JPEG 导入与导出均由 Zig 核心处理（导出为基线 4:4:4、透明铺白；
导入支持基线、渐进扫描、DRI 重启标记和 Adobe CMYK，测试与 Pillow 独立解码
对照；12-bit 精度尚不支持），GIF 由 Zig 核心解析（多帧、透明、
隔行、帧处置与延迟）并导出单帧 256 色调色板 GIF89a。无损单帧 WebP 的
CLI、Wasm 和浏览器互操作证据见[编解码器决策](decisions/implemented/feature/2026-12-14-native-webp.md)。

JPEG 解码支持 8-bit Huffman 基线及渐进式扫描，并校验 DRI 重启间隔中的 RST
标记序列、逐间隔重置预测状态；12-bit 精度仍不支持。渐进式解码由 Pillow
独立像素参考覆盖；文件能力表中的格式限制说明应以此为准。

PSD 组导出的独立读取证据、解析器对组名的语义以及尚未完成的 GUI 互操作验证，见
`docs/decisions/implemented/feature/2026-12-14-psd-layered-group-export.md`。
0.7.4 更正 README 中已经过时的“PSD 导出未实现”说明，并将实际支持边界与上述验证缺口列清楚。0.7.5 让分层文件可作为单次撤销操作追加到当前文档；0.7.7 修复较小目标画布上的负偏移裁切，将累计图层偏移转换为源像素窗口偏移，并反向补偿本地图层偏移和可编辑文字锚点。缩略图已存在于图层面板与历史 Wasm ABI，不再列为未实现缺口。0.7.6 将属性协议从“仅有限浮点”扩展为按声明类型解释的 JSON 值，并保留 0.7.3 的严格校验。
