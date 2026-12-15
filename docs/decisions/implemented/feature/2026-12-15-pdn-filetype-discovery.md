# Agent Note: Paint.NET FileType 工厂发现

Status: implemented

## Problem

paint-z 的真实 Paint.NET 宿主此前只发现和运行经典 `Effect`。Paint.NET FileType 是另一组独立接口：插件 DLL 公开 `IFileTypeFactory`，由工厂创建 FileType，再通过 `IFileTypeLoader` 和 `IFileTypeSaver` 处理文档。仅反射加载 DLL 不能证明该 API 可用。

## Decision

- 保持 `PaintDotNet.*` 代码位于隔离的 .NET 11 宿主，使用现有插件专用可回收 `AssemblyLoadContext`。
- 在协议 3 增加 `action: "filetype-list"`，发现公开、可实例化的工厂，调用其 `CreateFileTypes`，返回工厂类型、FileType 名称和读写扩展名。
- 给工厂传入最小 `IFileTypeHost` 代理。代理不伪造 Paint.NET imaging、Direct2D、DirectWrite 或 document factory 服务。
- FileType 接口继承带非公开成员的 `IInternalImpl`，普通 `DispatchProxy` 会在 CI 抛出 `TypeLoadException`。使用可回收动态程序集显式实现接口，仅对所需契约程序集启用访问检查豁免；内部标记成员为空操作，`GetService` 返回缺失服务，未实现的服务属性抛出 `NotSupportedException`。此适配依赖固定运行时的接口形状，不代表实现了官方内部宿主。
- 用针对 Paint.NET 5.2.1 API 编译的样例工厂和真实程序集 CI 检查返回元数据。

## Alternatives considered

- 仅反射 DLL 中的类型：能列出类型名，但无法证明工厂可实例化或 `CreateFileTypes` 可运行。
- 使用 `DispatchProxy`：FileType 接口继承带非公开成员的 `IInternalImpl`，运行时会抛 `TypeLoadException`。
- 伪造 Paint.NET imaging 或 document factory 服务：会让插件在缺少真实服务时表现出虚假的成功。

## Consequences

FileType 枚举及基础元数据现在可以被真实 DLL 的工厂代码发现。`filetype-list` 会执行插件工厂代码，因此只应对可信 DLL 使用。此切片**不支持 FileType 文档加载、保存、图层/元数据转换或配置 UI**；这些需要真实 document factory 与文件操作上下文，必须由后续 API 切片逐项实现并用真实文件往返证明。此处不宣称 Paint.NET 插件完全兼容。

## Verification

`tests/pdn-real.mjs` 在 GitHub Actions 构建 `PaintZ.FileTypeSample`，使用 Paint.NET 5.2.1 隔离宿主断言工厂与 `.pzsample` 扩展名。按用户要求，不在本机编译或运行测试；结果以远程 Actions 为准。
