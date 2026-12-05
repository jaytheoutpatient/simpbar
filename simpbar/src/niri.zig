// Simpbar Config — Niri settings state: model, JSON persistence, managed KDL
// generation, and monitor discovery for the Monitors page.
//
// This follows the Hyprland model's split:
//   - simpbar-config owns `~/.config/simpbar/niri.json` (the source of truth
//     edited by the GUI).
//   - It regenerates `~/.config/niri/simpbar.kdl`.
//   - The user's `~/.config/niri/config.kdl` gets one idempotent
//     `include "simpbar.kdl"` line, so hand-written config stays intact.
//
// Niri live-reloads its config on save. A "Reload Niri" button runs
// `niri msg action load-config-file` for an explicit nudge.

const std = @import("std");
const fmtz = @import("fmtz");
const mon = @import("monitors.zig");

// ---------------------------------------------------------------------
// libc externs (same style as hyprland.zig / mango.zig)
// ---------------------------------------------------------------------

extern "c" fn open(path: [*:0]const u8, flags: c_int, mode: c_uint) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn read(fd: c_int, buf: [*]u8, count: usize) isize;
extern "c" fn write(fd: c_int, buf: [*]const u8, count: usize) isize;
extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn pipe(fds: *[2]c_int) c_int;
extern "c" fn dup2(oldfd: c_int, newfd: c_int) c_int;
extern "c" fn rename(oldpath: [*:0]const u8, newpath: [*:0]const u8) c_int;
extern "c" fn unlink(path: [*:0]const u8) c_int;
extern "c" fn kill(pid: c_int, sig: c_int) c_int;
extern "c" fn waitpid(pid: c_int, status: *c_int, options: c_int) c_int;

const PollFd = extern struct { fd: c_int, events: i16, revents: i16 };
extern "c" fn poll(fds: [*]PollFd, nfds: c_ulong, timeout: c_int) c_int;
const POLLIN: i16 = 0x0001;

const libc_proc = struct {
    extern "c" fn fork() c_int;
};

const O_CREAT: c_int = 0o100;
const O_TRUNC: c_int = 0o1000;

const gpa = std.heap.c_allocator;

pub const MAX_PATH = 512;
pub const MAX_OUTPUTS = 8;
pub const MAX_BINDS = 48;
pub const MAX_STARTUPS = 16;
pub const MAX_ENV = 16;

const CONFIG_REL = "/.config/niri/config.kdl";
const MANAGED_REL = "/.config/niri/simpbar.kdl";
const JSON_REL = "/.config/simpbar/niri.json";
const INCLUDE_LINE = "include \"simpbar.kdl\"";

var config_path: [MAX_PATH:0]u8 = undefined;
var managed_path: [MAX_PATH:0]u8 = undefined;
var json_path: [MAX_PATH:0]u8 = undefined;
var home_slice: []const u8 = "";
var paths_ready = false;
var state_loaded = false;
var bootstrapped = false;

pub const Text = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    pub fn set(self: *Text, s: []const u8) void {
        const n = @min(s.len, self.buf.len);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = n;
    }

    pub fn slice(self: *const Text) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn isEmpty(self: *const Text) bool {
        return self.len == 0;
    }
};

pub const Transform = enum {
    normal,
    rot90,
    rot180,
    rot270,
    flipped,
    flipped90,
    flipped180,
    flipped270,

    pub fn kdlName(self: Transform) []const u8 {
        return switch (self) {
            .normal => "normal",
            .rot90 => "90",
            .rot180 => "180",
            .rot270 => "270",
            .flipped => "flipped",
            .flipped90 => "flipped-90",
            .flipped180 => "flipped-180",
            .flipped270 => "flipped-270",
        };
    }

    pub fn fromKdl(s: []const u8) Transform {
        if (std.mem.eql(u8, s, "90")) return .rot90;
        if (std.mem.eql(u8, s, "180")) return .rot180;
        if (std.mem.eql(u8, s, "270")) return .rot270;
        if (std.mem.eql(u8, s, "flipped")) return .flipped;
        if (std.mem.eql(u8, s, "flipped-90")) return .flipped90;
        if (std.mem.eql(u8, s, "flipped-180")) return .flipped180;
        if (std.mem.eql(u8, s, "flipped-270")) return .flipped270;
        return .normal;
    }
};

pub const Output = struct {
    enabled: bool = true,
    name: Text = .{},
    mode_w: u32 = 0,
    mode_h: u32 = 0,
    mode_hz: f64 = 0,
    scale: f64 = 1.0,
    transform: Transform = .normal,
    x: i32 = 0,
    y: i32 = 0,
};

pub const Bind = struct {
    key: Text = .{},
    action: Text = .{},
};

pub const EnvVar = struct {
    key: Text = .{},
    value: Text = .{},
};

pub const General = struct {
    gaps: u32 = 16,
    border_width: u32 = 4,
    focus_ring_width: u32 = 4,
    active_color: Text = .{},
    inactive_color: Text = .{},
    prefer_no_csd: bool = true,
    animations: bool = true,
};

pub const State = struct {
    general: General = .{},
    outputs: [MAX_OUTPUTS]Output = undefined,
    outputs_len: usize = 0,
    binds: [MAX_BINDS]Bind = undefined,
    binds_len: usize = 0,
    startups: [MAX_STARTUPS]Text = undefined,
    startups_len: usize = 0,
    env: [MAX_ENV]EnvVar = undefined,
    env_len: usize = 0,
};

