# Native Zig plugins

paint-z has two separate native plugin contracts. Effects use the original
`paintz_effect_query` ABI and are applied by `paint-z plugin-effect`. Extensions
use the version-1 `paintz_extension_query` ABI and cover brush sampling, theme
palettes, safe workspace insets, radial-menu data, video encoding, UI fonts,
control styling and stroke filtering. The three new slots use IDs 6–8 without
changing the descriptor or the payloads for slots 1–5.
Both contracts are Zig implementations using the C calling convention and
`extern` data structures; neither is a managed Paint.NET plugin API.

Video encoding runs in a child process. Other native extension slots load
libraries in the editor, even if the same library also provides an encoder.
Neither process is sandboxed. A plugin can access files with your permissions;
in-process plugins can crash paint-z. Only load code you trust. GitHub topic
search is discovery, not review or verification.

## Build and run the reference extension

The complete reference implementation is `examples/extensions_plugin.zig`.
Use the Zig version specified by `build.zig.zon`, then run:

```text
zig build extension-smoke
zig build extension-example
zig build
```

The smoke step verifies the dynamic ABI and exercises a filtered brush stroke,
theme, layout, font preset, pressed button, wheel selection and Y4M export without opening a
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
$env:PAINTZ_PLUGIN_TYPOGRAPHY = $plugin
$env:PAINTZ_PLUGIN_CONTROLS = $plugin
$env:PAINTZ_PLUGIN_STROKE_FILTER = $plugin
$env:PAINTZ_PLUGIN_COMMAND = $plugin
$env:PAINTZ_PLUGIN_IMAGE_FORMAT = $plugin
$env:PAINTZ_VIDEO_EXTENSION = 'y4m'
zig build gui
```

On Linux, set the same environment variables with `export`, pointing to the
installed `.so`. Each slot is optional; unset it to use the approved market
plugin or the built-in behavior. The example changes the accent color and canvas margins, reduces
pressure for the Soft brush, and provides a one-item wheel in immersive mode.

Radial layouts use `RadialAction` from the Zig SDK. Use `tone = 12` for the
tonal brush (left to lighten, right to darken).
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

### Brush case presets

Choose the brush in the tools panel. Use the arrows to browse three pens per
page. The first two pages hold six built-ins. The loaded brush extension, if
any, gets its own card before imported pens. Selecting a built-in bypasses
the extension. The host still loads only one native brush descriptor at a
time; multiple presets can use that same callback.

Use the folder button to enter the path to a file or directory. Try
[`lagoon.pzbrush`](../examples/brushes/lagoon.pzbrush) with its four sibling
SVGs. Copy the folder, change the name and replace any of the parts:

```json
{
  "name": "Lagoon",
  "base": "soft",
  "diameter": 36,
  "spacing": 25,
  "tip": "leaf.svg",
  "nib": "nib.svg",
  "grip": "grip.svg",
  "barrel": "barrel.svg"
}
```

- Only `name` is required (UTF-8, displayed name stored up to 96 bytes).
  `base` is `round` (default), `soft` or `flat`. `diameter` is 1–255 pixels
  (default 32). `spacing` is 1–1000 percent of diameter (default 20).
- `tip` supplies the actual stamp instead of the analytic base shape. Use
  a 64×64 image. Transparency supplies coverage; fully opaque images use
  inverted luminance (black paints, white does not). A bad or empty stamp
  invalidates the preset. Spacing applies only to stamps.
- `nib`, `grip` and `barrel` affect the illustration only, from top to bottom.
  Design each on a transparent 16×24 canvas. Missing, invalid or completely
  transparent parts fall back individually to the host drawing. Images must
  be sibling filenames, not paths or URLs. PNG and simple SVG shapes work;
  SVG uses the native base-layer renderer, not a browser. Prefer SVG parts
  when importing directories: standalone PNGs also count as brush tips.
- To add a custom appearance to a Zig brush, set `plugin` to its exact ABI
  descriptor name. Load the reference library as described above and import
  [`velvet.pzbrush`](../examples/brushes/velvet.pzbrush) to try `Sample brush`
  with a soft base and a custom barrel. Unmatched pens remain disabled.
  Importing a preset never loads code. Distribute these data files separately
  from the native plugin binary.

**Compatibility.** Directory import scans regular files one level deep,
skipping unrecognized files and identical pens. Plain tips receive default
artwork. The importer extracts static coverage, not the original brush engine:

| Input | What is read |
| --- | --- |
| PNG | Alpha or inverted luminance, as above |
| GIMP GBR v1/v2 | Grayscale or RGBA alpha; v2 spacing |
| GIMP GIH | Embedded GBR cells as separate pens, not an animated hose |
| Photoshop ABR | Selected v1/v2 and v6.1/v6.2 `8BIMsamp` records, 8-bit raw or PackBits |

ABR tests use synthetic records, not a survey of commercial libraries. Dynamic
settings, computed brushes, color textures, Krita KPP and Procreate archives
are not supported. Export a transparent PNG tip for unsupported presets.
The case holds up to 256 imported pens. Limits: 32 MiB per file, 4096 pixels
per side, 16 KiB per JSON preset and 256 KiB per SVG. Imported pens are cached
as `brushes.pzb` beside `workspace.json`, not in `.pzset` backups. Keep your
source presets for editing and sharing. Reimporting changed pens adds copies.

### Typography (6)

Set `PAINTZ_PLUGIN_TYPOGRAPHY` to a library implementing `.typography`.
At startup the host sends `FontRequest { platform, maximum_height }` with
`.windows` (1) or `.linux` (2) and a 16 px limit. Return a `FontStyle`:

- Copy an installed family name into `family` and set `family_length` to its
  UTF-8 byte count (1–96, not including a terminator). ASCII control bytes,
  commas, hyphens, `*` and `?` are not allowed in a family name.
- Set `pixel_height` to 10 through `maximum_height`, `weight` to 400–700,
  `italic` to 0 or 1 and `reserved` to 0.

The host copies the result and unloads this slot. It requests a system font,
not a font file. Windows may substitute a face; X11 maps weight 600 and up to
bold and retries the default font set if the requested set is incomplete.
The example requests Segoe UI on Windows and DejaVu Sans on Linux. This
changes UI labels, not text in a drawing.

### Controls (7)

Set `PAINTZ_PLUGIN_CONTROLS` to a library implementing `.controls`. For each
styled control the host passes `ControlRequest` with `role` (`button`, `tool`,
`layer`, `brush`, `swatch` or `input`), pixel `width` and `height` (1–16000),
`state` and the default `surface`, `outline` and `foreground` colors. Test
state bits independently: enabled = 1, hovered = 2, selected = 4, pressed = 8.
For example, the reference callback sets `surface` to `0x395b59` when
`control.state & abi.ControlState.pressed != 0` and otherwise keeps the
supplied background. Hold a brush-size button to see the difference.

Return `ControlStyle` with three `0xRRGGBB` colors, a radius from 0 through
`min(6, width / 2, height / 2)` and zero `reserved`. The callback receives
neither label text nor field contents. The host owns hit testing, geometry,
actions and drawing. An invalid result uses the native style for that control.

### Stroke filter (8)

Set `PAINTZ_PLUGIN_STROKE_FILTER` to a library implementing `.stroke_filter`.
The ordinary Brush tool sends `StrokeRequest { point, previous, first,
reserved }` before smoothing. `point` is the current input. When `first` is 1,
`previous` equals `point`; reset any per-stroke state. When it is 0, `previous`
is the previous filtered input. `reserved` is zero. Return a `StrokePoint`
with finite `f64` canvas coordinates (`abs(x)` and `abs(y)` at most 1e9) and
pressure in [0, 1]. Each coordinate may move at most 64 canvas pixels from
the input. Invalid responses leave that input unchanged. The example moves
one quarter of the way toward `previous`, capped at two pixels per axis.

The built-in path mode runs next, then the selected brush plugin can adjust
pressure. Pencil, Eraser and tonal strokes bypass this filter. Both controls
and stroke filters stay loaded and run synchronously on the UI thread. Avoid
blocking, file I/O and per-call allocation. Failure to load any of slots 6–8
leaves the built-in behavior available.

### Command (9)

Use `PAINTZ_PLUGIN_COMMAND` to register one command. Open **Tools → Tool
parameters → Plugin command** (the market icon). The host displays the
descriptor's UTF-8 name and a numeric stepper. The reference command changes
the current layer's opacity in 5% increments. Confirm once, then undo to
verify it goes through the regular editor history.

Return a stable `CommandSpec` for `CommandRequest.execute == 0`. Require
`minimum <= initial <= maximum <= 65535` and `1 <= step <= maximum - minimum`.
For `execute == 1`, consume `value` and return `CommandResult` with a numeric
`CommandOp` and a value from 0 to 255. `layer_opacity` uses that byte directly,
`auto_light` divides it by 255, and `grow` / `feather` use a pixel radius on
the current selection. No raw editor commands or file paths are accepted.
These checks do **not** sandbox native code. Only load trusted libraries.

### Image format (10)

Set `PAINTZ_PLUGIN_IMAGE_FORMAT` to register one extra file extension.
`ImageRequest.operation == .describe` expects `ImageFormat` containing 1–8
ASCII letters or digits without a dot. Built-in formats are reserved, and
the video encoder must use a different suffix. Save As lists this suffix
for either the active layer or the composite. If the saved plugin suffix
is unavailable or changes, Save As falls back to PNG. Project saves remain
`.pzdoc` and never go through this callback.

For `.encode_size` and `.decode_size`, return a native `usize` byte count
(1 through 512 MiB). For `.encode` and `.decode`, write exactly that many
bytes and set `response_length`. Encode receives PNG and produces your
format; decode does the reverse. Input is borrowed for each call. Do not
retain either buffer. Export may run on a worker thread. The host checks
cancellation before committing the atomic output, not inside a callback.
The example wraps PNG in a `PZIMG` header and version byte. Try saving a
painted canvas as `.pzimg` and reopening it. `zig build extension-smoke`
tests this round trip and verifies the source cannot be overwritten.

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
Eraser (2), Line (3), Rectangle (4), Ellipse (5), Fill (6), Undo (7), Colors (8),
Pencil (9), Wand (10), Eyedropper (11) or Tone (12).
Set `icon_id` to `0` for the action's icon or to another ID in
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

At startup the video slot records the library path and SHA-256 digest (32 MiB
library limit). Registration does not validate the encoder ABI. Each export
starts a fresh worker that rejects a changed digest and checks the ABI when
loading the encoder. Restart after intentionally replacing the library.

Return encoded bytes in the response buffer (up to 64 MiB per call) or set
the response length to zero if there is nothing to write yet. The worker
streams responses from `begin`, `frame` and `finish` in sequence. Never log
to stdout: it is reserved for encoded data. There is no seek access. The
parent replaces the destination only after successful export. Release state
on `finish` and `abort`. The worker attempts `abort` on ordinary failures
before `finish`, but a crash or forced cancellation can prevent cleanup.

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

## Plugin market

Open **Plugin market** (shopping bag in the top toolbar). Network actions use
GitHub CLI (`gh` on `PATH`) against github.com. Nothing is fetched on startup.
The separate `paint-z plugin-market` command only lists repositories.

1. **Token**: leave it empty to use normal `gh` authentication, including
   `GH_TOKEN` or `gh auth login`. Type or paste (Ctrl+V) a token and press Enter
   or **Save** to store it in Windows Credential Manager or Linux Secret Service
   (`secret-tool`). Only the first and last four characters of a token of at
   least 16 characters are shown. Use minimal read access; public releases need
   no write permissions. paint-z passes the override to `gh` via its environment,
   never as a command argument or registry field. **Clear** removes it from the
   credential store. If that store is unavailable, the app reports the failure
   rather than writing the token to a file. Settings exports exclude credentials.
   Clear your clipboard separately. Masking does not protect against malicious
   in-process plugins.
2. **Check limit** reads remaining / limit from `rate_limit.resources.search`.
   Authentication can affect the quota, but another token for the same account
   need not increase it. This is a snapshot, not the core API quota or a
   guarantee against secondary limits. **Explore → Search** requests the first
   100 `paint-z-plugin` topic matches once. Arrows browse that set locally.
3. Select a repository and **Install**. Check the owner, release tag, category
   and SHA-256 against an independent trusted source before **Download**.
   A topic or matching GitHub digest is not a signature or endorsement.
   A missing or incompatible release leaves existing installations untouched.
4. In **Local**, select **Enable**, review the warning and confirm trust.
   Restart paint-z to activate. The library runs **without a sandbox** and may
   execute code before ABI validation. Only one market plugin per category
   can be enabled. A `PAINTZ_PLUGIN_*` path takes precedence for that category;
   uninstalling a market entry never deletes a manually configured file.
5. **Update** checks the latest formal release by asset digest, not by comparing
   version numbers. An unchanged digest is already current. A replacement of
   the same category starts disabled; the prior approved version stays active
   until the replacement is trusted. **Restore** reverts the pending change.
   On successful startup registration, the previous copy is retired. If the
   new version fails verification or reports a load error, paint-z tries to
   restore the backup. This cannot recover a process crash or a later callback
   failure. **Disable** and confirmed **Remove** take effect on restart; removal
   drops both the entry and its backup. Local management works offline.

### Package a release

Add the `paint-z-plugin` topic to the source repository. Upload **one** matching
standalone v1 extension per OS/architecture to the latest published, non-draft,
non-prerelease GitHub Release. Use this exact case-sensitive asset name:

```text
paintz-v1-<os>-<arch>-<kind>.<suffix>
paintz-v1-windows-x86_64-theme.dll
paintz-v1-linux-x86_64-theme.so
```

Use the host Zig architecture name (`x86_64` or `aarch64`) and one of `brush`,
`theme`, `layout`, `radial_menu`, `video_encoder`, `typography`, `controls`,
`stroke_filter`, `command` or `image_format`. Each repository represents
one category. For example, build the reference extension on Windows with
`zig build extension-example`, copy `zig-out/bin/paintz-extensions.dll` to
`paintz-v1-windows-x86_64-theme.dll`, then in your **own** plugin repository
with the intended release tag already pushed:

```text
gh repo edit --add-topic paint-z-plugin
gh release create v1.0.0 paintz-v1-windows-x86_64-theme.dll --verify-tag --generate-notes
```

Use a printable ASCII tag without spaces (1–64 bytes). The release asset must
have GitHub's `sha256:` digest and be at most 32 MiB. The market checks byte
length, digest, PE/ELF platform headers and presence of the query symbol name
without loading the download. These are preliminary checks only; the loader
checks the actual export and ABI after approval. No archives, install scripts,
managed DLLs or `paintz_effect_query`-only libraries are supported here.

### Storage and testing

The user directory is `%LOCALAPPDATA%\paint-z\plugins` on Windows or
`$XDG_DATA_HOME/paint-z/plugins` (default `~/.local/share/paint-z/plugins`)
on Linux. It contains `installed-v1.json` (up to 100 entries), `registry.lock`
and digest-named libraries. Shared files are retained while referenced. Windows
can lock a loaded DLL; paint-z retries deletion on exit. If another instance
changed the registry, restart before retrying. A damaged registry is not
overwritten: close all instances and back up the directory before repairing it.
To bypass a crashing market plugin, move the registry aside with paint-z closed.

Run `zig build market-smoke` for the isolated offline UI and reference library
workflow. `zig build test` covers storage and response validation. For an
optional live quota and topic check, set `PAINTZ_TEST_GITHUB=1` and run:

```text
zig test --dep plugin_abi -Mroot=src/native/market_github.zig -Mplugin_abi=src/plugin_abi.zig
```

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
