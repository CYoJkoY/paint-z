# Agent Note: 以桌面外壳分发可直接打开的绘画界面

Status: proposed

## Problem

现有 Release 只包含命令行压缩档和静态 WebAssembly 文件。真正的绘画界面必须通过本地 HTTP 服务打开，用户需要终端、Node.js 和手动启动服务器，不符合「一键安装或双击即用」的要求。Windows 也没有安装版与便携版的区分。

## Proposal

用 Electron 39 作为桌面外壳，把 `zig build web` 产出的编辑器作为本地资源，由主进程在 `127.0.0.1:43817` 上提供与 `web/serve.mjs` 相同的响应头，再打开单实例窗口。固定端口保持浏览器存储源不变，让 IndexedDB 文档在退出重开后仍能恢复；若端口被占用，则使用临时端口并显示警告，因为浏览器存储源会随之改变。便携版将 Electron 用户数据放在可执行文件旁的 `paint-z-data` 目录中。渲染进程关闭 Node 集成并保持上下文隔离。绘画逻辑仍由 Zig 核心与现有前端负责，桌面外壳只负责启动。

`electron-builder` 在原生运行器上产出：

- Windows x86_64：NSIS 免管理员、按用户安装的安装版，以及便携版可执行文件。
- macOS：x86_64 与 arm64 的 DMG。
- Linux x86_64：AppImage 与 deb。

Windows 构建在打包前运行 `--smoke-test`：加载页面后检查编辑器确实初始化，超时或失败即退出非零。

## Alternatives considered

Tauri 体积更小，但 Windows 依赖 WebView2，Linux 依赖 WebKitGTK 等系统组件，与「不装依赖也能双击使用」冲突。直接分发静态网页仍需用户自己起服务器。仅提供命令行版不满足绘画用途。

Electron 的特点是其代价：每个安装包携带 Chromium，体积约一百多 MB。

## Acceptance criteria

- 标签构建成功后，GitHub Release 同时包含七个原有归档和 Windows 安装版、Windows 便携版、两个 macOS DMG、Linux AppImage 与 deb。
- Windows 烟雾测试在 CI 中通过。
- README 说明每个平台的下载与使用方式。
- README 说明各系统无签名包的 SmartScreen/Gatekeeper 提示，并记录启用签名的仓库 Secret 名称。

## Risks

跨平台打包只能在 GitHub 原生运行器上验证；当前 smoke test 仅在 Windows 运行。Windows PFX 与 macOS 开发者 ID/公证账户由仓库维护者提供，否则操作系统会要求用户批准首次运行。Linux AppImage 受发行版系统库影响，deb 会由系统包管理器安装声明的运行依赖。固定端口被其他程序占用时，应用仍可启动，但此前浏览器源里的文档和偏好不会自动显示。Electron 与 Chromium 需要随版本跟进安全更新。