pub var state: State = .{};

/// Resolution/refresh capabilities per connected output, filled by
/// refreshOutputs(). Kept out of the JSON state because it comes from the
/// running compositor on every session.
pub var caps: [MAX_OUTPUTS]mon.OutputCaps = @splat(.{});
pub var caps_names: [MAX_OUTPUTS]Text = @splat(.{});
pub var caps_len: usize = 0;

fn resolveHome() []const u8 {
    if (home_slice.len == 0) {
        home_slice = std.mem.span(getenv("HOME") orelse "/root");
    }
    return home_slice;
}

fn initPaths() void {
    if (paths_ready) return;
    paths_ready = true;
    const home = resolveHome();
    _ = fmtz.bufPrintZ(&config_path, "{s}{s}", .{ home, CONFIG_REL }) catch {};
    _ = fmtz.bufPrintZ(&managed_path, "{s}{s}", .{ home, MANAGED_REL }) catch {};
    _ = fmtz.bufPrintZ(&json_path, "{s}{s}", .{ home, JSON_REL }) catch {};
    var dir: [MAX_PATH:0]u8 = undefined;
    _ = fmtz.bufPrintZ(&dir, "{s}/.config/niri", .{home}) catch return;
    _ = mkdir(&dir, 0o755);
    _ = fmtz.bufPrintZ(&dir, "{s}/.config/simpbar", .{home}) catch return;
    _ = mkdir(&dir, 0o755);
}

fn fileExists(path: [:0]const u8) bool {
    if (path.len == 0) return false;
    const fd = open(path, 0, 0);
    if (fd < 0) return false;
    _ = close(fd);
    return true;
}

fn readFileAll(path: [:0]const u8) ?[]u8 {
    if (path.len == 0) return null;
    const fd = open(path, 0, 0);
    if (fd < 0) return null;
    defer _ = close(fd);
    var list: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = read(fd, &chunk, chunk.len);
        if (n <= 0) break;
        list.appendSlice(gpa, chunk[0..@intCast(n)]) catch break;
        if (list.items.len > 4 * 1024 * 1024) break;
    }
    return list.toOwnedSlice(gpa) catch null;
}

fn writeFileAll(path: [:0]const u8, data: []const u8) bool {
    if (path.len == 0) return false;
    const fd = open(path, 1 | O_CREAT | O_TRUNC, 0o644);
    if (fd < 0) return false;
    defer _ = close(fd);
    var off: usize = 0;
    while (off < data.len) {
        const n = write(fd, data[off..].ptr, data.len - off);
        if (n <= 0) return false;
        off += @intCast(n);
    }
    return true;
}

fn writeFileAtomic(path: [:0]const u8, data: []const u8) bool {
    if (path.len == 0) return false;
    const dir_end = std.mem.lastIndexOfScalar(u8, path, '/') orelse return false;
    var tmp_buf: [MAX_PATH:0]u8 = undefined;
    _ = fmtz.bufPrintZ(&tmp_buf, "{s}/.simpbar-niri-tmp", .{path[0..dir_end]}) catch return false;
    if (!writeFileAll(&tmp_buf, data)) {
        _ = unlink(&tmp_buf);
        return false;
    }
    if (rename(&tmp_buf, path) != 0) {
        _ = unlink(&tmp_buf);
        return false;
    }
    return true;
}

fn appendText(list: *std.ArrayList(u8), s: []const u8) !void {
    try list.append(gpa, '"');
    for (s) |c| {
        switch (c) {
            '"' => try list.appendSlice(gpa, "\\\""),
            '\\' => try list.appendSlice(gpa, "\\\\"),
            '\n' => try list.appendSlice(gpa, "\\n"),
            '\r' => try list.appendSlice(gpa, "\\r"),
            else => try list.append(gpa, c),
        }
    }
    try list.append(gpa, '"');
}

fn appendInt(list: *std.ArrayList(u8), v: anytype) !void {
    var buf: [32]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
    try list.appendSlice(gpa, s);
}

fn appendFloat(list: *std.ArrayList(u8), v: f64) !void {
    var buf: [64]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
    try list.appendSlice(gpa, s);
}

fn appendBool(list: *std.ArrayList(u8), v: bool) !void {
    try list.appendSlice(gpa, if (v) "true" else "false");
}

fn readChoice(name: []const u8, default: []const u8) Text {
    var path_buf: [MAX_PATH:0]u8 = undefined;
    _ = fmtz.bufPrintZ(&path_buf, "{s}/.config/simpbar/{s}", .{ resolveHome(), name }) catch return blk: {
        var t = Text{};
        t.set(default);
        break :blk t;
    };
    var out = Text{};
    if (readFileAll(&path_buf)) |raw| {
        defer gpa.free(raw);
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len > 0) {
            out.set(trimmed);
            return out;
        }
    }
    out.set(default);
    return out;
}

fn addBind(key: []const u8, action: []const u8) void {
    if (state.binds_len >= MAX_BINDS) return;
    var b = &state.binds[state.binds_len];
    b.key.set(key);
    b.action.set(action);
    state.binds_len += 1;
}

