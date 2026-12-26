# Architecture

## Current direction

paint-z is implemented around a Zig raster-editing core. The supported
applications are the `paint-z` command-line program and the native
`paint-z-gui` application for Windows and Linux. `paintz` is a shared library
with a versioned C ABI for use by other languages and native applications.
HTML, JavaScript, CSS, WebAssembly, Electron, browser loading and web servers
are not part of the current build or runtime.

The native UI is intentionally a focused subset of the former browser editor.
It uses platform window and drawing APIs directly, while document editing,
history, tools, codecs and compositing remain in the shared Zig core. Its
default workspace is canvas-first, with a middle-button radial selector
(default trigger; `Q` cycles middle, back and forward mouse buttons, `F8`
opens a keyboard-driven wheel), compact tool/size/zoom/color HUD and
toolbar-recalled management panels for layers, history, tools, document and
colors, plus the color panel via `C`. Hovering a toolbar module previews its
panel; leaving both dismisses it after 220 ms. Clicking the module keeps it
open. There are no edge hit targets or invisible edge click handlers;
explicitly opened or pinned panels share non-overlapping columns when space
permits, with the timeline below and the focused panel prioritized in compact
windows. `F10` pins and `M` switches the workspace mode. The layer inspector
caches a page of up to four 64-pixel thumbnails in stack order. Rows map to
document indices, excluding other frames and collapsed children. Paging does
not change the active layer; the dock keeps its preview in a separate slot
when off-page. Selection does not add history. A stroke refreshes just the
active row. Native interface icons share one local SVG sprite
(`src/native/icons.svg`). Each icon uses a 24 × 24 grid and explicit absolute
`M`, `L`, `C` and `Z` commands with integer coordinates. `src/native/icons.zig`
compiles the paths to segments for the Windows and X11 drawing backends. The
wheel adjusts freehand diameter over the workspace, using the same clamped
value as the zoom-scaled preview. Ctrl+wheel zooms around the pointer within
0.125–8×, with a separate high-resolution scroll remainder. Favorite swatches
are always below the color controls in a six-column grid with at most five
visible rows; scrolling this grid takes priority over canvas input. The history
list similarly consumes its own scroll. Only Ctrl+middle drag pans; arrows remain
available for keyboard navigation. The wand (`W`) selects connected pixels
(tolerance 24); `Ctrl+D` clears the mask. The UI uses `pz_selection_mask` for
display only: selected interiors retain their color, edges alternate black and
white, and a violet overlay marks excluded pixels. The eyedropper (`I`) reads committed RGBA. Both tools default to
the active layer; Ctrl samples the composite. Neither samples onion skin,
checkerboard or selection feedback. The tool panel exposes opacity, hardness,
wand tolerance, spacing and strength, with per-tool keyboard bindings and a
configurable tablet barrel-button action. Windows pointer-pen events provide
pressure, barrel and eraser input. X11 uses optional XInput2 master events,
matching source devices by absolute pressure axis, side buttons and eraser
name. It refreshes devices on hierarchy changes and selects core mouse events
only as a fallback. Windows follows per-window DPI. X11 uses optional XRender
to scale the backing pixmap to the startup Xft.dpi setting and maps pointer
positions back to logical units. X11 labels use an optional fontset with an English fallback;
Windows uses UTF-16 GDI text. Keyboard navigation and the Windows MSAA provider
share focus targets identified by action and owning panel. The provider exposes
names, roles, state and screen bounds, not input values. X11 supports keyboard
navigation but not AT-SPI. New UI tools should call core APIs rather than
reimplement editing behavior in a platform adapter.

## Build targets

`build.zig` defines these targets:

- `paint-z`: the native command-line application.
- `paintz`: the shared library and exported C ABI, built as a DLL on Windows
  and a shared object on Linux.
- `paint-z-gui`: the native workspace, using Win32 on Windows and X11 on Linux.
- `translations`: validate the native UI CSV and install one language pack per locale.
- `plugin-example`: build and install the reference Zig effect plugin.
- `plugin-smoke`: load the reference plugin and test pixel output, undo and rejection of a library without the plugin entry point.
- `extension-smoke`: exercise all ten Zig extension slots through the ABI and native workspace, including command undo, image round trips and preservation of an existing export on failure.
- `test`: Zig unit and integration tests.
- `smoke`: C ABI and native integration smoke checks.

