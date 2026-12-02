//! Real Unicode/glyph rendering via FreeType, replacing the earlier
//! hand-rolled 5x7 bitmap font. Loads one font file, rasterizes glyphs on
//! demand (8-bit anti-aliased coverage), and caches them by codepoint —
//! rasterizing on every redraw would be wasteful given how often the mpris
//! scroll animation redraws.
//!
//! FreeType is reached through the plain-C shim in font_shim.c: Zig 0.17
//! removed @cImport, and FT_FaceRec's deep size/metrics/glyph layout is not
//! something worth hand-mapping in Zig.

const std = @import("std");

const FontHandle = opaque {};
const GlyphBitmap = extern struct {
    width: u32,
    height: u32,
    pitch: i32,
    bitmap_left: i32,
    bitmap_top: i32,
    advance_x: i32,
    buffer: ?[*]const u8,
};

extern fn simpbar_font_open(path: [*:0]const u8, pixel_size: c_uint) ?*FontHandle;
extern fn simpbar_font_close(font: *FontHandle) void;
extern fn simpbar_font_ascent(font: *const FontHandle) i32;
extern fn simpbar_font_descent(font: *const FontHandle) i32;
extern fn simpbar_font_set_size(font: *FontHandle, pixel_size: c_uint) c_int;
extern fn simpbar_font_load(font: *FontHandle, codepoint: u32, out: *GlyphBitmap) c_int;

/// A Nerd Font covers both ordinary text and the icon glyphs waybar's
/// config uses (Private Use Area codepoints) — same icon set regardless of
/// which specific Nerd Font variant is installed, so this doesn't have to
/// be the exact "FiraCode Nerd Font" ~/.config/waybar/style.css names.
pub const FONT_PATH = "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf";

pub const Glyph = struct {
    width: u32,
    height: u32,
    bitmap_left: i32,
    bitmap_top: i32,
    advance_x: i32,
    /// 8-bit alpha coverage, width*height bytes, owned by the cache.
    pixels: []u8,
};

/// Rasterized bitmap returned by value from Font.glyphScaled (caller frees
/// `pixels` with the font's allocator).
pub const BigGlyph = struct {
    width: u32,
    height: u32,
    bitmap_left: i32,
    bitmap_top: i32,
    advance_x: i32,
    pixels: []u8,
};

pub const Font = struct {
    gpa: std.mem.Allocator,
    handle: *FontHandle,
    cache: std.AutoHashMap(u32, Glyph),
    pixel_size: u32,

    pub fn init(gpa: std.mem.Allocator, path: [:0]const u8, pixel_size: u32) !Font {
        const handle = simpbar_font_open(path.ptr, pixel_size) orelse
            return error.FontLoadFailed;
        errdefer simpbar_font_close(handle);

        return Font{
            .gpa = gpa,
            .handle = handle,
            .cache = std.AutoHashMap(u32, Glyph).init(gpa),
            .pixel_size = pixel_size,
        };
    }

    pub fn deinit(self: *Font) void {
        var it = self.cache.valueIterator();
        while (it.next()) |g| self.gpa.free(g.pixels);
        self.cache.deinit();
        simpbar_font_close(self.handle);
    }

    /// Ascent in pixels — how far above the baseline the font's tallest
    /// glyphs reach. Used to convert a "center this text vertically" target
    /// into a baseline y-coordinate for drawing.
    pub fn ascentPx(self: *const Font) i32 {
        return simpbar_font_ascent(self.handle);
    }

    pub fn descentPx(self: *const Font) i32 {
        return @intCast(@abs(simpbar_font_descent(self.handle)));
    }

    /// Rasterizes (or returns the cached bitmap for) one codepoint.
    pub fn glyph(self: *Font, codepoint: u32) !*const Glyph {
        const gop = try self.cache.getOrPut(codepoint);
        if (gop.found_existing) return gop.value_ptr;
        errdefer _ = self.cache.remove(codepoint);

        var bmp: GlyphBitmap = undefined;
        if (simpbar_font_load(self.handle, codepoint, &bmp) != 0) return error.GlyphLoadFailed;

        const pixels = try self.gpa.alloc(u8, @as(usize, bmp.width) * bmp.height);
        errdefer self.gpa.free(pixels);
        copyBitmap(&bmp, pixels);

        gop.value_ptr.* = Glyph{
            .width = bmp.width,
            .height = bmp.height,
            .bitmap_left = bmp.bitmap_left,
            .bitmap_top = bmp.bitmap_top,
            .advance_x = bmp.advance_x,
            .pixels = pixels,
        };
        return gop.value_ptr;
    }

    /// Rasterizes one codepoint at `scale`× the font's pixel size WITHOUT
    /// touching the cache (oversized one-off icons — the weather glyph):
    /// sets the face size, loads, copies the bitmap out, and restores the
    /// font's own size on every path (defer), so later cached loads are
    /// unaffected. Note FreeType substitutes its .notdef box for genuinely
    /// missing glyphs instead of failing — callers that must not show tofu
    /// (the weather arm) gate on codepoint coverage themselves.
    pub fn glyphScaled(self: *Font, codepoint: u32, scale: u32) !BigGlyph {
        if (scale < 1) return error.SetPixelSizeFailed;
        if (simpbar_font_set_size(self.handle, self.pixel_size * scale) != 0)
            return error.SetPixelSizeFailed;
        defer _ = simpbar_font_set_size(self.handle, self.pixel_size);

        var bmp: GlyphBitmap = undefined;
        if (simpbar_font_load(self.handle, codepoint, &bmp) != 0) return error.GlyphLoadFailed;
        const pixels = try self.gpa.alloc(u8, @as(usize, bmp.width) * bmp.height);
        errdefer self.gpa.free(pixels);
        copyBitmap(&bmp, pixels);

        return BigGlyph{
            .width = bmp.width,
            .height = bmp.height,
            .bitmap_left = bmp.bitmap_left,
            .bitmap_top = bmp.bitmap_top,
            .advance_x = bmp.advance_x,
            .pixels = pixels,
        };
    }
};

/// Copies one FreeType 8-bit bitmap into a tightly packed width×height
/// buffer, skipping the row padding FreeType's pitch may include.
fn copyBitmap(bmp: *const GlyphBitmap, pixels: []u8) void {
    if (bmp.width == 0 or bmp.height == 0) return;
    const buffer = bmp.buffer orelse return;
    const pitch: usize = @intCast(@abs(bmp.pitch));
    var row: u32 = 0;
    while (row < bmp.height) : (row += 1) {
        const src = buffer[row * pitch ..][0..bmp.width];
        @memcpy(pixels[row * bmp.width ..][0..bmp.width], src);
    }
}