fn addStartup(cmd: []const u8) void {
    if (state.startups_len >= MAX_STARTUPS) return;
    state.startups[state.startups_len].set(cmd);
    state.startups_len += 1;
}

fn addEnv(key: []const u8, value: []const u8) void {
    if (state.env_len >= MAX_ENV) return;
    var e = &state.env[state.env_len];
    e.key.set(key);
    e.value.set(value);
    state.env_len += 1;
}

fn seedDefaults(terminal: []const u8, file_manager: []const u8) void {
    state = .{};
    state.general.gaps = 16;
    state.general.border_width = 4;
    state.general.focus_ring_width = 4;
    state.general.active_color.set("#7fc8ff");
    state.general.inactive_color.set("#505050");
    state.general.prefer_no_csd = true;
    state.general.animations = true;

    addBind("Mod+Return", blk: {
        var b: [96]u8 = undefined;
        break :blk std.fmt.bufPrint(&b, "spawn \"{s}\"", .{terminal}) catch "spawn \"foot\"";
    });
    addBind("Mod+E", blk: {
        var b: [96]u8 = undefined;
        break :blk std.fmt.bufPrint(&b, "spawn \"{s}\"", .{file_manager}) catch "spawn \"nautilus\"";
    });
    addBind("Mod+Space", "spawn \"appdrawer\"");
    addBind("Mod+Shift+Space", "spawn \"rofi\" \"-show\" \"run\"");
    addBind("Mod+W", "spawn-sh \"pkill -x simpbar; simpbar &\"");
    addBind("Mod+Tab", "spawn \"appdrawer\"");
    addBind("Mod+Shift+Tab", "spawn \"appdrawer\" \"wallpapers\"");
    addBind("Mod+Shift+S", "spawn \"simpbar-config\"");
    addBind("Mod+Shift+Q", "spawn \"appdrawer\" \"power\"");
    addBind("Mod+Q", "close-window");
    addBind("Alt+W", "toggle-overview");
    addBind("Mod+Shift+K", "show-hotkey-overlay");

    addBind("Mod+1", "focus-workspace 1");
    addBind("Mod+2", "focus-workspace 2");
    addBind("Mod+3", "focus-workspace 3");
    addBind("Mod+4", "focus-workspace 4");
    addBind("Mod+5", "focus-workspace 5");
    addBind("Mod+6", "focus-workspace 6");
    addBind("Mod+7", "focus-workspace 7");
    addBind("Mod+8", "focus-workspace 8");
    addBind("Mod+9", "focus-workspace 9");
    addBind("Mod+Ctrl+1", "move-column-to-workspace 1");
    addBind("Mod+Ctrl+2", "move-column-to-workspace 2");
    addBind("Mod+Ctrl+3", "move-column-to-workspace 3");
    addBind("Mod+Ctrl+4", "move-column-to-workspace 4");
    addBind("Mod+Ctrl+5", "move-column-to-workspace 5");
    addBind("Mod+Ctrl+6", "move-column-to-workspace 6");
    addBind("Mod+Ctrl+7", "move-column-to-workspace 7");
    addBind("Mod+Ctrl+8", "move-column-to-workspace 8");
    addBind("Mod+Ctrl+9", "move-column-to-workspace 9");

    addBind("Mod+Left", "focus-column-left");
    addBind("Mod+Right", "focus-column-right");
    addBind("Mod+Up", "focus-window-up");
    addBind("Mod+Down", "focus-window-down");
    addBind("Mod+Shift+Left", "move-column-left");
    addBind("Mod+Shift+Right", "move-column-right");
    addBind("Mod+F", "maximize-column");
    addBind("Mod+Shift+F", "fullscreen-window");
    addBind("Mod+V", "toggle-window-floating");
    addBind("Mod+R", "switch-preset-column-width");
    addBind("Mod+Minus", "set-column-width \"-10%\"");
    addBind("Mod+Equal", "set-column-width \"+10%\"");

    addBind("XF86AudioRaiseVolume", "spawn-sh \"wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+\"");
    addBind("XF86AudioLowerVolume", "spawn-sh \"wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-\"");
    addBind("XF86AudioMute", "spawn-sh \"wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle\"");
    addBind("XF86AudioPlay", "spawn-sh \"playerctl play-pause\"");
    addBind("XF86AudioNext", "spawn-sh \"playerctl next\"");
    addBind("XF86AudioPrev", "spawn-sh \"playerctl previous\"");
    addBind("XF86MonBrightnessUp", "spawn-sh \"brightnessctl -e4 -n2 set 5%+\"");
    addBind("XF86MonBrightnessDown", "spawn-sh \"brightnessctl -e4 -n2 set 5%-\"");
    addBind("Print", "spawn \"niri\" \"msg\" \"action\" \"screenshot\"");

    addStartup("simpbar");
    addStartup("appdrawer start");
    addStartup("swaync");
    addStartup("simpbar-welcome");
    addStartup("simpbar-restore-wallpaper");
    addStartup("simpbar-shell");
    addStartup("wl-paste --watch cliphist store");
    addStartup("/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1");
    addStartup("easyeffects --gapplication-service");

    var path_buf: [512]u8 = undefined;
    const path_value = std.fmt.bufPrint(&path_buf, "{s}/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", .{resolveHome()}) catch "/usr/local/bin:/usr/bin:/bin";
    addEnv("PATH", path_value);
    addEnv("QT_QPA_PLATFORMTHEME", "qt6ct");
    addEnv("XCURSOR_THEME", "Bibata-Modern-Ice");
    addEnv("XCURSOR_SIZE", "24");
}