The supported release matrix is Windows and Linux on x86_64 and AArch64. The
native Linux UI currently requires X11 and a 24-bit default visual. macOS is
not a supported target. The C header is `include/paint-z.h`; its ABI version
must be incremented when an incompatible public contract change is required.

## Core ownership and ABI

`Surface` (`src/surface.zig`) stores sparse 32x32 tiles with reference-counted
copy-on-write snapshots. `Document` (`src/document.zig`) owns frames, layers,
profiles, selection and editable text data. Each layer belongs to one frame;
group relationships stay within that frame. Frame duplication shares pixel
tiles until edited. A reversible merge wraps adjacent sibling layers without
replacing their pixels, names or settings. A default merge composites its
children in place so their blend modes still see the layers below them. Splitting
restores the children to the layer stack and removes the wrapper. The project
codec stores frame and reversible-merge metadata in `PZDOC007` and embedded SVG
source in `PZDOC008` when applicable. `History` (`src/history.zig`) stores
transactional tile patches and preserves alternate redo branches. Its 64-edit
budget excludes the root: oldest abandoned leaves are removed first, then
the root is promoted along a linear path if needed. Stable IDs survive pruning.
History is not serialized and is reset when a document is opened. The native
`history_view.zig` owns bounded operation metadata and at most six 24-pixel
visible previews, loading them on demand through the existing history ABI.
Clicking a named step seeks its stable ID, including an alternate branch. Tools,
effects, transforms and codecs operate on the same core types regardless of
whether the caller is the CLI, native UI or C ABI.

`src/c_api.zig` owns the exported `pz_*` functions. Callers create an isolated
context with `pz_create` and release it with `pz_destroy`; independent contexts
do not share document or history state. Strings crossing the boundary are
UTF-8. Render, state, histogram, history thumbnail and encoded results have
explicit result ownership and are released with `pz_result_clear`. Callers
must not retain pointers beyond their documented result lifetime. The C test
in `tests/c_api.c` exercises context isolation, live stroke preview, history,
codec output and error handling.

The C ABI is the interoperability boundary, not a second implementation of
document behavior. New exported functions should remain small adapters over
existing core operations, validate pointer/length pairs before access, and
report failures through the documented return values and `pz_error`.

## Native effect plugins

The native effect ABI (`src/plugin_abi.zig`) is separate from the public `pz_*`
C ABI and from the managed Paint.NET bridge. The Zig CLI runs an explicitly
selected native library with `paint-z plugin-effect <input> <output> <plugin>`.
`zig build plugin-example` installs `paintz-invert.dll` under `zig-out/bin/`
or `libpaintz-invert.so` under `zig-out/lib/`. Use a library built for the
host OS and architecture. The CLI does not discover or load effects automatically.

- Export `paintz_effect_query` with the C calling convention. The caller
  supplies its ABI version, output structure size in bytes and a pointer to
  a host-owned `Effect`. The entry point must check version and size before
  writing. ABI v1 requires an exact version/size match, a non-null `render`
  callback and return value `1` (any other value rejects the request).
- `render` receives width, height, independent source and destination byte
  pointers, and their shared length (`width * height * 4`). Pixels are
  contiguous row-major, straight-alpha RGBA8 in the document's working color
  space. Destination starts as a copy of source. The host owns both buffers;
  the plugin may only write within destination and must not free or retain
  either buffer or the descriptor pointer. Calls are synchronous. The library
  is unloaded after the operation; threads and callbacks must not outlive it.
- The host applies only to an editable active raster layer, blends the result
  through the document selection (including feathering and layer offsets),
  and commits one undoable edit only after a successful render (`1`). Returns
  of other values do not change the document or write the CLI output. An empty
  selection skips execution. ABI v1 requires whole-layer buffers, not tiles.
- This is in-process native code, not a sandbox. The library can execute code
  as soon as it loads, before ABI negotiation; it can crash the host or access
  anything the host can access. Use only trusted libraries. The contract
  handles reported failure, not invalid pointers, crashes or arbitrary writes.

