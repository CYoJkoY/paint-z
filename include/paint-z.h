#ifndef PAINT_Z_H
#define PAINT_Z_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct pz_context pz_context;

/* ABI 1: cdecl, UTF-8, sizes in bytes. Status: 1 success, 0 failure.
 * Each context is independent and must be externally serialized, including
 * reads. Separate contexts may be used on separate threads. NULL is accepted
 * for zero-length inputs and destroy; other invalid pointers are caller errors.
 * Results belong to the context until the next successful result-producing
 * call, result_clear or destroy. Copy before another call. Failed calls leave
 * the previous result intact; never treat that result as a successful output.
 * Error strings belong to the context; successful calls may clear them.
 * Never free returned pointers with the host allocator.
 * JSON commands use the documented frontend Command schema (ABI major 1).
 * ABI-breaking changes require a new pz_abi_version major.
 */
uint32_t pz_abi_version(void);
const char *pz_version(void);
pz_context *pz_create(uint32_t width, uint32_t height);
void pz_destroy(pz_context *context);
const char *pz_error(pz_context *context);
int pz_apply(pz_context *, const uint8_t *json, size_t length,
             const uint8_t *rgba, size_t rgba_length);
int pz_open(pz_context *, const uint8_t *bytes, size_t length, int as_layers);
uint32_t pz_width(pz_context *);
uint32_t pz_height(pz_context *);
int pz_render(pz_context *); /* top-down packed RGBA8, including live draft */
int pz_sample_rgba(pz_context *, int32_t x, int32_t y, uint32_t *rgba); /* committed composite, 0xRRGGBBAA */
int pz_sample_active_rgba(pz_context *, int32_t x, int32_t y, uint32_t *rgba);
int pz_selection_mask(pz_context *, uint8_t *coverage, size_t length); /* active selection, width*height bytes */
int pz_state(pz_context *); /* UTF-8 JSON, not NUL terminated */
int pz_workspace_state(pz_context *); /* state JSON without thumbnails */
int pz_render_frame(pz_context *, size_t frame); /* committed frame as RGBA8 */
int pz_layer_thumbnail(pz_context *, size_t index, uint32_t *width, uint32_t *height); /* RGBA8 */
int pz_layer_thumbnail_sized(pz_context *, size_t index, uint32_t maximum, uint32_t *width, uint32_t *height); /* RGBA8, longest edge 1..256 */
int pz_histogram(pz_context *); /* UTF-8 JSON */
int pz_history_thumbnail(pz_context *, size_t history_id);
int pz_encode(pz_context *, const uint8_t *extension, size_t length);
int pz_encode_layer(pz_context *, const uint8_t *extension, size_t length);
int pz_copy_png(pz_context *);
int pz_paste_image(pz_context *, const uint8_t *image, size_t length);
const uint8_t *pz_result(pz_context *, size_t *length);
void pz_result_clear(pz_context *);
/* rgba is 0xRRGGBBAA; begin/point preview does not add history. End commits
 * one undo transaction, or cancels when commit=0. Mutations cancel previews. */
int pz_stroke_begin(pz_context *, uint32_t rgba, double diameter, int erase);
int pz_stroke_point(pz_context *, double x, double y, double pressure);
int pz_stroke_end(pz_context *, int commit);

typedef struct { double horizontal, vertical, pressure; } pz_stroke_sample;
typedef struct { int32_t left, top, right, bottom; } pz_stroke_region;
enum pz_stroke_style { PZ_ROUND, PZ_SOFT, PZ_FLAT, PZ_PENCIL, PZ_ERASER, PZ_DODGE, PZ_BURN };
int pz_stroke_begin_styled(pz_context *, uint32_t rgba, double diameter, int style);
int pz_stroke_begin_tip(pz_context *, uint32_t rgba, double diameter, const uint8_t *alpha, size_t length, uint16_t spacing);
int pz_stroke_points(pz_context *, const pz_stroke_sample *, size_t count);
/* Consume the accumulated dirty rectangle in document coordinates and return
 * packed RGBA8 (through pz_result). The returned byte count is
 * (right-left)*(bottom-top)*4. An empty rectangle leaves pz_result intact. */
int pz_stroke_preview(pz_context *, pz_stroke_region *region);

#ifdef __cplusplus
}
#endif
#endif