pub fn loadOrInit() void {
    if (state_loaded) return;
    state_loaded = true;
    initPaths();
    var terminal_buf = readChoice("terminal-choice", "foot");
    var file_manager_buf = readChoice("file-manager-choice", "nautilus");
    const raw = readFileAll(&json_path) orelse {
        seedDefaults(terminal_buf.slice(), file_manager_buf.slice());
        return;
    };
    defer gpa.free(raw);
    seedDefaults(terminal_buf.slice(), file_manager_buf.slice());
    loadStateFromDisk(raw);
}

fn optStr(obj: std.json.ObjectMap, key: []const u8) []const u8 {
    const v = obj.get(key) orelse return "";
    return switch (v) {
        .string => |s| s,
        else => "",
    };
}

fn optInt(obj: std.json.ObjectMap, key: []const u8, default: i64) i64 {
    const v = obj.get(key) orelse return default;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => default,
    };
}

fn optFloat(obj: std.json.ObjectMap, key: []const u8, default: f64) f64 {
    const v = obj.get(key) orelse return default;
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => default,
    };
}

fn optBool(obj: std.json.ObjectMap, key: []const u8, default: bool) bool {
    const v = obj.get(key) orelse return default;
    return switch (v) {
        .bool => |b| b,
        else => default,
    };
}

fn loadStateFromDisk(raw: []const u8) void {
    const tree = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return;
    defer tree.deinit();
    const root = tree.value;
    if (root != .object) return;

    if (root.object.get("general")) |gv| {
        if (gv == .object) {
            state.general.gaps = @intCast(@max(optInt(gv.object, "gaps", 16), 0));
            state.general.border_width = @intCast(@max(optInt(gv.object, "border_width", 4), 0));
            state.general.focus_ring_width = @intCast(@max(optInt(gv.object, "focus_ring_width", 4), 0));
            state.general.active_color.set(optStr(gv.object, "active_color"));
            if (state.general.active_color.isEmpty()) state.general.active_color.set("#7fc8ff");
            state.general.inactive_color.set(optStr(gv.object, "inactive_color"));
            if (state.general.inactive_color.isEmpty()) state.general.inactive_color.set("#505050");
            state.general.prefer_no_csd = optBool(gv.object, "prefer_no_csd", true);
            state.general.animations = optBool(gv.object, "animations", true);
        }
    }

    state.outputs_len = 0;
    if (root.object.get("outputs")) |ov| {
        if (ov == .array) {
            for (ov.array.items) |item| {
                if (item != .object or state.outputs_len >= MAX_OUTPUTS) continue;
                var o = &state.outputs[state.outputs_len];
                o.* = .{};
                o.name.set(optStr(item.object, "name"));
                o.enabled = optBool(item.object, "enabled", true);
                o.mode_w = @intCast(@max(optInt(item.object, "mode_w", 0), 0));
                o.mode_h = @intCast(@max(optInt(item.object, "mode_h", 0), 0));
                o.mode_hz = @max(optFloat(item.object, "mode_hz", 0), 0);
                o.scale = @max(optFloat(item.object, "scale", 1.0), 0.1);
                o.x = @intCast(optInt(item.object, "x", 0));
                o.y = @intCast(optInt(item.object, "y", 0));
                o.transform = Transform.fromKdl(optStr(item.object, "transform"));
                state.outputs_len += 1;
            }
        }
    }

    state.binds_len = 0;
    if (root.object.get("binds")) |bv| {
        if (bv == .array) {
            for (bv.array.items) |item| {
                if (item != .object or state.binds_len >= MAX_BINDS) continue;
                const key = optStr(item.object, "key");
                const action = optStr(item.object, "action");
                if (key.len == 0) continue;
                var b = &state.binds[state.binds_len];
                b.key.set(key);
                b.action.set(action);
                state.binds_len += 1;
            }
        }
    }

    state.startups_len = 0;
    if (root.object.get("startups")) |sv| {
        if (sv == .array) {
            for (sv.array.items) |item| {
                if (item != .string or state.startups_len >= MAX_STARTUPS) continue;
                if (item.string.len == 0) continue;
                state.startups[state.startups_len].set(item.string);
                state.startups_len += 1;
            }
        }
    }

    state.env_len = 0;
    if (root.object.get("env")) |ev| {
        if (ev == .array) {
            for (ev.array.items) |item| {
                if (item != .object or state.env_len >= MAX_ENV) continue;
                const k = optStr(item.object, "key");
                if (k.len == 0) continue;
                var e = &state.env[state.env_len];
                e.key.set(k);
                e.value.set(optStr(item.object, "value"));
                state.env_len += 1;
            }
        }
    }
}

