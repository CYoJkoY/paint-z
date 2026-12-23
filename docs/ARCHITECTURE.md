# Architecture

## Goals

paint-z is a core for a paint application: everything a GUI or a script would
need to edit a layered raster document, plus two thin front ends (a CLI and a
Wasm browser UI). The design favors cheap snapshots (for history), strict
bounds handling and explicit ownership, so the core can be embedded by any
front end. `src/frontend.zig` holds the JSON command interpreter shared by the
CLI and the Wasm ABI in `src/web.zig`.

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
A layer may also be locked and carry an editable `Text` record (content,
position, size, colour) alongside its rendered pixels. The document also owns
an optional selection mask. The active index can be moved, and `composite`
folds the visible layers bottom to top through `blend.composite`. Layer count
is capped at 256.

Compositing walks only allocated source tiles and skips fully transparent
pixels. It clips translated tile pixels against the canvas before blending;
empty layers and transparent regions therefore avoid per-pixel destination
work while preserving blend and group-offset semantics.

`compositeRegion` takes a canvas rectangle and restricts the same layer walk
to the tiles and rows inside it, so a caller that needs only a changed area
does not pay for the rest of the canvas. Group children, layer offsets, blend
modes, opacity and clipping bases are unchanged; the returned surface keeps
canvas coordinates. `composite` is the full-canvas case.

Layers may also form groups: a layer with `group = true` carries no pixels of
its own and composites its children recursively (`compositeChildren`), which
may themselves be groups up to a depth of 32. Every layer has a stable `id` and
an optional `parent` group id; `editablePixels` rejects a group or an ancestor
that is locked, and `mergeDown` refuses layers with different parents or
offsets. Layers also carry signed `offset_x`/`offset_y`, accumulated through
the group chain by `offset`, so a child is drawn shifted relative to its
group's origin. `PZDOC004` persists the ids, parents, group flag, offsets, the
document colour profile and an optional ICC byte blob. `PZDOC005` adds editable
text font family, bold/italic flags and alignment; older project versions
decode with the default text style. `PZDOC006` adds the per-layer clipping flag;
a clipping layer's alpha is multiplied by the base layer's alpha and opacity.

The web layer panel requests `Session.state`, which embeds a 32-pixel
aspect-preserving base64 RGBA thumbnail per non-group layer, produced by
`transform.thumbnail` (a bilinear resize). Group rows omit it because they hold
no pixels of their own.

The layer list uses a roving tab index: only the active row has `tabIndex`
`0` and `aria-current="true"`, while every other row is `tabIndex="-1"`, so the
list is a single Tab stop. With a row focused, `ArrowUp` and `ArrowDown` select
the previous or next row in display order (clamped at the ends), `Home` and
`End` select the top and bottom rows, and `Enter` or `Space` selects the row.
Each selection moves focus with the active row, and the list's own key handler
ignores events targeted at the visibility button. The visibility button stays
keyboard reachable; `Enter` and `Space` on it toggle only that layer's
visibility through a `.layer` command with `select: false`, so the active layer
does not change. The help dialog lists these shortcuts and `tests/browser.mjs`
covers them. This is a usability change with no speedup claim.

Keyboard help also lists the existing `Q` (liquify) and `V` (move selection)
tool shortcuts. Browser regression checks compare every advertised built-in
tool key with the help terms and exercise `Q` and `V` from a different tool.
Tool mappings and the existing `O`/`U` tonal aliases remain unchanged.

Named brush presets (diameter, hardness, opacity) live in browser
`localStorage` under `paint-z.brush-presets`; they configure the tool options
only and never enter the document or its history.

Named curve presets (per-channel control points) live in browser
`localStorage` under `paint-z.curve-presets` as `{name, points}` entries;
invalid entries are ignored, and like brush presets they only fill the curve
editor and never enter the document or its history.

Session preferences live under `paint-z.preferences`: zoom, pixel grid,
inspector collapse state, the foreground/background colours, the selected tool,
and the shared tool options
(diameter, hardness, opacity, tolerance, fill mode, sample mode, dodge/burn
strength and tonal range, liquify mode, grid-warp subdivision, selection
combine mode). They restore on load and never enter the document or its
history; storage failures are ignored so painting keeps working with storage
disabled.

Each open tab owns a stable slot in the Wasm session table. Tab order and
filenames cannot identify an editor, since closing a neighbor shifts indices
and names can repeat. `pz_select` moves the clipboard to the selected session
and leaves both history trees intact. It accepts project bytes only for an
unused slot. The UI opens files in a new slot and rolls back to the previous
one on decode failure. `pz_close` requires a different active slot, so closing
the current tab first selects its successor. Closing the last tab replaces its
document with a blank one. Retaining up to 32 live histories costs more memory
than reopening a serialized project on each switch.

`pz_snapshot` encodes a slot without changing the active editor. The browser
invalidates its cached snapshot on edits and loads inactive recovered tabs on
first use. The `paint-z-session` IndexedDB database stores a debounced snapshot
of every open document and the active tab under one `latest` session record.
Each snapshot uses the regular PZDOC encoder, so document content, layers,
selection, and text recover after reload, while undo history does not. Writes
run after edits and tab changes and on page visibility loss. Recovery is
best-effort and does not block editing when IndexedDB is unavailable or full.

## Selection

`Selection` (`src/selection.zig`) wraps an 8-bit coverage mask. Rectangles,
ellipses, polygons and magic-wand regions are rasterised into it, then combined
with `replace`/`add`/`subtract`/`intersect`/`xor`. `invert`, `grow` (dilated
disc) and `feather` (box blur) refine it. Every painting tool and effect takes
the mask as an optional clip, so a selection gates all edits without special
cases in each tool. Selection bounds scan nonzero coverage only in allocated
mask tiles that could extend the current bounds.

Inversion acquires each writable mask tile once and complements alpha in its
valid rows, resetting RGB as before. Previously unallocated tiles are filled
with opaque alpha in bulk; existing tiles retain per-pixel alpha complementation.
Partial edge-tile padding is untouched and shared tiles retain copy-on-write
isolation. `tests/benchmark.mjs` includes sparse and full-selection cases at
2048x2048 and 4096x4096 (or runs only these cases with `--selection-invert`);
`PAINTZ_BENCHMARK_WASM` selects an alternate build for comparison. Two
alternating local baseline/candidate rounds measured sparse 2048x2048 medians of
4.04/4.18ms versus 2.32/2.13ms, and 4096x4096 medians of 16.35/16.97ms versus
10.06/9.58ms. Full-selection results varied: 2048x2048 baseline 5.61/5.25ms,
candidate 6.40/4.95ms; 4096x4096 baseline 24.97/21.87ms, candidate
22.38/21.21ms. These are directional host-specific measurements, not CI
thresholds.

A fully opaque selection is inverted by clearing the mask instead: whole tiles
are released and partial edge tiles keep their padding with transparent valid
rows. Three alternating rounds measured 4096x4096 full-selection medians of
22.13/23.81/27.21ms before and 13.86/12.85/13.02ms after; sparse selections were
unchanged within noise. These are directional measurements, not CI thresholds.

