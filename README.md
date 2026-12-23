# paint-z

A layered raster editor written from scratch in Zig 0.17.1, aiming at the
feature range of a desktop paint program: sparse copy-on-write surfaces, a
layer document model with Paint.NET-style blend modes, transactional
undo/redo, selection masks, editable text layers, an effect pipeline,
transforms, a multi-format codec and a checksummed project format. It ships as
a library (`paintz`), a scriptable command line front end (`paint-z`) and a
browser editor compiled to WebAssembly (`zig build web`).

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
zig build --release=safe
zig build web          # compile the Wasm core and copy the browser UI to zig-out/web
```

Push a `vX.Y.Z` tag matching `build.zig.zon` to build the CLI for Windows,
Linux and macOS (x86_64 and ARM64), package the WebAssembly editor, and create
desktop downloads. The GitHub Release includes Windows x64 per-user setup and
portable apps, macOS x64 and arm64 disk images, and Linux x64 AppImage and deb
packages, alongside the CLI archives. The optional Windows Paint.NET host is
built separately.

For most users, download the desktop package for your system from the
[latest release](https://github.com/CYoJkoY/paint-z/releases/latest):

- **Windows:** run the setup file for a per-user install, or double-click the
  portable `.exe` without installing; its `paint-z-data` folder beside the
  executable keeps documents and preferences together. Files are named
  `paint-z-<version>-windows-x64-setup.exe` and
  `paint-z-<version>-windows-x64-portable.exe`. When Windows signing secrets
  are not configured, SmartScreen may ask you to approve the first launch.
- **macOS:** open the `.dmg` and drag paint-z into Applications. The release
  build is signed and notarized when the repository has the Apple signing
  secrets configured; otherwise macOS requires approving it once in Privacy &
  Security before the first launch. Downloads are named
  `paint-z-<version>-macos-x64.dmg` or
  `paint-z-<version>-macos-arm64.dmg`.
- **Linux:** double-click the `.AppImage` after allowing it to run as an
  application, or open the `.deb` in your desktop package installer, which
  installs required system libraries and adds a desktop launcher. Downloads
  are named `paint-z-<version>-linux-x64.AppImage` and
  `paint-z-<version>-linux-x64.deb`.

These desktop packages open the drawing workspace directly. You do not need
to install Zig or Node.js or start a local web server. The WebAssembly archive
is intended for web hosting; browsers cannot open its modules and Wasm directly
from `file://`. GitHub Actions launches the packaged Windows setup/portable
apps, macOS disk image app, and Linux AppImage/deb builds before uploading
them, so a release is only published after the editor initializes in every
platform package.