fn buildStateJson() ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);

    try list.appendSlice(gpa, "{\"general\":{");
    try list.appendSlice(gpa, "\"gaps\":");
    try appendInt(&list, state.general.gaps);
    try list.appendSlice(gpa, ",\"border_width\":");
    try appendInt(&list, state.general.border_width);
    try list.appendSlice(gpa, ",\"focus_ring_width\":");
    try appendInt(&list, state.general.focus_ring_width);
    try list.appendSlice(gpa, ",\"active_color\":");
    try appendText(&list, state.general.active_color.slice());
    try list.appendSlice(gpa, ",\"inactive_color\":");
    try appendText(&list, state.general.inactive_color.slice());
    try list.appendSlice(gpa, ",\"prefer_no_csd\":");
    try appendBool(&list, state.general.prefer_no_csd);
    try list.appendSlice(gpa, ",\"animations\":");
    try appendBool(&list, state.general.animations);
    try list.appendSlice(gpa, "},\"outputs\":[");
    for (state.outputs[0..state.outputs_len], 0..) |*o, i| {
        if (i != 0) try list.append(gpa, ',');
        try list.appendSlice(gpa, "{\"name\":");
        try appendText(&list, o.name.slice());
        try list.appendSlice(gpa, ",\"enabled\":");
        try appendBool(&list, o.enabled);
        try list.appendSlice(gpa, ",\"mode_w\":");
        try appendInt(&list, o.mode_w);
        try list.appendSlice(gpa, ",\"mode_h\":");
        try appendInt(&list, o.mode_h);
        try list.appendSlice(gpa, ",\"mode_hz\":");
        try appendFloat(&list, o.mode_hz);
        try list.appendSlice(gpa, ",\"scale\":");
        try appendFloat(&list, o.scale);
        try list.appendSlice(gpa, ",\"transform\":");
        try appendText(&list, o.transform.kdlName());
        try list.appendSlice(gpa, ",\"x\":");
        try appendInt(&list, o.x);
        try list.appendSlice(gpa, ",\"y\":");
        try appendInt(&list, o.y);
        try list.append(gpa, '}');
    }
    try list.appendSlice(gpa, "],\"binds\":[");
    for (state.binds[0..state.binds_len], 0..) |*b, i| {
        if (i != 0) try list.append(gpa, ',');
        try list.appendSlice(gpa, "{\"key\":");
        try appendText(&list, b.key.slice());
        try list.appendSlice(gpa, ",\"action\":");
        try appendText(&list, b.action.slice());
        try list.append(gpa, '}');
    }
    try list.appendSlice(gpa, "],\"startups\":[");
    for (state.startups[0..state.startups_len], 0..) |*s, i| {
        if (i != 0) try list.append(gpa, ',');
        try appendText(&list, s.slice());
    }
    try list.appendSlice(gpa, "],\"env\":[");
    for (state.env[0..state.env_len], 0..) |*e, i| {
        if (i != 0) try list.append(gpa, ',');
        try list.appendSlice(gpa, "{\"key\":");
        try appendText(&list, e.key.slice());
        try list.appendSlice(gpa, ",\"value\":");
        try appendText(&list, e.value.slice());
        try list.append(gpa, '}');
    }
    try list.appendSlice(gpa, "]}\n");
    return list.toOwnedSlice(gpa);
}

fn kdlQuote(list: *std.ArrayList(u8), s: []const u8) !void {
    try list.append(gpa, '"');
    for (s) |c| {
        switch (c) {
            '"' => try list.appendSlice(gpa, "\\\""),
            '\\' => try list.appendSlice(gpa, "\\\\"),
            '\n' => try list.appendSlice(gpa, "\\n"),
            else => try list.append(gpa, c),
        }
    }
    try list.append(gpa, '"');
}

fn appendMode(list: *std.ArrayList(u8), o: *const Output) !void {
    if (o.mode_w == 0 or o.mode_h == 0) return;
    var buf: [64]u8 = undefined;
    const s = if (o.mode_hz > 0)
        std.fmt.bufPrint(&buf, "{d}x{d}@{d:.3}", .{ o.mode_w, o.mode_h, o.mode_hz }) catch return
    else
        std.fmt.bufPrint(&buf, "{d}x{d}", .{ o.mode_w, o.mode_h }) catch return;
    try list.appendSlice(gpa, "        mode ");
    try kdlQuote(list, s);
    try list.append(gpa, '\n');
}