Contiguous wand and bucket fills traverse connected regions as horizontal spans.
Each discovered span is marked in a per-pixel visited bitmap, while adjacent
rows are scanned only across the span's horizontal extent. Wand spans write
white coverage through tile-row slices; bucket spans mutate each tile-row slice
in place while preserving color tolerance, selection and mask clipping, brush
opacity, and erase behavior. The visited bitmap uses one byte per canvas pixel;
the span stack grows with the connected region's row runs rather than its pixel
count. A second per-row count records how many pixels have already been marked;
once a row is complete, later neighboring spans skip that row without scanning
its interval again. This keeps the visited bitmap as the correctness source
while avoiding repeated full-row probes on large solid regions.

## Text

`Text` (`src/text.zig`) stores the source string, position, size and colour; a
layer keeps both the record and its rasterised pixels. `Document.setText`
replaces the pixels and the record atomically, `rasterizeText` drops the record
to make the layer ordinary, and the project format persists both so a text
layer stays editable across save/load.

## Clone sampling

`clone_stamp` snapshots the active layer by default, a layer chosen by stable
ID (`sample_layer_id`, CLI `layer=<id>`), or, when `sample_merged` is set, the
visible document composite; the two source selectors conflict. Source pixels are
remapped from the source layer's accumulated group offset into active-layer
coordinates. Sampling ignores visibility and lock state, because it never
modifies the source. The browser exposes the picker only while the Clone Stamp
tool is active. Healing keeps its active-layer source.

## Blending

`src/blend.zig` implements 20 separable modes based on Paint.NET 3.36, ported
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

`Editor` (`src/history.zig`) keeps a branching tree of committed states, not a
pair of linear stacks. Each `Node` holds a document snapshot, a label, its
`parent`, its `children`, a stable `id` and the tile `patches` that produced it.
`begin(label)` clones the document into a working copy; the caller edits that
copy. `commit` appends the edited document as a new child of the current node
instead of discarding existing redo branches, then prunes the oldest leaf
branches once the node count exceeds the limit (the current node and its
ancestors are never pruned).

Because a `Surface` patch records only the changed 32x32 tiles (refcounted),
each node stores just the touched tiles rather than a full pixel copy;
`applyPatches` replays them when a state is materialised. `undo`/`redo` walk
parent/child; `seek(id)` jumps to any node by its stable id (used by the
`history-id` CLI command and the clickable history panel); `jump(position)`
moves along the current path. `labels()` returns the current path
oldest-to-newest, and `branches()` reports every node with its parent, label
and tile count. Each node exposes its own canvas dimensions so thumbnails
keep the correct aspect ratio across crops, resizes and tab switches.
`materializedDocument(id)` rebuilds a node's full state so the
history panel can render a small thumbnail per entry through the
`pz_history_thumbnail` Wasm export. Dropping an uncommitted `Edit` deinitializes the working copy,
which is the rollback path.

