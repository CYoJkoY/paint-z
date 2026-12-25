# Native Zig plugins

paint-z has two separate native plugin contracts. Effects use the original
`paintz_effect_query` ABI and are applied by `paint-z plugin-effect`. Extensions
use the version-1 `paintz_extension_query` ABI and cover brush sampling, theme
palettes, safe workspace insets, radial-menu data and video-encoder messages.
Both contracts are Zig implementations using the C calling convention and
`extern` data structures; neither is a managed Paint.NET plugin API.

Native libraries execute inside the application process. A plugin can access
everything the process can access, corrupt memory or crash paint-z. Only load
code you trust. GitHub topic search is discovery, not review or verification.

## Build and run the reference extension

The complete reference implementation is `examples/extensions_plugin.zig`.
Use the Zig version specified by `build.zig.zon`, then run:

```text
zig build extension-smoke
zig build extension-example
zig build
```

The smoke step verifies the dynamic ABI and exercises a brush stroke, theme,
layout, wheel selection and Y4M export through the workspace without opening a
window. `extension-example` installs `zig-out/bin/paintz-extensions.dll` on
Windows or `zig-out/lib/libpaintz-extensions.so` on Linux.

To try the example on Windows in PowerShell:

```powershell
$plugin = (Resolve-Path .\zig-out\bin\paintz-extensions.dll).Path
$env:PAINTZ_PLUGIN_BRUSH = $plugin
$env:PAINTZ_PLUGIN_THEME = $plugin
$env:PAINTZ_PLUGIN_LAYOUT = $plugin
$env:PAINTZ_PLUGIN_RADIAL_MENU = $plugin
$env:PAINTZ_PLUGIN_VIDEO_ENCODER = $plugin
$env:PAINTZ_VIDEO_EXTENSION = 'y4m'
zig build gui
```

On Linux, set the same environment variables with `export`, pointing to the
installed `.so`. Each slot is optional; unset it to restore the built-in
behavior. The example changes the accent color and canvas margins, reduces
pressure for the Soft brush, and provides a one-item wheel in immersive mode.
To test the encoder, use **Save As** with a path ending in `.y4m` and open the
result with a Y4M-capable player. Give all animation frames the same duration
for this example; it rejects variable timing. The example encodes grayscale
video and does not require FFmpeg to export.

For an independent plugin repository, copy `src/plugin_abi.zig` and
`examples/extensions_plugin.zig` as `plugin_abi.zig` and `plugin.zig`. Keep the
query function and only the callbacks you implement; return `0` for other
kinds. In that directory, build with:

```text
zig build-lib -dynamic --dep plugin_abi -Mroot=plugin.zig -Mplugin_abi=plugin_abi.zig
```

Point the matching slot at the resulting library and relaunch the editor.
Use the same OS and CPU architecture as the host. Keep a copy of the ABI source
for the release you target; do not change its struct layouts or call signatures.

## Extension ABI v1

Import the project's `src/plugin_abi.zig` as module `plugin_abi`. Export exactly
one `paintz_extension_query(host_version: u32, output_size: u32,
output: *Extension) callconv(.c) u32` function. The host initializes
`output.kind` with the requested category and passes the exact structure size.
Reject unknown versions/sizes; on success, fill `abi_version`, `struct_size`,
the same `kind`, a UTF-8 name (1–256 bytes, no NUL), and a non-null `invoke`.
The host rejects a category mismatch. A library can implement several
categories by returning the callback and stable name for the requested kind,
as the example does.

`invoke(context, request_ptr, request_length, response_ptr, response_capacity,
response_length_ptr) callconv(.c) u32` is synchronous. Return `1` on success;
any other value becomes `PluginCallFailed`. Write no more than response
capacity and set the exact response length. The host owns request and response
buffers; they are borrowed only for the call and must not be retained or freed.
The descriptor name must remain valid until the library is unloaded. Context
is plugin-owned. If non-null, provide `shutdown(context)`; the host calls it
once before unloading. No callback or worker thread may outlive the library.
Do not expose private paint-z structs or allocator state through this ABI.

The fixed-width C-layout payload structures and their validators are defined
in `src/plugin_abi.zig`; use those definitions rather than recreating layouts.
Fields are passed in native-endian ABI memory and are intended for matching
host/target builds, not a serialized network format.

### Brush