fn buildManagedKdl() ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);

    try list.appendSlice(gpa, "// Generated by simpbar-config. Edit values in Simpbar Config.\n");
    try list.appendSlice(gpa, "// Manual additions belong in config.kdl, which includes this file.\n\n");

    try list.appendSlice(gpa, "input {\n    keyboard {\n        xkb {\n        }\n    }\n    touchpad {\n        tap\n        natural-scroll\n    }\n}\n\n");
    try list.appendSlice(gpa, "hotkey-overlay {\n    skip-at-startup\n}\n\n");
    try list.appendSlice(gpa, "screenshot-path \"~/Pictures/Screenshots/Screenshot from %Y-%m-%d %H-%M-%S.png\"\n\n");

    try list.appendSlice(gpa, "layout {\n");
    var nbuf: [64]u8 = undefined;
    try list.appendSlice(gpa, "    gaps ");
    try list.appendSlice(gpa, std.fmt.bufPrint(&nbuf, "{d}", .{state.general.gaps}) catch "16");
    try list.appendSlice(gpa, "\n    center-focused-column \"never\"\n    default-column-width {\n        proportion 0.5\n    }\n");
    try list.appendSlice(gpa, "    focus-ring {\n        width ");
    try list.appendSlice(gpa, std.fmt.bufPrint(&nbuf, "{d}", .{state.general.focus_ring_width}) catch "4");
    try list.appendSlice(gpa, "\n        active-color ");
    try kdlQuote(&list, state.general.active_color.slice());
    try list.appendSlice(gpa, "\n        inactive-color ");
    try kdlQuote(&list, state.general.inactive_color.slice());
    try list.appendSlice(gpa, "\n    }\n    border {\n        width ");
    try list.appendSlice(gpa, std.fmt.bufPrint(&nbuf, "{d}", .{state.general.border_width}) catch "4");
    try list.appendSlice(gpa, "\n        active-color ");
    try kdlQuote(&list, state.general.active_color.slice());
    try list.appendSlice(gpa, "\n        inactive-color ");
    try kdlQuote(&list, state.general.inactive_color.slice());
    try list.appendSlice(gpa, "\n    }\n}\n\n");

    if (state.general.prefer_no_csd) {
        try list.appendSlice(gpa, "prefer-no-csd\n\n");
    }
    if (!state.general.animations) {
        try list.appendSlice(gpa, "animations {\n    off\n}\n\n");
    }

    for (state.outputs[0..state.outputs_len]) |*o| {
        if (o.name.isEmpty()) continue;
        try list.appendSlice(gpa, "output ");
        try kdlQuote(&list, o.name.slice());
        try list.appendSlice(gpa, " {\n");
        if (!o.enabled) {
            try list.appendSlice(gpa, "        off\n");
        } else {
            try appendMode(&list, o);
            try list.appendSlice(gpa, "        scale ");
            try appendFloat(&list, o.scale);
            try list.append(gpa, '\n');
            try list.appendSlice(gpa, "        transform ");
            try kdlQuote(&list, o.transform.kdlName());
            try list.append(gpa, '\n');
            try list.appendSlice(gpa, "        position x=");
            try appendInt(&list, o.x);
            try list.appendSlice(gpa, " y=");
            try appendInt(&list, o.y);
            try list.append(gpa, '\n');
        }
        try list.appendSlice(gpa, "}\n\n");
    }

    for (state.startups[0..state.startups_len]) |*s| {
        if (s.isEmpty()) continue;
        try list.appendSlice(gpa, "spawn-sh-at-startup ");
        try kdlQuote(&list, s.slice());
        try list.append(gpa, '\n');
    }
    if (state.startups_len > 0) try list.append(gpa, '\n');

    if (state.env_len > 0) {
        try list.appendSlice(gpa, "environment {\n");
        for (state.env[0..state.env_len]) |*e| {
            if (e.key.isEmpty()) continue;
            try list.appendSlice(gpa, "    ");
            try list.appendSlice(gpa, e.key.slice());
            try list.append(gpa, ' ');
            try kdlQuote(&list, e.value.slice());
            try list.append(gpa, '\n');
        }
        try list.appendSlice(gpa, "}\n\n");
    }

    try list.appendSlice(gpa, "binds {\n");
    for (state.binds[0..state.binds_len]) |*b| {
        if (b.key.isEmpty() or b.action.isEmpty()) continue;
        try list.appendSlice(gpa, "    ");
        try list.appendSlice(gpa, b.key.slice());
        try list.appendSlice(gpa, " { ");
        try list.appendSlice(gpa, b.action.slice());
        try list.appendSlice(gpa, "; }\n");
    }
    try list.appendSlice(gpa, "}\n");
    return list.toOwnedSlice(gpa);
}

/// Writes niri.json + simpbar.kdl and ensures config.kdl includes the managed
/// file. Returns true only if all three succeeded.
pub fn saveAll() bool {
    initPaths();
    const json = buildStateJson() catch return false;
    defer gpa.free(json);
    if (!writeFileAtomic(&json_path, json)) return false;

    const kdl = buildManagedKdl() catch return false;
    defer gpa.free(kdl);
    if (!writeFileAtomic(&managed_path, kdl)) return false;

    return ensureBootstrapped();
}

/// Adds `include "simpbar.kdl"` to config.kdl if it is missing, creating the
/// file with that line when it doesn't exist. Never rewrites existing content.
pub fn ensureBootstrapped() bool {
    if (bootstrapped) return true;
    initPaths();
    // A config.kdl with an include needs the included file to exist, even
    // before the user edits anything. Never overwrite an existing managed
    // file (it may already carry the installer's terminal/file-manager picks).
    if (!fileExists(&managed_path)) {
        const kdl = buildManagedKdl() catch return false;
        defer gpa.free(kdl);
        if (!writeFileAll(&managed_path, kdl)) return false;
    }
    const raw = readFileAll(&config_path) orelse {
        const fresh = "// Simpbar-managed Niri config.\n// Extra manual settings can be added below.\n" ++ INCLUDE_LINE ++ "\n";
        bootstrapped = writeFileAll(&config_path, fresh);
        return bootstrapped;
    };
    defer gpa.free(raw);
    if (std.mem.indexOf(u8, raw, INCLUDE_LINE) != null) {
        bootstrapped = true;
        return true;
    }

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    buf.appendSlice(gpa, raw) catch return false;
    if (buf.items.len > 0 and buf.items[buf.items.len - 1] != '\n') {
        buf.append(gpa, '\n') catch return false;
    }
    buf.appendSlice(gpa, "\n// Simpbar-managed Niri settings:\n" ++ INCLUDE_LINE ++ "\n") catch return false;
    bootstrapped = writeFileAtomic(&config_path, buf.items);
    return bootstrapped;
}

