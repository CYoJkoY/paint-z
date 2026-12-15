# Agent Note: 用包版本校验跨平台构建标签

Status: implemented

## Problem

仅 Windows 的常规 CI 无法确认其余目标能否编译打包。标签、下载文件名和程序自报版本若分别维护，容易产生同名异版的产物。

## Decision

以 `build.zig.zon` 作为版本来源。标签与包版本匹配后才展开矩阵。变更构建配置的 PR 预先运行同一套打包任务。[工作流](../../../../.github/workflows/release.yml)将归档保存在 Actions 中，仅需仓库读取权限。

## Alternatives considered

每个平台单独使用原生运行器便于运行程序，但需要额外的 ARM64 运行器。直接从标签覆盖包版本会掩盖忘记升级清单的问题。

## Consequences

交叉编译覆盖六个 CLI 目标，另打包浏览器资源。Linux x86_64 运行版本检查，其余交叉目标的打包成功不能证明原生运行行为。Actions 产物受保留期限限制。各平台范围见[构建说明](../../../../README.md#build)。
