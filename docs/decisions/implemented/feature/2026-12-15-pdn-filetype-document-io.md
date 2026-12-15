# Agent Note: Paint.NET FileType 文档读写桥

Status: implemented

## Problem

此前的 FileType 切片只运行工厂并读取名称与扩展名，宿主代理没有文档服务。Paint.NET 的官方契约要求加载器从数据流产生 `IFileTypeDocument`，保存器把只读文档写入数据流；文档工厂负责创建文档、位图图层、元数据和保存选项。仅凭扩展名或“能实例化工厂”不能证明插件格式可用。

约束：继续把 `PaintDotNet.*` 类型隔离在 .NET 11 宿主进程；不伪造文档服务；不把不可信插件当作安全沙箱内代码；协议必须有尺寸和内存上限；本轮不得在本机编译或运行测试，验证由 Windows GitHub Actions 完成。

## Decision

协议 3 增加 `filetype-load` 与 `filetype-save`。

- 请求以 `typeName` 指定公开的 `IFileTypeFactory`，以 `fileTypeName` 精确选择工厂创建的 FileType；重名视为歧义。
- 宿主通过 Paint.NET 实际提供的 `FileTypeDocumentFactory` 单例取得 `IFileTypeDocumentFactory`，并用组件模型的 `CreateRef` 管理引用。该具体类型与上下文类型由反射取得，因为它们是内部实现，不是公开构造函数。
- 加载直接调用插件的 `IFileTypeLoader.Load(Stream)`；保存调用 `IFileTypeSaver.Save(Stream, document, options, progress)`。保存选项来自 `IFileTypeSaver.CreateDefaultSaveOptions()`，并可通过 `filetype-options` 操作导出：宿主用文档工厂的属性包调用公开的 `IFileTypeSaveOptions.SerializeTo`，保存时用 `DeserializeFrom` 复用。预设记录协议版本、工厂类型、FileType 名称、插件程序集 SHA-256 与规范化键值；只接受插件默认选项里存在的键，并重新序列化确认选项确实被保留。保存选项实现 `ICloneable`，不实现 `IDisposable`，由组件创建后按 API 约定使用。
- 桥只接受 BGRA32 文档和与文档同尺寸的 BGRA32 位图图层。图层名称、可见性、不透明度与混合模式在桥响应中保留；像素按 RGBA JSON/base64 传输，并在位图边界交换红蓝通道。
- 上限为单边 32768、128 图层、像素总量 512 MiB，并限制文件与 base64 输入大小。请求中的保存预设也已计入基线的 1 MiB 大小上限。保存预设另限 1 MiB、128 个选项、单键 256 字符与单值 65536 字符。输出流包装为有上限的流，保存结果为空则失败。
- CI 的 `PaintZ.FileTypeSample` 实现单图层 `.pzsample`（官方 “mine” 结构：magic、宽、高、像素格式 GUID、BGRA 行），保存后独立断言文件字节，再加载并断言像素。非法头、截断、超限尺寸、非法 base64、未知 FileType、错误图层长度、不透明度、混合模式和多图层保存均须非零退出且无部分输出。

## Alternatives considered

- 继续只做工厂发现：能证明插件可构造，但不能证明文档读写，用户仍无法用该插件处理文件。
- 自行实现替代的 `IFileTypeDocument` 或像素对象：会绕开插件所依赖的真实 Paint.NET 对象身份，成功也只代表仿制品。
- 把任意像素格式静默转换成 BGRA32：实现简单，但会隐藏格式、元数据和颜色语义的丢失。当前明确拒绝非 BGRA32，待有真实样本与转换策略再扩展。
- 将多图层交给单图层样例格式：保存会静默丢层，因此样例显式拒绝多图层；桥本身保留多图层能力。
- 仅提供宿主协议、不提供 CLI 入口：会让已有的可执行 .NET 宿主无法被普通 paint-z 文件转换流程使用；因此本切片同时提供 CLI 命令和远程端到端样例。

## Consequences

收益：FileType 兼容从元数据发现推进到真实加载器和保存器的文档往返，图层属性跨桥保留，错误路径有上限与原子失败约束。

代价与边界：依赖 Paint.NET 5.2.1 的内部文档工厂类型，升级 SDK 或运行时需重新验证；只支持 BGRA32 位图图层；尚不转换文档/图层元数据、ICC 配置或图层组；保存选项可导出和复用，但没有设置界面，也不能表达插件自定义控件。浏览器尚未提供 FileType 导入/导出对话框。样例格式只存一层，不能代表所有第三方 FileType。

验证证据：`tests/pdn-real.mjs` 在 GitHub Actions 中使用固定 Paint.NET 5.2.1 构建宿主与样例并执行协议字节往返、CLI 文件往返和失败用例；最终结果以远程 CI 为准，本轮本地提交不等于远程通过。

前序切片见 `2026-12-15-pdn-filetype-discovery.md`。
