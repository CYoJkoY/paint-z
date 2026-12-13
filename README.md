# paint-z

A small layered raster editor written from scratch in Zig 0.17.1: sparse
copy-on-write surfaces, a layer document model with Paint.NET-style blend
modes, transactional undo/redo, painting tools, transforms, a PNG/PPM codec and
a checksummed project format. It ships as a library (`paintz`) plus a
scriptable command line front end (`paint-z`).

Inspired by the architecture of [daijro/paint.rs](https://github.com/daijro/paint.rs),
[LabyStudio/paintdotjs](https://github.com/LabyStudio/paintdotjs) and
[vancevoj/paint.c](https://github.com/vancevoj/paint.c). No code was copied from
those projects; the blend formulas follow the MIT-licensed Paint.NET 3.36
reference math documented in paint.c's `NOTICE`.

## Build

Requires Zig 0.17.1.

```sh
zig build              # build the CLI into zig-out/bin/paint-z
zig build test         # run every unit test (core library + CLI)
zig build run -- help  # run without installing
zig build -Doptimize=ReleaseSafe
```

## CLI

```
paint-z info <file.pzdoc>
paint-z export <file.pzdoc> <output.png|output.ppm>
paint-z script <commands.txt> [output.png]
paint-z demo [output.png]
```

`info` prints document size, layer stack and blend settings. `export` flattens
the document and writes a PNG (RGBA) or PPM (opaque, composited over white).

## Scripting

A script is one command per line; lines starting with `#` are comments. Each
editing command is a transaction: it is applied to a copy of the document, then
committed to the undo history. See `examples/poster.txt`.

| Command | Description |
| --- | --- |
| `new <w> <h>` | Replace the document with a blank one |
| `open <file.pzdoc>` / `save <file.pzdoc>` | Load / store a project |
| `add-layer <name>`, `duplicate-layer <i>`, `remove-layer <i>`, `move-layer <from> <to>`, `select-layer <i>` | Layer stack editing |
| `rename-layer <i> <name>`, `layer-opacity <i> <0-255>`, `layer-blend <i> <mode>`, `layer-visible <i> <true\|false>` | Layer properties |
| `fill <color>` | Fill the active layer |
| `stroke <color> <diameter> <x1> <y1> [<x2> <y2> ...]` | Soft round brush along a polyline |
| `rect` / `ellipse <color> <l> <t> <r> <b> [filled]` | Shape outlines or fills |
| `flood <x> <y> <color> [tolerance]` | Flood fill |
| `gradient <c0> <c1> <x0> <y0> <x1> <y1>` | Premultiplied-alpha linear gradient |
| `resize <w> <h> [nearest\|bilinear]`, `crop <l> <t> <r> <b>`, `flip-h`, `flip-v`, `rotate` | Canvas transforms |
| `flatten` | Merge all layers |
| `undo`, `redo` | History navigation |

Colors are `#rrggbb` or `#rrggbbaa`. Blend modes: `normal`, `multiply`,
`additive`, `color_burn`, `color_dodge`, `reflect`, `glow`, `overlay`,
`difference`, `negation`, `lighten`, `darken`, `screen`, `xor`.

## Architecture

See `docs/ARCHITECTURE.md`. In short:

- `src/surface.zig` - 32x32 sparse tiles with reference counting; a clone is a
  cheap snapshot and a write copies only the touched tile.
- `src/document.zig` - layers (name, pixels, visibility, opacity, blend mode)
  and compositing.
- `src/history.zig` - transactional editing: `begin` clones, `commit` pushes a
  memento, dropping the edit rolls back; a new commit clears redo.
- `src/blend.zig` / `src/color.zig` - 14 separable blend modes and
  Paint.NET-style 8-bit alpha compositing.
- `src/tools.zig` - brush strokes, shapes, flood fill, gradients.
- `src/transform.zig` - resize (nearest/bilinear), crop, flip, rotate.
- `src/codec.zig` - hand-written PNG encoder/decoder and PPM writer.
- `src/project.zig` - `PZDOC001` project format with CRC32 integrity check.

## Project format

`PZDOC001` stores width, height, active layer, then per layer: name length,
visibility/opacity/blend byte, UTF-8 name and straight RGBA8 pixels, followed
by a little-endian CRC32 of everything before it. Files are capped at 256 MiB
and documents at 256 layers / 64 million pixels.

## Tests

`zig build test` runs the library suite (sparse tiles, blend reference values,
layer compositing, transaction rollback and branching, tools, transforms, PNG
round trips with multi-block deflate, project corruption handling, plus
`checkAllAllocationFailures` for the history and project codecs) and the CLI
helpers.

## License

The code in this repository is original work. Referenced projects keep their
own licenses: paint.rs is GPL-3.0, paintdotjs is a JavaScript port of Paint.NET
3.36, and paint.c documents the MIT-licensed Paint.NET blend formulas.
