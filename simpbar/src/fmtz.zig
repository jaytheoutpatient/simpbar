//! Compatibility shim for code written against Zig 0.16.
//!
//! `std.fmt.bufPrintZ` was removed in Zig 0.17 (its successor is
//! `std.mem.printSentinel`), but keeping the old one-call shape avoids
//! threading an extra sentinel argument through every formatting site.

const std = @import("std");

pub fn bufPrintZ(buf: []u8, comptime fmt: []const u8, args: anytype) std.mem.PrintError![:0]u8 {
    return std.mem.printSentinel(buf, fmt, args, 0);
}
