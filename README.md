# paint-z

paint-z 是一款用 Zig 构建的 Windows 和 Linux 桌面绘画软件，适合绘制和编辑分层位图、制作逐帧动画，以及在不同图像格式之间转换。除了桌面界面，也提供命令行和用于集成的 C 接口。

## 主要功能

- 区分像素铅笔和绘画笔刷；画笔支持圆头、软头、扁头以及样条和平稳运笔。
- 支持图层混合、活动图层预览和可拆分的合并；合并后可恢复原图层，不必撤销后续编辑。
- 从底部时间轴添加、复制和播放动画帧，可打开洋葱皮对照相邻帧。
- 通过环形菜单切换工具，支持 HEX 调色。界面语言由 CSV 为每种语言单独生成，运行时只加载选中的语言包。

## 文件格式

| 格式 | 导入 | 导出 |
| --- | --- | --- |
| PZDOC | 图层、帧和编辑数据 | 保留项目结构，推荐作为工作文件 |
| OpenRaster（ORA）、Paint.NET（PDN）、Photoshop（PSD） | 支持部分图层和属性 | 导出当前帧；不保证目标软件的所有特性往返保留 |
| PNG、JPEG、BMP、TGA、PPM、WebP、DDS、TIFF | 静态位图；WebP 支持无损模式，DDS 和 TIFF 支持部分变体 | 静态位图；多帧项目导出当前帧 |
| GIF | 动画帧与帧时长 | 循环逐帧动画 |
| MP4 | 不支持 | 桌面端通过 FFmpeg 导出动画 |
| SVG | 不支持 | 不支持 |

paint-z 不是视频编辑器，不提供视频剪辑或音轨编辑。界面使用 SVG 图标，但不支持打开、编辑或无损保存 SVG 文档。

## 插件

命令行可以加载匹配架构的原生效果插件（Windows `.dll`、Linux `.so`），通过 `paint-z plugin-effect <输入> <输出> <插件路径>` 处理活动图层。`paint-z plugin-market` 使用已安装并登录的 GitHub CLI 搜索 `paint-z-plugin` 主题仓库。笔刷、主题、布局、轮盘和视频编码器也有版本化 Zig 接口、动态库宿主调用和可运行示例（`zig build extension-smoke`）；这些接口目前尚未自动接入 GUI 对应子系统。仅加载信任的插件。

部分 Paint.NET 经典效果和 FileType 插件可通过独立的 Windows .NET 桥接运行。托管 DLL 不能当作原生效果插件加载。插件 ABI、所有权、安全边界和 GUI 接入边界见[原生 Zig 插件指南](docs/PLUGINS.md)。

## 构建

使用 Zig 0.17.1 执行 `zig build`。运行 `zig build gui` 启动桌面界面（Linux 需要 X11），或运行 `zig build run -- help` 查看命令行用法。

许可证见 [LICENSE](LICENSE)。
