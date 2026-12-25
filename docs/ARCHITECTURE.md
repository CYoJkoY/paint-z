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
edge-recalled management panels: left layers, right history, top tools, bottom
document, plus the color panel via `C`. Panels stay open while hovered, dismiss
after a 220 ms delay once left, and can be pinned with `F10`; `M` switches to
the full studio layout. Native interface icons share one local SVG sprite
(`src/native/icons.svg`). Each icon uses a 24 × 24 grid and explicit absolute
`M`, `L`, `C` and `Z` commands with integer coordinates. `src/native/icons.zig`
compiles the paths to segments for the Windows and X11 drawing backends. The
HUD does not yet expose tool-specific
hardness/opacity, selection or gradient controls, and the native panels are
basic views rather than the complete management UI. X11 labels use an optional
fontset with an English fallback; Windows uses UTF-16 GDI text. High-DPI
awareness, tablet-button mapping and assistive-technology focus trees remain
unimplemented. These are known UI limitations, not supported features. New UI
tools should call core APIs rather than reimplement editing behavior in a
platform adapter.

## Build targets

`build.zig` defines these targets:

- `paint-z`: the native command-line application.
- `paintz`: the shared library and exported C ABI, built as a DLL on Windows
  and a shared object on Linux.
- `paint-z-gui`: the native workspace, using Win32 on Windows and X11 on Linux.
- `translations`: validate the native UI CSV and install one language pack per locale.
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
codec stores frame and reversible-merge metadata in `PZDOC007`. `History` (`src/history.zig`) stores
transactional tile patches and preserves alternate redo branches. Tools,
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

## Native UI boundaries

`src/native/main.zig` contains platform-independent application state and
editing actions. `src/native/windows.zig` adapts those actions to Win32 window,
input and drawing facilities. `src/native/linux.zig` provides the corresponding
X11 adapter. `src/native/win32.h` contains the minimal platform declarations
needed by the Zig implementation.

The native application currently exposes a hard-edged pixel pencil with its own
diameter and a brush with round, soft and flat tips plus direct, spline and
stabilized input, alongside eraser, line, rectangle, ellipse and fill tools.
Freehand previews composite the damaged image region before the stroke commits.
The Windows adapter paints the first mark during the mouse-down event and
reuses its DIB backbuffer between paints, reallocating it when the client size
changes. Shared interaction state and document mutations belong in Zig modules
that can be tested without a window system.

The animation dock and active-layer card use frame metadata and an on-demand
layer thumbnail from the C ABI. Playback selects existing frames without
creating undo entries. Onion skinning composites tinted neighboring frames only
for the canvas preview. GIF uses the shared Zig format dispatcher; the GUI's
optional MP4 adapter (`src/native/motion.zig`) streams rendered frames to FFmpeg
with their document timings and replaces the output file only after a successful
encode. The shared library and core do not require FFmpeg.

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

## Verification and releases

Run `zig fmt --check build.zig build.zig.zon src`, `zig build`,
`zig build test` and `zig build smoke`. The CI workflow verifies Windows and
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
