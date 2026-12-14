# 分层文档导入到当前画布

Status: implemented

## Problem

PSD、PDN、OpenRaster 与 PZDOC 已可作为独立文档打开，但无法在当前画布中合并外部工程图层。浏览器导入入口此前只接受浏览器可解码的单幅图像，CLI 也没有复用格式解码结果导入图层的接口。

## Decision

- 在共享 `frontend.Session` 增加 `importLayers(bytes)`，经 `formats.decode` 识别输入，并在单个 editor transaction 中追加源图层。
- 保留层序、名称、可见性、锁定、不透明度、混合模式、图层偏移、文字数据与嵌套组；父级使用新文档中的稳定 layer ID 重映射。
- 目标文档决定画布尺寸、选择蒙版与色彩配置。源图层稀疏 tile 按相同局部坐标复制到目标尺寸的图层表面；图层及组偏移仍由原图层模型累计应用，合成时再按目标画布边界裁切。
- 达到 256 层上限、格式无法解码或复制失败时不提交编辑，因此历史与当前文档保持原样。
- Wasm 提供字节缓冲区 ABI `pz_import_layers`，避免把大型文件扩展成 base64 JSON；CLI 提供 `layers <file>` 脚本命令和 `import-layers <input-project> <layers-file> <output-project>`。
- 浏览器 Import 按钮及 Shift-drop 对 PZDOC、PDN、PSD、ORA 使用此路径；普通浏览器图像继续作为单层导入。

## Evidence

- `src/frontend.zig` 测试覆盖嵌套组父级重映射、属性保留、目标画布裁剪、目标选择/profile 保留、单步历史与损坏 ORA 原子失败。
- `tests/wasm.mjs` 覆盖 Wasm ABI、像素裁剪、单步撤销和损坏输入回滚。
- `tests/browser.mjs` 覆盖浏览器从 ORA 导入整组图层并单步撤销。
- 依赖 GitHub Actions 执行 Zig、Wasm 与 Playwright 验证；本地不构建、不运行测试。

## Consequences

- PZDOC、PDN、PSD 与 ORA 的图层可直接带入当前画布，不需要先转换为 PNG；单图格式仍只提供单层内容。
- 不支持的 PSD/PDN 数据仍由各自解码器拒绝；导入不会把源文档 ICC 配置或选择蒙版覆盖到目标，也不会把源画布尺寸改成目标尺寸。
- 图层像素存储尺寸与目标画布相同，因此复制只保留目标尺寸内的图层局部坐标；对于负偏移下仍能移入画布的局部坐标之外像素，目前也会被丢弃。要完整保留这类超出局部表面的像素，需要让图层像素尺寸独立于画布并同步扩展工程格式与编辑工具。
- 方法复制源像素 tile，不共享源文档 tile 的所有权；这隔离历史事务，代价是大图导入会产生与目标画布相符的复制开销。
