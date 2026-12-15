# DDS texture import

Status: implemented; awaiting the `0.7.13` GitHub Actions run.

## Decision

Add DDS as a read-only raster decoder in the existing Zig codec path. Decode
the first 2D image into the regular sparse `Surface`, so CLI, Wasm and browser
opening share the same parser and bounds checks. Do not add a second texture
representation to the document model.

Support legacy masked 24/32-bit RGB and block-compressed DXT1, DXT3 and DXT5.
Reject DX10 headers and unsupported FourCC values, cubemaps, volume textures,
invalid dimensions, undersized row pitch and truncated payloads. Export, mipmap
selection, arrays, and GPU texture metadata remain outside this slice.

## Safety and ownership

Validate the fixed DDS and pixel-format header sizes before reading fields,
validate dimensions through `surface.validateDimensions`, calculate payload
sizes with checked arithmetic, and verify bytes are present before creating
pixels. The decoder owns its returned `Surface`; partial surfaces are released
on any decode error. Compressed edge blocks are clipped to the declared image
dimensions.

## Verification

Unit coverage includes masked BGRA channel ordering and alpha, codec signature
dispatch, DXT1/DXT3/DXT5 edge-block decoding, truncated payload rejection, and
invalid headers. The `0.7.13` GitHub Actions run is the required verification
gate; local builds and tests are intentionally not run.
