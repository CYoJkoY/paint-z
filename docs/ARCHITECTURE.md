# Architecture

## Goals

paint-z is a headless core for a paint application: everything a GUI or a
script would need to edit a layered raster document, without the GUI. The
design favors cheap snapshots (for history), strict bounds handling and
explicit ownership, so the core can be embedded by any front end.

## Surfaces: sparse copy-on-write tiles

`Surface` is a grid of 32x32 tiles (`src/surface.zig`). Empty tiles are `null`,
so a 4096x4096 transparent canvas costs only the pointer table. Each `Tile`
carries a reference count; `clone` copies the pointer table and bumps every
reference, while `set` first copies a shared tile ("copy on write") before
mutating it. A snapshot is therefore O(tiles) pointers and a stroke only
duplicates the tiles it actually touches. Reads and writes outside the canvas
are clipped: reads return transparent, writes are ignored.

Dimensions are validated once (non-zero, at most 32768 per side, at most 64M
pixels) so every later loop can use unchecked `usize` math.

## Documents and layers

`Document` (`src/document.zig`) owns an ordered list of layers. Each layer has
a UTF-8 name, a `Surface`, a visibility flag, an opacity byte and a blend mode.
The active index can be moved, and `composite` folds the visible layers bottom
to top through `blend.composite`. Layer count is capped at 256.

## Blending

`src/blend.zig` implements the 14 separable modes of Paint.NET 3.36, ported
from the reference formulas documented in paint.c (`pc_blend.c`). Channel
blending is integer-only; the final composite uses straight-alpha source-over
with per-mode channel weights:

```
as   = scale(source.a, opacity)
ab'  = scale(backdrop.a, 255 - as)
over = scale(backdrop.a, as)
out  = (backdrop * ab' + source * (as - over) + blend(backdrop, source) * over) / (ab' + as)
```

`src/color.zig` provides the rounded 8-bit `scale` (`(x*f+128 + ((x*f+128)>>8)) >> 8`)
shared by blending, brushes and erasing.

## Transactional history

`Editor` (`src/history.zig`) owns the live document and two stacks of
snapshots. `begin(label)` clones the document into a working copy; the caller
edits that copy. `commit` pushes the previous document onto the undo stack,
installs the working copy and clears the redo stack (a new edit is a new
branch). Dropping an uncommitted `Edit` deinitializes the working copy, which
is the rollback path. Because snapshots share tiles, keeping 64 mementos is
usually far cheaper than 64 full copies. The history limit is enforced by
dropping the oldest entry.

## Tools

`src/tools.zig` operates on the active surface:

- `stroke` walks a polyline and computes the distance from each pixel centre
  to the nearest segment, so overlapping segments do not accumulate opacity;
  coverage is feathered by brush hardness.
- `shape` renders rectangle/ellipse outlines or fills with anti-aliased edges.
- `floodFill` is a 4-connected BFS with optional colour tolerance and a
  rectangular selection clip.
- `gradient` interpolates in premultiplied space so transparent stops do not
  bleed dark fringes.

Every tool takes an optional selection rectangle and respects layer bounds.

## Transforms

`src/transform.zig` applies an operation to a surface or every layer of a
document: resize (nearest or alpha-correct bilinear), crop (with transparent
padding outside the source), horizontal/vertical flip and clockwise rotation.
`document` works on a clone first, so a failed allocation leaves the original
untouched.

## Codecs

`src/codec.zig` contains a hand-written PNG encoder (RGBA8, single IDAT,
zlib-wrapped stored deflate blocks) and decoder (all five filters, RGBA8/RGB8,
strict CRC, trailing-data and truncation checks) plus an opaque PPM writer.
`src/project.zig` defines the native `PZDOC001` format with a CRC32 trailer and
length validation on decode.

## Error handling and testing

Fallible functions return error unions and use `errdefer` for partial
ownership. Tests cover the sparse-tile copy-on-write behaviour, blend
reference values for all modes, layer operations, transaction rollback/branch
invalidation, tool geometry, transforms, PNG round trips spanning several
deflate blocks, corrupt project data, and `checkAllAllocationFailures` for the
history and project codecs.
