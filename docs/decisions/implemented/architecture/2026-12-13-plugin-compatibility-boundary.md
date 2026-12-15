# Agent Note: 插件兼容边界与 Paint.NET 宿主路线

Status: implemented

宿主边界已实现：自定义 `IPaintZEffect` 协议、加载真实 Paint.NET 经典 Effect 的 .NET 11 宿主，以及 Zig CLI 的独立进程调用。经典 Effect 像素兼容由真实 `Flip.dll` 测试证明；完整 Paint.NET 插件兼容仍未实现。

## Problem

paint.rs 的固定版本文档说明，它以嵌入式 CoreCLR 和自有 Paint.NET API 替代层运行原始 DLL，覆盖经典 Effect、部分 WinForms 设置窗、FileType 与 GPU API，并同时列出尚未覆盖的 API、平台和系统依赖限制。paint.c 选择独立的 C 插件接口，并明确不加载 Paint.NET .NET 插件；paintdotjs 提供独立版本化 JavaScript API，也明确原生 DLL 不兼容。因此，通用插件接口、DLL 反射加载、单个效果跑通均不能证明 Paint.NET 兼容。

Zig/Wasm 核心跨平台，浏览器不能直接加载任意 .NET 程序集。`pdn-host/PaintZ.RealPdnHost` 从 Paint.NET 目录解析 `PaintDotNet.*` 程序集，构造 `Surface`、`RenderArgs`、`EffectEnvironmentParameters` 与 `EffectSelectionInfo`，调用经典效果的六参数 `Render`，再把 BGRA 转回 RGBA。宿主注入 Paint.NET 的 `IEnumLocalizerFactory` 服务，供属性型插件创建属性集合。测试设置 `DOTNET_ReadyToRun=0`，避免预编译程序集与 JIT 版本不匹配。

