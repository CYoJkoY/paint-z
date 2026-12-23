# Agent Note: 以桌面外壳分发可直接打开的绘画界面

Status: implemented

## Problem

现有 Release 只包含命令行压缩档和静态 WebAssembly 文件。真正的绘画界面必须通过本地 HTTP 服务打开，用户需要终端、Node.js 和手动启动服务器，不符合「一键安装或双击即用」的要求。Windows 也没有安装版与便携版的区分。

## Decision

用 Electron 39 作为桌面外壳，把 `zig build web` 产出的编辑器作为本地资源，由主进程在 `127.0.0.1:43817` 上提供与 `web/serve.mjs` 相同的响应头，再打开单实例窗口。固定端口保持浏览器存储源不变，让 IndexedDB 文档在退出重开后仍能恢复；若端口被占用，则使用临时端口并显示警告，因为浏览器存储源会随之改变。便携版将 Electron 用户数据放在可执行文件旁的 `paint-z-data` 目录中。渲染进程关闭 Node 集成并保持上下文隔离。绘画逻辑仍由 Zig 核心与现有前端负责，桌面外壳只负责启动。

`electron-builder` 在原生运行器上产出：

- Windows x86_64：NSIS 免管理员、按用户安装的安装版，以及便携版可执行文件。
- Linux x86_64：AppImage 与 deb。

此后按用户要求移除了 macOS 与独立网页版的发布构建，仅保留 Windows 与 Linux。所有桌面平台在打包后运行 `--smoke-test`：加载页面后检查编辑器确实初始化，超时或失败即退出非零。Windows 检查解包应用、便携版与安装版；Linux 运行 AppImage 并安装 deb 后运行已安装程序。发布任务只收集八个明确列出的最终资产，不发布解包目录、blockmap 或打包元数据。空签名配置会在调用 `electron-builder` 前移除，避免被当作证书路径；`--publish never` 阻止构建步骤隐式发布。

## Alternatives considered

Tauri 体积更小，但 Windows 依赖 WebView2，Linux 依赖 WebKitGTK 等系统组件，与「不装依赖也能双击使用」冲突。直接分发静态网页仍需用户自己起服务器。仅提供命令行版不满足绘画用途。

Electron 的特点是其代价：每个安装包携带 Chromium，体积约一百多 MB。

## Consequences

标签构建成功后，GitHub Release 包含 Windows 与 Linux（x86_64 与 arm64）四个命令行归档，以及 Windows 安装版、Windows 便携版、Linux AppImage 与 deb，每个桌面资产都在 CI 中实际启动过；不再发布 macOS DMG 或独立网页版归档。Windows 签名由仓库维护者提供的 Secret 控制，没有 Secret 时系统会要求用户批准首次运行，Linux 则依赖系统包管理器安装 deb 声明的运行库。AppImage 受发行版系统库影响，固定端口被其他程序占用时应用仍可启动，但此前浏览器源里的文档和偏好不会自动显示。Electron 与 Chromium 需要随版本跟进安全更新。使用与 Secret 说明见[构建说明](../../../../README.md#build)。