`src/plugin_abi.zig` defines the versioned `Extension` descriptor and fixed
category payloads for brush sampling, RGB theme palettes, constrained layout
insets, radial-menu entries, encoder messages, typography, control styles and
stroke input, numeric commands and image codecs. `src/plugin_host.zig`
validates category/version/size and copies bounded responses into host-owned
values. `src/native/extensions.zig` binds explicit local library paths to
workspace extension slots. It copies theme, font and wheel data at startup,
keeping brush, layout, control, command, image and stroke filter instances live for
later callbacks. The optional filter adjusts ordinary brush input before
path smoothing; failure passes the original point through. Brush
responses modulate the pressure of smoothed stroke samples, layout responses
set bounded canvas insets, and wheel IDs map to existing editor actions.
The video slot stores an absolute library path and SHA-256 digest instead of a
live instance. Each export starts a fresh `--encoder-worker` process that
checks the digest before loading the existing encoder ABI. The parent streams
frame delays and RGBA pixels to stdin and directs stdout to an atomic file.
It publishes only nonempty output after success, sync and a cancellation check.
Cancellation requests worker termination. This isolates faults, not permissions;
other extension slots may still load the same library in the editor.
The existing FFmpeg route handles MP4 when no encoder overrides it. The reference
library implements a grayscale Y4M encoder and needs no external encoder.
See [Native Zig plugins](PLUGINS.md) for payloads, ownership, lifecycle and
build and activation steps.

The native toolbar uses 27–29 px action buttons with a default 5 px radius.
The canvas starts at y=50 in immersive mode and y=132 in Studio; the normal
timeline and layer strip occupies 40 px. Two-line dialog actions and preview
cards keep room for their content. A primary press records the enabled
control's bounds. The next draw applies a tint and accent outline while the
pointer is inside. Release, cancellation or leaving the window clears the
press. Windows presents the press immediately; X11 repaints on input events.
No animation timer runs for button feedback. Control plugins receive bounded
geometry, state and colors, not widget pointers or text; invalid styles fall
back to the host rendering for that draw.

