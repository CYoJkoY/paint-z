#include "paint-z.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #condition); exit(1); } } while (0)

static int command(pz_context *context, const char *json) {
    return pz_apply(context, (const uint8_t *)json, strlen(json), NULL, 0);
}

int main(void) {
    CHECK(pz_abi_version() == 1);
    CHECK(pz_version() != NULL && strncmp(pz_version(), "0.7.", 4) == 0);
    CHECK(pz_create(0, 0) == NULL);
    pz_context *first = pz_create(32, 24);
    pz_context *second = pz_create(8, 8);
    CHECK(first && second);
    CHECK(pz_width(first) == 32 && pz_height(first) == 24);
    uint32_t width, height;
    size_t preview_length = 0;
    CHECK(pz_layer_thumbnail(first, 0, &width, &height));
    CHECK(width == 32 && height == 24);
    CHECK(pz_result(first, &preview_length) && preview_length == 32 * 24 * 4);
    CHECK(pz_layer_thumbnail_sized(first, 0, 64, &width, &height));
    CHECK(width == 64 && height == 48);
    CHECK(pz_result(first, &preview_length) && preview_length == 64 * 48 * 4);
    CHECK(!pz_layer_thumbnail_sized(first, 0, 0, &width, &height));
    CHECK(!pz_layer_thumbnail_sized(first, 0, 257, &width, &height));
    CHECK(!pz_apply(first, NULL, 10, NULL, 0));
    CHECK(strcmp(pz_error(first), "NullPointer") == 0);
    CHECK(!command(first, "not json"));
    CHECK(command(first, "{\"op\":\"rectangle\",\"right\":32,\"bottom\":24,\"filled\":true,\"color\":\"#ffffff\"}"));
    CHECK(pz_stroke_begin(first, 0xff0000ff, 6, 0));
    CHECK(pz_stroke_point(first, 5, 5, 1));
    CHECK(pz_stroke_point(first, 15, 5, 1));
    CHECK(pz_render(first));
    size_t length = 0;
    const uint8_t *pixels = pz_result(first, &length);
    CHECK(pixels && length == 32 * 24 * 4);
    CHECK(pixels[(5 * 32 + 10) * 4 + 1] == 0);
    uint8_t preview[32 * 24 * 4];
    memcpy(preview, pixels, length);
    CHECK(pz_stroke_end(first, 1));
    CHECK(pz_render(first));
    CHECK(memcmp(preview, pz_result(first, &length), sizeof preview) == 0);
    CHECK(command(first, "{\"op\":\"undo\"}"));
    CHECK(pz_render(first));
    CHECK(pz_result(first, &length)[(5 * 32 + 10) * 4 + 1] == 255);
    CHECK(command(first, "{\"op\":\"redo\"}"));
    pz_stroke_region region;
    const pz_stroke_sample samples[] = {
        { 2.5, 2.5, 1 }, { 12.5, 3.5, 0.75 }, { 16.5, 9.5, 0.5 }
    };
    CHECK(pz_stroke_begin_styled(first, 0x0000ffff, 7, PZ_SOFT));
    CHECK(pz_stroke_points(first, samples, sizeof samples / sizeof samples[0]));
    CHECK(pz_stroke_preview(first, &region));
    CHECK(region.right > region.left && region.bottom > region.top);
    size_t patch_length = 0;
    const uint8_t *patch = pz_result(first, &patch_length);
    CHECK(patch && patch_length == (size_t)(region.right - region.left) * (size_t)(region.bottom - region.top) * 4);
    pz_stroke_region empty;
    CHECK(pz_stroke_preview(first, &empty));
    CHECK(empty.left == empty.right && empty.top == empty.bottom);
    CHECK(pz_result(first, &length) == patch && length == patch_length);
    CHECK(pz_stroke_end(first, 0));
    CHECK(pz_stroke_begin_styled(first, 0x000000ff, 3, PZ_FLAT));
    CHECK(pz_stroke_point(first, 18, 12, 1));
    CHECK(pz_stroke_end(first, 0));
    CHECK(pz_stroke_begin_styled(first, 0x000000ff, 3, PZ_PENCIL));
    CHECK(pz_stroke_point(first, 18, 12, 1));
    CHECK(pz_stroke_end(first, 0));
    CHECK(PZ_ERASER == 4 && PZ_DODGE == 5 && PZ_BURN == 6);
    CHECK(pz_stroke_begin_styled(first, 0, 8, PZ_DODGE));
    CHECK(pz_stroke_point(first, 10.5, 5.5, 1));
    CHECK(pz_render(first));
    CHECK(pz_result(first, &length)[(5 * 32 + 10) * 4 + 1] == 100);
    CHECK(pz_stroke_end(first, 0));
    CHECK(pz_stroke_begin_styled(first, 0, 8, PZ_BURN));
    CHECK(pz_stroke_point(first, 10.5, 5.5, 1));
    CHECK(pz_render(first));
    CHECK(pz_result(first, &length)[(5 * 32 + 10) * 4] == 155);
    CHECK(pz_stroke_end(first, 0));
    CHECK(!pz_stroke_begin_styled(first, 0, 3, 99));
    CHECK(pz_stroke_begin(first, 0x00ff00ff, 5, 0));
    CHECK(pz_stroke_point(first, 10, 10, 0.5));
    CHECK(pz_stroke_end(first, 0));
    CHECK(pz_render(first));
    CHECK(memcmp(preview, pz_result(first, &length), sizeof preview) == 0);
    CHECK(!pz_stroke_begin(first, 0, -1, 0));
    CHECK(!pz_stroke_point(first, 0, 0, 1));
    CHECK(!pz_stroke_begin(first, 0, NAN, 0));
    CHECK(!pz_stroke_begin(first, 0, INFINITY, 0));
    CHECK(pz_stroke_begin(first, 0, 5, 0));
    CHECK(pz_stroke_end(first, 1));
    const double bad_points[][3] = {
        {NAN, 0, 1}, {0, INFINITY, 1}, {1000001, 0, 1},
        {0, 0, NAN}, {0, 0, -0.1}, {0, 0, 1.1}
    };
    for (size_t index = 0; index < sizeof bad_points / sizeof bad_points[0]; ++index) {
        CHECK(pz_stroke_begin(first, 0, 5, 0));
        CHECK(!pz_stroke_point(first, bad_points[index][0], bad_points[index][1], bad_points[index][2]));
        CHECK(!pz_stroke_end(first, 1));
        CHECK(pz_render(first));
        CHECK(memcmp(preview, pz_result(first, &length), sizeof preview) == 0);
    }
    CHECK(pz_state(first));
    CHECK(pz_state(first));
    const uint8_t *state = pz_result(first, &length);
    CHECK(state != NULL && length > 0);
    CHECK(pz_history_thumbnail(first, 0));
    CHECK(pz_result(first, &length) != NULL && length > 0);
    CHECK(pz_histogram(first));
    CHECK(pz_encode(first, (const uint8_t *)"png", 3));
    const uint8_t *png = pz_result(first, &length);
    CHECK(length > 8 && png[0] == 137 && png[1] == 'P');
    size_t saved_length = length;
    CHECK(!pz_encode(first, (const uint8_t *)"invalid", 7));
    CHECK(pz_result(first, &length) == png && length == saved_length);
    CHECK(pz_open(second, png, length, 0));
    CHECK(pz_width(second) == 32 && pz_height(second) == 24);
    CHECK(pz_render(second));
    CHECK(memcmp(preview, pz_result(second, &length), sizeof preview) == 0);
    CHECK(!pz_open(second, (const uint8_t *)"bad", 3, 0));
    CHECK(pz_width(second) == 32);
    pz_result_clear(second);
    CHECK(pz_result(second, &length) == NULL && length == 0);
    pz_destroy(first);
    pz_destroy(second);
    pz_destroy(NULL);
    puts("PASS: C ABI shared library, isolated contexts, live preview, undo, codecs and errors");
    return 0;
}
