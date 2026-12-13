# Agent Note: 插件兼容边界与 Paint.NET 宿主路线

Status: proposed

宿主边界原型已实现；Paint.NET DLL 兼容性未实现。此记录和原型均不代表已获得 Paint.NET 插件兼容性。

## Problem

paint.rs 的固定版本文档说明，它以嵌入式 CoreCLR 和自有 Paint.NET API 替代层运行原始 DLL，覆盖经典 Effect、部分 WinForms 设置窗、FileType 与 GPU API，并同时列出尚未覆盖的 API、平台和系统依赖限制。paint.c 选择独立的 C 插件接口，并明确不加载 Paint.NET .NET 插件；paintdotjs 提供独立版本化 JavaScript API，也明确原生 DLL 不兼容。因此，通用插件接口、DLL 反射加载、单个效果跑通均不能证明 Paint.NET 兼容。

当前 Zig/Wasm 核心是平台无关的，浏览器不能直接加载任意 .NET 程序集。本机安装了 Paint.NET 5.2.1（面向 .NET 11）和经典 `Flip.dll`；用 Paint.NET 自带 API 程序集及宿主反射实验成功调用 `Flip.FlipHEffect.Render`，验证 3×2 像素水平翻转输出。实验运行时禁用了 ReadyToRun，且只验证了无属性 UI 的经典 Flip 效果；本机正式 .NET SDK 仍为 8.0.428、桌面 runtime 为 .NET 8/10，没有 .NET 11 SDK/runtime。该实验不是仓库 `IPaintZEffect` 宿主的测试，也未形成可交付的 PDN 宿主/集成。

## Proposal

1. PDN 兼容层作为隔离的宿主边界实现，不把 `PaintDotNet.*` 替代类型混入 Zig 核心。宿主通过明确版本的二进制协议传输图像区域、效果属性、取消信号与元数据；Zig 保留文档、选择、历史和事务的所有权。
2. 插件执行结果必须先写入隔离缓冲区，成功且尺寸、格式、范围校验通过后才提交至历史；异常、取消和非法输出保持文档不变。
3. 兼容验收按真实 DLL 清单分层覆盖经典 Effect、属性/IndirectUI、EffectConfigDialog、FileType、GPU API、插件依赖、取消/区域渲染及 Windows 外平台。每个条目记录插件版本、API 能力和像素差异，不以“加载成功”代替行为兼容。
4. 宿主权限按网络、文件、子进程、原生库分别隔离；无法形成硬隔离的平台不把权限提示宣传为安全沙箱。Web 侧只允许受限插件格式，不因 .NET 桌面宿主而开放浏览器任意代码执行。
5. 首个可持续切片是 `pdn-host/` 中隔离运行的 .NET 8 自定义效果协议与反相样本；仓库测试只验证进程边界、程序集装载、RGBA 校验和失败时不返回部分表面，不实现 Paint.NET 的 `Effect` ABI。另有一次非交付性的 Paint.NET 5.2.1 `Flip.dll` 本机实验，证明真实经典效果在配备对应 Paint.NET API、环境参数与兼容运行时的条件下可加载并运行；它不改变本仓库宿主仍未支持 PDN DLL 的事实。后续须先把真实运行时、真实 API、像素兼容测试和进程生命周期纳入可复现宿主，再逐项扩大替代面。当前 `IPaintZEffect` 是 paint-z 自定义接口。PDN/PSD 文件格式解析是另一个互操作任务，不能由插件宿主替代。

## Alternatives considered

- 直接把 `PaintDotNet.*` 替代类型嵌入 Zig 核心：会让 CLR 生命周期和兼容代码污染平台无关核心，浏览器与 Wasm 也无法承载任意 .NET 程序集，因此保留为隔离宿主。
- 只提供自有的 `IPaintZEffect` 接口：实现简单，但无法证明任何真实 Paint.NET 插件兼容，只能作为协议与像素校验的第一片切片。
- 以“能加载 DLL”作为兼容标准：加载成功不等于行为兼容，必须按真实 DLL 清单分层验收像素、属性 UI、FileType 与 GPU API。

分离宿主可隔离 CLR 生命周期和兼容代码，也允许 CLI 与桌面前端复用；代价是跨进程复制图像、需要管理独立运行时，并且不能覆盖依赖 Windows 专属设施的插件。当前 JSON/base64 协议会额外复制完整图像，且没有超时终止、进程权限收缩或区域更新机制；该原型不是安全沙箱。将 CLR 直接嵌入 Wasm 不可行，因此浏览器要么使用不同的受限 ABI，要么明确标记不支持原生 PDN DLL。

## Risks

- 跨进程复制完整图像有性能与内存代价；当前协议没有超时终止、进程权限收缩或区域更新机制，不构成安全沙箱。
- 依赖 Windows 专属设施的插件无法在非 Windows 平台或浏览器中运行；Web 侧只能支持受限插件格式。
- 若没有可复现的真实 PDN DLL 样本与版本化运行时，兼容性声明容易停留在手工实验，无法由 CI 证明。

## Acceptance criteria

- 隔离宿主可加载真实 Paint.NET 经典 Effect DLL，并在像素兼容测试中通过。
- Zig CLI 能启动并管理宿主，覆盖区域像素往返、硬超时/取消、异常回滚与进程退出。
- 属性枚举与持久化可用，并有版本化兼容矩阵记录每个插件版本、API 能力与像素差异。
- 兼容层不在 Zig 核心中引入 `PaintDotNet.*` 类型，失败时不污染文档与历史。

## 未完成事项

- 将已验证的 Paint.NET 5.2.1 `Flip.dll` 经典效果场景纳入可复现的宿主集成测试，并覆盖版本/runtime 部署；当前仓库 `IPaintZEffect` 仍是自定义接口。
- 在 Zig CLI 中启动并管理宿主，完成区域像素往返、硬超时/取消、异常回滚和进程退出测试；当前只有独立 Node 测试驱动宿主。
- 实现设置属性枚举与持久化，再评估 WinForms 窗口和 FileType/GPU API 的可行范围。
- 加入真实公开插件样本与版本化兼容矩阵。目前只在本机 Paint.NET 5.2.1 对无属性 UI 的经典 `Flip.dll` 做过一次手动验证；尚无仓库自动化测试证明真实 PDN DLL 兼容。

已验证的仓库原型命令：`node tests/pdn-host.mjs`。它构建独立进程宿主及样本插件，并检查反相像素值、RGBA 长度校验和失败时无部分输出；证据仅针对 paint-z 自定义 ABI。额外的 Paint.NET 5.2.1 `Flip.dll` 实验验证真实 PDN API 可在专门环境下运行，不代表该自定义宿主支持该 DLL。

## 依据

- [paint.rs 插件文档（固定提交）](https://github.com/daijro/paint.rs/blob/0aecc981a6ae0cd183caf3d7f9afc467f2abd8ec/PLUGINS.md)
- [paint.c README（固定提交）](https://github.com/vancevoj/paint.c/blob/d35776d9da210e5e55baf9b9a9c7800d99f10acc/README.md)
- [paintdotjs README（固定提交）](https://github.com/LabyStudio/paintdotjs/blob/5193554bacf8233446664b335a4c4d32c47efd17/README.md)
