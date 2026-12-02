#include "font_shim.h"
#include <ft2build.h>
#include FT_FREETYPE_H
#include <stdlib.h>

struct SimpbarFont {
    FT_Library library;
    FT_Face face;
};

SimpbarFont *simpbar_font_open(const char *path, unsigned pixel_size) {
    FT_Library library;
    if (FT_Init_FreeType(&library)) return NULL;

    FT_Face face;
    if (FT_New_Face(library, path, 0, &face)) {
        FT_Done_FreeType(library);
        return NULL;
    }
    if (FT_Set_Pixel_Sizes(face, 0, pixel_size)) {
        FT_Done_Face(face);
        FT_Done_FreeType(library);
        return NULL;
    }

    SimpbarFont *font = malloc(sizeof(SimpbarFont));
    if (!font) {
        FT_Done_Face(face);
        FT_Done_FreeType(library);
        return NULL;
    }
    font->library = library;
    font->face = face;
    return font;
}

void simpbar_font_close(SimpbarFont *font) {
    if (!font) return;
    FT_Done_Face(font->face);
    FT_Done_FreeType(font->library);
    free(font);
}

int32_t simpbar_font_ascent(const SimpbarFont *font) {
    return (int32_t)(font->face->size->metrics.ascender >> 6);
}

int32_t simpbar_font_descent(const SimpbarFont *font) {
    return (int32_t)(font->face->size->metrics.descender >> 6);
}

int simpbar_font_set_size(SimpbarFont *font, unsigned pixel_size) {
    return FT_Set_Pixel_Sizes(font->face, 0, pixel_size) ? -1 : 0;
}

int simpbar_font_load(SimpbarFont *font, uint32_t codepoint, SimpbarGlyph *out) {
    if (FT_Load_Char(font->face, codepoint, FT_LOAD_RENDER)) return -1;
    FT_GlyphSlot slot = font->face->glyph;
    FT_Bitmap *bmp = &slot->bitmap;

    out->width = bmp->width;
    out->height = bmp->rows;
    out->pitch = bmp->pitch;
    out->bitmap_left = slot->bitmap_left;
    out->bitmap_top = slot->bitmap_top;
    out->advance_x = (int32_t)(slot->advance.x >> 6);
    out->buffer = bmp->buffer;
    return 0;
}
