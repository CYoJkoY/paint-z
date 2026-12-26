# paint-z

English · [简体中文](README.zh-CN.md)

paint-z is a desktop painting app for Windows and Linux, written in Zig. Draw on layers, make frame-by-frame animations, and convert images between formats. A command-line tool and a C API are also available.

## Painting

- The pixel pencil and brush remember their sizes separately. Select the brush and open the brush case in Tools. Use the arrows to browse round, soft, flat, chisel, rake and spray tips. Choose direct, spline or stabilized strokes.
- Click the folder in the brush case and enter a file or directory path to import PNG, GIMP GBR/GIH, supported Photoshop ABR sampled tips or `.pzbrush` presets. Plain tips get a default pen body. See [brush templates and format limits](docs/PLUGINS.md#brush-case-presets).
- Scroll over the canvas to change the brush, pencil, eraser or tonal brush diameter. The cursor shows the new size. Hold `Ctrl` while scrolling to zoom around the pointer, or drag with `Ctrl` and the middle button to pan. The middle button alone opens the radial menu by default.
- Click the sun in Tools or press `Ctrl+U` for **Auto Lighting**. It estimates relief from the active layer's silhouette and lightness, adding highlights toward the upper left and shading toward the lower right.
- Choose the **Tonal Brush** (`U`) from Tools or the radial menu. Paint with the left button to lighten or the right to darken. Both lighting tools respect the selection and adjust lightness at a default strength of 100/255 without changing hue or alpha. `Esc` cancels a stroke; `Ctrl+Z` undoes an edit.
- Choose the wand (`W`) or eyedropper (`I`) from Tools or the radial menu. Both sample the active layer, including transparent pixels. Hold `Ctrl` to sample the visible layers of the current frame together. `Ctrl+D` clears the selection.
- The wand leaves selected pixels in their original colors, outlines them with black and white dashes, and tints the rest purple. This overlay is not exported.

## Colors

Press `C` and select **L** or **R** to edit the left or right mouse color. On the canvas, use either button to paint, fill or pick a color for that button. You don't have to switch slots first.

- Switch between **RGB** (0–255 per channel) and **HSV** (hue 0–360°, saturation and value 0–100%). Both modes have an **A** slider for alpha, from 0 (transparent) to 255 (opaque).
- Drag a slider or click its value, type a number and press `Enter`. You can also use the color wheel or enter `#RRGGBB` or `#RRGGBBAA`. In a compact window, select **HEX** to return to the wheel and hex field.
- Favorite swatches appear directly below the color controls, in six columns and up to five visible rows. Scroll over them to browse more colors; the header has add, remove, import and export buttons. Import and export `.hex` palettes with alpha intact.

## Layers and animation

Hover over a toolbar module to preview its panel; leaving the module and panel closes the preview after a short delay. Click the module to keep it open. Window edges neither open panels nor intercept painting. Wider windows can show multiple panels alongside the timeline.

History shows operation names, small previews and alternate branches. Click a step to return to it, or scroll to browse older edits. History belongs only to the current editing session and is reset when you open a document. It stores changed tiles rather than full images and retains up to 64 edits plus a root, pruning old branches and promoting the root when needed.

Layers shows up to four previews per page. Thumbnails use a 64-pixel long edge and account for pixel coverage and opacity when shrinking fine strokes. Use the header arrows to browse without changing the active layer. Click a preview or name to select it directly. Drag a row to reorder it. `Ctrl`-click to multi-select, then use batch controls to hide, lock, group, ungroup or set clipping. Click the trash button to delete the active layer and `Ctrl+Z` to undo. You can't delete the last layer of a frame. Split a joined group before deleting its members.

Open **Tools** for opacity, hardness, wand tolerance, spacing and strength. Bind a tool to another letter by choosing its shortcut and pressing the new key. Map a tablet barrel button to secondary color, eraser or undo. Compatible pens report pressure on Windows and on Linux/X11 with `libXi` and an absolute pressure axis. X11 falls back to mouse input without XInput2. Windows follows the window DPI; X11 uses `Xft.dpi` at startup when XRender is available.

Use `Tab` or `Shift+Tab` to move the focus outline and `Enter` or `Space` to activate a button. On Windows, assistive tools can read control names, roles, focus and positions through MSAA. Protected input values are not exposed. Linux does not yet provide an AT-SPI interface.

Use the timeline to add, duplicate and play frames, or turn on onion skinning. paint-z does not edit video clips or audio tracks.

## Saving and clipboard

`Ctrl+S` saves the complete project as `.pzdoc`. `Ctrl+Shift+S` and **Save As** open a dialog for exporting the complete project or just the active layer. Click the format field to open a menu and select a format directly; `Esc` closes the menu without closing the dialog. Select **Set as default** to remember it across restarts; choosing another format once does not change that default. Image exports do not change your project save destination or mark unsaved project edits as saved.

Imported source images are protected from overwriting. Existing export files require replacement confirmation. Writes use a synced temporary file in the destination directory and an atomic update, so an interrupted write does not truncate the previous file.

On Windows and Linux, `Ctrl+C` copies the current layer as a transparent image and `Ctrl+V` pastes image data into that layer as an undoable edit. A selection limits both operations. Other layers are not changed. Windows exchanges PNG and DIB bitmap data; Linux uses the X11 PNG clipboard, including chunked transfers for large images.

## File formats

| Format | Import | Export |
| --- | --- | --- |
| PZDOC | Layers, frames and editing data | Preserves project structure. Recommended for work in progress. |
| OpenRaster (ORA), Paint.NET (PDN), Photoshop (PSD) | A subset of layers and properties | Current frame. Some application-specific features may not survive a round trip. |
| PNG, JPEG, BMP, TGA, PPM, WebP, DDS, TIFF | Still images, including lossless WebP and selected DDS and TIFF variants | Still image of the current frame |
| GIF | Animation frames and timing | Looping animation |
| MP4 | Not supported | Animation via FFmpeg in the desktop app |
| SVG | Preserves source structure and previews common shapes | Unedited files pass through unchanged. Supports basic fill edits and painted overlays. Raster content is embedded as PNG. |

To change a shape's fill, select the `SVG` layer and click the shape with Fill (`F`). Draw on the `Paint` layer. When saved as `.svg`, the original shapes stay vector and brushwork appears as a transparent PNG overlay. Save a `.pzdoc` to keep the layers editable. Preview supports common hexadecimal, named, RGB and HSL colors, inherited colors, fill/stroke opacity and local linear and centered radial gradient fills. Unedited SVG source passes through unchanged. Gradient strokes, linked gradients, text and other complex elements may survive in the source without a complete preview. Full node editing, automatic vectorization and external resources are not supported.

## Settings and backups

Workspace preferences are saved on normal exit. After an unexpected shutdown, paint-z offers the independent recovery snapshot; accepting it reopens the recovered document as unsaved work. Recovery never replaces the original project file. An unclean exit with native plugins enabled starts the next session in plugin-safe mode. Use **Export settings** and **Import settings** in Document to back up the layout, brushes, both mouse colors, color mode, radial trigger, timeline and favorites in a `.pzset` file. Backups use a separate passphrase and exclude GitHub tokens, plugin files and artwork. Choose a strong passphrase and keep it safe: the app can't recover a lost one.

Interface translations are built from CSV into separate language packs. Only the selected language is loaded at runtime.

## Plugins

Open the **Plugin Marketplace** from the top toolbar to find, install, update or remove native Zig brushes, stroke filters, themes, UI fonts, control styles, canvas layouts, radial menus and video encoders. Install GitHub CLI, then run `gh auth login` or type or paste a token on the Token tab and press `Enter`. The tab shows the remaining GitHub search quota and masks all but the first and last four characters of normal-length tokens. Tokens are stored in the system credential store and reloaded at startup. Linux requires `secret-tool` and a running Secret Service.

Newly downloaded plugins are disabled by default. Check the source under Installed, mark the plugin as trusted and restart to run it. Start `paint-z-gui --safe-mode` to skip plugins. The [plugin guide](docs/PLUGINS.md) covers packaging, storage, rollback, the ABI, ownership and GUI integration. `paint-z plugin-market` only lists repositories. `paint-z plugin-effect <input> <output> <plugin-path>` applies a local effect to the active layer.

With a command plugin installed, open **Tools → Tool parameters → Plugin command** to adjust and apply it. Image format plugins add a suffix to **Save As** and open matching files. [Try both reference plugins](docs/PLUGINS.md#command-9).

Video encoder plugins run in a separate process for each export. Press `Esc` to cancel a background export. Only a successful export replaces the previous file. Other native plugins run in the editor. Neither process is sandboxed, so install only trusted code.

Some classic Paint.NET effects and FileType plugins can run through a separate Windows .NET bridge. Managed DLLs cannot be loaded as native effects.

## Build

Use Zig 0.17.1 and run `zig build`. Launch the desktop app with `zig build gui` (X11 required on Linux), or run `zig build run -- help` for command-line usage.

See [LICENSE](LICENSE) for licensing terms.
