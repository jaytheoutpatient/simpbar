/* Minimal plain-C wrapper around the few FreeType calls the bar and shell
 * need. Zig 0.17 removed @cImport, and FreeType's structs (FT_FaceRec with
 * its size/metrics/glyph members) are not worth hand-mapping: this shim
 * exposes only plain integers and a pixel pointer, exactly like
 * gdkpixbuf_shim.h does for image decoding. Compiled by a real C compiler. */
#ifndef SIMPBAR_FONT_SHIM_H
#define SIMPBAR_FONT_SHIM_H

#include <stdint.h>

typedef struct SimpbarFont SimpbarFont;

typedef struct {
    uint32_t width;
    uint32_t height;
    int32_t pitch;
    int32_t bitmap_left;
    int32_t bitmap_top;
    int32_t advance_x;
    const unsigned char *buffer; /* NULL when the glyph has no bitmap */
} SimpbarGlyph;

/* NULL on failure (missing font file, FreeType init error, bad size). */
SimpbarFont *simpbar_font_open(const char *path, unsigned pixel_size);
void simpbar_font_close(SimpbarFont *font);

/* Pixel metrics of the face at its current pixel size. */
int32_t simpbar_font_ascent(const SimpbarFont *font);
int32_t simpbar_font_descent(const SimpbarFont *font);

/* Selects the face's pixel size. Returns 0 on success. */
int simpbar_font_set_size(SimpbarFont *font, unsigned pixel_size);

/* Rasterizes one codepoint at the current pixel size. Returns 0 on success. */
int simpbar_font_load(SimpbarFont *font, uint32_t codepoint, SimpbarGlyph *out);

#endif