Repository owners can enable trusted installs by adding the signing secrets
`WINDOWS_CERTIFICATE` (base64 PFX) and `WINDOWS_CERTIFICATE_PASSWORD`, plus
the Apple signing and notarization secrets documented in
[Release builds](docs/ARCHITECTURE.md#release-builds).

The browser editor is served over HTTP (module scripts and WebAssembly cannot
be loaded from `file://`):

```sh
zig build web
node web/serve.mjs 8080
# open http://127.0.0.1:8080
```

Zoom, the pixel grid, inspector collapse state, grid-warp subdivision,
foreground/background colours, the selected tool and the shared tool options
are kept in `localStorage` and restored on reload; named
brush presets are stored separately. Open up to 32 tabs. Each keeps its own
undo branches, current history position and selection. Copy or cut in one
tab and paste in another. Closing a document releases its history. IndexedDB
snapshots restore open documents on reload, without history or clipboard.

## .NET effect hosts

`pdn-host/` contains two separate-process hosts:

- `PaintZ.PdnHost` (`.NET 8`) runs paint-z's own `IPaintZEffect` contract with a
  sample invert plug-in. `node tests/pdn-host.mjs` checks the versioned
  JSON/base64 RGBA protocol, pixel output, length validation and failure
  atomicity.
- `PaintZ.RealPdnHost` (`.NET 11-windows`) loads an actual Paint.NET classic
  `Effect` assembly against the installed Paint.NET API assemblies, builds
  `Surface`/`RenderArgs`, supplies `EffectEnvironmentParameters` and calls
  `Render`. `node tests/pdn-real.mjs` flips a 3x2 RGBA image with BoltBait's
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
  file conversion path, not full Paint.NET plugin compatibility or a browser
  file picker.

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
`tests/pdn-real.mjs` when Paint.NET 5.x and .NET 11 are installed. This is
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
supported raster file to an existing project and saves the result. The browser's
Import button and Shift-drop use the same transactional core for layered formats;
they retain layer order, groups, names, visibility, opacity, blend mode and
offsets, preserve pixels that become visible through negative layer offsets,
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
bitmap-layer limits above. The browser does not yet provide plugin-backed file
dialogs. Managed plugin dependencies are resolved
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
| `dodge` / `burn` | Tonal brush commands that brighten or darken existing pixels; the browser's single 明暗 tool maps left and right mouse buttons to them, with strength and tonal-range controls |
| `liquify <x> <y> ... <diameter> [strength] [mode]` | Warp painted pixels with `push`, `pinch`, `bloat`, `twirl` or `smooth` |
| `undo`, `redo`, `history <position>` | History navigation; position 0 is the oldest retained state and the current state is the history length |

Colors are `#rrggbb` or `#rrggbbaa`. Blend modes: `normal`, `multiply`,
`additive`, `color_burn`, `color_dodge`, `reflect`, `glow`, `overlay`,
`difference`, `negation`, `lighten`, `darken`, `screen`, `xor`, `hard_light`,
`soft_light`, `exclusion`, `subtract`, `divide`, `linear_burn`. Effects are
listed by `paint-z effects`.

## Browser editor

`zig build web` produces `zig-out/web`: the Zig core as `paint-z.wasm`, a
Paint.NET-flavoured dark UI (`index.html`, `style.css`, `app.js`) and a small
static server. The UI exposes brush, pencil, eraser, colour picker, bucket,
gradient, line, rectangle, ellipse, rectangular/elliptical/lasso/magic-wand
selection, text, clone stamp (active layer, visible composite or any reference layer by ID, hidden or not),
healing brush, and smudge. The left toolbox's **明暗** section has one tool,
modelled on PixiEditor's Brightness brush: the left mouse button (or pen/touch)
brightens existing pixels and the right mouse button darkens them as you drag;
Alt+left (or the pen eraser end) also darkens, so touch and pen-only devices can
reach both directions; O and U both select it. It retains HSL hue and saturation and preserves alpha,
defaults to all tones (with optional shadow/midtone/highlight targeting), and
uses adjustable strength, brush opacity and per-sample pen pressure. Hovering
shows the current brush diameter. The adjacent `液化` brush can push, pinch,
bloat, twirl or smooth pixels under the brush; move-pixels,
move-selection, four-corner perspective and hand tools; layer visibility, name, blend mode, opacity,
lock and grouping (nest/unnest into groups); ruler, pixel grid, zoom and pan
(Ctrl+wheel keeps the image point under the cursor in view, within scroll limits);
the gradient tool keeps its last start/end handles so either endpoint can be
dragged again with the same colours, geometry, repeat, stops, dithering and
transparency options, as one undoable step;
and dialogs for new/resize, text, effects (with a cancellable background
preview, a shared levels and curves panel, overlaid RGB histogram, independent
RGB/red/green/blue curves, five built-in presets plus saved custom presets, an
overlay toggle and black/white/gamma controls), a
per-channel or luminance histogram of the composite, colour-profile
assignment/conversion, export and shortcuts. It accepts drag-and-drop files
(including `.ora`) and applies pen pressure per sample along a stroke.

Browser integrations can register a tool before or after Wasm initialization:

```js
const stopRefresh = window.paintZ.on('refresh', () => {
  // Read current editor state with window.paintZ.getState().
});
const unregister = window.paintZ.registerTool({
  id: 'sample-tool', label: 'Sample', shortcut: '', icon: '◇',
  select() {},
  options: () => {
    const label = document.createElement('label');
    label.textContent = 'Sample setting';
    return label;
  },
  dispose() {},
});
// Call both returned functions when the integration is removed.
```

`options` may be a DOM node or a function that creates one. It is mounted in
the tool settings only while the extension tool is selected; built-in
tool-specific controls are hidden at that time. `dispose` runs when mounted
options are cleared. `paintZ.on` supports `tool-change`, `refresh`,
`document-change`, and `blur`, and returns an unsubscribe function. A failing
tool activation callback is reported in the status area without changing the
selected tool. Event listener failures are reported but do not roll back the
event's state change. This is a same-origin JavaScript API, not a security
sandbox.

Every tool button with a shortcut advertises it through `aria-keyshortcuts`
using the space-separated form: built-in tools (including both `O U` aliases on
the tonal tool) and extension tools registered with a non-empty `shortcut`
string whose actual bound key belongs to that extension. Extension `shortcut`
values must be a single unmodified key character (not a modifier combination,
reserved editor key, or whitespace-separated list); whitespace-only extension
shortcuts are treated as absent. Extension shortcuts activate the tool while
the extension is registered, following the same first-match rule as built-in
tools: keys already claimed by a built-in tool or alias are not advertised or
rebound for an extension, and every binding is removed when the extension is
unregistered.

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
- `src/project.zig` - `PZDOC001`-`PZDOC006` project format with CRC32 integrity check.
- `src/profile.zig` - ICC profile validation and sRGB/Display P3 conversion.
- `src/pdn_format.zig` - Paint.NET `.pdn` import and export (NRBF metadata,
  gzip/raw chunked BGRA surfaces, layers and blend modes).
- `src/psd_format.zig` - layered Photoshop PSD v1 RGB 8/16-bit import with raw or
  PackBits channels, layer offsets, visibility, opacity and mapped blend modes.
- `src/openraster.zig` - OpenRaster `.ora` layer import/export on a strict ZIP
  reader (`src/ora_zip.zig`) and a small XML parser (`src/ora_xml.zig`).
- `src/formats.zig` - sniffs and dispatches project, PDN, OpenRaster and image files.
- `src/frontend.zig` - the shared JSON command layer used by the CLI and Wasm.
- `src/web.zig` - the Wasm C ABI consumed by the browser UI.

## Project format

`PZDOC001` stores width, height, active layer, then per layer: name length,
visibility/opacity/blend byte, UTF-8 name and straight RGBA8 pixels, followed
by a little-endian CRC32 of everything before it. `PZDOC002` adds the
selection mask; `PZDOC003` adds layer lock flags and editable text records.
`PZDOC004` adds stable layer ids, group parents, layer offsets, the document
colour profile and an optional ICC profile blob. `PZDOC005` adds text font
family, bold/italic flags and alignment. `PZDOC006` adds the per-layer clipping
flag (a layer clipped to the alpha of the layer below it). Older versions still
decode; text without stored styles receives sans-serif, regular, left-aligned
defaults.
Files are capped at 256 MiB and documents at 256 layers / 64 million pixels.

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
silently; pass `--rasterize-groups` to `convert` (or check the browser export
option) to merge each top-level group's visible contents into a single bitmap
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

The browser stack has two additional Node checks (they need Node and a
Playwright-compatible browser):

```sh
zig build web
node tests/wasm.mjs      # WebAssembly ABI and codecs, no browser needed
node tests/browser.mjs   # full UI flow via Playwright
node tests/pdn-host.mjs  # paint-z's own IPaintZEffect ABI in a .NET sidecar
PAINTNET_DIR=<Paint.NET dir> PAINTZ_DOTNET=<.NET 11 SDK/dotnet> node tests/pdn-real.mjs
                         # real Paint.NET classic Effect pixel compatibility (CI runs it)
node tests/benchmark.mjs # composite / project-encode timings (after zig build web)
python tests/openraster.py --cli zig-out/bin/paint-z.exe --workdir <tmp-dir>
                         # independent Python ZIP/XML/PNG interoperability check
```

`tests/browser.mjs` honours `PAINTZ_PLAYWRIGHT` (module path) and
`PAINTZ_BROWSER` (browser executable).

## Limits

- The native text renderer uses a built-in bitmap font limited to printable
  ASCII; the browser UI renders any browser font (including Chinese) and stores
  the rendered pixels alongside the editable text.
- JPEG import and export are native in the Zig core: export is baseline 4:4:4,
  quality 92, transparency composited over white; import decodes baseline
  and progressive 8-bit Huffman streams, including restart intervals, CMYK and YCCK.
  GIF import/export is native in the Zig core
  (single-frame export with a 256-colour palette; animated GIFs import one layer per frame, named with its delay).
- The CLI and browser editor read and write still lossless WebP (`.webp`),
  including transparency. The browser uses its image decoder for lossy and
  animated WebP, AVIF and SVG. Layered import (PZDOC, PDN, PSD and ORA) and
  raster-only import-as-layer are supported. Animated WebP opens as a still.
- DDS import supports masked 24/32-bit RGB and DXT1/DXT3/DXT5 2D textures;
  DDS export writes one uncompressed 32-bit BGRA 2D texture. DX10 formats,
  arrays, cubemaps, volume textures and compressed export are not supported.
- TIFF import supports baseline single-IFD strips: uncompressed, LZW and
  PackBits, horizontal predictor 2, 1/2/4-bit grayscale or palette,
  8/16-bit grayscale/RGB/RGBA/palette, and orientation 1-8. Tiled, planar,
  multi-page and floating-point TIFFs are rejected. TIFF export writes one
  uncompressed 8-bit RGBA image in a single IFD, so imported TIFFs round trip.
- The Paint.NET effect bridge is available through the Windows CLI.

## License

The code in this repository is original work. Referenced projects keep their
own licenses: paint.rs is GPL-3.0, paintdotjs is a JavaScript port of Paint.NET
3.36, and paint.c documents the MIT-licensed Paint.NET blend formulas.