pub fn reloadNiri() bool {
    return runQuiet(&.{ "niri", "msg", "action", "load-config-file" }, 3000);
}

fn runQuiet(argv: []const []const u8, timeout_ms: i32) bool {
    if (argv.len == 0 or argv.len > 12) return false;
    var fds: [2]c_int = undefined;
    if (pipe(&fds) != 0) return false;
    _ = close(fds[0]);
    _ = close(fds[1]);
    const pid = libc_proc.fork();
    if (pid < 0) return false;
    if (pid == 0) {
        var buf: [13]?[*:0]const u8 = undefined;
        buf[0] = "/usr/bin/env";
        var z: [12][MAX_PATH]u8 = undefined;
        for (argv, 0..) |a, i| {
            const n = @min(a.len, MAX_PATH - 1);
            @memcpy(z[i][0..n], a[0..n]);
            z[i][n] = 0;
            buf[i + 1] = z[i][0..n :0].ptr;
        }
        buf[argv.len + 1] = null;
        _ = std.c.execve("/usr/bin/env", @ptrCast(&buf), std.c.environ);
        std.c._exit(127);
    }
    var status: c_int = undefined;
    _ = waitpid(pid, &status, 0);
    _ = timeout_ms; // waitpid bound is deliberate: niri msg is short-lived
    return true;
}

/// Runs a argv and returns stdout (page allocator). Mirrors
/// hyprland.captureOutput, used for `niri msg --json outputs`.
fn captureOutput(argv: []const []const u8, timeout_ms: i32) ?[]u8 {
    if (argv.len == 0 or argv.len > 12) return null;
    var fds: [2]c_int = undefined;
    if (pipe(&fds) != 0) return null;
    const read_fd = fds[0];
    const write_fd = fds[1];

    const pid = libc_proc.fork();
    if (pid < 0) {
        _ = close(read_fd);
        _ = close(write_fd);
        return null;
    }
    if (pid == 0) {
        _ = close(read_fd);
        _ = dup2(write_fd, 1);
        _ = close(write_fd);
        var buf: [13]?[*:0]const u8 = undefined;
        buf[0] = "/usr/bin/env";
        var z: [12][MAX_PATH]u8 = undefined;
        for (argv, 0..) |a, i| {
            const n = @min(a.len, MAX_PATH - 1);
            @memcpy(z[i][0..n], a[0..n]);
            z[i][n] = 0;
            buf[i + 1] = z[i][0..n :0].ptr;
        }
        buf[argv.len + 1] = null;
        _ = std.c.execve("/usr/bin/env", @ptrCast(&buf), std.c.environ);
        std.c._exit(127);
    }
    _ = close(write_fd);

    var list: std.ArrayList(u8) = .empty;
    var chunk: [1024]u8 = undefined;
    var timed_out = false;
    while (true) {
        var pfd = [1]PollFd{.{ .fd = read_fd, .events = POLLIN, .revents = 0 }};
        const pr = poll(&pfd, 1, timeout_ms);
        if (pr <= 0) {
            timed_out = true;
            break;
        }
        const n = read(read_fd, &chunk, chunk.len);
        if (n <= 0) break;
        list.appendSlice(gpa, chunk[0..@intCast(n)]) catch {
            timed_out = true;
            break;
        };
        if (list.items.len > 2 * 1024 * 1024) break;
    }
    _ = close(read_fd);
    if (timed_out) {
        _ = kill(pid, 9);
        var status: c_int = undefined;
        _ = waitpid(pid, &status, 0);
        list.deinit(gpa);
        return null;
    }
    var status: c_int = undefined;
    _ = waitpid(pid, &status, 0);
    return list.toOwnedSlice(gpa) catch null;
}

fn findOutput(name: []const u8) ?*Output {
    for (state.outputs[0..state.outputs_len]) |*o| {
        if (std.mem.eql(u8, o.name.slice(), name)) return o;
    }
    return null;
}

pub fn capsFor(name: []const u8) ?*const mon.OutputCaps {
    for (caps_names[0..caps_len], 0..) |*n, i| {
        if (std.mem.eql(u8, n.slice(), name)) return &caps[i];
    }
    return null;
}

