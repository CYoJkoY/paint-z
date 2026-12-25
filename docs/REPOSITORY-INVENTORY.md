# Repository inventory

This classifies the tracked files that are not Zig implementation source.
It excludes ignored build outputs and other local files. Default releases
do not ship a Python or .NET runtime. OS libraries remain dependencies of the
native applications; FFmpeg is an optional runtime dependency for MP4 export.

| Tracked file or group | Purpose and dependency | Zig-first disposition |
| --- | --- | --- |
| `build.zig.zon` | Zig package manifest; no package dependencies | Keep as Zig build metadata |
| `include/paint-z.h` | Public C ABI contract; consumed by external callers and translated for the GUI build | Keep to preserve interoperability |
| `src/native/win32.h`, `src/native/windows.rc` | Windows declarations for `translate-c` and executable icon resource | Keep build inputs unless equally complete Zig declarations and resource packaging replace them |
| `tests/c_api.c` | CI verifies the public header from a real C consumer | Keep, even if the main test suite is Zig |
| `pdn-host/PaintZ.PdnHost/`, `pdn-host/PaintZ.PluginAbi/`, `pdn-host/PaintZ.SamplePlugin/` (`.cs`, `.csproj`) | Optional .NET 8 custom managed host, contract and sample | Retire only with an explicit migration decision for existing consumers |
| `pdn-host/PaintZ.RealPdnHost/` (`.cs`, `.csproj`) | Optional Windows CLR and Paint.NET classic Effect/FileType adapter | Keep while that compatibility matters; any replacement must preserve managed type identity, dependencies and verified behaviors |
| `pdn-host/PaintZ.ClassicSample/`, `pdn-host/PaintZ.SampleChannels/`, `pdn-host/PaintZ.FileTypeSample/` (`.cs`, `.csproj`) | Managed test DLLs and dependency fixture; not in default releases | Keep while verifying the CLR bridge |
| `tests/pdn_host.py`, `tests/pdn_real.py` | Launch managed host and CLI, assert interoperability in CI | Replace with Zig drivers only after preserving pixel, property, dependency and failure cases |
| `tests/openraster.py`, `tests/pdn_fixture.py` | Independent OpenRaster checks and PDN fixture tooling; not product runtime | Replace with independent Zig test tooling before removing |
| `src/pdn_42_fixture.pdn` | Binary Paint.NET 4.2 regression fixture | Keep unless equivalent test coverage replaces it |
| `src/native/icons.svg`, `assets/icon.ico` | UI icon source and Windows build resource | Keep as artwork, not application code |
| `assets/icon.svg`, `assets/icon-mark.svg`, `assets/icon.png` | Editable or alternate branding artwork; not loaded by the runtime | Keep as design assets; consider a separate asset cleanup if needed |
| `src/native/messages.csv` | Editable localization source; Zig generator packages one translation per locale | Keep as data; the GUI does not read the CSV at runtime |
| `examples/poster.txt` | Example input to the Zig CLI's command interpreter | Keep as usage data, not a second implementation language |
| `.github/workflows/ci.yml`, `.github/workflows/release.yml` | CI and packaging workflows | Retain workflow configuration; move substantive new tooling into Zig where feasible |
| `.gitignore`, `.gitattributes`, `.vscode/git-graph-rs.json` | Git and editor settings; not application inputs | Keep repository metadata separate from implementation |
| `README.md`, `docs/**/*.md`, `LICENSE` | Product docs, design history and licensing | Keep documentation and license notices |