Request: `BrushSample { x, y, pressure, diameter, hardness }` (`f32`). Response:
`BrushCoverage { coverage }` (`f32`, finite and 0–1). The host validates input
pressure/hardness (0–1), diameter (>0 and <=32768), finite coordinates and the
returned coverage. The brush tool uses the returned coverage as effective
pressure after path smoothing. This controls width and opacity through the
built-in rasterizer; it does not expose the canvas or replace the rasterizer.
Coordinates are in document pixels. Pencil, eraser and shapes use their built-in
behavior. A callback error cancels the active stroke.

### Theme

Request: `ThemeRequest { dark, high_contrast, reserved }`; boolean bytes must be
0 or 1. Response: `ThemePalette`, twelve `u32` colors in RGB `0xRRGGBB` form.
The host rejects colors over `0xffffff`. The workspace requests a dark palette
at startup, copies the result, and unloads the theme library. The palette
does not change the operating system's window decorations.

### Layout

Request: `LayoutRequest { width, height }`. Response: `LayoutInsets { left,
top, right, bottom }` in `u16` pixels. The host rejects a zero viewport and any
insets that consume the full width or height. The API returns constrained
canvas margins, not arbitrary widget trees or window pointers. The workspace
applies bounded insets at startup and on resize, leaving toolbars and panels
in place. An invalid response on resize uses zero insets.

### Radial menu

Request: a four-byte `u32` reserved request. Response: `RadialMenu` with 1–12
items. Each item uses an action from `RadialAction` in the ABI: Brush (1),
Eraser (2), Line (3), Rectangle (4), Ellipse (5), Fill (6), Undo (7), Colors (8)
or Pencil (9). Set `icon_id` to `0` for the action's icon or to another ID in
the same list. Supply a 1–48 byte UTF-8 label. The workspace copies the menu
at startup and uses its order for both pointer and keyboard selection. It
unloads the library after copying the data.

### Video encoder

Request: `EncoderMessage` immediately followed by `payload_length` bytes;
`payload_length` must match the supplied payload. Width and height are the
document dimensions for all operations. The editor calls them as follows:

| Operation | `frame_index` | `delay_centiseconds` | Payload |
| --- | --- | --- | --- |
| `begin` | Total frame count | First frame delay | Format extension without the dot, e.g. `mp4` |
| `frame` | Zero-based frame index | This frame's delay | Composited, tightly packed RGBA8 pixels, row-major |
| `finish` | Total frame count | 0 | Empty |
| `abort` | 0 | 0 | Empty |

Return encoded bytes in the response buffer (up to 64 MiB per call) or set
the response length to zero if there is nothing to write yet. The editor
concatenates responses from `begin`, `frame` and `finish` into a temporary
output and replaces the destination only after a successful export. On
failure before successful `finish` it calls `abort` and discards that output.
Reset per-export state on `finish` and `abort`; the same plugin instance can
handle several exports. This interface expects sequential output; it does
not provide seek access to the destination.

The encoder slot handles `mp4` by default, including timeline MP4 export.
Set `PAINTZ_VIDEO_EXTENSION` to one extension (1–16 ASCII letters or digits,
excluding `pzdoc`) for a different format. Use **Save As** for custom formats.
Provide an encoder that actually produces the configured format. If the
configured encoder rejects the export, the editor reports the failure rather
than silently switching to a different encoder. Without an MP4 override,
the built-in MP4 command uses FFmpeg.

For all categories, malformed response sizes, invalid data or callback failure
are returned as errors; values are copied into host-owned result structs before
the call returns. `LoadedExtension.deinit` must be called once while the
library is still loaded. If an explicitly configured library fails to load or
register, startup reports the slot and error. No GitHub result is loaded
automatically.

## GitHub discovery

Mark a source repository with the GitHub topic `paint-z-plugin`. Search from a
machine with authenticated GitHub CLI:

```text
paint-z plugin-market
```

The command uses `gh api` to query repositories tagged with that topic and
prints repository, URL and description. It downloads, installs and runs
nothing. A topic can be applied incorrectly or maliciously; inspect source,
license, ABI compatibility, build target and release provenance independently.
There is no automatic update or installation mechanism.

## Existing effect ABI

For a pixel effect, export `paintz_effect_query` and implement `Effect.render`;
`examples/invert_plugin.zig` is the working sample. The host passes independent
host-owned contiguous RGBA8 source and destination buffers. A successful result
commits as one undoable edit; any reported failure discards it. Run
`zig build plugin-smoke` to validate loading, rejection and undo behavior.

## Paint.NET boundary

Paint.NET plugin DLLs are commonly managed .NET assemblies that depend on the
Paint.NET API and CLR. They do not export the Zig native query symbols and are
not interchangeable with these plugins. The existing opt-in compatibility
bridge is a separate managed process; this guide does not claim general
Paint.NET plugin support.