The `paint-z-plugin` topic is discovery, not trust. The CLI only lists results.
The GUI's `src/native/market.zig` owns the modal, confirmation state and startup
slot selection. `market_github.zig` runs one user-initiated `gh api` request at
a time off the UI thread. Results own their arena; the UI cannot change the
borrowed request or token until the worker finishes. `market_store.zig` keeps
the per-user registry separate from credentials. The Windows Credential Manager
or Linux Secret Service stores explicit marketplace tokens. Content-addressed files allow
an update to be staged without overwriting a loaded library. A locked revision
check precedes atomic registry replacement; a stale instance must restart.
Only explicitly approved versions are eligible for startup. Explicit paths
override marketplace slots. See [package and trust rules](PLUGINS.md#plugin-market).

### Paint.NET interoperability

Paint.NET plugin DLLs are normally .NET assemblies, not native libraries
exporting `paintz_effect_query`. Even if the CLR can read their IL, execution
depends on the correct runtime, Paint.NET API assemblies and any
Windows-specific components the plugin uses. A portable assembly container
does not make a Windows-dependent plugin portable.

Keep the existing opt-in Windows CLI bridge. `pdn-host/` runs separately from
the Zig process and reuses Paint.NET assemblies; it is not a security sandbox.
CI covers selected classic effects and a bitmap FileType sample against pinned
versions. No general compatibility is promised for `BitmapEffect`, GPU effects,
configuration dialogs or untested FileType features. See the
[managed compatibility decision](decisions/implemented/architecture/2026-12-13-plugin-compatibility-boundary.md).

## Native UI boundaries

`src/native/main.zig` contains platform-independent application state and
editing actions. `src/native/windows.zig` adapts those actions to Win32 window,
input and drawing facilities. `src/native/linux.zig` provides the corresponding
X11 adapter. `src/native/win32.h` contains the minimal platform declarations
needed by the Zig implementation.

The native application currently exposes a hard-edged pixel pencil with its own
diameter and a brush with analytic and sampled tips plus direct, spline and
stabilized input, alongside eraser, line, rectangle, ellipse and fill tools.
`src/native/brush_case.zig` separates pen artwork from coverage. The GUI sends
the chosen 64×64 alpha mask through `pz_stroke_begin_tip`, which copies all
4096 bytes into the stroke. `StrokeCoverage` carries the distance to the next
stamp across input batches, with spacing in percent of diameter (minimum one
pixel). Preview and commit use the same coverage, selection and undo path.
See [brush case presets](PLUGINS.md#brush-case-presets) for import limits.
Freehand previews composite the damaged image region before the stroke commits.
The Windows adapter paints the first mark during the mouse-down event and
reuses its DIB backbuffer between paints, reallocating it when the client size
changes. Shared interaction state and document mutations belong in Zig modules
that can be tested without a window system.

`auto_light` (`Ctrl+U`) estimates 2D relief from the active layer's alpha
multiplied by `(3 + HSL lightness) / 4`. It reads a copy-on-write snapshot
and computes a diagonal first moment over a square neighborhood. Sliding
column and row sums take O(width × height) time and O(width) scratch space.
The sign selects dodge or burn under an upper-left light. Selection coverage
in layer coordinates scales the adjustment, not the relief, so selection
edges do not cast shadows. An unchanged result creates no history entry.

The tonal brush (`U`) uses `PZ_DODGE` on left press and `PZ_BURN` on right
press. It uses peak coverage against the original pixels for the entire
stroke, not repeated blending per pointer event. Both tools move HSL lightness
toward white or black at a default strength of 100/255, preserving hue,
saturation and alpha. Neither uses the paint color as a tint.

The color editor keeps two RGBA values with independent HSV state. Switching
RGB/HSV changes the controls without converting the stored color. Both modes
edit the same alpha byte. A stroke captures its button and color at press time;
only the matching release commits it. Version 1 preferences keep the left
color in `color` and default missing secondary color and mode to white and RGB.

The animation dock and active-layer card use frame metadata and static previews,
regenerated on workspace refresh, page change or stroke commit, not on each
pointer movement. `pz_layer_thumbnail` keeps its 32-pixel limit while
`pz_layer_thumbnail_sized` accepts a longest edge of 1–256 pixels. Reduction
averages premultiplied channels over the source footprint and returns straight
RGBA8, skipping unallocated tiles. Playback selects existing frames without
creating undo entries. Onion skinning composites tinted neighboring frames only
for the canvas preview. GIF uses the shared Zig format dispatcher; the GUI's
optional MP4 adapter (`src/native/motion.zig`) streams rendered frames to FFmpeg
with their document timings and replaces the output file only after a successful
encode. The shared library and core do not require FFmpeg.

Sparse tile storage and damaged-region stroke previews avoid unnecessary work.
For canvases above four megapixels, the native UI requests a viewport region
and downsamples while zoomed out; pan, zoom and frame changes refresh that view.
Stroke updates rerender only the intersecting visible region. Layer thumbnails
are revision-keyed and stay cached while their source layer is unchanged.
Off-screen pixels remain in document data and still contribute to exports.
Document decoding and compositing are not generally lazy, and view refreshes
are synchronous; viewport rendering does not imply every large-document
operation is backgrounded.

The recovery store writes independent PZDOC snapshots atomically under the
application data directory. It never writes to a source or export path. A
previous snapshot is offered at startup; accepting it opens the recovered
document as unsaved work. An unclean-shutdown marker disables native plugin
loading on the next launch. A clean exit clears the recovery snapshot and
marker. Animation encoding may run in a background job, writes to a temporary
destination and publishes only a completed result; cancellation or failure
leaves the previous export intact.

The native UI looks up stable message keys through `src/native/localization.zig`.
A Zig tool runs on the build host, reads one CSV record at a time, and writes
independent locale files. Only the selected locale is read at startup;
English fallback strings are generated from the same source and built into
the GUI. The CLI, library and C ABI do not depend on language packs. See
[Editing translations](LOCALIZATION.md).

## Core modules

- `src/surface.zig`: sparse tiled RGBA surfaces and copy-on-write storage.
- `src/document.zig`: layers, groups, compositing, profiles and text records.
- `src/history.zig`: transactional edits and branching undo history.
- `src/tools.zig`, `src/selection.zig`, `src/transform.zig`: editing behavior.
- `src/effects.zig`: filters, adjustments and histograms.
- `src/codec.zig`, `src/formats.zig`: raster codecs and format dispatch.
- `src/project.zig`, `src/openraster.zig`, `src/pdn_format.zig`,
  `src/psd_format.zig`: project and layered-file support.
- `src/frontend.zig`: JSON command interface used by the CLI.
- `src/c_api.zig`: stable native interoperability boundary.
- `src/native/`: Windows and Linux native application adapters.

The blend formulas follow the MIT-licensed Paint.NET 3.36 math documented in
the [paint.c NOTICE](https://github.com/vancevoj/paint.c/blob/d35776d9da210e5e55baf9b9a9c7800d99f10acc/NOTICE).

## Workspace Preferences

`workspace.json` stores local workspace preferences, not credentials. A `.pzset`
export encrypts that versioned payload with XChaCha20-Poly1305 and a key derived
from the user's passphrase with Argon2id. Random salt and nonce separate backups.
Import authenticates and validates before applying any preferences. This is not
obfuscation or protection from code running in the process. Installed plugins,
documents and GitHub credentials are outside the backup; `.hex` swatch files
are deliberately plain text for interchange.

## Project saves and image clipboard

The GUI separates the imported `source_path` from the native `save_path`.
`Ctrl+S` writes the entire document as PZDOC; Save As (`Ctrl+Shift+S`) may
encode the whole document or only the active layer. The format field opens a
three-column menu of all supported formats, above or below the field according
to available space; Esc or an outside click dismisses the menu. Only a successful whole
PZDOC save changes the project destination and clears dirty state. Explicitly
setting a default format persists it in version-1 workspace preferences; older
preferences fall back to PNG. Source images and the current project are
protected against destructive image or single-layer exports.

Encoded output is written to a same-directory atomic file, synced before
publication. Unconfirmed exports use an exclusive link rather than replacement,
preventing a destination created after the existence check from being overwritten.
Confirmed replacement and normal project updates use atomic replacement. This
protects the old file from partial writes, not from every filesystem or power-loss
failure. Encoding finishes before the target is updated.

`pz_copy_png` snapshots the active sampling surface, cropped and alpha-masked
by the selection if present. `pz_paste_image` decodes PNG or BMP and commits
an undoable edit to the active editable layer, respecting offsets and selection.
`pz_encode_layer` uses an independent document to preserve active-layer canvas
placement without modifying other layers. Returned encoded bytes follow the
existing borrowed `pz_result` lifetime.

Windows publishes PNG and CF_DIB, and accepts PNG, CF_DIBV5 and CF_DIB. Linux
owns an X11 image/png snapshot, advertises TARGETS and uses INCR for large
transfers. Pending paste results are discarded after document or layer changes.
Clipboard decoding is capped at 256 MiB. Text-entry controls retain their own
paste handling; image exchange only runs when the canvas is idle.

## SVG fidelity boundary

The document SVG parser is separate from the UI icon compiler. SVG stores an
immutable shared source alongside a locked raster preview; project save and undo
retain the source. The Fill tool on the SVG base replaces a supported shape's
effective fill value without serializing the rest of the XML. Painting stays in layers
above the base. Export preserves the XML and appends a transparent PNG overlay
when needed; reopening separates that overlay from the source. Unsupported
changes to the base or overlay blending fail instead of flattening the SVG.

The preview covers common shapes, paths, transforms and embedded PNGs, with
hexadecimal alpha colors, common named colors, RGB/HSL forms, inherited
currentColor and fill/stroke opacity. Group opacity is applied after composing
its children, avoiding excess darkening where shapes overlap. Safe inline color
styles are supported without reserializing unrelated source markup. A local
definition pass resolves linear and centered radial gradient fills, including
object bounds, user-space coordinates, transforms and spread modes. Export
accepts an exact match to a historical flat preview but rejects changed raster
pixels in the vector base. It is
not a full SVG renderer: examples of incomplete or unrendered features include
text, gradient strokes, linked gradients, filters and reference-based shapes. Passive unsupported markup
may be preserved without preview support; active content, stylesheets and
external resources are not accepted. This is not an SVG sanitization service.

## Repository language policy

Use Zig for new core, host, plugin, UI and tooling code by default. The current
non-Zig inventory and what would be needed to retire exceptions are documented
in [Repository inventory](REPOSITORY-INVENTORY.md).

## Verification and releases

Run `zig fmt --check build.zig build.zig.zon src examples tests`, `zig build`,
`zig build test`, `zig build plugin-smoke` and `zig build smoke`. The CI workflow verifies Windows and
Linux builds and tests and checks that obsolete web and desktop artifacts are
absent. The release workflow builds native CLI, GUI and shared-library
packages for supported Windows and Linux architectures when a `v*` tag is
pushed. Each package includes the GUI language packs, public C header and
project documentation.

The Paint.NET compatibility hosts are separate .NET processes used by the
Windows integration tests. They do not load a web runtime and are not part of
the core library or native UI implementation.

## Historical records

Earlier architecture notes described the browser editor, WebAssembly ABI,
Electron shell, browser storage, and browser-specific benchmarks. Those
descriptions document the former implementation and are superseded for current
build and runtime behavior by this document and the root `README.md`. Durable
rationale for the earlier and current design transitions is retained in
`docs/decisions/implemented/`.
