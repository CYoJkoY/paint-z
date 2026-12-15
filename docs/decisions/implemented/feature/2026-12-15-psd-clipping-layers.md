# Agent Note: PSD 裁剪图层

Status: implemented

## Problem

PSD 图层记录中的裁剪字节此前被直接拒绝，导致带裁剪蒙版的常见 PSD 无法
导入。Photoshop 的语义是裁剪图层只显示在下方最近的非裁剪基底之内，
paint.rs 的图层栈也支持这一模型。约束是保持旧版工程文件可读、合并操作
不得静默丢失裁剪标志，并让浏览器、CLI 与 Wasm 共用同一标志。

## Decision

Treat the PSD layer-record clipping byte as a per-layer document flag instead
of rejecting it. `Layer.clipping` participates in compositing: when a layer is
clipped, its foreground alpha is multiplied by `scale(base.alpha, base.opacity)`
sampled from the nearest non-clipping layer below it (or the group's composite
when that base is a group). Consecutive clipping layers share one base, which
matches Photoshop semantics. `mergeDown` refuses layers whose clipping flags
differ so a merge can never silently drop the mask.

The native project format moves to `PZDOC006`: each layer header gains one
clipping byte after the group flag. Decoding keeps accepting `PZDOC001`-`005`
with clipping defaulting to false. PSD import reads the byte (values above 1
remain `UnsupportedPsdClipping`) and export writes it back, so a clipped stack
round trips.

The browser layer panel exposes a "裁剪到下层" checkbox and the layer row
appends a `剪` marker; `Command.clipping` and `LayerState.clipping` carry the
flag through the shared JSON front-end used by the CLI and Wasm.

## Alternatives considered

- 继续拒绝裁剪字节：会丢失图层外观，且无法往返保存。
- 把裁剪展平成普通 alpha：不可逆，用户无法恢复原始图层语义。
- 允许不同裁剪标志的图层合并：会产生难以解释的蒙版结果，因此显式拒绝。

## Consequences

Group composites reused as a clipping base are owned by `compositeChildren`
and freed when the base changes or the scope exits; raster bases borrow the
layer surface. Out-of-bounds base samples read as zero coverage.

Unit tests cover the composite mask (a clipped black layer over a partially
covered white base), the `PZDOC006` round trip, legacy `PZDOC004` decoding with
the shifted header, and PSD layer-record parsing with the clipping byte. The
`0.7.18` GitHub Actions run is the verification gate; local builds and tests
are intentionally not run.
