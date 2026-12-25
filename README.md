# paint-z

A layered raster editor written from scratch in Zig 0.17.1, aiming at the
feature range of a desktop paint program: sparse copy-on-write surfaces, a
layer document model with Paint.NET-style blend modes, transactional
undo/redo, selection masks, editable text layers, an effect pipeline,
transforms, a multi-format codec and a checksummed project format. It ships as
a core library, a C ABI shared library (`paintz`), a scriptable command line
front end (`paint-z`) and a native painting workspace (`paint-z-gui`) for
Windows and Linux.

Inspired by the architecture of [daijro/paint.rs](https://github.com/daijro/paint.rs),
[LabyStudio/paintdotjs](https://github.com/LabyStudio/paintdotjs) and
[vancevoj/paint.c](https://github.com/vancevoj/paint.c). No code was copied from
those projects; the blend formulas follow the MIT-licensed Paint.NET 3.36
reference math documented in paint.c's `NOTICE`.

## Build

Requires Zig 0.17.1.

```sh
zig build              # build the CLI, GUI and shared library into zig-out/
zig build test         # run every unit test (core, CLI, C ABI and GUI)
zig build run -- help  # run without installing
zig build gui          # run the native painting workspace
zig build smoke        # exercise the native UI and shared library headlessly
zig build --release=safe
```

`zig build` installs:

- `zig-out/bin/paint-z` (`.exe` on Windows) - the scriptable CLI.
- `zig-out/bin/paint-z-gui` (`.exe` on Windows) - the native painting
  workspace, built with Zig and the platform's windowing API (Win32 GDI on
  Windows, X11 on Linux).
- `zig-out/bin/translations/*.translation` - native UI language packs.
- `zig-out/lib/libpaintz.so` on Linux or `zig-out/bin/paintz.dll` plus the
  import library `zig-out/lib/paintz.lib` on Windows - the shared library.
- `zig-out/include/paint-z.h` - the public C header.

The native UI supports Windows and Linux only. There is no HTML/JavaScript/CSS
front end, WebAssembly build, Electron shell or web server.

Push a `vX.Y.Z` tag matching `build.zig.zon` to build and publish archives for
Windows and Linux (x86_64 and ARM64) with the CLI, the native GUI, its language
packs, the shared library and the header. See [Verification and releases](docs/ARCHITECTURE.md#verification-and-releases).

## Native painting workspace

`paint-z-gui` opens in an immersive canvas-first workspace. The compact top bar
keeps document, layers, tools, colors and history visible even with every drawer
closed. The bottom strip shows dimensions, zoom, active layer and save state.
Click Studio or press `M` to show a fuller toolbar, and click Immersive or press
`M` again to return. In narrow windows, hover over compact icons to see their
names without covering the toolbar, and open the Tools drawer to adjust brush
diameter. The workspace uses a minimum client area of 240 × 400 pixels so its
drawers remain usable in Studio mode. Narrow windows place feedback and
shortcuts above the document summary so neither competes with the zoom label.

In immersive mode, hold the middle mouse button (the default trigger) and
release toward one of the eight SVG icons in the tool ring to choose brush,
eraser, line, rectangle, ellipse, fill, undo or the color panel. The open center
shows the highlighted action. Release in the center or click the trigger
without moving to cancel. Near a window edge, the ring moves fully into view.
Move onto a visible sector before releasing. Press `Q` to cycle the trigger through the
middle mouse button, mouse button 4 (back) and mouse button 5 (forward). The
selected button is reserved for the wheel while immersive mode is active.
`F8` opens the wheel from the keyboard; arrow keys move the selection, Enter
confirms and `Esc` cancels.

Click a top-bar entry to open its drawer; click it again or use the drawer's
close button to hide it. In immersive mode, hover at an edge or click its thin
marker: left for layers, right for history, top for tools and bottom for document.
Clicking a marker keeps the drawer open until you dismiss it.
An edge-opened drawer dismisses 220 ms after the pointer leaves. Click the pin
or press `F10` to keep the drawer open while drawing. Click outside an unpinned
drawer to dismiss it, or press `Esc`. `C` toggles colors in immersive mode.
Edge recall and automatic dismissal pause during a stroke, radial gesture or
color adjustment.

In the Colors drawer, drag on the circular picker to set hue and saturation,
and use the horizontal slider to adjust brightness. The preview and HEX field
track the chosen color. Click the field and enter `#RRGGBB` or `#RRGGBBAA`
(the `#` is optional). Press Enter or click the check mark to apply. `Esc`
discards the draft. Invalid input leaves the active color unchanged. The ten
preset swatches remain available for quick selection.

The toolbar shows the active diameter and current color. Choose Pencil (`P`)
for hard, pixel-aligned edges and its own diameter (1 px by default). Choose
Brush (`B`) for antialiased strokes. In the Tools drawer, choose Round, Soft
or Flat, and click the path control to cycle between Direct, Spline (default),
and Stabilized. Direct joins input without filtering; Spline rounds corners;
Stabilized also damps small pointer movements. All paths show the first mark
on press and finish at the release point. `[` and `]` change the active diameter.
The native preview updates only the affected canvas area during a stroke.

Independent hardness/opacity, selection-combination and gradient-stop controls
are not implemented. The wheel retains its eight shortcuts; Pencil is in the
Tools drawer and Studio toolbar or available with `P`. There is no
separate command palette or color-swatch group.

Open and Save wrap their localized instructions to the available width. Type
into the path field, then click the primary button or press Enter; Cancel and
Esc close the dialog without applying changes. A failed operation leaves the
path available to edit and shows the error beside it.

Toolbar, drawer, wheel, dialog and status icons share the local SVG sprite
`src/native/icons.svg`. Its paths compile into geometry rendered by
`src/native/icons.zig`, with antialiased strokes, rounded controls and ring
edges. Windows renders
localized labels with UTF-16 text through Win32 GDI. Linux uses an X11
font set for UTF-8 labels and falls back to English labels if the font set
is unavailable. Pen/tablet button mapping, touchpad-specific gestures,
per-monitor high-DPI awareness and an assistive-technology focus tree are not
implemented.

The full studio layout retains its toolbar and palette:

- Tools: brush, pencil, eraser, line, rectangle, ellipse and flood fill. Freehand
  strokes preview live while dragging; line, rectangle and ellipse show
  their outline while dragging.
- Buttons: New, Open, Save, Undo, Redo, add layer, previous layer and next
  layer.
- Options: the Colors drawer, diameter, brush presets, path mode and zoom.
- Keyboard: `B` brush, `P` pencil, `E` eraser, `L` line, `R` rectangle, `O` ellipse,
  `F` fill, `[`/`]` brush diameter, `+`/`-` zoom, arrow keys pan, `Esc`
  cancels the gesture, and `Ctrl+N`, `Ctrl+O`, `Ctrl+S`, `Ctrl+Z`, `Ctrl+Y`
  map to the toolbar buttons.

The GUI is built on the same core as the CLI and uses the shared library's
C ABI, including incremental stroke previews.

The command line flags `--smoke-test`, `--window-smoke-test` and `--help` are
available for automated checks; `zig build smoke` runs the headless smoke
test.

### Animation and layers

- Click **Timeline** at the bottom of the workspace, or press `T`. If a drawer
  leaves too little room for the dock, click the small timeline icon above the
  status bar to open it. Add a blank frame or duplicate the current one; select
  a numbered frame to draw on its own layer stack. Set each frame's
  duration in milliseconds (multiples of 10). Press Space to play or pause.
- Turn on **Onion skin** to see the previous frame in pink and the next in
  blue behind transparent areas of the current frame. These guides are not
  included in exports.
- The bottom-right card shows the active layer's name and contents. Click or
  right-click it to browse, add, duplicate, or hide layers and change their
  blend modes. Merge Up/Down keeps the source layers intact under one entry;
  choose **Split merged layer** to recover them without undoing other edits.
  Split first if you want to paint on one of those source layers again.
- Save as `.pzdoc` to keep frames, delays, and split-ready layers. **Export
  GIF** writes a looping animation with native GIF encoding. **Export MP4**
  requires an `ffmpeg` executable with `libx264` on `PATH`. MP4 has no alpha:
  transparent areas are composited on white and odd dimensions are padded by
  one pixel. Non-GIF image exports use only the selected frame.

### Interface language

The GUI follows the Windows display language or the Linux message locale
(`LC_ALL`, `LC_MESSAGES`, then `LANG`). To override it at launch, set
`PAINTZ_LOCALE`, for example `PAINTZ_LOCALE=zh-CN zig build gui` in a POSIX
shell or `$env:PAINTZ_LOCALE = 'zh-CN'; zig build gui` in PowerShell.

The GUI looks next to its executable in `translations/` and loads only the
selected `.translation` file. English is built in and is used if a language,
pack, or individual message is missing, or if a pack cannot be read. See
[Editing translations](docs/LOCALIZATION.md) for the CSV format and build steps.

## C ABI shared library

The `paintz` shared library (`.dll` on Windows, `.so` on Linux) exposes a
stable ABI declared in `include/paint-z.h`. It is an extensibility surface for
hosts written in any language that can call C.

- ABI version 1, `cdecl` calling convention, UTF-8 strings, sizes in bytes.
- Status codes: `1` success, `0` failure.
- `pz_abi_version`, `pz_version`, `pz_create`, `pz_destroy`, `pz_error`.
- `pz_apply` (document frontend JSON command), `pz_open` (image/project bytes),
  `pz_width`, `pz_height`.
- `pz_render` (top-down packed RGBA8, including the live draft), `pz_state`,
  `pz_histogram`, `pz_history_thumbnail`.
- `pz_encode` (extension-selected export), `pz_result`,
  `pz_result_clear`.
- `pz_stroke_begin`, `pz_stroke_point`, `pz_stroke_end` for live-preview
  strokes that commit one undo transaction (or cancel with `commit = 0`).
- `pz_stroke_begin_styled`, `pz_stroke_points` and `pz_stroke_preview` expose
  hard pixel-aligned pencil strokes, round/soft/flat brush tips, batched input
  samples and an affected-region RGBA preview. The preview consumes only the
  accumulated dirty rectangle; call it between sample batches to avoid
  re-rendering the full canvas on every pointer event.

Each `pz_context` is independent and results remain valid until the next
successful result-producing call, `pz_result_clear` or `pz_destroy`. See the
header for the complete ownership and threading rules. `tests/c_api.c` is the
executable reference client; `zig build test` builds and runs it.

`pz_state` and `pz_histogram` return UTF-8 JSON whose length is obtained from
`pz_result`; JSON commands passed to `pz_apply` use the `src/frontend.zig`
`Command` schema.

The previous browser extension API (`window.paintZ`) was removed with the
web UI; browser JavaScript tool extensions are no longer supported.

## .NET effect hosts

`pdn-host/` contains two separate-process hosts:

- `PaintZ.PdnHost` (`.NET 8`) runs paint-z's own `IPaintZEffect` contract with a
  sample invert plug-in. `python -B tests/pdn_host.py` checks the versioned
  JSON/base64 RGBA protocol, pixel output, length validation and failure
  atomicity.
- `PaintZ.RealPdnHost` (`.NET 11-windows`) loads an actual Paint.NET classic
  `Effect` assembly against the installed Paint.NET API assemblies, builds
  `Surface`/`RenderArgs`, supplies `EffectEnvironmentParameters` and calls
  `Render`. `python -B tests/pdn_real.py` flips a 3x2 RGBA image with BoltBait's
  real `Flip.dll`, checks every output byte plus malformed-input failure, then
  runs the property-based `GaussianBlurPlus.dll` with a radius property and
  checks that red and blue blend across the row.
  It requires `PAINTNET_DIR` (a Paint.NET 5.x install), a .NET 11 SDK
  (`PAINTZ_DOTNET` or `dotnet` on `PATH`) and is skipped otherwise; it runs the
  host with `DOTNET_ReadyToRun=0` because Paint.NET's ReadyToRun assemblies are
  not compatible with every JIT. CI downloads the pinned Paint.NET 5.2.1
  portable x64 archive (SHA-256 verified) and runs both host test suites, so
  the classic-Effect evidence is reproducible remotely instead of depending on
  a developer machine. Both DLLs come from the separately downloaded,
  SHA-256 pinned [BoltBait Pack 611](https://www.boltbait.com/pdn/).
  CI requires both in `PAINTNET_DIR/Effects` and never launches the installer.
  The same isolated host can enumerate Paint.NET FileType factories and their
  names and extensions with `action: "filetype-list"`. A CI sample verifies
  this metadata path against Paint.NET 5.2.1. The host protocol also exposes
  `filetype-load` and `filetype-save`: it transfers BGRA32 documents and layer
  properties through real Paint.NET FileType loaders and savers. The CI sample
  plugin exercises a one-layer format round trip. The CLI exposes this bridge
  through `pdn-filetype-list`, `pdn-filetype-load` and `pdn-filetype-save`, and
  CI checks that the CLI round trip preserves rendered pixels. This is a usable
  file conversion path, not full Paint.NET plugin compatibility.

The Zig CLI can invoke the real classic effect host with `pdn-effect`, passing
named effect properties as trailing `name=value` arguments. The host also has
a protocol-level `describe` operation that discovers a property's name, value
kind, default value, enum choices and public numeric bounds from a real
`PropertyBasedEffect`; it reports number, boolean, string, enum and unsupported
kinds, exposes ranges only when the Paint.NET property declares them, and does
not claim to reproduce Paint.NET's IndirectUI dialog.
Property values are converted strictly: booleans accept only 0 or 1, integer
properties require whole numbers within range, and out-of-range, non-finite,
wrongly typed strings or undefined enum values fail before rendering instead
of being rounded or coerced.
Real discovery is asserted for the sample GaussianBlurPlus plugin in
`tests/pdn_real.py` when Paint.NET 5.x and .NET 11 are installed. This is
  not full Paint.NET plugin compatibility: Paint.NET's official v5 SDK presents
  the `Paint.NET.Plugin.SDK` `BitmapEffect` (CPU) as the replacement for the
  classic `Effect` base class and adds `GpuEffect` (Direct2D) APIs, none of
  which this host implements; property UI (IndirectUI),
  `EffectConfigDialog`, per-pixel selection coverage inside the plugin and
  non-Windows platforms remain unsupported. FileType bridging currently uses Paint.NET 5.2.1
interfaces, accepts only BGRA32 documents with same-size bitmap layers, and
does not yet transfer document/layer metadata, color profiles, groups, or save
options. The process
boundary manages lifecycle and timeouts but is not a security sandbox. See
[`docs/decisions/implemented/architecture/2026-12-13-plugin-compatibility-boundary.md`](docs/decisions/implemented/architecture/2026-12-13-plugin-compatibility-boundary.md)
for the verified scope and remaining compatibility gaps.

## CLI

```
paint-z info <file.pzdoc|pdn|ora|psd|png|ppm|bmp|tga|jpg|jpeg|gif>
paint-z export <input> <output>
paint-z script <commands.txt> [output.png]
paint-z demo [output.png]
paint-z convert <input.pzdoc|pdn|ora|psd|png|ppm|bmp|tga|jpg|jpeg|gif> <output.pzdoc|ora|pdn|png|ppm|bmp|tga|jpg|jpeg|gif> [--rasterize-groups]
paint-z import-layers <input-project> <layers-file> <output-project>
paint-z pdn-effect <input> <output> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <type-name> [name=value ...]
paint-z pdn-list <dotnet> <host.dll> <paint.net-dir> <plugin.dll>
paint-z pdn-describe <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <type-name>
paint-z pdn-filetype-list <dotnet> <host.dll> <paint.net-dir> <plugin.dll>
paint-z pdn-filetype-load <input> <output.pzdoc> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <factory-type> <filetype-name>
paint-z pdn-filetype-save <input.pzdoc> <output> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <factory-type> <filetype-name>
paint-z effects
```

`info` prints document size, layer stack and blend settings. `export` flattens
the document for single-image outputs (PNG RGBA, PPM opaque over white, BMP,
TGA or JPEG) and keeps the layer stack for `.pzdoc`, OpenRaster `.ora` and
Paint.NET `.pdn` outputs.
`convert` decodes any supported input into a layered document first.
`--rasterize-groups` is accepted only with a `.pdn` output and writes each
top-level group as one flattened bitmap layer instead of rejecting it.
`import-layers` appends layers from a `.pzdoc`, `.pdn`, `.psd`, `.ora` or
supported raster file to an existing project and saves the result. Layered
import retains layer order, groups, names, visibility, opacity, blend mode and
offsets, preserves pixels that become visible through negative layer offsets,
and keep the target selection/profile. Composition clips the result to the
target canvas.
One import is one undo step, and a decode or capacity failure leaves the document
unchanged. Raster-only formats import as a single layer.
`pdn-effect` applies a Paint.NET classic `Effect` to the active layer and saves
the result. It commits the change as one editor history transaction, clips the
result through the active selection (including feathered coverage), and accepts
paths with spaces through normal process argument quoting. The selection's
bounding box is sent to the host as the region of interest, so plugins can query
the real selection bounds; the plugin still renders the full layer surface and
the ROI carries no per-pixel coverage, so selection-sensitive plugins are not
yet equivalent to Paint.NET's interactive host. An empty selection returns the
layer unchanged without starting the host. For example, pass
`Flip.FlipHEffect` with BoltBait's `Effects/Flip.dll`. The host requires the
matching .NET 11 SDK/runtime and a built `PaintZ.RealPdnHost.dll`; build it with
`dotnet build pdn-host/PaintZ.RealPdnHost/PaintZ.RealPdnHost.csproj`. Set
`DOTNET_ReadyToRun=0` in the CLI process environment for Paint.NET's ReadyToRun
assemblies. The command processes the full active layer before clipping to the
document selection; named properties are passed to classic
`PropertyBasedEffect` plugins. Property arguments are typed: plain numbers set
numeric values, `true`/`false` set boolean values, and any other word is sent as
a string or enum member name. Use `name:=json` for an explicit JSON value.
For example, pass `'Offset:=[-0.5,0]'` to `PaintZ.ClassicSample.VectorOffset`
to shift the image one pixel left with clamped edges. A `DoubleVectorProperty`
is described as `vector2` with `vectorDefault`, `vectorMinimum` and
`vectorMaximum` in horizontal, vertical order. Both numbers must be finite
and within their respective bounds. In `TypedPropertyProbe`, `Tint=Blue` and `Tint=9` select
the same channel. Use the underlying value, never the list index. The host rejects
unknown members, wrong JSON kinds, non-integers for integer properties and
out-of-range values before rendering, without returning partial output. The
paint-z custom `IPaintZEffect` host keeps its numeric property protocol.
IndirectUI settings dialogs, BitmapEffect
and GPU plugins are not implemented. FileType plugins can be enumerated
(`pdn-filetype-list`) and loaded/saved through the CLI, within the BGRA32 and
bitmap-layer limits above. Managed plugin dependencies are resolved
from the plugin directory in a collectible load context. PaintDotNet API assemblies
stay shared with the default context. Offset layers map the selection into layer coordinates.

`pdn-list` prints a JSON `effects` array of public classic effect type names
from one trusted DLL. Pass a name from this list to `pdn-describe` or `pdn-effect`.
Listing loads the assembly without constructing effects. A listed effect can
still fail during setup or rendering. Only use trusted plugins, even for listing.
`pdn-host/PaintZ.ClassicSample` demonstrates a multi-effect assembly built
against Paint.NET 5.1.12 (`CLASSIC_PDN_DIR`), with a separate channel helper DLL.
CI loads it using 5.2.1 (`PAINTNET_DIR`), which rejects new calls to the
classic constructor at compile time.

`pdn-describe` queries the same host without opening an image and prints the
effect's discoverable properties as JSON (name, value kind, default value,
enum choices and any public numeric bounds). It validates the host response
before printing it and does not build IndirectUI controls.

## Scripting

A script is one command per line; lines starting with `#` are comments. Each
editing command is a transaction: it is applied to a copy of the document, then
committed to the undo history. See `examples/poster.txt`.

| Command | Description |
| --- | --- |
| `new <w> <h>` | Replace the document with a blank one |
| `open <file.pzdoc\|ora\|pdn\|png\|ppm\|bmp\|tga>` / `save <file.pzdoc\|ora\|pdn\|psd>` | Load any supported file / store a project, OpenRaster, Paint.NET or Photoshop document |
| `layers <file>` | Append a supported image or layered document as one undoable layer import |
| `add-layer <name>`, `duplicate-layer <i>`, `remove-layer <i>`, `move-layer <from> <to>`, `select-layer <i>` | Layer stack editing |
| `rename-layer <i> <name>`, `layer-opacity <i> <0-255>`, `layer-blend <i> <mode>`, `layer-visible <i> <true\|false>` | Layer properties |
| `fill <color>` | Fill the active layer |
| `stroke <color> <diameter> <x1> <y1> [<x2> <y2> ...]` | Soft round brush along a polyline |
| `pencil` / `erase <color> <diameter> <x1> <y1> [...]` | Hard-edged pencil and eraser strokes |
| `rect` / `ellipse <color> <l> <t> <r> <b> [filled]` | Shape outlines or fills |
| `flood <x> <y> <color> [tolerance]` | Flood fill |
| `gradient <c0> <c1> <x0> <y0> <x1> <y1> [linear\|radial\|reflected\|conic\|diamond\|spiral_cw\|spiral_ccw] [repeat:none\|wrap\|mirror] [dither] [stops:<pos>:<c>,...]` | Document coordinates, premultiplied alpha, up to 16 ordered CLI stops (0 to 1). Angular and spiral phases already cycle by default. Mirror folds each cycle back to the first colour. |
| `resize <w> <h> [nearest\|bilinear\|bicubic]`, `crop <l> <t> <r> <b>`, `flip-h`, `flip-v`, `rotate` | Canvas transforms |
| `move-pixels <dx> <dy> [scale-x scale-y angle filter]`, `move-selection <dx> <dy> [scale-x scale-y angle filter]` | Transform selected pixels or only the selection mask; negative scales mirror |
| `perspective x1 y1 x2 y2 x3 y3 x4 y4 [filter]` | Apply a four-corner perspective transform to the active selection or canvas |
| `flatten` | Merge all layers |
| `select-rect <l> <t> <r> <b> [ellipse] [mode]`, `select-lasso <x> <y> ... [mode]`, `select-wand <x> <y> [tolerance] [global]` | Build a selection mask (`replace`, `add`, `subtract`, `intersect`, `xor`) |
| `select-invert`, `select-clear`, `select-grow <radius>`, `select-feather <radius>` | Modify the selection |
| `text <x> <y> <size> <color> <content...>` / `edit-text ...` | Create or edit an editable text layer |
| `rasterize-text`, `merge-down`, `lock-layer <true\|false>` | Layer operations |
| `effect <name> [amount=<n>] [radius=<n>] [seed=<n>]` | Apply one effect to the active layer |
| `effect-pipeline <name> ... ; <name> ...` | Chain several effects in one transaction |
| `clone-stamp <x> <y> ... <offset-x> <offset-y> <diameter> [image|layer=<id>]` | Clone-stamp strokes; append `image` to sample the visible composite or `layer=<id>` to sample any raster layer, hidden or not, with its group offset applied |
| `dodge` / `burn` | Tonal brush commands that brighten or darken existing pixels, with strength and tonal-range controls |
| `liquify <x> <y> ... <diameter> [strength] [mode]` | Warp painted pixels with `push`, `pinch`, `bloat`, `twirl` or `smooth` |
| `undo`, `redo`, `history <position>` | History navigation; position 0 is the oldest retained state and the current state is the history length |

Colors are `#rrggbb` or `#rrggbbaa`. Blend modes: `normal`, `multiply`,
`additive`, `color_burn`, `color_dodge`, `reflect`, `glow`, `overlay`,
`difference`, `negation`, `lighten`, `darken`, `screen`, `xor`, `hard_light`,
`soft_light`, `exclusion`, `subtract`, `divide`, `linear_burn`. Effects are
listed by `paint-z effects`.

## Native painting workspace

`paint-z-gui` is a native Zig application for Windows and Linux. It uses the
platform window and drawing APIs directly; it does not load HTML, JavaScript,
CSS, WebAssembly, Electron or a web server. The current toolbar provides brush,
eraser, line, rectangle, ellipse and fill tools, with live stroke and shape
previews, colour palette, brush diameter, zoom and pan, layer controls, file
open/save, undo and redo. The native workspace is intentionally a focused
subset of the former browser editor; additional native tools can be added
without introducing a web runtime. The previous `window.paintZ` JavaScript
extension API is not available in this native application.

## Architecture

See `docs/ARCHITECTURE.md`. In short:

- `src/surface.zig` - 32x32 sparse tiles with reference counting; a clone is a
  cheap snapshot and a write copies only the touched tile.
- `src/document.zig` - layers (name, pixels, visibility, opacity, blend mode)
  and compositing, plus selection state and editable text layers.
- `src/history.zig` - transactional editing on a branching history tree:
  `begin` clones, `commit` appends a child node (existing redo branches are
  kept), dropping the edit rolls back; each node stores only its changed tiles.
- `src/blend.zig` / `src/color.zig` - 20 separable blend modes and
  Paint.NET-style 8-bit alpha compositing.
- `src/tools.zig` - brush strokes, shapes, flood fill, gradients, clone stamp,
  dodge/burn tonal brushes and snapshot-based liquify warps.
- `src/selection.zig` - rectangle/ellipse/polygon/wand masks, boolean
  combination, invert, grow and feather.
- `src/text.zig` - editable text layers with a built-in bitmap font.
- `src/effects.zig` - 19 adjustments and filters (including levels), single or
  chained, plus an alpha-weighted RGB/luminance histogram.
- `src/transform.zig` - resize (nearest/bilinear/bicubic), crop, flip, rotate, affine selection transforms and aspect-preserving thumbnails.
- `src/codec.zig` - hand-written PNG encoder/decoder and BMP/TGA/PPM codecs.
- `src/project.zig` - `PZDOC001`-`PZDOC007` project format with CRC32 integrity check.
- `src/profile.zig` - ICC profile validation and sRGB/Display P3 conversion.
- `src/pdn_format.zig` - Paint.NET `.pdn` import and export (NRBF metadata,
  gzip/raw chunked BGRA surfaces, layers and blend modes).
- `src/psd_format.zig` - layered Photoshop PSD v1 RGB 8/16-bit import with raw or
  PackBits channels, layer offsets, visibility, opacity and mapped blend modes.
- `src/openraster.zig` - OpenRaster `.ora` layer import/export on a strict ZIP
  reader (`src/ora_zip.zig`) and a small XML parser (`src/ora_xml.zig`).
- `src/formats.zig` - sniffs and dispatches project, PDN, OpenRaster and image files.
- `src/frontend.zig` - the shared JSON command layer used by the CLI.
- `src/c_api.zig` - the stable C ABI shared library (`paintz`), declared in `include/paint-z.h`.
- `src/native/` - the native Zig UI for Windows and Linux (`paint-z-gui`).

## Project format

`PZDOC001` stores width, height, active layer, then per layer: name length,
visibility/opacity/blend byte, UTF-8 name and straight RGBA8 pixels, followed
by a little-endian CRC32 of everything before it. `PZDOC002` adds the
selection mask; `PZDOC003` adds layer lock flags and editable text records.
`PZDOC004` adds stable layer ids, group parents, layer offsets, the document
colour profile and an optional ICC profile blob. `PZDOC005` adds text font
family, bold/italic flags and alignment. `PZDOC006` adds the per-layer clipping
flag (a layer clipped to the alpha of the layer below it). `PZDOC007` stores
frame durations, each layer's frame number and the reversible-merge flag. Older
versions still decode as single-frame documents; text without stored styles
receives sans-serif, regular, left-aligned defaults.
Files are capped at 256 MiB and each frame at 64 million pixels. A document
can hold up to 256 frames, sharing a total budget of 256 layer entries.

## OpenRaster

`.ora` is the interchange format for layered documents (GIMP, Krita,
MyPaint and others). Export writes the required `mimetype` entry first and
uncompressed, a `stack.xml`, one PNG per layer under `data/`, plus
`mergedimage.png` and `Thumbnails/thumbnail.png`. Layer names, visibility,
opacity, signed layer offsets, nested layer groups (as nested `<stack>`
elements with their own opacity, blend mode and offset) and the
OpenRaster-compatible blend modes are preserved. Text layers
are written as their rendered pixels, so they reopen as ordinary layers;
selections and lock flags are not part of OpenRaster. A layer using a blend
mode OpenRaster cannot express (`additive`, `reflect`, ...) makes the export
fail with `UnsupportedOraBlendMode` instead of silently changing the image.

Import accepts stored and deflated entries, with or without data descriptors,
nested group stacks with signed offsets (pixel data outside the canvas is
clipped), and restores group hierarchy, offsets, opacity and blend modes.
Non-PNG layers and unknown composite modes are rejected with an error, and a
failed import leaves the open document
unchanged. Entry names must be relative UTF-8 paths, the declared sizes are
capped, and every entry is CRC-checked before use.

## Paint.NET PDN

`.pdn` documents written by Paint.NET 3/4/5 are imported: the NRBF
metadata stream is parsed for the layer list and each layer's gzip-compressed
chunked BGRA surface, then mapped onto paint-z layers with their name,
visibility, opacity and blend mode. Import is atomic; an unsupported blend
mode or a truncated stream leaves the open document unchanged.

Export writes a Paint.NET 4 document (`PDN3` header, versioned XML header, an
NRBF stream with one layer record per layer and uncompressed 1 MiB BGRA
chunks). Layer name, visibility, opacity and blend mode are preserved and
layer offsets are baked into a full-document surface, so the file opens at the
right position in Paint.NET. By default layer groups (or any layer with a
parent) are rejected with `UnsupportedPdnGroups` instead of being flattened
silently; pass `--rasterize-groups` to `convert` to merge each top-level
group's visible contents into a single bitmap
layer. Blend modes Paint.NET 4 cannot express are still rejected with
`UnsupportedPdnBlendMode`; text layers are written as their current raster
pixels.

## Photoshop PSD

PSD v1 layered RGB documents at 8 or 16 bits per channel can be opened and
converted; 16-bit samples are rounded to 8-bit on import.
Raw and PackBits channel data are supported; layer order, bounds/offsets, names,
opacity, visibility, nested groups and common normal/multiply/screen/overlay/
darken/lighten/difference/hard-light/soft-light/color-burn/color-dodge modes
are mapped into the editor. Unicode `luni` layer names take precedence over
the legacy Pascal name. Standard 8/16-bit PSD user masks are composited into
imported layer alpha; mask editing and mask-preserving export are unsupported.
PSD v1 RGB 8-bit documents can also be exported with
the same layer structure, offsets, names, opacity, visibility and mapped blend
modes. Import rejects PSB, non-RGB and depths other than 8/16-bit; export is 8-bit.
Both directions reject extended mask parameters, blending ranges and unsupported blend modes;
clipping layers keep their flag on import and export and are masked by the base layer alpha when composited;
Photoshop/GIMP/Krita GUI interoperability has not yet been verified.

## Tests

`zig build test` runs the library suite (sparse tiles, blend reference values,
layer compositing, transaction rollback and branching, tools, selections, text,
effects, transforms, PNG/BMP/TGA/PPM round trips, PSD/PDN parsing and corruption handling,
OpenRaster round trips/corruption/offset clipping, plus
`checkAllAllocationFailures` for the history, project and OpenRaster codecs), the CLI
helpers and the JSON front-end command layer.

The native build and C ABI smoke checks are:

```sh
zig build                # CLI, shared C ABI library and native GUI
zig build test           # Zig unit and integration tests
zig build smoke          # C ABI and codec smoke tests
zig-out/bin/paint-z-gui --smoke-test
zig-out/bin/paint-z-gui --window-smoke-test
python -B tests/pdn_host.py
python -B tests/pdn_real.py # requires Paint.NET 5.x and .NET 11; CI runs it
python tests/openraster.py --cli zig-out/bin/paint-z.exe --workdir <tmp-dir>
                         # independent Python ZIP/XML/PNG interoperability check
```

## Limits

- The native text renderer uses a built-in bitmap font limited to printable
  ASCII and stores the rendered pixels alongside the editable text.
- JPEG import and export are native in the Zig core: export is baseline 4:4:4,
  quality 92, transparency composited over white; import decodes baseline
  and progressive 8-bit Huffman streams, including restart intervals, CMYK and YCCK.
  GIF import/export is native in the Zig core. Export uses a palette of up to
  256 colors per frame and 1-bit transparency; complex frames are quantized.
- The CLI and native editor read and write still lossless WebP (`.webp`),
  including transparency. Lossy and animated WebP, AVIF and SVG are unsupported.
  Layered import (PZDOC, PDN, PSD and ORA) and raster-only import-as-layer are
  supported. Animated WebP opens as a still.
- DDS import supports masked 24/32-bit RGB and DXT1/DXT3/DXT5 2D textures;
  DDS export writes one uncompressed 32-bit BGRA 2D texture. DX10 formats,
  arrays, cubemaps, volume textures and compressed export are not supported.
- TIFF import supports baseline single-IFD strips: uncompressed, LZW and
  PackBits, horizontal predictor 2, 1/2/4-bit grayscale or palette,
  8/16-bit grayscale/RGB/RGBA/palette, and orientation 1-8. Tiled, planar,
  multi-page and floating-point TIFFs are rejected. TIFF export writes one
  uncompressed 8-bit RGBA image in a single IFD, so imported TIFFs round trip.
- The Paint.NET effect bridge is available through the Windows CLI.
- The native UI currently targets Windows and Linux; macOS, HTML/JavaScript/CSS,
  WebAssembly, Electron and browser file loading are not build targets.

## License

The code in this repository is original work. Referenced projects keep their
own licenses: paint.rs is GPL-3.0, paintdotjs is a JavaScript port of Paint.NET
3.36, and paint.c documents the MIT-licensed Paint.NET blend formulas.