`history_limit` bounds leaf branches, not the active path: `prune` never
removes the current node or its ancestors, so a long linear session can hold
far more nodes than the limit. The browser history panel therefore derives
node depths in `web/history-layout.js` with one memoized pass over the tree
(each node's depth is computed once and reused by its descendants) instead of
walking every node's parent chain, which was quadratic in the active path
length. Depth is rendered as caption indentation rather than repeated `· `
prefixes, so labels stay plain text.

## Plugins

`pdn-host/` contains two separate-process hosts:

- `PaintZ.PdnHost` (`.NET 8`) runs paint-z's own small `IPaintZEffect` ABI. It
  loads one managed effect assembly, exchanges a versioned JSON/base64 RGBA
  request, validates dimensions and byte count, and writes the result only
  after the effect succeeds. `tests/pdn-host.mjs` builds the sample invert
  effect and checks success plus malformed-input failure.
- `PaintZ.RealPdnHost` (`.NET 11-windows`) loads a real Paint.NET classic
  `Effect` DLL. It resolves `PaintDotNet.*` assemblies from an installed
  Paint.NET directory, creates `Surface`, `RenderArgs`,
  `EffectEnvironmentParameters` and `EffectSelectionInfo`, invokes the effect's
  six-argument `Render`, injects the `IEnumLocalizerFactory` service that
  property-based effects request, and returns BGRA pixels as RGBA.
  The plugin is loaded into its own collectible `AssemblyLoadContext` backed by
  an `AssemblyDependencyResolver`, so helper assemblies beside the plugin are
  resolved there; `PaintDotNet.*` names always reuse the default-context
  assemblies loaded from the Paint.NET directory to keep one CLR type identity.
  `tests/pdn-real.mjs` runs BoltBait's real `Flip.dll` on a 3x2 asymmetric
  image, asserts the exact flipped bytes, asserts malformed input exits
  non-zero without partial output, and then runs `GaussianBlurPlus.dll` with a
  radius property and checks the red/blue blend. It needs `PAINTNET_DIR`, a
  .NET 11 SDK (`PAINTZ_DOTNET` or `dotnet`), and sets `DOTNET_ReadyToRun=0`;
  without them it is skipped. CI installs .NET 11 and the pinned, hash-checked
  Paint.NET 5.2.1 portable archive. For CLI coverage, `CLASSIC_PDN_DIR` points
  to the pinned 5.1.12 compile references. Only the newer installation supplies
  runtime API assemblies, including when loading the classic sample DLL.
  This covers only the classic `Effect` API; the Paint.NET 5 SDK's
  `BitmapEffect`/`GpuEffect` APIs have no adapter here yet. The host also has a
  `filetype-list` discovery operation: it loads public `IFileTypeFactory`
  implementations in the same collectible context, supplies a minimal host
  proxy, and reports each created FileType's name and load/save extensions.
  Protocol 3 also exposes `filetype-load` and `filetype-save`. The bridge
  supplies Paint.NET's real document factory and calls the plugin's stream
  loader or saver, then converts same-size BGRA32 bitmap
  layers to and from JSON RGBA buffers while preserving layer name,
  visibility, opacity and blend mode in the bridge response. A CI sample
  performs a `.pzsample` byte and pixel round trip; that sample format stores
  one layer only. The bridge depends on internal Paint.NET 5.2.1 concrete
  factory and context types, so SDK or runtime changes require renewed
  compatibility checks. It does not transfer metadata, color profiles, layer
  groups, non-BGRA32 data or user-selected save options. The CLI exposes
  `pdn-filetype-list`, `pdn-filetype-load` and `pdn-filetype-save`; the browser
  does not yet provide plugin-backed file dialogs. CI also compares rendered
  CLI pixels after a sample-format save/load round trip.

The CLI `pdn-effect [name=value ...]` command dispatches one classic effect
against the active layer through the isolated host. It commits one history
transaction only after the whole-layer response passes protocol validation;
failures do not export a partial result. The process client enforces a
whole-call deadline and response size limit. The document selection's bounding
box is sent as the region of interest, and named effect properties are applied
through the host's `PropertyBasedEffect` property collection before rendering.
Property values are typed JSON: numbers stay numeric, `true`/`false` become
booleans, and other words are enum member names. The host converts by the
declared property type. For `StaticListChoiceProperty`, the current boxed enum
and homogeneous `ValueChoices` determine the type and available options for both
discovery and rendering. The host rejects invalid members,
kinds, non-integers and out-of-range values before rendering; a failure returns
no partial pixels.
For an offset active layer the selection mask is first sampled at the layer's
accumulated offset, matching how other layer-local tools consume document
coordinates.

The real-PDN host verifies two BoltBait classic `Effect` plugins. Full Paint.NET
compatibility remains open. Property values are
passed, but property UI (IndirectUI), WinForms/`EffectConfigDialog`, FileType
metadata conversion and GPU APIs,
region rendering, cancellation and non-Windows deployment remain
unimplemented, and a separate process is a lifecycle boundary, not a security
sandbox. The CLI dispatches classic effects; the Wasm editor cannot load .NET
assemblies.

Protocol 3 supports `action: "list"` for one assembly. The host filters exported
types by shared CLR `Effect` identity, visibility and a public parameterless
constructor. It skips abstract and open generic classes and orders names ordinally.
`pdn-list` checks the response version and unique, nonempty type names before
printing. Discovery runs no effect constructors. Loading a DLL still requires trust.

Protocol 3 also supports `action: "filetype-list"`. It finds public, concrete
`IFileTypeFactory` implementations with public parameterless constructors,
invokes them with a minimal `IFileTypeHost` proxy, then reports FileType names
and load/save extensions. Unlike classic-effect `list`, this action executes
plugin factory code and constructors, so only trusted DLLs may be inspected.
`PaintZ.FileTypeSample` and `tests/pdn-real.mjs` exercise the metadata path
against the pinned Paint.NET 5.2.1 assemblies. The proxy does not implement
Paint.NET imaging or Direct2D services. The separate load/save actions use the
real document factory and document contexts, but depend on internal Paint.NET
5.2.1 types and accept only bounded BGRA32 bitmap layers. They do not yet
convert document/layer metadata, ICC profiles, groups or save options, nor are
they wired to a CLI/browser file workflow. CI asserts sample round-trip bytes
and pixels and rejects malformed or unsupported requests.

The real host protocol also supports `action: "describe"`. It creates the
effect's property collection and returns names, primitive kinds, current
default values and enum member names. This is metadata discovery only; it does
not construct IndirectUI controls, infer numeric ranges, persist settings or
add a browser property editor. Numeric `MinValue` and `MaxValue` are included
only when exposed by the actual Paint.NET property, and the host enforces those
bounds before assigning a requested value. The Zig client exposes it as
`pdn-describe <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <type-name>`,
reusing the same process deadline, exit-code and response-size checks as
`render`, and validating protocol version, echoed type name and property kinds
before printing. The real-plugin test checks the
propertyless `Flip.dll` case and, when available, the property-based
`GaussianBlurPlus.dll` case.
The staged boundary and compatibility matrix are tracked in
`docs/decisions/implemented/architecture/2026-12-13-plugin-compatibility-boundary.md`.
The Zig core continues to own document transactions and must validate a full
result before committing it.

## Tools

`src/tools.zig` operates on the active surface:

- `stroke` walks a polyline and computes the distance from each pixel centre
  to the nearest segment, so overlapping segments do not accumulate opacity;
  coverage is feathered by brush hardness. Each point carries its own
  `pressure`, interpolated along the segment, so a pen stroke changes width
  per sample rather than averaging one value over the stroke.
- `shape` renders rectangle/ellipse outlines or fills with anti-aliased edges.
  It resolves each row one tile-wide segment at a time: coverage, selection
  clip and mask become a small opacity buffer, then one writable tile slice is
  blended in bulk, so pixels pay a single tile lookup per segment instead of
  per pixel.
- `floodFill` is a 4-connected BFS with optional colour tolerance and a
  rectangular selection clip.
- `gradientMaskedKind` implements the four Paint.NET gradient geometries
  (`linear`, `radial`, `reflected`, `conic`) around the start point, interpolates
  in premultiplied space so transparent stops do not bleed dark fringes, and
  applies the selection mask as per-pixel coverage instead of a boolean clip so
  feathered selections stay soft.
  `diamond` and the two `spiral` kinds, wrap/mirror repetition, ordered
  dithering and multi-stop ramps share the same `gradientWithOptions` path.
  Gradient rows are loaded into a contiguous buffer, resolved pixel by pixel,
  then only changed tile-row segments are copied back in bulk. This avoids a
  per-pixel tile lookup and copy-on-write check while preserving sparse tiles.
  Setting `transparency` fades the existing alpha from the primary colour's
  alpha to the inverse of the secondary colour's alpha (Paint.NET transparency
  mode) without touching RGB; `reverse` swaps the two ends, mirroring Paint.NET's
  right-button drag.
- The browser retains the last gradient's endpoints and option snapshot while
  the gradient tool remains selected. Dragging either endpoint reapplies the
  same gradient parameters as one new history operation; the core command and
  non-browser interfaces remain stateless.
  Undo, redo, history jumps, tool changes and document switches discard the
  handles so they never describe pixels that are no longer on the canvas.
- `cloneStamp` copies from a snapshot of the surface so overlapping source and
  destination regions do not smear.
- `retouch` implements both the healing brush (`healing = true`, sampling an
  offset source and matching local colour) and the smudge tool (dragging
  colour along the stroke); both act only inside the painted coverage mask.
- `dodgeBurn` powers the single left-toolbox 明暗 tool (O or U). The left mouse
  button (and pen/touch) paints `dodge`, the right mouse button paints `burn`,
  and Alt+left or the pen eraser end also paints `burn` so devices without a
  right button can darken, following PixiEditor's Brightness brush. Brush size, hardness,
  opacity and per-sample pen pressure control coverage; adjustable strength
  defaults to all tones and can use a smooth HSL-lightness mask for shadows,
  midtones, or highlights. A lightness-based chroma rescale preserves HSL hue
  and saturation, including when crossing the lightness midpoint; alpha is
  unchanged.
- Editable text keeps its content and browser-rendered pixels alongside a
  persisted font-family choice, bold/italic flags and alignment. Browser
  rendering uses the chosen system font; the portable native rasterizer remains
  an ASCII bitmap fallback.
- `liquify` snapshots the source once per gesture and inverse-samples that
  stable image for push, pinch, bloat and twirl warps; smooth blends toward a
  premultiplied-alpha local average. Brush pressure, hardness, selection and
  mask coverage limit each dab, keeping results independent of pixel traversal
  order and undoable as one normal edit.

Every tool takes an optional selection mask and respects layer bounds.

## Effects