Paint.NET 5.2.1 便携包的 `Effects` 目录为空。两个经典插件均来自独立的 [BoltBait Pack 611](https://www.boltbait.com/pdn/)。CI 分别校验两个包的 SHA-256，只读取安装包中的指定资源，不启动安装程序，也不在仓库中再分发 DLL。

## Decision

1. PDN 兼容层作为隔离的宿主边界实现，不把 `PaintDotNet.*` 替代类型混入 Zig 核心。宿主通过明确版本的二进制协议传输图像区域、效果属性、取消信号与元数据；Zig 保留文档、选择、历史和事务的所有权。
2. 插件执行结果必须先写入隔离缓冲区，成功且尺寸、格式、范围校验通过后才提交至历史；异常、取消和非法输出保持文档不变。
3. 兼容验收按真实 DLL 清单分层覆盖经典 Effect、属性/IndirectUI、EffectConfigDialog、FileType、GPU API、插件依赖、取消/区域渲染及 Windows 外平台。每个条目记录插件版本、API 能力和像素差异，不以“加载成功”代替行为兼容。
4. 宿主权限按网络、文件、子进程、原生库分别隔离；无法形成硬隔离的平台不把权限提示宣传为安全沙箱。Web 侧只允许受限插件格式，不因 .NET 桌面宿主而开放浏览器任意代码执行。
5. `pdn-host/` 同时包含 .NET 8 自定义效果协议与反相样本，以及 .NET 11 的真实 Paint.NET 经典 Effect 宿主。Zig CLI 的 `pdn-effect` 命令以隔离事务渲染活动图层，并支持外部宿主超时与失败回滚；自定义宿主与真实宿主的像素验证分别由 `tests/pdn-host.mjs`、`tests/pdn-real.mjs` 覆盖。`IPaintZEffect` 仍是 paint-z 自定义接口。PDN/PSD 文件格式解析是另一个互操作任务，不能由插件宿主替代。
6. 协议版本 2 把选择边界框作为 ROI 传入宿主：宿主用该矩形构造 `EffectSelectionInfo`、`PdnRegion` 与六参数 `Render` 的 ROI 列表，因此插件可以查询真实选择边界。坐标仍是整层画布坐标，宿主仍渲染整层；CLI 在宿主成功返回后，将输出按 paint-z 的选择蒙版覆盖率合成回原图层，因此硬选择与羽化选择都限制最终改动。空选区不启动宿主并原样返回。失败仍不污染文档与历史。
7. 已达成：隔离宿主可加载真实 Paint.NET 经典 Effect DLL 并通过像素兼容测试（`tests/pdn-real.mjs`，Paint.NET 5.2.1 `Flip.dll`，3×2 RGBA 逐字节断言，含越界 ROI 拒绝）；Zig CLI 能管理宿主进程，覆盖活动图层像素往返、硬超时、异常回滚与进程退出；兼容层不在 Zig 核心中引入 `PaintDotNet.*` 类型。`src/pdn.zig` 的进程夹具测试断言协议版本、ROI 字段、不透明与半透明选择的结果裁切，以及空选区不调用宿主。
8. 协议版本 3 携带效果属性：请求的 `properties` 是以 Paint.NET 属性名为键的 JSON 基本值映射。宿主对 `PropertyBasedEffect` 调用其公开 `CreatePropertyCollection`，用 `PropertyCollection.TryGetProperty` 按名查找，以最具体的可写 `Property.Value` 赋值（按声明类型严格转换），再构造 `PropertyBasedEffectConfigToken` 并先调用 `SetRenderInfo(token, destination, source)`，最后把同一 token 传给六参数 `Render`。未知属性名或非法类型值在渲染前失败，不返回部分结果。属性型插件需要的运行时服务由宿主注入；在 `.NET 11` 下 `GaussianBlurPlus.dll` 已通过真实像素测试，属性值经自定义宿主协议另有端到端测试。
9. 真实宿主增加协议级 `action: "describe"`：实例化效果并创建属性集合，通过 `PropertyNames` 与 `TryGetProperty` 返回属性名、`Value` 的类型类别、默认值及枚举成员。它不声称可构造 IndirectUI。数值属性只有在 Paint.NET 对象公开 `MinValue`/`MaxValue` 时才报告这些范围；赋值前按相同元数据拒绝越界值。真实插件测试覆盖 0..10 范围描述及上下界拒绝。Zig 客户端以 `pdn-describe <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <type-name>` 复用 `render` 的进程截止时间、退出码与响应大小限制，并在打印前校验协议版本、回显类型名、属性类别与范围元数据；自定义 .NET 8 宿主通过 `IPaintZEffectWithProperties` 为样本插件提供同样的发现路径。属性编辑 UI 与设置持久化仍未实现。
10. 真实经典宿主为每个插件建立可回收 `AssemblyLoadContext`，通过 `AssemblyDependencyResolver` 在插件目录解析托管与原生依赖；`PaintDotNet.*` 与 `paintdotnet` 始终复用默认上下文中由 Paint.NET 安装目录加载的程序集，以免插件与宿主持有不同的 API 类型身份。非 Paint.NET 依赖不再进入默认上下文。CLI 将文档选择蒙版按活动图层累计偏移采样到局部坐标，再交给插件 ROI 和选区混合流程，使偏移图层上选择的位置与渲染像素一致。两者不改变协议版本；此 ALC 是依赖与类型身份边界，不是安全沙箱，每次调用仍以独立进程运行。

11. `pdn-list` 通过协议 3 的 `list` 操作枚举单个 DLL 的公开经典效果。按共享的 CLR `Effect` 类型筛选并检查无参构造函数，避免靠类名猜测或逐个实例化。`describe` 和 `render` 使用同一筛选条件。这样可在构造失败时继续发现同包其他效果，但列表只证明类型符合条件。`PaintZ.ClassicSample` 使用真实 API 与独立通道处理程序集，`tests/pdn-real.mjs` 分别验证枚举、像素与缺失依赖时的失败行为。

12. 属性值转换保持严格：布尔属性只接受 `0` 或 `1`；整数类型要求整数值；溢出、非法转换、非有限浮点与未定义的枚举成员都在渲染前失败，宿主返回非零退出码且不产生部分输出。`PaintZ.ClassicSample` 的 `TypedPropertyProbe`（`Int32Property` + `BooleanProperty`）在 `tests/pdn-real.mjs` 中覆盖 describe、布尔 `0/1` 的像素差异、整数 `1.5` 与 `1e100` 的拒绝、布尔 `2` 的拒绝，并额外断言 `GaussianBlurPlus` 的 `Amount1: 1e300` 失败。

13. 经典效果属性按类型传递。布尔接受 JSON 布尔值及 0/1，数值属性保留原有校验。Paint.NET 的 `StaticListChoiceProperty.CreateForEnum` 返回 `Property<object>` 的子类，单看声明类型会漏掉枚举。因此发现与赋值共用当前值和同类型 `ValueChoices`，只接受列表中的成员名或底层整数。`TypedPropertyProbe` 故意使用不连续的值，CLI 集成测试验证 `Tint=Blue` 与 `Tint=9` 得到相同像素，拒绝下标 `2` 并保留已有输出。自定义 `IPaintZEffect` 仍使用数值协议。
14. 经典宿主把声明为 `string` 的属性作为 `string` 元数据报告，并只接受 JSON 字符串赋值；空字符串也可通过 Zig 客户端协议。真实 `TypedPropertyProbe` 的 `Channel` 属性改变选中的颜色通道，CI 验证配置后的像素与非字符串输入拒绝。其他自定义引用类型仍描述为 `unsupported` 并且不能被赋值，避免把 Paint.NET 的复合类型猜测转换成字符串。

15. `0.7.23` 扩展真实经典宿主的协议 3。CLI 使用 `name:=json` 显式传递数组，保留 `name=value` 的标量解析。Zig 限制数组为两个有限数，拒绝重复属性名。宿主仅对 `PaintDotNet.PropertySystem.DoubleVectorProperty` 读取 `ValueX/Y`、`MinValueX/Y`、`MaxValueX/Y`。两个轴均通过范围校验后才写入并回读，失败时丢弃配置。`pdn-describe` 返回机器可读的默认向量和每轴边界，Zig 拒绝缺失、非有限或相互矛盾的边界。直接使用 Paint.NET 公共属性避免依赖不同版本的向量内部存储。示例 `VectorOffset` 和 `tests/pdn-real.mjs` 验证两个方向与越界回滚。其余复合属性仍不支持。

16. `0.7.26` 增加真实 FileType 工厂发现 `filetype-list`。宿主在插件 ALC 中识别 `IFileTypeFactory`，将 Paint.NET API 身份共享给默认上下文，并通过最小宿主代理实例化工厂，返回 FileType 名称与读写扩展名。工厂执行意味着此动作仅适用于可信 DLL。CI 样例编译于真实 Paint.NET API 并通过 5.2.1 宿主验证。代理没有 document factory 或图形服务，因此只证明工厂与元数据发现；当时的文档加载/保存尚未实现，后续由第 17 条扩展。详见 `docs/decisions/implemented/feature/2026-12-15-pdn-filetype-discovery.md`。
17. `0.7.29` 增加 `filetype-load`/`filetype-save`：使用 Paint.NET 真实文档工厂、类型化加载上下文和保存器选项，在协议上限内往返 BGRA32 位图图层及图层属性。它仍依赖 5.2.1 内部具体类型，不转换元数据、ICC、图层组或保存选项，也未接入 CLI/浏览器。详见 `docs/decisions/implemented/feature/2026-12-15-pdn-filetype-document-io.md`。

## Alternatives considered

- 直接把 `PaintDotNet.*` 替代类型嵌入 Zig 核心：会让 CLR 生命周期和兼容代码污染平台无关核心，浏览器与 Wasm 也无法承载任意 .NET 程序集，因此保留为隔离宿主。
- 只提供自有的 `IPaintZEffect` 接口：实现简单，但无法证明任何真实 Paint.NET 插件兼容，只能作为协议与像素校验的第一片切片。
- 以“能加载 DLL”作为兼容标准：加载成功不等于行为兼容，必须按真实 DLL 清单分层验收像素、属性 UI、FileType 与 GPU API。

## Consequences

分离宿主隔离 CLR 生命周期和兼容代码。Zig CLI 当前可以调用经典 Effect 并在失败时丢弃事务。插件专用 ALC 避免依赖进入默认上下文，但不隔离文件、网络、进程或原生代码权限。代价是跨进程复制完整图像、需要管理独立运行时，并且不能覆盖依赖 Windows 专属设施的插件。describe 元数据为后续设置 UI 提供输入，但当前不构造控件、不暴露未验证范围，也不持久化设置。JSON/base64 协议有内存复制开销，也没有进程权限收缩或区域更新机制。该进程边界不是安全沙箱。当前 CLI 把选择边界框作为 ROI 交给宿主，并在宿主返回后按文档选择（含羽化覆盖率）合成插件输出。宿主仍渲染整层画布。协议版本 3 可按属性名为经典 `PropertyBasedEffect` 赋类型化值并运行 `SetRenderInfo`。属性编辑器、IndirectUI 和 `EffectConfigDialog` 仍未实现。将 CLR 直接嵌入 Wasm 不可行，因此浏览器要么使用不同的受限 ABI，要么明确标记不支持原生 PDN DLL。

## Risks

- 跨进程复制完整图像有性能与内存代价；Zig 客户端对整次调用设有全程截止时间并在超时时终止子进程，但协议没有进程权限收缩或区域更新机制，不构成安全沙箱。
- 依赖 Windows 专属设施的插件无法在非 Windows 平台或浏览器中运行；Web 侧只能支持受限插件格式。
- 若没有可复现的真实 PDN DLL 样本与版本化运行时，兼容性声明容易停留在手工实验，无法由 CI 证明。

## 未完成事项

- PDNv5 `BitmapEffect` 的公开 SDK 调查结论：效果通过受保护的 `Environment` 访问 `IBitmapEffectEnvironment`，但该接口在公开 SDK 参考程序集中没有实现；`IEffectInfo2.CreateInstance` 只接收经典 `IEffectEnvironment`。因此当前无法在公开 API 下证明 `BitmapEffect` 端到端可运行，需要官方文档或可用的运行时环境实现后再适配，不能以“能编译”代替兼容。
- 基于 describe 元数据实现类型安全的数值/布尔/字符串/枚举设置界面，并持久化用户设置。CLI 属性赋值已覆盖这四类；界面与持久化仍缺，对照 Paint.NET IndirectUI 展示规则而非仅依赖 `Value` 类型。
- 属性编辑器、IndirectUI 与持久化 UI，以及记录每个插件版本、API 能力与像素差异的版本化兼容矩阵。当前 CLI 接受数值、布尔、字符串和枚举；更复杂的 Paint.NET 属性对象仍不支持。
- ROI 只表达选择边界框。Zig 客户端持有逐像素覆盖率，回写时与内置效果共用预乘 Alpha 插值。覆盖率为零时还原原像素（包括选区空洞），满覆盖时直接使用插件结果，避免半透明像素重复叠加。属性 UI（IndirectUI）仍未实现，属性只能通过请求映射设置。
- 实现设置持久化，再评估 WinForms 窗口、FileType 元数据/保存选项与 GPU API 的可行范围。
- 加入更多公开插件样本与版本化兼容矩阵。目前样本为 BoltBait 的经典 `Flip.dll`、属性型 `GaussianBlurPlus.dll` 与自编 FileType 读写样例。
- 已加入 CI：GitHub Actions 通过 `actions/setup-dotnet` 安装 .NET 11，下载并校验 Paint.NET 5.2.1 官方便携版 x64 包后设置 `PAINTNET_DIR`，再运行 `tests/pdn-host.mjs` 与 `tests/pdn-real.mjs`。CI 使用 `PAINTZ_REQUIRE_PDN_SAMPLES=1` 强制 GaussianBlurPlus 样本存在，防止真实属性插件用例意外静默跳过。经典样本只覆盖 `Effect` API；PDNv5 `BitmapEffect`/`GpuEffect`、IndirectUI、FileType 元数据/保存选项和第三方插件依赖仍缺真实样本与适配器。FileType 样例覆盖工厂发现与单层 BGRA32 文档往返。

`node tests/pdn-host.mjs`（自定义 ABI：构建独立进程宿主及样本插件，检查反相像素值、`Amount` 属性的部分强度结果、越界属性值拒绝、RGBA 长度校验和失败时无部分输出）。真实插件测试为 `PAINTNET_DIR=<Paint.NET 目录> PAINTZ_DOTNET=<.NET 11 SDK dotnet> node tests/pdn-real.mjs`：覆盖 `Flip.dll` 水平翻转逐字节断言、无属性效果描述为空、越界 ROI 与未知属性拒绝、失败原子性，以及属性型 `GaussianBlurPlus.dll` 的属性发现与半径属性像素结果。CI 现已提供固定版本的 .NET 11 与 Paint.NET 便携版，但按用户要求不在本机编译或测试；本地结果记为 NOT RUN，只有远程 GitHub Actions 通过才算验证。

## 依据

- [paint.rs 插件文档（固定提交）](https://github.com/daijro/paint.rs/blob/0aecc981a6ae0cd183caf3d7f9afc467f2abd8ec/PLUGINS.md)
- [paint.c README（固定提交）](https://github.com/vancevoj/paint.c/blob/d35776d9da210e5e55baf9b9a9c7800d99f10acc/README.md)
- [paintdotjs README（固定提交）](https://github.com/LabyStudio/paintdotjs/blob/5193554bacf8233446664b335a4c4d32c47efd17/README.md)
- [Paint.NET PDNv5 Effect Samples](https://github.com/paintdotnet/PdnV5EffectSamples)：官方 `BitmapEffect` 示例与 `Paint.NET.Plugin.SDK` 引用。
- [Paint.NET API 文档](https://paintdotnet.github.io/apidocs/)
