# Agent Note: 用包版本校验跨平台构建标签

Status: implemented

## Problem

仅 Windows 的常规 CI 无法确认其余目标能否编译打包。标签、下载文件名和程序自报版本若分别维护，容易产生同名异版的产物。仅将归档保存为 Actions workflow artifacts，也没有提供用户预期的正式版本下载页。发布任务若不检出源码，`gh` 便没有仓库上下文，0.7.32 的标签运行因此在上传前失败。

## Decision

以 `build.zig.zon` 作为版本来源。标签与包版本匹配后才展开矩阵。变更构建配置的 PR 预先运行同一套打包任务。Tag 构建成功并产出六个 CLI 与一个 WebAssembly 归档后，[工作流](../../../../.github/workflows/release.yml)使用最小写权限创建或更新对应 GitHub Release，并上传七个归档。发布任务通过 `GH_REPO` 指向当前仓库，不依赖检出目录。

## Alternatives considered

每个平台单独使用原生运行器便于运行程序，但需要额外的 ARM64 运行器。直接从标签覆盖包版本会掩盖忘记升级清单的问题。

## Consequences

交叉编译覆盖六个 CLI 目标，另打包浏览器资源。Linux x86_64 运行版本检查，其余交叉目标的打包成功不能证明原生运行行为。Actions workflow artifacts 作为发布中间产物，正式下载由 GitHub Release 提供。发布任务只下载本次运行的全部归档，因此归档数量不足七个时会直接失败，而不是发布残缺的 Release。各平台范围见[构建说明](../../../../README.md#build)。