`src/effects.zig` implements 19 adjustments and filters (colour adjustments,
levels, threshold/posterize, noise, vignette, box/gaussian blur, sharpen,
emboss, edge detection, pixelate). `apply` runs one effect and `pipeline`
chains up to 64 in a single transaction, each stage honouring the selection and
preserving alpha and the source surface. `levels` maps the input black/white
points to the full range and then applies gamma. `histogram` accumulates
alpha-weighted RGB and luminance bins (multiplied by selection coverage) for
the UI. The read-only `pz_histogram` Wasm entry point returns full bins, while
`pz_histogram_rgb` returns RGB bins with zero-filled luminance bins. RGB views
skip luminance calculation; the UI requests luminance bins only for the
luminance and all-channel views, with separate cached results.
Vignette uses a dedicated path that calculates radial attenuation once per
pixel: each tile column's horizontal square is computed once and reused across
its tile rows, the row's vertical square is reused across pixels, and the factor
applies to all three channels; other effects do not pay for this specialized
work.
`invert`, `grayscale` and `threshold` use comptime-specialized tiled loops, so
their pixel loops do not dispatch on the effect kind or calculate channels they
do not need. The loops retain the shared selection-coverage blend. The
`--pointwise-non-table-ab` benchmark checks rendered-byte parity with and
without partial selection coverage, then alternates eight baseline/candidate
rounds. On a local 512x512 ReleaseFast Wasm run, medians were 2.17/0.14ms for
invert, 2.58/2.01ms for grayscale, and 6.76/0.49ms for threshold (baseline /
candidate; each candidate won 8/8 rounds). These timings are directional and
not CI thresholds. Sepia, hue and saturation remain on the generic loop because
repeated local runs did not establish stable wins for them; saturation reached
7/8 wins in one review run, which was not reproduced consistently.
Both blurs are separable with a sliding window. Box blur reads each source row
once into a buffer and slides the horizontal sums over that buffer instead of
re-resolving tile coordinates through `Surface.get` per column; the vertical
pass keeps a ring of horizontal sums so each row is added and removed once.
`pixelate` processes rows in tile-aligned blocks: the anchor row of each block
is loaded once and its samples are expanded into a width-sized buffer, and
each row is written back to its tiles only when it differs from the source.
Selection coverage still blends each pixel with the block anchor. The
`--pixelate-ab` benchmark checks rendered-byte parity with and without partial
selection coverage, then alternates eight baseline/candidate rounds. In two
local 512x512 ReleaseFast Wasm runs, the baseline/candidate medians were
2.0335/0.4238ms and 2.0137/0.4483ms (candidate won 8/8 rounds in both). These
timings are directional and not CI thresholds.

`curves` is also available: `curveTable` validates 2–32 monotonic control
points that span input 0 to 255 and interpolates them with monotone cubic
Hermite tangents into a 256-entry lookup. The `channel` option (`rgb`, `red`,
`green`, `blue`) restricts the curve to one channel. The browser curve editor
draws the same lookup through `pz_curve_table`, so its line matches rendered
pixels. The browser graph overlays the RGB master and red, green and blue
lookups in restrained channel colours over the alpha-weighted channel
histogram. Each channel keeps independent control points and can use linear,
lighten, darken, contrast or negative presets; the selected channel remains
editable with mouse and keyboard through the cancellable preview flow. Curves
are applied as an ordered effect pipeline: input levels first, then the RGB
master curve, then individual channels. Black point, white point and gamma
participate in the same single-step preview and commit. The browser histogram
panel can show any single channel or luminance, not just the combined view.
Curves saved from the editor persist under `paint-z.curve-presets` and appear
as additional presets that can be reloaded or deleted, and an overlay toggle
controls whether the inactive channels are drawn behind the edited one.

`levelsTable` feeds both the renderer and `pz_levels_table`. The graph shows
the input composite histogram and each transfer function separately. The
worker applies the command to its isolated document, then renders and collects
the output composite histogram from that same snapshot. Selection coverage
is applied per stage. Neutral stages are skipped.

## Release builds

The browser WebAssembly module graph defaults to `fast` optimization, which
disables runtime safety checks. Use `zig build web -Dwasm-optimize=safe` to
build a safety-enabled artifact for regression testing. Native builds keep
their standard optimization mode.

`.github/workflows/release.yml` requires a `vMAJOR.MINOR.PATCH` tag matching
`build.zig.zon` on push. PRs changing the build or release workflow rehearse
the same matrix with the manifest version. On tag pushes, native runner jobs
also package the editor in an Electron desktop shell. The shell serves the
existing WebAssembly UI on a dedicated loopback port and opens it directly in
a single-instance window; the stable origin preserves browser storage across
launches. It does not require a separately installed Node.js runtime. Windows
produces per-user setup and portable executables, macOS produces x64 and arm64
DMGs, and Linux produces AppImage and deb packages. A Windows smoke test opens
the unpacked, portable, and installed applications and waits for the Wasm
editor to initialize. The macOS job mounts each DMG and runs the bundled app,
while the Linux job launches the AppImage and the deb-installed executable
under Xvfb.

