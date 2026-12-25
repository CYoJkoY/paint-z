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
Build it and load every category through the real dynamic-library host:

```text
zig build extension-smoke
zig build plugin-example
zig build plugin-smoke
```

`extension-smoke` builds a shared library and executable for the current target,
loads it five times with a requested category and checks a real response for
each category. `plugin-example` installs the separate invert effect. Outputs
use the target's shared-library extension (`.dll` on Windows, `.so` on Linux).
Build plugins with the same OS, CPU architecture and compatible Zig/C ABI.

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
returned coverage. This interface supplies a brush coverage sample; it does
not yet replace the GUI stroke rasterizer or add new UI brush controls.

### Theme

Request: `ThemeRequest { dark, high_contrast, reserved }`; boolean bytes must be
0 or 1. Response: `ThemePalette`, twelve `u32` colors in RGB `0xRRGGBB` form.
The host rejects colors over `0xffffff`. This API yields a validated palette;
the current GUI does not yet discover or apply extension themes automatically.

### Layout

Request: `LayoutRequest { width, height }`. Response: `LayoutInsets { left,
top, right, bottom }` in `u16` pixels. The host rejects a zero viewport and any
insets that consume the full width or height. The API returns constrained
layout margins, not arbitrary widget trees or window pointers; GUI layout
selection is not yet wired to plugin discovery.

### Radial menu

Request: a four-byte `u32` reserved request. Response: `RadialMenu` with 1–12
items. Every item has a nonzero stable `action_id`, an optional numeric
`icon_id`, and a 1–48 byte valid UTF-8 label. The host only returns this data;
it does not execute plugin-provided function pointers, and current GUI wheel
registration is not automatic. An application must map action IDs through its
own allowlisted actions.

### Video encoder

Request: `EncoderMessage` immediately followed by `payload_length` bytes;
`payload_length` must match the supplied payload. Operations are `begin`,
`frame`, `finish` and `abort`; dimensions, frame index and delay in
centiseconds accompany messages. For `frame`, payload is host-provided RGBA8
pixels; response bytes are plugin-produced opaque encoded data. The host owns
both buffers. This ABI does not itself write files or promise MP4 support, and
the current FFmpeg export path is not replaced by extension loading.

For all categories, malformed response sizes, invalid data or callback failure
are returned as errors; values are copied into host-owned result structs before
the call returns. `LoadedExtension.deinit` must be called once while the
library is still loaded. The extension categories are callable host interfaces
and have a load-and-exercise example; they are not yet automatically connected
to their corresponding GUI subsystems.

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