/// Queries the running compositor and merges current modes, logical positions
/// and scale into state.outputs, plus full mode capabilities for the page.
pub fn refreshOutputs() bool {
    initPaths();
    const raw = captureOutput(&.{ "niri", "msg", "--json", "outputs" }, 3000) orelse return false;
    defer gpa.free(raw);
    const tree = std.json.parseFromSlice(std.json.Value, gpa, raw, .{}) catch return false;
    defer tree.deinit();
    if (tree.value != .object) return false;

    caps_len = 0;
    for (tree.value.object.keys(), tree.value.object.values()) |name, val| {
        if (caps_len >= MAX_OUTPUTS) break;
        if (val != .object) continue;
        caps_names[caps_len].set(name);
        caps[caps_len] = .{};
        const obj = val.object;
        const current_idx: ?usize = if (obj.get("current_mode")) |cm| blk: {
            if (cm == .integer and cm.integer >= 0) break :blk @intCast(cm.integer);
            break :blk null;
        } else null;
        var current_w: u32 = 0;
        var current_h: u32 = 0;
        var current_hz: f64 = 0;
        if (obj.get("modes")) |mv| {
            if (mv == .array) {
                for (mv.array.items, 0..) |mi, mi_idx| {
                    if (mi != .object) continue;
                    const w: i32 = @intCast(@max(optInt(mi.object, "width", 0), 0));
                    const h: i32 = @intCast(@max(optInt(mi.object, "height", 0), 0));
                    const hz = @as(f64, @floatFromInt(optInt(mi.object, "refresh_rate", 0))) / 1000.0;
                    caps[caps_len].addMode(w, h, hz);
                    if (current_idx != null and mi_idx == current_idx.?) {
                        current_w = @intCast(@max(w, 0));
                        current_h = @intCast(@max(h, 0));
                        current_hz = hz;
                    }
                }
            }
        }
        caps[caps_len].sortModes();
        const logical = if (obj.get("logical")) |lv| lv else null;

        const o = findOutput(name) orelse blk: {
            if (state.outputs_len >= MAX_OUTPUTS) break :blk null;
            var new_o = &state.outputs[state.outputs_len];
            new_o.* = .{};
            new_o.name.set(name);
            state.outputs_len += 1;
            break :blk new_o;
        };
        if (o) |out| {
            out.enabled = current_idx != null;
            if (current_idx != null) {
                if (current_w > 0 and current_h > 0) {
                    out.mode_w = current_w;
                    out.mode_h = current_h;
                }
                if (current_hz > 0) out.mode_hz = current_hz;
            }
            if (logical) |lv| {
                if (lv == .object) {
                    out.x = @intCast(optInt(lv.object, "x", out.x));
                    out.y = @intCast(optInt(lv.object, "y", out.y));
                    out.scale = @max(optFloat(lv.object, "scale", out.scale), 0.1);
                }
            }
        }
        caps_len += 1;
    }
    return true;
}

/// Destroys the managed state and re-seeds defaults + detected outputs.
pub fn resetToDefaults() void {
    initPaths();
    var terminal_buf = readChoice("terminal-choice", "foot");
    var file_manager_buf = readChoice("file-manager-choice", "nautilus");
    seedDefaults(terminal_buf.slice(), file_manager_buf.slice());
    _ = refreshOutputs();
    _ = saveAll();
}

pub fn addOutput(name: []const u8) void {
    if (state.outputs_len >= MAX_OUTPUTS) return;
    var o = &state.outputs[state.outputs_len];
    o.* = .{};
    o.name.set(name);
    o.enabled = true;
    state.outputs_len += 1;
}

pub fn removeOutput(idx: usize) void {
    if (idx >= state.outputs_len) return;
    var i = idx;
    while (i + 1 < state.outputs_len) : (i += 1) state.outputs[i] = state.outputs[i + 1];
    state.outputs_len -= 1;
}

pub fn addBindRow() void {
    if (state.binds_len >= MAX_BINDS) return;
    var b = &state.binds[state.binds_len];
    b.key.set("Mod+");
    b.action.set("spawn \"\"");
    state.binds_len += 1;
}

pub fn removeBind(idx: usize) void {
    if (idx >= state.binds_len) return;
    var i = idx;
    while (i + 1 < state.binds_len) : (i += 1) state.binds[i] = state.binds[i + 1];
    state.binds_len -= 1;
}

pub fn addStartupRow() void {
    if (state.startups_len >= MAX_STARTUPS) return;
    state.startups[state.startups_len].set("");
    state.startups_len += 1;
}

pub fn removeStartup(idx: usize) void {
    if (idx >= state.startups_len) return;
    var i = idx;
    while (i + 1 < state.startups_len) : (i += 1) state.startups[i] = state.startups[i + 1];
    state.startups_len -= 1;
}

pub fn addEnvRow() void {
    if (state.env_len >= MAX_ENV) return;
    var e = &state.env[state.env_len];
    e.key.set("KEY");
    e.value.set("");
    state.env_len += 1;
}

pub fn removeEnv(idx: usize) void {
    if (idx >= state.env_len) return;
    var i = idx;
    while (i + 1 < state.env_len) : (i += 1) state.env[i] = state.env[i + 1];
    state.env_len -= 1;
}

/// Switches a workspace by index on a named output. Niri's indices are
/// per-output, so focus the monitor first when one is known.
pub fn focusWorkspace(idx: u8, output: []const u8) bool {
    if (output.len > 0) {
        var out_buf: [256]u8 = undefined;
        const out_req = std.fmt.bufPrint(&out_buf, "{{\"Action\":{{\"FocusMonitor\":{{\"output\":\"{s}\"}}}}}}", .{output}) catch return false;
        _ = runQuiet(&.{ "niri", "msg", "raw-request", out_req }, 2000);
    }
    var buf: [256]u8 = undefined;
    const req = std.fmt.bufPrint(&buf, "{{\"Action\":{{\"FocusWorkspace\":{{\"reference\":{{\"Index\":{d}}}}}}}}}}", .{idx}) catch return false;
    return runQuiet(&.{ "niri", "msg", "raw-request", req }, 2000);
}