The final job waits for all six CLI targets, the WebAssembly bundle and all
desktop packages, then verifies all thirteen expected release assets before
publishing only those assets to GitHub Releases; intermediate unpacked apps,
blockmaps, and packaging metadata are excluded. Reruns replace matching assets. Windows
packages are signed when `WINDOWS_CERTIFICATE` (base64 PFX) and
`WINDOWS_CERTIFICATE_PASSWORD` are configured; otherwise SmartScreen may ask
for approval on first launch. macOS packages are signed and notarized when the
repository secrets `APPLE_CERTIFICATE`, `APPLE_CERTIFICATE_PASSWORD`,
`APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, and `APPLE_TEAM_ID` are configured;
without them, the first launch needs user approval in macOS Privacy & Security. See
[Build](../README.md#build) for artifact names and installation steps. The CLI
embeds that version for `--version`.

## Colour management

`src/profile.zig` validates an ICC profile structurally (declared size,
`acsp` signature, RGB/XYZ data space, tag table bounds) and converts between
sRGB and Display P3 with a linear-light matrix and the sRGB transfer curve,
preserving alpha. `Document.assignIcc` stores a validated profile blob and
`convertProfile` remaps every layer between the two built-in profiles; a
custom ICC blob cannot be converted yet and returns
`CustomIccConversionUnsupported`.

## Transforms

`src/transform.zig` applies an operation to a surface or every layer of a
document: resize (nearest, alpha-correct bilinear or bicubic), crop (with
transparent padding outside the source), horizontal/vertical flip and clockwise
rotation. Affine selection transforms move/scale/rotate selected pixels or
transform only the selection mask, using inverse mapping and a shared
nearest/bilinear/bicubic sampler. Four-corner perspective warps a selection
through one inverse homography, while a grid warp splits the layer into
quadrilaterals and inverse-maps each with a Newton-solved bilinear map, so
adjacent cells agree on their shared edges; results blend by selection
coverage. `document` works on a clone first, so a failed allocation leaves the
original untouched.

`gridWarp` precomputes each cell's affine and twist coefficients once, and
skips cells whose bounding box (expanded by 0.001 to cover the inverse-bilinear
residual tolerance) cannot contain the target pixel before running Newton
iteration. The `--grid-warp-ab` benchmark checks rendered-byte parity for a
warped 2x2 mesh, an identity 4x4 mesh, overlapping mesh rows, and pixel-center
boundaries with all three sampling filters. It warms each timed operation
before alternating eight baseline/candidate rounds, and disposes both Wasm
sessions on completion or failure. On a local 512x512 ReleaseFast Wasm run,
the baseline/candidate medians were 58.2747/29.3824ms for 2x2 and
64.6944/24.9713ms for 4x4 (candidate won 8/8 rounds in both). These timings
are directional and not CI thresholds.

## Codecs

`src/codec.zig` contains a hand-written PNG encoder (RGBA8, single IDAT,
zlib-wrapped deflate via `std.compress.flate`) and decoder (all five filters, 8/16-bit
grayscale, gray+alpha, RGB, RGBA, palette at 1/2/4/8 bits, `tRNS` transparency,
strict CRC, trailing-data and truncation checks), plus BMP (24/32-bit,
`BI_BITFIELDS` alpha masks), TGA (true-colour, RLE, both origins) and PPM P6
codecs. `src/jpeg.zig` encodes baseline 4:4:4 JPEG and decodes 8-bit baseline and
progressive Huffman streams: DQT/DHT/SOF0-2/SOS parsing, canonical Huffman tables,
inverse DCT and nearest-neighbour chroma upsampling to opaque RGB. Restart
intervals are decoded with sequence-checked RST markers and reset DC predictors.
Adobe transform 0 CMYK and transform 2 YCCK are converted to RGB; 12-bit precision remains
unsupported.
`src/gif.zig` decodes GIF87a/GIF89a stills and animations (global and local
colour tables, transparency, interlacing, frame disposal, delays) and encodes a
single-frame GIF89a with a 256-entry palette and variant-LZW compression.
The decode test compares against a Pillow-decoded fixture with a per-channel
tolerance, so encoder and decoder cannot share the same mistake unnoticed.
`src/webp.zig` reads RIFF/VP8L still images, including the four reversible
transforms, local Huffman groups, LZ77 and the color cache. The encoder combines
channel prefix codes and backward references for repeated pixels. CLI and Wasm
use the same codecs. The browser delegates lossy and animated WebP to its image
decoder. See the [WebP codec decision](decisions/implemented/feature/2026-12-14-native-webp.md).
`src/dds.zig` decodes masked 24/32-bit RGB and DXT1/DXT3/DXT5 2D textures;
DX10 headers, arrays, cubemaps and volume textures are unsupported. `encode`
writes an uncompressed 32-bit BGRA texture with the standard DDS header.
`src/tiff.zig` decodes baseline single-IFD TIFF strips: uncompressed, LZW and
PackBits, horizontal predictor 2, 1/2/4-bit grayscale or palette, 8/16-bit
grayscale/RGB/RGBA/palette samples, and orientations 1-8. It rejects tiled,
planar, multi-page and non-integer sample data. `encode` writes one
uncompressed 8-bit RGBA image in a single little-endian IFD with a single
strip, which the decoder accepts back.
`src/project.zig` defines the native `PZDOC001`-`PZDOC006` formats with
a CRC32 trailer and length validation on decode; `PZDOC004` adds layer ids,
group parents, offsets, the colour profile and an optional ICC blob, while
`PZDOC005` persists editable text style and `PZDOC006` persists the clipping flag.
Layer rows and selection rows copy through the sparse tiles (`src/surface.zig`)
instead of resolving each pixel, and `src/checksum.zig` provides a slice-by-8
CRC32 that matches `std.hash.Crc32` for the trailer and ZIP checksums.

`src/openraster.zig` adds OpenRaster (`.ora`) layered interchange.
`src/ora_zip.zig` is a strict ZIP reader (stored/deflate, data descriptors,
central-directory cross-checks, CRC32) and a stored-entry writer;
`src/ora_xml.zig` escapes text and parses the limited, entity-decoding XML
subset needed for `stack.xml` without accepting DTDs. Export reverses the
layer list (OpenRaster stacks are top-first) and writes `mimetype` first,
per-layer PNGs, a merged image and a thumbnail. Import maps signed layer
offsets onto layers (pixel data outside the canvas is clipped at composite
time), reads nested `<stack>` groups with their hierarchy, offsets, opacity
and blend modes, and builds a new document before replacing anything, so
corrupt input is atomic. Export writes the same nested structure. Export
rejects non-sRGB profiles with `UnsupportedOraProfile` rather than changing
color silently.
`src/formats.zig` sniffs `PZDOC`, `PDN3`, `PK` and image signatures so the CLI, the
JSON front end and the browser share one dispatch.

`src/pdn_format.zig` imports Paint.NET `.pdn` documents in pure Zig. It parses
the NRBF stream after the `PDN3` header (class records, member references,
typed primitives, single-dimensional arrays and `BinaryArray` records), reads
LayerList members, and decodes each layer's `MemoryBlock` surface: gzip or raw
chunks with big-endian chunk headers, possibly out of order, into BGRA rows.
Member lookup accepts both the metadata spelling (`Layer+properties`) and
pypdn's `_` spelling. Layer name, visibility, opacity and blend mode map to
`Document`; all 14 Paint.NET 4 modes are mapped, and unsupported blend modes fail with `UnsupportedPdnBlendMode`
instead of silently changing the image, and a partially built document is
freed before the error propagates. `src/pdn_42_fixture.pdn`, an 800×600
Paint.NET 4.21 sample, is embedded in the unit tests and its flat composite was
verified pixel-for-pixel against pypdn.

`src/psd_format.zig` reads layered Photoshop PSD v1 files with 8- or 16-bit RGB
channels; 16-bit samples are rounded to 8-bit. It parses the layer/mask section with bounded slices, preserves the
bottom-to-top layer stack, signed bounds, visibility, opacity and supported
blend keys, prefers the `luni` Unicode layer name over the Pascal name, and
decodes raw or PackBits channel payloads (including row-length
tables). It reconstructs nested groups from `lsct`/`lsdk` section-divider
records, including the bounding and folder-close markers, and rejects
unbalanced or overly deep group structures. Standard 20-byte 8/16-bit user masks
are applied to layer alpha during import, including default coverage, relative
position, disabled and inverted mask flags. The mask itself is baked into the
raster alpha and is not retained as an editable object. It rejects PSB, other
color modes/depths, extended mask parameters, blending ranges and
unsupported blend keys rather than silently changing the render. Layer channel
data is stored in layer-local coordinates and the layer rectangle becomes the document offset.
The clipping byte of each layer record is read into the document layer, so
clipped layers composite against the alpha of the layer below.
The same file also writes PSD v1: raw
R/G/B/A channels per raster layer, `luni` names, opacity, visibility, offsets
and the blend modes that have a Photoshop key, plus a flattened composite.
Nested groups are emitted as pass-through folder records and type-1 section
dividers. Unreachable parent structures and blend modes without a key are
rejected explicitly. External PSD-reader verification remains outstanding.

The same file exports Paint.NET 4 documents. It writes the `PDN3` header with
the versioned XML metadata, a minimal NRBF stream (`SerializedStreamHeader`,
`BinaryLibrary`, a layer `ArrayList` and a `Layer` class per layer with
`properties` holding name, visibility, opacity, blend mode and offset), then
one uncompressed `MemoryBlock` per layer in 1 MiB big-endian chunks. Blend
modes map to Paint.NET's numeric encoding; layer offsets are baked into a
full-document BGRA surface so the file opens in place. Groups and blend modes
outside the Paint.NET 4 set are rejected rather than flattened by default.
`encodeRasterizedGroups` (exposed through `convert --rasterize-groups` and the
browser PDN export option) instead writes only top-level layers and composites
each group's visible children, with the group's own offset, into one bitmap
layer. Group opacity and blend mode therefore live in that merged layer, and
child layers are no longer separately editable in Paint.NET.

## Front ends

- `src/main.zig` is the scriptable CLI: `info`, `export`, `convert`,
  `import-layers`, `demo`,
  `effects` and a line-oriented `script` language, each editing command run as
  a history transaction.
- `src/frontend.zig` turns a JSON `Command` into an `Operation` on a `Session`
  (editor plus clipboard), which keeps the browser and tests on the same code
  paths as the CLI. A `.layer` command updates the layer at `index` (or the
  active layer when `index` is omitted); `select` defaults to `true` and
  makes that layer active, while `select: false` edits name, visibility,
  lock, parent, blend mode, opacity or clipping without changing the active
  layer. `Session.importLayers(bytes)` decodes through the shared
  format registry, appends copied layer metadata and sparse pixel tiles bounded
  by target-sized layer surfaces inside one editor transaction. If a negative
  accumulated layer/group offset would clip pixels that should appear on the
  target canvas, it shifts the copied source window and compensates the local
  layer offset and editable text anchor. It remaps group IDs and commits only
  after every layer succeeds. The target canvas, selection and profile remain
  authoritative.
- `src/web.zig` exports a small C ABI (`pz_alloc`, `pz_apply`, `pz_open`,
  `pz_import_layers`,
  `pz_open_preview_snapshot`, `pz_preview`, `pz_preview_stroke_patch`,
  `pz_preview_stroke_append`, `pz_state`, `pz_render`, `pz_mask`,
  `pz_histogram`, `pz_encode`, ...) built for `wasm32-freestanding`;
  `web/app.js` drives it from a Canvas UI. Live previews (strokes, effect
  dialogs) run in `web/preview-worker.js`, a Web Worker with its own Wasm
  instance: the main thread encodes the current project, transfers it to the
  worker, which reopens it with `pz_open_preview_snapshot` and applies the
  preview command there. The main thread allows one request in flight and
  retains only the newest pending preview. During an active gesture it paints
  each completed frame before dispatching the pending frame, so continuous
  input does not starve the preview. Effects show only the latest requested
  result; ending a gesture or changing documents invalidates old responses.
  Line previews and one-shot stroke previews use `pz_preview_stroke_patch` and
  return a little-endian canvas rectangle followed by tightly packed RGBA
  pixels, compositing only that rectangle instead of the full document. Brush,
  pencil and erase gestures instead use `pz_preview_stroke_append`, which keeps
  a cloned draft document and per-tile maximum coverage inside the worker and
  rasterizes only the newly sampled segments, returning a delta patch for that
  frame. The worker paints each rectangle and restores the previous preview
  rectangle from the committed `ImageData` when the brush moves or produces an
  empty patch. Any applied edit, selection change, document switch or import
  discards the draft. Other preview operations retain the full-canvas
  `pz_preview` response because their changed area is not cheaply known in
  advance. A clean pan has no preview to restore, so ending it avoids an
  unnecessary write of the committed canvas pixels.
  The selection marching-ants
  boundary is built as a cached `Path2D` when document state refreshes, scanning
  only the selection bounds and checking neighboring pixels, so pointer-driven
  overlay redraws do not rescan the selection mask. Idle
  pointer hover redraws are coalesced with `requestAnimationFrame`, keeping
  bursts of pointer events to at most one full overlay redraw per frame.
  Brush and lasso gestures append new samples to a gesture-local `Path2D`
  rather than replaying previous samples in JavaScript on each redraw. A
  one-point brush gesture also paints a circular dab matching the visible
  brush width so pointer-down feedback
  appears before the first move event. The
  lasso draws a closed copy so that subsequent samples extend its open path.
  Line, rectangle and ellipse gestures draw a dashed live outline from the
  same geometry that `gestureCommand()` will commit. Gradient gestures draw
  their live endpoints and keep completed handles editable. Pixel moves show
  the translated or transformed outline, while perspective and grid-warp
  gestures redraw their live corners or mesh points. Escape invalidates the
  preview, restores any previous gradient handles and the committed image,
  and leaves history unchanged; pointer release uses the same operation as the
  final overlay geometry. Switching to a different tool or running a command
  while a gesture is in progress also cancels the gesture without committing
  it, so releasing the pointer later cannot apply a stale operation.
  On release, the selection core sorts edge crossings per intersecting row and
  fills even-odd spans in tile-sized segments, using the same pixel-center rule.
  Canvas rulers are redrawn only when document dimensions or zoom changes;
  ordinary edits skip their unchanged layout and tick rendering.
  Each refresh composites once and clears both histogram caches.
  `pz_render_refresh()` and `pz_render_refresh_mode(nonzero)` populate the
  full cache for `pz_histogram()`. `pz_render_refresh_rgb()` populates only
  the RGB cache for `pz_histogram_rgb()` (zero-filled luminance bins).
  `pz_render_refresh_mode(0)` returns just the composite. Either histogram
  reader computes missing bins on demand without evicting the other result.
  Edits, document switches and disposal invalidate both caches.
  Copy and layer selection, rename, or lock updates reuse the
  committed canvas and selection outline while refreshing editor state.
  `pz_mask` exports only the
  selection surface's allocated tiles, and
  the browser skips it entirely when the document has no selection.
  `pz_render` exports the composite to RGBA by visiting only allocated
  Surface tiles over a pre-zeroed buffer, so sparse large canvases cost their
  real pixels rather than the full canvas.
  Browser tools can be added with `window.paintZ.registerTool` before or after
  Wasm initialization. Extensions provide a unique ID, label, `select()`
  callback, optional icon/shortcut/status/cursor, and optional DOM `options`
  (a node or node factory). The shared settings row mounts those options only
  for the selected extension and hides built-in tool controls. An optional
  `dispose()` callback runs when mounted options are cleared. `window.paintZ.on`
  subscribes to `tool-change`, `refresh`, `document-change`, and `blur`, and
  returns an unsubscribe function. Errors thrown by extension callbacks
  (`select`, `options`, `dispose`, and event listeners) are caught and shown
  in the status area; exceptions from custom-element lifecycle callbacks such as
  `disconnectedCallback` are reported by the browser itself, but cleanup still
  completes and is not skipped. This API runs in the page's JavaScript context
  and does not isolate extensions from the document or editor state.
  Tool buttons with a shortcut expose it through `aria-keyshortcuts` in the
  space-separated form (the tonal tool advertises `O U`), including extension
  tools whose `shortcut` actually resolves to that extension. Extension
  `shortcut` values must be a single unmodified key character and are rejected
  with `TypeError` when they are reserved editor keys, modifier combinations,
  or whitespace-separated lists. Extension shortcuts select the extension from
  the keyboard while registered; keys already claimed by a built-in tool or
  alias are not advertised or rebound, all bindings are dropped on
  unregistration, and the lookup is rebuilt whenever an extension is registered
  or removed while keeping the first tool for a given key.

## Error handling and testing

Fallible functions return error unions and use `errdefer` for partial
ownership. Zig tests cover the sparse-tile copy-on-write behaviour, blend
reference values, layer operations, transaction rollback/branch invalidation,
tool geometry, selections, text, effects, transforms, codec round trips,
corrupt project data, and `checkAllAllocationFailures` for the history and
project codecs. `tests/wasm.mjs` checks the WebAssembly ABI and
`tests/browser.mjs` drives the UI end to end with Playwright.
`tests/pdn-host.mjs` builds and exercises the experimental .NET sidecar and
sample plug-in ABI. `tests/pdn-real.mjs` (skipped without `PAINTNET_DIR` and a
.NET 11 SDK) runs real Paint.NET classic effects, both a plain `Flip.dll` and a
property-based `GaussianBlurPlus.dll`, and compares exact and blended pixels.
`tests/benchmark.mjs` measures composite and project-encode latency (median and
p95) on a 512x512 document, a four-layer 2048x2048 sparse render and combined
render/histogram refresh, full and region stroke previews, full-frame brightness
preview, an 8px stroke plus undo, and 1000 document-tab round trips. It also asserts that the
full 2048x2048 composite is byte-identical after undo and tab switching. The
contiguous wand and bucket fill benchmarks use one isolated Wasm instance per
operation, warm the operation at the measured canvas size, and replace the
document between samples to clear fill history without measuring cold-start
compilation or allocating a new Wasm instance for every sample. They report
median and minimum for three samples at 2048x2048 and 4096x4096; large-canvas
timings remain directional and are not CI thresholds. The
stroke preview benchmark also replays a 400-point path as 30 cumulative
animation-frame updates, once by re-rendering each full prefix and once through
the incremental append path; a local Windows run measured 163.07ms for the
replay and 10.84ms incremental (about 15x), and a second run measured 205.42ms
versus 11.27ms, while a single full 400-point patch stayed around 12ms. Preview
work runs in a Worker while the pointer
path is drawn immediately on the overlay, so these numbers are tracked without
a CI timing threshold.
CI verify job runs it on the Windows runner; latest medians there were 4.1ms
(512x512 composite), 3.0ms (project encode), 10.2ms (2048x2048 four-layer
render, down from 139ms before sparse compositing), 1.4ms (stroke + undo) and
0.04ms (1000 tab round trips). A local Windows benchmark after adding an opaque
normal-layer compositor fast path measured 1.3ms (512x512 composite), 7.2ms
(2048x2048 four-layer render), 8.7ms (2048x2048 render/histogram refresh) and
0.5ms (stroke + undo); the prior local medians were 3.3ms, 9.7ms and 0.5ms,
respectively. A further local pass made the Surface-to-RGBA export walk only
allocated tiles (pre-zeroing the buffer) instead of reading every canvas pixel:
2048x2048 four-layer sparse render fell from 14.8ms to 4.7ms, 2048x2048
render/histogram refresh from 12.1ms to 6.5ms and 512x512 composite from 2.2ms
to 1.6ms. A hard-brush stroke fast path uses squared-distance bounds to avoid
square roots for full and zero coverage samples while retaining the same
antialiased edge formula; local 400-point 12px stroke median improved from
5.5ms to 4.5ms. PNG export now flattens the sparse surface once into a
contiguous RGBA buffer and computes residuals only for the chosen row filter;
the new 512x512 PNG encode benchmark measured about 23ms locally, down from
about 26ms, though raw deflate alone accounts for only ~4.6ms. These figures
are environment-specific and are tracked as directional comparisons rather
than CI thresholds.

The histogram now walks each allocated source tile and reads the matching
selection tile's coverage directly (skipping tiles outside the selection,
and the 255-coverage multiply) instead of resolving every pixel through
`Selection.coverage`; luminance still uses the original floating point
formula so bin output is unchanged. On the same local run, the 512x512
histogram with a rectangular selection fell from 3.0ms to 1.5ms, the
512x512 render/histogram refresh from 3.9ms to 3.0ms and the 2048x2048
four-layer refresh from 8.4ms to 6.5ms.

PNG row filter selection now scores all five filters (none, sub, up, average,
Paeth) in a single pass over the row with a residual-magnitude lookup table,
instead of five separate passes; the lowest-scoring filter still wins with the
same tie-breaking order, so encoded bytes are unchanged (verified against the
previous encoder by hashing its output for several surfaces). A regression test
compares the chosen filter against the per-filter reference scan on random
rows. The 512x512 PNG encode benchmark fell from about 22ms to 13.6ms locally.

PNG row residual generation now writes directly into a precisely sized scanline
buffer and specializes the chosen filter once per row, avoiding the growable
writer and per-byte filter switch. A regression test compares residual bytes
against the reference formula for every filter. The local 512x512 PNG encode
median moved from 13.6ms to 12.1ms (p95 13.1ms); this directional result is
environment-specific and not a CI threshold.

The effects-preview worker now builds histograms by indexing RGBA bytes directly
instead of allocating a four-byte `subarray` view for every pixel. A randomized
reference-equivalence test protects all bins and alpha weights. On a local
2048x2048 opaque RGBA benchmark, the same-process median fell from 146.1ms to
34.9ms; timings are directional and not a CI threshold.

Histogram accumulation no longer skips zero-alpha pixels before updating bins:
adding zero leaves the exact bins unchanged and avoids a per-pixel branch. The
regression covers transparent-heavy input and more than 2^32 accumulated alpha
weight, preserving precise ordinary-number counters. Two alternating local
2048x2048 runs measured roughly 11% lower opaque time, 8% lower random RGBA
time, and 12% lower mostly translucent RGBA time; these results are directional
and not a CI threshold.

Effects-preview histograms now omit luminance accumulation because that panel
displays RGB only; the default histogram API still computes all four channels.
Reference tests cover both modes, including unaligned data and alpha weights over
2^32. Six alternating local 2048x2048 rounds measured the RGB-only path at
19.9ms versus 40.8ms for opaque pixels, 26.0ms versus 93.6ms for random RGBA,
and 28.1ms versus 87.5ms for translucent RGBA. These timings are directional,
environment-specific, and not a CI threshold.

Selection combination now follows the sparse tile representation instead of
scanning every canvas pixel. Add, subtract, intersect and xor only visit tiles
that can change; replace swaps in a copy-on-write mask. A regression compares
all five combine modes against the per-pixel reference across tile boundaries.
On a local 1024x1024 Wasm probe, adding a 1px rectangle fell from about 23ms to
0.04ms, while adding a larger rectangle moved from about 12ms to 6ms. The
selection benchmark remains directional because each command also commits a
history snapshot.

Project save/load moved from per-pixel accessors to tile-row copies and swapped
the byte-at-a-time CRC32 for a slice-by-8 implementation (equivalence tested
against `std.hash.Crc32` over many lengths). On a local 4096x4096 document with
a small painted rectangle, project encode fell from about 208ms to 63ms and
open from about 256ms to 61ms; at 2048x2048 encode fell from 50ms to 16ms and
open to 14ms. Session recovery re-encodes after edits, so this shortens the
debounced autosave too. These are directional local numbers, not CI thresholds.

RGBA export now copies each tile row into the packed output with one `@memcpy`
over the tile's pixel bytes instead of assigning the four color fields per
pixel; `Color` is already a packed four-byte struct and destination rows are
contiguous. The export test still compares every pixel of sparse, partial-edge
and irregular surfaces against `Surface.get`. On a warm 2048x2048 opaque
four-layer document, `pz_render_refresh` fell from about 614ms to about 114ms
locally (composite about 87ms, histogram about 17ms); the first refresh of a
process additionally pays Wasm memory growth and is not part of that figure.
Timings are directional and not a CI threshold.

Compositing now resolves each destination tile's pixel slice once per tile run
in a row (through `Surface.writableTile`, which also owns the copy-on-write
logic used by `setChanged`) and reads source pixels straight from the source
tile, instead of paying bounds checks and tile lookup for every pixel. Blend,
clipping and offset handling are unchanged. On a local 512x512 fully opaque
four-layer document, `pz_render` fell from about 5.5-6.4ms to about 4.5-4.8ms
and `pz_render_refresh` from about 7.3-8.3ms to about 6.2-6.4ms; the
2048x2048 numbers on this machine vary several-fold between runs and are not
used as evidence. Timings are directional and not a CI threshold.

The same compositor now copies runs of fully opaque source pixels on an
opaque normal layer straight into the destination tile, segmenting each run at
destination tile edges and clipping it to the canvas, instead of reading and
blending the backdrop pixel by pixel; partial runs still take the general
path. Because this machine's timings drift several-fold between runs, the
result was measured with alternating baseline/candidate builds: four rounds of
the 512x512 composite benchmark gave 1.05-1.44ms for the baseline and
0.39-0.47ms after the change (about 2.6x), while the 2048x2048 sparse render
ranges overlapped and are not claimed. A regression composites a long opaque
run over a patterned backdrop at three offsets crossing tile edges and both
canvas borders and compares every pixel with `blend.composite`.

Ellipse shape rasterization now squares normalized coordinates with direct
multiplication. The vertical square is computed once per canvas row and reused
for every pixel in that row; the coverage formula and its reference-equivalence
test are unchanged. Alternating baseline/candidate WebAssembly builds for the
512x512 ellipse-outline benchmark gave 7.43-8.43ms versus 2.19-2.33ms across
four rounds on a local Windows run. This directional comparison is environment
specific and is not a CI threshold.

A filled rectangle with integer bounds now skips the geometric loop entirely:
every pixel is at least half a pixel inside the edges, so coverage is exactly
full and the float distance, clamp and rounding only produced 255. `shape`
dispatches to `solidRect`, which walks tile row segments and composites (or
erases) with the brush's constant opacity. Masks and selections still take the
general path, and the geometric loop moved into its own function so the fast
path did not perturb ellipse code generation. The per-pixel reference model
test covers filled, erased, masked and out-of-canvas rectangles. Alternating
baseline/candidate WebAssembly builds on a local Windows run measured the
448x448 filled rectangle at a 3.6-3.8ms median versus 1.4-1.6ms across nine
rounds, and the 768x768 selection rectangle (which reuses the same path) at
9.8-10.1ms versus 4.0-4.2ms; ellipse fill and outline medians stayed equal
within noise (2.98 vs 2.97ms and 2.22 vs 2.23ms over thirty rounds). The
`tests/benchmark.mjs` filled-rectangle case reports 1.46ms locally. These are
directional numbers, not CI thresholds.

Contiguous bucket fill first checks whether the entire Surface has the seed
color when tolerance is zero and no selection or mask limits the operation. A
uniform match can then apply one brush result to the tiled surface directly,
avoiding the visited bitmap and span traversal. Other canvases retain the
general connected-component path. An alternating local Wasm comparison on a
fully connected uniform canvas measured 2048x2048 fill at 71.3ms baseline and
5.6ms with the fast path, and 4096x4096 at 515.7ms and 40.5ms. A cross-tile
reference test compares normal, erasing and zero-opacity brushes pixel by
pixel; timings are directional and not CI thresholds.

The contiguous wand extends that whole-surface shortcut to nonzero tolerance
through `tools.withinTolerance`, which visits every valid pixel and compares
each channel with the seed color, treating unallocated tiles as transparent
like `get`. `tools.withinToleranceCorners` first checks the four corners with
the same predicate, so canvases whose differences sit at the corners are
rejected before the full scan; the wand then fills the mask with white. A
canvas with an interior pixel outside the tolerance still pays the full scan
before falling back to the connected-component path: in all three alternating
local Wasm runs described below, that interior-difference diagnostic showed no
speedup (candidate won 2, 2, and 0 of 8 rounds). The wand fast path therefore
filters common uniform or sparse canvases without changing the general path.
Bucket fill keeps its
connected-component path for nonzero tolerance, because a separate
whole-surface scan followed by per-pixel compositing regressed on a
non-uniform canvas whose pixels all remained within tolerance.

Alternating 2048x2048 ReleaseFast Wasm runs at tolerance 1
(`node tests/benchmark.mjs --contiguous-fill-ab`, baseline source commit
f6e752d06e0f5cfae9a003ab7228d38366671dd8 with pinned Wasm SHA-256
8060402805f81301ba311e230189729526b57dce91c1251df79c369f8b46fd2c; the
script checks that the pinned source commit is an ancestor of the current
HEAD and that the supplied baseline Wasm matches that SHA-256) measured the uniform wand at
16.6608ms baseline versus 10.4710ms candidate in one run and 17.1834ms versus
10.5524ms in a second run, winning 8 of 8 rounds in both with byte-identical
masks; the benchmark also clears through the resulting selection and asserts
byte-identical rendered output for every scenario. The corner-difference diagnostic measured 17.9238ms versus 17.1084ms
(5 of 8 wins) and 17.2415ms versus 15.9379ms (8 of 8 wins), while the
interior-difference diagnostic measured 26.1072ms versus 29.8324ms and
23.7375ms versus 33.6128ms (2 of 8 wins each); a third run measured
22.6625ms versus 27.2319ms (0 of 8 wins). In that third run, the corner
diagnostic measured 17.9048ms versus 15.2994ms (6 of 8 wins), and the uniform
wand measured 14.0976ms versus 10.2418ms (8 of 8 wins). Both non-uniform
scenarios are diagnostics, not speedup claims, and the benchmark fails only
when the uniform-wand scenario wins fewer than 7 of 8 rounds. Earlier
alternating runs of the same uniform wand scenario measured 14.2184/10.5194ms
and 14.8089/10.6173ms, also 8 of 8 wins. Timings are directional and not CI
thresholds.

Span traversal compares every candidate pixel against the seed color through
one tolerance predicate shared by the wand (`src/selection.zig`) and bucket fill
(`src/tools.zig`). At tolerance zero that predicate is plain RGBA equality, so
it now returns `Color.eql` directly instead of evaluating four signed channel
differences; nonzero tolerance keeps the inclusive per-channel rule. Unit tests
in both modules compare the predicate with an independent maximum channel
difference for every tolerance from 0 to 255. Alternating local Wasm runs on
4096x4096 gave a wand with one interior color difference medians of 115.8 and
174.2ms for the baseline versus 75.4 and 91.8ms for the candidate; minimums were
96.1 and 105.1ms versus 68.5 and 70.0ms. Uniform wand and bucket fill stayed
within noise. These are directional, not CI thresholds.
