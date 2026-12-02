// Simpbar Config — Hyprland settings pages (the "Hyprland" section of the
// navigation sidebar). Every page reads/writes hyprland.zig's in-memory
// model (hypr.state), which hyprland.zig persists to
// ~/.config/simpbar/hyprland.json and renders into the managed Lua snippet
// (~/.config/hypr/hyprland-simpbar.lua). Every change that lands in the
// model immediately calls hypr.saveAll(), matching the Appearance tab's
// "every single change writes the config back to disk" convention.
//
// Convention notes (mirroring config_main.zig):
//   - GTK4/libadwaita is reached only through welcome_gtk.zig (+ hypr_gtk.zig's
//     extra bindings), never @cImport.
//   - List pages back their rows with a plain GtkListBox ("boxed-list" CSS,
//     exactly like the Modules tab) so rows can be removed/rebuild freely —
//     AdwPreferencesGroup doesn't expose its internal listbox.
//   - Edit dialogs are AdwDialog (hypr_gtk.zig) hosting AdwPreferencesGroup
//     form rows. Fields edit the model LIVE via their notify::*/value-changed
//     signals (user_data = a stable address inside hypr.state), the "Done"
//     button just closes, and the dialog's "closed" signal rebuilds the list.
//   - Rows/buttons get stable addresses (fixed-capacity arrays in hypr.state)
//     or plain small ints as GObject user_data — never heap structs that can
//     dangle.

const std = @import("std");
const fmtz = @import("fmtz");
const gtk = @import("welcome_gtk.zig");
const hg = @import("hypr_gtk.zig");
const hypr = @import("hyprland.zig");
const desk = @import("desk_theme.zig");
const mon = @import("monitors.zig");

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

/// True when running under MangoWM — the hyprland.lua pages then show a
/// notice instead of live settings, and hypr.state is never touched.
pub var g_mango: bool = false;

// ---------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------

pub const MAX_ZBUF = 512;
pub const MAX_TITLE = 260;

/// Copies `s` into `buf` (must be >= s.len + 1) and returns it zero-terminated.
pub fn zCopy(s: []const u8, buf: []u8) [*:0]const u8 {
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return buf[0..n :0].ptr;
}

/// bufPrintZ wrapper returning a zero-terminated pointer ("" on overflow).
pub fn fmtZ(buf: []u8, comptime fmt: []const u8, args: anytype) [*:0]const u8 {
    const s = fmtz.bufPrintZ(buf, fmt, args) catch return "";
    return s.ptr;
}

pub fn pageBox() *gtk.GtkBox {
    const outer = gtk.gtk_box_new(gtk.ORIENTATION_VERTICAL, 18);
    gtk.gtk_widget_set_margin_top(@ptrCast(outer), 24);
    gtk.gtk_widget_set_margin_bottom(@ptrCast(outer), 24);
    gtk.gtk_widget_set_margin_start(@ptrCast(outer), 24);
    gtk.gtk_widget_set_margin_end(@ptrCast(outer), 24);
    return outer;
}

pub fn sectionHeading(outer: *gtk.GtkBox, title: [:0]const u8) void {
    const h = gtk.gtk_label_new(title);
    gtk.gtk_widget_add_css_class(@ptrCast(h), "heading");
    gtk.gtk_label_set_xalign(h, 0);
    gtk.gtk_box_append(outer, @ptrCast(h));
}

pub fn newListBox() *gtk.GtkListBox {
    const lb = gtk.gtk_list_box_new();
    gtk.gtk_widget_add_css_class(@ptrCast(lb), "boxed-list");
    return lb;
}

pub fn appendActionButton(parent: *gtk.GtkBox, label: [:0]const u8, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    const row = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 0);
    gtk.gtk_widget_set_halign(@ptrCast(row), gtk.ALIGN_CENTER);
    gtk.gtk_widget_set_margin_top(@ptrCast(row), 6);
    const btn = gtk.gtk_button_new_with_label(label);
    gtk.gtk_widget_add_css_class(@ptrCast(btn), "suggested-action");
    _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", cb, user_data, null, 0);
    gtk.gtk_box_append(row, @ptrCast(btn));
    gtk.gtk_box_append(parent, @ptrCast(row));
}

pub fn addRowButton(row: *gtk.AdwActionRow, label: [:0]const u8, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    const btn = gtk.gtk_button_new_with_label(label);
    gtk.gtk_widget_set_valign(@ptrCast(btn), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", cb, user_data, null, 0);
    gtk.adw_action_row_add_suffix(row, @ptrCast(btn));
}

pub fn addRowSwitch(row: *gtk.AdwActionRow, active: bool, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    const sw = gtk.gtk_switch_new();
    gtk.gtk_switch_set_active(sw, if (active) 1 else 0);
    gtk.gtk_widget_set_valign(@ptrCast(sw), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(sw), "notify::active", cb, user_data, null, 0);
    gtk.adw_action_row_add_suffix(row, @ptrCast(sw));
}

// Hex <-> GdkRGBA (accepts "#rrggbb", "#rrggbbaa", "0xrrggbbaa").
pub fn hexToRgba(hex: []const u8) ?gtk.GdkRGBA {
    var strip = hex;
    if (strip.len > 0 and strip[0] == '#') {
        strip = strip[1..];
    } else if (std.mem.startsWith(u8, strip, "0x")) {
        strip = strip[2..];
    }
    if (strip.len != 6 and strip.len != 8) return null;
    const v = std.fmt.parseInt(u32, strip, 16) catch return null;
    const alpha = if (strip.len == 8) @as(f32, @floatFromInt((v >> 24) & 0xff)) / 255.0 else 1.0;
    return .{
        .red = @as(f32, @floatFromInt((v >> 16) & 0xff)) / 255.0,
        .green = @as(f32, @floatFromInt((v >> 8) & 0xff)) / 255.0,
        .blue = @as(f32, @floatFromInt(v & 0xff)) / 255.0,
        .alpha = alpha,
    };
}

fn rgbaToHex(c: gtk.GdkRGBA, buf: []u8) []const u8 {
    const clamp = std.math.clamp;
    const r: u32 = @intFromFloat(@round(clamp(c.red, 0.0, 1.0) * 255.0));
    const g: u32 = @intFromFloat(@round(clamp(c.green, 0.0, 1.0) * 255.0));
    const b: u32 = @intFromFloat(@round(clamp(c.blue, 0.0, 1.0) * 255.0));
    return std.fmt.bufPrint(buf, "#{X:0>2}{X:0>2}{X:0>2}", .{ r, g, b }) catch "#000000";
}

/// Hyprland shadow colors keep their alpha as a trailing byte ("0xrrggbbaa"),
/// unlike border colors (plain "#rrggbb").
fn rgbaToShadowHex(c: gtk.GdkRGBA, buf: []u8) []const u8 {
    const clamp = std.math.clamp;
    const r: u32 = @intFromFloat(@round(clamp(c.red, 0.0, 1.0) * 255.0));
    const g: u32 = @intFromFloat(@round(clamp(c.green, 0.0, 1.0) * 255.0));
    const b: u32 = @intFromFloat(@round(clamp(c.blue, 0.0, 1.0) * 255.0));
    const a: u32 = @intFromFloat(@round(clamp(c.alpha, 0.0, 1.0) * 255.0));
    return std.fmt.bufPrint(buf, "0x{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ a, r, g, b }) catch "0xee1a1a1a";
}

pub fn setEntryZ(buffer: *gtk.GtkEntryBuffer, s: []const u8) void {
    var buf: [300]u8 = undefined;
    const n = @min(s.len, buf.len - 1);
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    gtk.gtk_entry_buffer_set_text(buffer, buf[0..n :0].ptr, @intCast(n));
}

pub fn entryText(entry: *gtk.GtkEntry) []const u8 {
    return std.mem.span(gtk.gtk_entry_buffer_get_text(gtk.gtk_entry_get_buffer(entry)));
}

// ---------------------------------------------------------------------
// Generic model-changing callbacks. user_data is always a stable field
// address inside hypr.state (or a static marker for enum/color targets).
// ---------------------------------------------------------------------

fn onTextChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const t: *hypr.Text = @ptrCast(@alignCast(user_data.?));
    t.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    _ = hypr.saveAll();
}

fn onIntChanged(spin: *gtk.GtkSpinButton, user_data: ?*anyopaque) callconv(.c) void {
    const v: *i32 = @ptrCast(@alignCast(user_data.?));
    v.* = gtk.gtk_spin_button_get_value_as_int(spin);
    _ = hypr.saveAll();
}

fn onFloatChanged(spin: *gtk.GtkSpinButton, user_data: ?*anyopaque) callconv(.c) void {
    const v: *f64 = @ptrCast(@alignCast(user_data.?));
    v.* = hg.gtk_spin_button_get_value(spin);
    _ = hypr.saveAll();
}

fn onBoolChanged(sw: *gtk.GtkSwitch, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const v: *bool = @ptrCast(@alignCast(user_data.?));
    v.* = gtk.gtk_switch_get_active(sw) != 0;
    _ = hypr.saveAll();
}

fn onLayoutChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const v: *hypr.LayoutChoice = @ptrCast(@alignCast(user_data.?));
    v.* = enumFromIntSafe(hypr.LayoutChoice, gtk.adw_combo_row_get_selected(row)) orelse return;
    _ = hypr.saveAll();
}

/// std.meta.intToEnum was removed in Zig 0.16; range-checked replacement.
fn enumFromIntSafe(comptime T: type, v: anytype) ?T {
    const Info = @typeInfo(T).@"enum";
    const last_name = Info.field_names[Info.field_names.len - 1];
    const max_value: i128 = @backingInt(@field(T, last_name));
    const value: i128 = @intCast(v);
    if (value < 0 or value > max_value) return null;
    return @fromBackingInt(@intCast(@as(Info.tag_type, @intCast(value))));
}

const LAYOUT_LABELS = [_][*:0]const u8{ "Master", "Dwindle", "Scrolling" };

const FOLLOW_MOUSE_LABELS = [_][*:0]const u8{ "Disabled", "Follow", "Follow + raise", "Follow + raise + ws cycle" };

fn onAccelChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const t: *hypr.Text = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    t.set(switch (idx) {
        0 => "none",
        1 => "flat",
        2 => "adaptive",
        else => "flat",
    });
    _ = hypr.saveAll();
}

const ACCEL_LABELS = [_][*:0]const u8{ "None", "Flat", "Adaptive" };

fn accelIndexOf(current: []const u8) c_uint {
    if (std.mem.eql(u8, current, "none")) return 0;
    if (std.mem.eql(u8, current, "adaptive")) return 2;
    return 1;
}

// Tri-state combos (xwayland / float_state in window rules): Any / No / Yes
// <-> stored i32 -1 / 0 / 1.
const TRISTATE_LABELS = [_][*:0]const u8{ "Any", "No", "Yes" };

fn triStateIndex(v: i32) c_uint {
    return switch (v) {
        0 => 1,
        1 => 2,
        else => 0,
    };
}

fn onTriStateChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const v: *i32 = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    v.* = switch (idx) {
        0 => -1,
        1 => 0,
        2 => 1,
        else => -1,
    };
    _ = hypr.saveAll();
}

// VRR combo (monitors): Default / Off / On / Auto <-> -1 / 0 / 1 / 2.
const VRR_LABELS = [_][*:0]const u8{ "Default", "Off", "On", "Auto" };

fn vrrIndex(v: i32) c_uint {
    const clamped = @max(@min(v, 2), -1);
    return @intCast(clamped + 1);
}

fn onVrrChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const v: *i32 = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    v.* = @as(i32, @intCast(idx)) - 1;
    _ = hypr.saveAll();
}

// Color buttons (borders + shadow).
const BorderField = enum { active_border, inactive_border, shadow_color };
var f_active_border: BorderField = .active_border;
var f_inactive_border: BorderField = .inactive_border;
var f_shadow_color: BorderField = .shadow_color;

fn onBorderColorChanged(button: *gtk.GtkColorDialogButton, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const which: *const BorderField = @ptrCast(@alignCast(user_data.?));
    const rgba = gtk.gtk_color_dialog_button_get_rgba(button).*;
    var buf: [16]u8 = undefined;
    const hex = switch (which.*) {
        .shadow_color => rgbaToShadowHex(rgba, &buf),
        else => rgbaToHex(rgba, &buf),
    };
    switch (which.*) {
        .active_border => hypr.state.general.active_border.set(hex),
        .inactive_border => hypr.state.general.inactive_border.set(hex),
        .shadow_color => hypr.state.general.shadow_color.set(hex),
    }
    _ = hypr.saveAll();
}

// ---------------------------------------------------------------------
// Form-row helpers — every one appends an AdwActionRow into an
// AdwPreferencesGroup (used for on-page rows AND inside edit dialogs).
// Each connects its signal AFTER the initial value is set so construction
// doesn't fire a spurious saveAll/rebuild.
// ---------------------------------------------------------------------

pub fn addEntryRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, initial: []const u8, width: c_int, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    const entry = gtk.gtk_entry_new();
    gtk.gtk_widget_set_size_request(@ptrCast(entry), width, -1);
    gtk.gtk_widget_set_valign(@ptrCast(entry), gtk.ALIGN_CENTER);
    const buffer = gtk.gtk_entry_get_buffer(entry);
    setEntryZ(buffer, initial);
    _ = gtk.g_signal_connect_data(@ptrCast(buffer), "notify::text", cb, user_data, null, 0);
    gtk.adw_action_row_add_suffix(row, @ptrCast(entry));
    gtk.adw_preferences_group_add(group, @ptrCast(row));
}

fn addTextRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, target: *hypr.Text, width: c_int) void {
    addEntryRow(group, title, target.slice(), width, @ptrCast(&onTextChanged), @ptrCast(target));
}

pub fn addSpinRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, min: f64, max: f64, step: f64, initial: f64, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    const spin = gtk.gtk_spin_button_new_with_range(min, max, step);
    gtk.gtk_spin_button_set_value(spin, initial);
    gtk.gtk_widget_set_valign(@ptrCast(spin), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(spin), "value-changed", cb, user_data, null, 0);
    gtk.adw_action_row_add_suffix(row, @ptrCast(spin));
    gtk.adw_preferences_group_add(group, @ptrCast(row));
}

pub fn addComboRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, labels: []const [*:0]const u8, selected: c_uint, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    var arr: [128]?[*:0]const u8 = undefined;
    const n = @min(labels.len, arr.len - 1);
    for (labels[0..n], 0..) |l, i| arr[i] = l;
    arr[n] = null;
    const row = gtk.adw_combo_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    gtk.adw_combo_row_set_model(row, @ptrCast(gtk.gtk_string_list_new(@ptrCast(&arr))));
    gtk.adw_combo_row_set_selected(row, selected);
    _ = gtk.g_signal_connect_data(@ptrCast(row), "notify::selected", cb, user_data, null, 0);
    gtk.adw_preferences_group_add(group, @ptrCast(row));
}

pub fn addSwitchRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, subtitle: [:0]const u8, active: bool, cb: gtk.GCallback, user_data: ?*anyopaque) void {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    gtk.adw_action_row_set_subtitle(row, subtitle);
    const sw = gtk.gtk_switch_new();
    gtk.gtk_switch_set_active(sw, if (active) 1 else 0);
    gtk.gtk_widget_set_valign(@ptrCast(sw), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(sw), "notify::active", cb, user_data, null, 0);
    gtk.adw_action_row_add_suffix(row, @ptrCast(sw));
    gtk.adw_preferences_group_add(group, @ptrCast(row));
}

// ---------------------------------------------------------------------
// Edit-dialog scaffolding
// ---------------------------------------------------------------------

const DIALOG_KEY = "simpbar-dialog";

fn onDialogDoneClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (gtk.g_object_get_data(@ptrCast(button), DIALOG_KEY)) |d| {
        hg.adw_dialog_close(@ptrCast(@alignCast(d)));
    }
}

pub fn addDialogFooter(box: *gtk.GtkBox, dialog: *hg.AdwDialog) void {
    const row = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 0);
    gtk.gtk_widget_set_halign(@ptrCast(row), gtk.ALIGN_CENTER);
    gtk.gtk_widget_set_margin_top(@ptrCast(row), 12);
    const btn = gtk.gtk_button_new_with_label("Done");
    gtk.gtk_widget_add_css_class(@ptrCast(btn), "suggested-action");
    gtk.g_object_set_data(@ptrCast(btn), DIALOG_KEY, @ptrCast(dialog));
    _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", @ptrCast(&onDialogDoneClicked), null, null, 0);
    gtk.gtk_box_append(row, @ptrCast(btn));
    gtk.gtk_box_append(box, @ptrCast(row));
}

pub fn newDialogBox() *gtk.GtkBox {
    const content = gtk.gtk_box_new(gtk.ORIENTATION_VERTICAL, 12);
    gtk.gtk_widget_set_margin_top(@ptrCast(content), 12);
    gtk.gtk_widget_set_margin_bottom(@ptrCast(content), 12);
    gtk.gtk_widget_set_margin_start(@ptrCast(content), 12);
    gtk.gtk_widget_set_margin_end(@ptrCast(content), 12);
    return content;
}

pub fn presentDialog(parent: *anyopaque, title: [:0]const u8, content: *gtk.GtkBox, on_closed: gtk.GCallback) void {
    const d = hg.adw_dialog_new();
    hg.adw_dialog_set_title(d, title);
    hg.adw_dialog_set_content_width(d, 560);
    hg.adw_dialog_set_child(d, @ptrCast(content));
    _ = gtk.g_signal_connect_data(@ptrCast(d), "closed", on_closed, null, null, 0);
    addDialogFooter(content, d);
    hg.adw_dialog_present(d, parent);
}

// ---------------------------------------------------------------------
// Array mutation helpers (fixed-capacity model arrays)
// ---------------------------------------------------------------------

pub fn removeAt(comptime T: type, arr: [*]T, len: *usize, idx: usize) void {
    if (idx >= len.*) return;
    var i = idx;
    while (i + 1 < len.*) : (i += 1) arr[i] = arr[i + 1];
    len.* -= 1;
}

fn pushAt(comptime T: type, arr: [*]T, max: usize, len: *usize, v: T) ?*T {
    if (len.* >= max) return null;
    arr[len.*] = v;
    len.* += 1;
    return &arr[len.* - 1];
}

// ---------------------------------------------------------------------
// Connected-monitor discovery (hyprctl monitors -j). config_main.zig has
// the same scan; this binary can't import config_main, so it's duplicated.
// ---------------------------------------------------------------------

const MAX_EXT_MONITORS = 8;
const MonitorName = struct {
    buf: [64]u8 = undefined,
    len: usize = 0,
    fn slice(self: *const MonitorName) []const u8 {
        return self.buf[0..self.len];
    }
};
var monitor_names: [MAX_EXT_MONITORS]MonitorName = undefined;
var monitor_name_count: usize = 0;

fn discoverMonitorsExternal() void {
    if (monitor_name_count != 0) return;
    const output = hypr.captureOutput(&.{ "hyprctl", "monitors", "-j" }, 3000) orelse return;
    defer std.heap.c_allocator.free(output);

    const needle = "\"name\"";
    var depth: usize = 0;
    var captured_this_object = false;
    var i: usize = 0;
    while (i < output.len) : (i += 1) {
        const c = output[i];
        if (c == '{') {
            depth += 1;
            if (depth == 1) captured_this_object = false;
            continue;
        }
        if (c == '}') {
            if (depth > 0) depth -= 1;
            continue;
        }
        if (depth != 1 or captured_this_object) continue;
        if (i + needle.len > output.len or !std.mem.eql(u8, output[i .. i + needle.len], needle)) continue;

        var j = i + needle.len;
        while (j < output.len and (output[j] == ' ' or output[j] == '\t')) : (j += 1) {}
        if (j >= output.len or output[j] != ':') continue;
        j += 1;
        while (j < output.len and (output[j] == ' ' or output[j] == '\t')) : (j += 1) {}
        if (j >= output.len or output[j] != '"') continue;
        j += 1;
        const value_start = j;
        while (j < output.len and output[j] != '"') : (j += 1) {}
        if (j >= output.len) continue;
        const value = output[value_start..j];

        captured_this_object = true;
        if (monitor_name_count < MAX_EXT_MONITORS) {
            const n = &monitor_names[monitor_name_count];
            const nn = @min(value.len, n.buf.len);
            @memcpy(n.buf[0..nn], value[0..nn]);
            n.len = nn;
            monitor_name_count += 1;
        }
        i = j;
    }
}

// ---------------------------------------------------------------------
// Cursor + GTK theme (General page). Cursor theme/size live in the
// XCURSOR_THEME / XCURSOR_SIZE env vars (written to hyprland-simpbar.lua
// like every other env) and are pushed desktop-wide through gsettings plus
// `hyprctl setcursor` for immediate effect. The dropdowns list real
// directories: ~/.cursors (then ~/.icons, XDG/system icon dirs) for
// cursors, ~/.themes (then XDG/system theme dirs) for GTK themes.
// ---------------------------------------------------------------------

fn hyprCursorTheme() []const u8 {
    if (hypr.getEnv("XCURSOR_THEME")) |v| {
        if (v.len != 0) return v;
    }
    return "Bibata-Modern-Ice";
}

fn hyprCursorSize() u32 {
    if (hypr.getEnv("XCURSOR_SIZE")) |v| {
        const n = std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t"), 10) catch null;
        if (n) |s| return std.math.clamp(s, 8, 128);
    }
    return desk.currentCursorSize();
}

fn onCursorThemeChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    const idx = gtk.adw_combo_row_get_selected(row);
    const vals = desk.cursorValues();
    if (idx >= vals.len) return;
    const name = vals[idx];
    hypr.setEnv("XCURSOR_THEME", name);
    _ = hypr.saveAll();
    desk.applyCursorTheme(name);
    desk.refreshHyprCursor(name, hyprCursorSize());
}

fn onCursorSizeChanged(spin: *gtk.GtkSpinButton, _: ?*anyopaque) callconv(.c) void {
    const size: u32 = @intCast(gtk.gtk_spin_button_get_value_as_int(spin));
    var nbuf: [16]u8 = undefined;
    const n = std.fmt.bufPrint(&nbuf, "{d}", .{size}) catch return;
    hypr.setEnv("XCURSOR_SIZE", n);
    _ = hypr.saveAll();
    desk.applyCursorSize(size);
    desk.refreshHyprCursor(hyprCursorTheme(), size);
}

fn onGtkThemeChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    const idx = gtk.adw_combo_row_get_selected(row);
    const vals = desk.gtkValues();
    if (idx >= vals.len) return;
    desk.applyGtkTheme(vals[idx]);
}

fn cursorIndexOf(current: []const u8) c_uint {
    const vals = desk.cursorValues();
    for (vals, 0..) |v, i| {
        if (std.mem.eql(u8, current, v)) return @intCast(i);
    }
    return 0;
}

fn gtkIndexOf(current: []const u8) c_uint {
    const vals = desk.gtkValues();
    for (vals, 0..) |v, i| {
        if (std.mem.eql(u8, current, v)) return @intCast(i);
    }
    return 0;
}

fn buildCursorGroup(outer: *gtk.GtkBox) void {
    desk.discoverCursors();
    const cur = hyprCursorTheme();
    desk.ensureCursorPresent(cur);
    const cursor_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(cursor_group, "Cursor");
    gtk.adw_preferences_group_set_description(cursor_group, "Cursor theme and size (XCURSOR_THEME / XCURSOR_SIZE). Drop themes into ~/.cursors to list them here.");
    const vals = desk.cursorValues();
    if (vals.len == 0) {
        gtk.gtk_box_append(outer, @ptrCast(cursor_group));
        return;
    }
    addComboRow(cursor_group, "Cursor Theme", desk.cursorLabels(), cursorIndexOf(cur), @ptrCast(&onCursorThemeChanged), null);
    addSpinRow(cursor_group, "Cursor Size (px)", 8, 128, 1, @floatFromInt(hyprCursorSize()), @ptrCast(&onCursorSizeChanged), null);
    gtk.gtk_box_append(outer, @ptrCast(cursor_group));
}

fn buildGtkThemeGroup(outer: *gtk.GtkBox) void {
    desk.discoverGtkThemes();
    var cbuf: [desk.MAX_NAME]u8 = undefined;
    const cur = desk.currentGtkThemeBuf(&cbuf);
    desk.ensureGtkPresent(cur);
    const vals = desk.gtkValues();
    const gtk_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(gtk_group, "GTK Theme");
    gtk.adw_preferences_group_set_description(gtk_group, "Theme for GTK apps (gsettings + settings.ini). Drop themes into ~/.themes to list them here.");
    if (vals.len == 0) {
        gtk.gtk_box_append(outer, @ptrCast(gtk_group));
        return;
    }
    addComboRow(gtk_group, "GTK Theme", desk.gtkLabels(), gtkIndexOf(cur), @ptrCast(&onGtkThemeChanged), null);
    gtk.gtk_box_append(outer, @ptrCast(gtk_group));
}

// ---------------------------------------------------------------------
// General page
// ---------------------------------------------------------------------

pub fn buildGeneralPage() *gtk.GtkBox {
    const outer = pageBox();

    const general_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(general_group, "General");
    gtk.adw_preferences_group_set_description(general_group, "Gaps, borders and the window layout algorithm.");
    addSpinRow(general_group, "Inner Gap (px)", 0, 64, 1, @floatFromInt(hypr.state.general.gaps_in), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.gaps_in));
    addSpinRow(general_group, "Outer Gap (px)", 0, 64, 1, @floatFromInt(hypr.state.general.gaps_out), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.gaps_out));
    addSpinRow(general_group, "Border Size (px)", 0, 16, 1, @floatFromInt(hypr.state.general.border_size), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.border_size));
    addComboRow(general_group, "Layout", &LAYOUT_LABELS, @backingInt(hypr.state.general.layout), @ptrCast(&onLayoutChanged), @ptrCast(&hypr.state.general.layout));
    addSwitchRow(general_group, "Allow Tearing", "Permit tearing (no vsync) where the window chooses to.", hypr.state.general.allow_tearing, @ptrCast(&onBoolChanged), @ptrCast(&hypr.state.general.allow_tearing));
    gtk.gtk_box_append(outer, @ptrCast(general_group));

    const decor_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(decor_group, "Decorations");
    addSpinRow(decor_group, "Rounding (px)", 0, 32, 1, @floatFromInt(hypr.state.general.rounding), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.rounding));
    addSpinRow(decor_group, "Rounding Power", 0, 10, 0.1, hypr.state.general.rounding_power, @ptrCast(&onFloatChanged), @ptrCast(&hypr.state.general.rounding_power));
    addSpinRow(decor_group, "Active Opacity", 0.1, 1, 0.05, hypr.state.general.active_opacity, @ptrCast(&onFloatChanged), @ptrCast(&hypr.state.general.active_opacity));
    addSpinRow(decor_group, "Inactive Opacity", 0.1, 1, 0.05, hypr.state.general.inactive_opacity, @ptrCast(&onFloatChanged), @ptrCast(&hypr.state.general.inactive_opacity));

    const border_row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(border_row), "Active Border Color");
    const active_dialog = gtk.gtk_color_dialog_new();
    const active_button = gtk.gtk_color_dialog_button_new(active_dialog);
    if (hexToRgba(hypr.state.general.active_border.slice())) |r| gtk.gtk_color_dialog_button_set_rgba(active_button, &r);
    gtk.gtk_widget_set_valign(@ptrCast(active_button), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(active_button), "notify::rgba", @ptrCast(&onBorderColorChanged), @ptrCast(&f_active_border), null, 0);
    gtk.adw_action_row_add_suffix(border_row, @ptrCast(active_button));
    gtk.adw_preferences_group_add(decor_group, @ptrCast(border_row));

    const inactive_row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(inactive_row), "Inactive Border Color");
    const inactive_dialog = gtk.gtk_color_dialog_new();
    const inactive_button = gtk.gtk_color_dialog_button_new(inactive_dialog);
    if (hexToRgba(hypr.state.general.inactive_border.slice())) |r| gtk.gtk_color_dialog_button_set_rgba(inactive_button, &r);
    gtk.gtk_widget_set_valign(@ptrCast(inactive_button), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(inactive_button), "notify::rgba", @ptrCast(&onBorderColorChanged), @ptrCast(&f_inactive_border), null, 0);
    gtk.adw_action_row_add_suffix(inactive_row, @ptrCast(inactive_button));
    gtk.adw_preferences_group_add(decor_group, @ptrCast(inactive_row));

    gtk.gtk_box_append(outer, @ptrCast(decor_group));

    const blur_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(blur_group, "Blur");
    addSwitchRow(blur_group, "Enable Blur", "Blur window backgrounds (\"blue\" and \"glass\" style).", hypr.state.general.blur_enabled, @ptrCast(&onBoolChanged), @ptrCast(&hypr.state.general.blur_enabled));
    addSpinRow(blur_group, "Blur Size", 0, 16, 1, @floatFromInt(hypr.state.general.blur_size), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.blur_size));
    addSpinRow(blur_group, "Blur Passes", 1, 8, 1, @floatFromInt(hypr.state.general.blur_passes), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.blur_passes));
    addSpinRow(blur_group, "Blur Vibrancy", 0, 2, 0.05, hypr.state.general.blur_vibrancy, @ptrCast(&onFloatChanged), @ptrCast(&hypr.state.general.blur_vibrancy));
    gtk.gtk_box_append(outer, @ptrCast(blur_group));

    const shadow_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(shadow_group, "Shadows");
    addSwitchRow(shadow_group, "Enable Shadows", "Window shadows (also needs shadows enabled in the compositor).", hypr.state.general.shadow_enabled, @ptrCast(&onBoolChanged), @ptrCast(&hypr.state.general.shadow_enabled));
    addSpinRow(shadow_group, "Shadow Range", 0, 32, 1, @floatFromInt(hypr.state.general.shadow_range), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.shadow_range));
    addSpinRow(shadow_group, "Shadow Render Power", 1, 8, 1, @floatFromInt(hypr.state.general.shadow_render_power), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.general.shadow_render_power));

    const shadow_color_row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(shadow_color_row), "Shadow Color");
    const shadow_dialog = gtk.gtk_color_dialog_new();
    const shadow_button = gtk.gtk_color_dialog_button_new(shadow_dialog);
    if (hexToRgba(hypr.state.general.shadow_color.slice())) |r| gtk.gtk_color_dialog_button_set_rgba(shadow_button, &r);
    gtk.gtk_widget_set_valign(@ptrCast(shadow_button), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(shadow_button), "notify::rgba", @ptrCast(&onBorderColorChanged), @ptrCast(&f_shadow_color), null, 0);
    gtk.adw_action_row_add_suffix(shadow_color_row, @ptrCast(shadow_button));
    gtk.adw_preferences_group_add(shadow_group, @ptrCast(shadow_color_row));

    gtk.gtk_box_append(outer, @ptrCast(shadow_group));

    const input_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(input_group, "Input");
    addTextRow(input_group, "Keyboard Layout", &hypr.state.input.kb_layout, 120);
    addTextRow(input_group, "Keyboard Variant", &hypr.state.input.kb_variant, 120);
    addComboRow(input_group, "Mouse Follows", &FOLLOW_MOUSE_LABELS, @intCast(hypr.state.input.follow_mouse), @ptrCast(&onIntChanged), @ptrCast(&hypr.state.input.follow_mouse));
    addComboRow(input_group, "Mouse Acceleration", &ACCEL_LABELS, accelIndexOf(hypr.state.input.accel_profile.slice()), @ptrCast(&onAccelChanged), @ptrCast(&hypr.state.input.accel_profile));
    addSpinRow(input_group, "Mouse Sensitivity", -1, 1, 0.05, hypr.state.input.sensitivity, @ptrCast(&onFloatChanged), @ptrCast(&hypr.state.input.sensitivity));
    addSwitchRow(input_group, "Natural Scrolling", "Invert the touchpad scroll direction.", hypr.state.input.natural_scroll, @ptrCast(&onBoolChanged), @ptrCast(&hypr.state.input.natural_scroll));
    gtk.gtk_box_append(outer, @ptrCast(input_group));

    buildCursorGroup(outer);
    buildGtkThemeGroup(outer);

    return outer;
}

// ---------------------------------------------------------------------
// Monitors page — Event-Horizon-style editor: capability-aware
// resolution/refresh dropdowns (from hyprctl availableModes), a visual
// arrange canvas (click to select, drag to move, snap + normalize on
// drop), side-by-side / align-tops helpers, and the original Auto-detect
// button (fills name/mode/position/scale/transform from live outputs).
// ---------------------------------------------------------------------

var g_monitors_list: ?*gtk.GtkListBox = null;
var g_mon_canvas: ?*hg.GtkDrawingArea = null;
var g_mon_selected: usize = 0;

// Capability cache: one OutputCaps per output name, refreshed from
// `hyprctl monitors -j` (availableModes + current mode as fallback).
var g_caps: [hypr.MAX_MONITORS]mon.OutputCaps = undefined;
var g_caps_names: [hypr.MAX_MONITORS]MonitorName = undefined;
var g_caps_n: usize = 0;

// Edit-dialog dropdown storage (one dialog at a time; GtkStringList copies
// what it is given, but the label pointers must stay alive while the
// dialog lives, so they live here, not on the stack).
var g_dlg_res_bufs: [mon.MAX_RES][16:0]u8 = undefined;
var g_dlg_res_ptrs: [mon.MAX_RES][*:0]const u8 = undefined;
var g_dlg_hz_bufs: [mon.MAX_HZ][16:0]u8 = undefined;
var g_dlg_hz_ptrs: [mon.MAX_HZ][*:0]const u8 = undefined;

const TRANSFORM_LABELS = [_][*:0]const u8{ "0° normal", "90°", "180°", "270°", "Flip", "Flip 90°", "Flip 180°", "Flip 270°" };

const MON_CANVAS_W: c_int = 620;
const MON_CANVAS_H: c_int = 280;
const MON_CANVAS_PAD: f64 = 0.1;

var g_drag_idx: isize = -1;
var g_drag_anchor_x: i32 = 0;
var g_drag_anchor_y: i32 = 0;
var g_drag_fit_min_x: f64 = 0;
var g_drag_fit_min_y: f64 = 0;
var g_drag_fit_scale: f64 = 1;

fn onMonitorEnableChanged(sw: *gtk.GtkSwitch, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const m: *hypr.Monitor = @ptrCast(@alignCast(user_data.?));
    m.enabled = gtk.gtk_switch_get_active(sw) != 0;
    _ = hypr.saveAll();
    queueMonCanvasDraw();
}

fn onMonitorEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const idx: usize = @intFromPtr(user_data.?);
    openMonitorDialog(@ptrCast(button), idx);
}

fn onMonitorRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const idx: usize = @intFromPtr(user_data.?);
    removeAt(hypr.Monitor, &hypr.state.monitors, &hypr.state.monitors_len, idx);
    if (g_mon_selected >= hypr.state.monitors_len and hypr.state.monitors_len > 0) {
        g_mon_selected = hypr.state.monitors_len - 1;
    }
    _ = hypr.saveAll();
    rebuildMonitorsList();
    queueMonCanvasDraw();
}

fn queueMonCanvasDraw() void {
    if (g_mon_canvas) |c| hg.gtk_widget_queue_draw(@ptrCast(c));
}

/// Builds canvas rects from the model. Returns count; fills `rects` and
/// `disabled` in parallel.
fn hyprRects(rects: []mon.ArrangeRect, disabled: []bool) usize {
    const n = @min(hypr.state.monitors_len, rects.len);
    for (hypr.state.monitors[0..n], 0..) |*m, i| {
        disabled[i] = !m.enabled;
        const spec = mon.parseHyprModeString(m.mode.slice());
        var px: i32 = 0;
        var py: i32 = 0;
        if (m.position.len != 0) {
            _ = mon.parsePositionXy(m.position.slice(), &px, &py);
        }
        var lw: i32 = 0;
        var lh: i32 = 0;
        const scale_s: []const u8 = if (m.scale.len != 0) m.scale.slice() else "1";
        mon.logicalExtents(spec.w, spec.h, scale_s, m.transform, &lw, &lh);
        rects[i] = .{ .x = px, .y = py, .w = lw, .h = lh };
    }
    return n;
}

fn writeHyprPositions(rects: []const mon.ArrangeRect) void {
    for (hypr.state.monitors[0..hypr.state.monitors_len], 0..) |*m, i| {
        if (i >= rects.len) break;
        if (!m.enabled) continue;
        var buf: [32]u8 = undefined;
        if (mon.formatPositionXy(rects[i].x, rects[i].y, &buf)) |s| {
            m.position.set(s);
        } else |_| {}
    }
}

fn capsForOutput(output: []const u8) ?*mon.OutputCaps {
    if (output.len == 0) return null;
    var i: usize = 0;
    while (i < g_caps_n) : (i += 1) {
        if (std.mem.eql(u8, g_caps_names[i].slice(), output)) return &g_caps[i];
    }
    return null;
}

fn scanJsonFloat(obj: []const u8, key: []const u8) ?f64 {
    var needle: [64]u8 = undefined;
    const nk = std.fmt.bufPrint(&needle, "\"{s}\"", .{key}) catch return null;
    const ki = std.mem.indexOf(u8, obj, nk) orelse return null;
    var k = ki + nk.len;
    while (k < obj.len and (obj[k] == ' ' or obj[k] == '\t')) k += 1;
    if (k >= obj.len or obj[k] != ':') return null;
    k += 1;
    while (k < obj.len and (obj[k] == ' ' or obj[k] == '\t')) k += 1;
    const start = k;
    if (k < obj.len and (obj[k] == '-' or obj[k] == '+')) k += 1;
    var digits = false;
    while (k < obj.len and (std.ascii.isDigit(obj[k]) or obj[k] == '.')) : (k += 1) {
        if (std.ascii.isDigit(obj[k])) digits = true;
    }
    if (!digits) return null;
    return std.fmt.parseFloat(f64, obj[start..k]) catch null;
}

fn scanJsonString(obj: []const u8, key: []const u8) ?[]const u8 {
    var needle: [64]u8 = undefined;
    const nk = std.fmt.bufPrint(&needle, "\"{s}\"", .{key}) catch return null;
    const ki = std.mem.indexOf(u8, obj, nk) orelse return null;
    var k = ki + nk.len;
    while (k < obj.len and (obj[k] == ' ' or obj[k] == '\t')) k += 1;
    if (k >= obj.len or obj[k] != ':') return null;
    k += 1;
    while (k < obj.len and (obj[k] == ' ' or obj[k] == '\t')) k += 1;
    if (k >= obj.len or obj[k] != '"') return null;
    k += 1;
    const start = k;
    while (k < obj.len and obj[k] != '"') : (k += 1) {}
    if (k >= obj.len) return null;
    return obj[start..k];
}

/// Refreshes the caps cache from `hyprctl monitors -j` without touching
/// the saved config. Called on page build and by the Refresh button.
fn refreshHyprCaps() void {
    g_caps_n = 0;
    const output = hypr.captureOutput(&.{ "hyprctl", "monitors", "-j" }, 3000) orelse return;
    defer std.heap.c_allocator.free(output);
    // Split top-level objects (depth-1 members of the root array).
    var depth: usize = 0;
    var obj_start: ?usize = null;
    var i: usize = 0;
    while (i < output.len) : (i += 1) {
        const c = output[i];
        if (c == '"') {
            i += 1;
            while (i < output.len and output[i] != '"') : (i += 1) {
                if (output[i] == '\\' and i + 1 < output.len) i += 1;
            }
            continue;
        }
        if (c == '{') {
            if (depth == 1 and obj_start == null) obj_start = i;
            depth += 1;
            continue;
        }
        if (c == '}') {
            if (depth > 0) depth -= 1;
            if (depth == 1 and obj_start != null) {
                const obj = output[obj_start.? .. i + 1];
                obj_start = null;
                const nm = scanJsonString(obj, "name") orelse continue;
                if (nm.len == 0 or g_caps_n >= hypr.MAX_MONITORS) continue;
                const idx = g_caps_n;
                const nn = @min(nm.len, g_caps_names[idx].buf.len);
                @memcpy(g_caps_names[idx].buf[0..nn], nm[0..nn]);
                g_caps_names[idx].len = nn;
                g_caps[idx] = .{};
                mon.mergeHyprAvailableModes(obj, &g_caps[idx]);
                // Current mode as fallback (covers compositors/versions
                // without availableModes, and guarantees the configured
                // mode is always selectable).
                const w = scanJsonFloat(obj, "width");
                const h = scanJsonFloat(obj, "height");
                const hz = scanJsonFloat(obj, "refreshRate") orelse scanJsonFloat(obj, "refresh");
                if (w != null and h != null) {
                    g_caps[idx].addMode(@intFromFloat(@trunc(w.?)), @intFromFloat(@trunc(h.?)), hz orelse 0);
                    g_caps[idx].sortModes();
                }
                g_caps_n += 1;
            }
            continue;
        }
        if (c == '[' and depth == 0) {
            depth = 1;
            continue;
        }
        if (c == ']' and depth == 1) {
            depth = 0;
            continue;
        }
    }
}

// --- Canvas paint + interaction ---

fn onMonCanvasDraw(_: *hg.GtkDrawingArea, cr: *hg.CairoT, w: c_int, h: c_int, _: ?*anyopaque) callconv(.c) void {
    var rects: [hypr.MAX_MONITORS]mon.ArrangeRect = undefined;
    var disabled: [hypr.MAX_MONITORS]bool = undefined;
    const n = hyprRects(&rects, &disabled);
    const cw: i32 = @intCast(w);
    const ch: i32 = @intCast(h);
    // Background.
    hg.cairo_set_source_rgb(cr, 0.11, 0.11, 0.14);
    hg.cairo_rectangle(cr, 0, 0, @floatFromInt(@max(1, cw)), @floatFromInt(@max(1, ch)));
    hg.cairo_fill(cr);
    if (n == 0) {
        hg.cairo_set_source_rgb(cr, 0.6, 0.6, 0.65);
        hg.cairo_select_font_face(cr, "monospace", 0, 0);
        hg.cairo_set_font_size(cr, 13);
        hg.cairo_move_to(cr, 16, 24);
        var msg: [128:0]u8 = undefined;
        const s = fmtz.bufPrintZ(&msg, "No monitors — Add one or hit Auto-detect.", .{}) catch "No monitors.";
        hg.cairo_show_text(cr, s.ptr);
        return;
    }
    const fit = mon.computeCanvasFit(rects[0..n], cw, ch, MON_CANVAS_PAD);
    const sf = @max(fit.fit_scale, 1e-6);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const r = rects[i];
        if (r.w <= 0 or r.h <= 0) continue;
        const sx = (r.x - fit.min_x) * sf;
        const sy = (r.y - fit.min_y) * sf;
        const sw: f64 = @as(f64, @floatFromInt(r.w)) * sf;
        const sh: f64 = @as(f64, @floatFromInt(r.h)) * sf;
        const selected = (i == g_mon_selected);
        const dis = disabled[i];
        if (selected) {
            hg.cairo_set_source_rgba(cr, 0.28, 0.55, 0.95, 0.45);
        } else if (dis) {
            hg.cairo_set_source_rgba(cr, 0.4, 0.4, 0.45, 0.35);
        } else {
            hg.cairo_set_source_rgba(cr, 0.35, 0.38, 0.48, 0.55);
        }
        hg.cairo_rectangle(cr, sx, sy, @max(4, sw), @max(4, sh));
        hg.cairo_fill(cr);
        if (selected) {
            hg.cairo_set_source_rgb(cr, 0.45, 0.7, 1.0);
        } else {
            hg.cairo_set_source_rgb(cr, 0.55, 0.58, 0.65);
        }
        hg.cairo_set_line_width(cr, if (selected) 2.5 else 1.5);
        hg.cairo_rectangle(cr, sx, sy, @max(4, sw), @max(4, sh));
        hg.cairo_stroke(cr);
        // Label: output name.
        hg.cairo_set_source_rgb(cr, 0.92, 0.92, 0.95);
        hg.cairo_select_font_face(cr, "monospace", 0, 0);
        hg.cairo_set_font_size(cr, 12);
        hg.cairo_move_to(cr, sx + 6, sy + 16);
        var lbuf: [72:0]u8 = undefined;
        const m = &hypr.state.monitors[i];
        const lbl = if (m.output.len != 0) m.output.slice() else "???";
        const zs = fmtz.bufPrintZ(&lbuf, "{s}", .{lbl}) catch "?";
        hg.cairo_show_text(cr, zs.ptr);
    }
}

fn monCanvasHit(px: f64, py: f64) isize {
    var rects: [hypr.MAX_MONITORS]mon.ArrangeRect = undefined;
    var disabled: [hypr.MAX_MONITORS]bool = undefined;
    const n = hyprRects(&rects, &disabled);
    if (n == 0) return -1;
    const fit = mon.computeCanvasFit(rects[0..n], MON_CANVAS_W, MON_CANVAS_H, MON_CANVAS_PAD);
    const sf = @max(fit.fit_scale, 1e-6);
    var i: isize = @intCast(n);
    while (i > 0) {
        i -= 1;
        const idx: usize = @intCast(i);
        const r = rects[idx];
        if (r.w <= 0 or r.h <= 0) continue;
        const sx = (r.x - fit.min_x) * sf;
        const sy = (r.y - fit.min_y) * sf;
        const sw: f64 = @as(f64, @floatFromInt(r.w)) * sf;
        const sh: f64 = @as(f64, @floatFromInt(r.h)) * sf;
        if (px >= sx and px < sx + sw and py >= sy and py < sy + sh) return i;
    }
    return -1;
}

fn onMonCanvasPressed(_: *hg.GtkGestureClick, n_press: c_int, x: f64, y: f64, user_data: ?*anyopaque) callconv(.c) void {
    const hit = monCanvasHit(x, y);
    if (hit >= 0) {
        g_mon_selected = @intCast(hit);
        queueMonCanvasDraw();
        if (n_press >= 2) {
            if (user_data) |parent| openMonitorDialog(parent, @intCast(hit));
        }
    }
}

fn onMonDragBegin(_: *hg.GtkGestureDrag, x: f64, y: f64, _: ?*anyopaque) callconv(.c) void {
    const hit = monCanvasHit(x, y);
    g_drag_idx = hit;
    if (hit < 0) return;
    const idx: usize = @intCast(hit);
    if (idx < hypr.state.monitors_len) {
        g_mon_selected = idx;
    }
    var rects: [hypr.MAX_MONITORS]mon.ArrangeRect = undefined;
    var disabled: [hypr.MAX_MONITORS]bool = undefined;
    const n = hyprRects(&rects, &disabled);
    const fit = mon.computeCanvasFit(rects[0..n], MON_CANVAS_W, MON_CANVAS_H, MON_CANVAS_PAD);
    g_drag_fit_min_x = fit.min_x;
    g_drag_fit_min_y = fit.min_y;
    g_drag_fit_scale = @max(fit.fit_scale, 1e-6);
    const m = &hypr.state.monitors[idx];
    var ax: i32 = 0;
    var ay: i32 = 0;
    if (m.position.len != 0) _ = mon.parsePositionXy(m.position.slice(), &ax, &ay);
    g_drag_anchor_x = ax;
    g_drag_anchor_y = ay;
    queueMonCanvasDraw();
}

fn onMonDragUpdate(gesture: *hg.GtkGestureDrag, _: f64, _: f64, _: ?*anyopaque) callconv(.c) void {
    if (g_drag_idx < 0) return;
    const idx: usize = @intCast(g_drag_idx);
    if (idx >= hypr.state.monitors_len) return;
    var ox: f64 = 0;
    var oy: f64 = 0;
    hg.gtk_gesture_drag_get_offset(gesture, &ox, &oy);
    const inv = 1.0 / @max(g_drag_fit_scale, 1e-9);
    const nx: i32 = g_drag_anchor_x + @as(i32, @intFromFloat(@round(ox * inv)));
    const ny: i32 = g_drag_anchor_y + @as(i32, @intFromFloat(@round(oy * inv)));
    var buf: [32]u8 = undefined;
    if (mon.formatPositionXy(nx, ny, &buf)) |s| {
        hypr.state.monitors[idx].position.set(s);
    } else |_| {}
    queueMonCanvasDraw();
}

fn onMonDragEnd(_: *hg.GtkGestureDrag, _: f64, _: f64, _: ?*anyopaque) callconv(.c) void {
    if (g_drag_idx < 0) return;
    const moved: usize = @intCast(g_drag_idx);
    g_drag_idx = -1;
    var rects: [hypr.MAX_MONITORS]mon.ArrangeRect = undefined;
    var disabled: [hypr.MAX_MONITORS]bool = undefined;
    const n = hyprRects(&rects, &disabled);
    mon.finalizeDrag(rects[0..n], disabled[0..n], moved);
    writeHyprPositions(rects[0..n]);
    _ = hypr.saveAll();
    rebuildMonitorsList();
    queueMonCanvasDraw();
}

fn onMonArrangeClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    var rects: [hypr.MAX_MONITORS]mon.ArrangeRect = undefined;
    var disabled: [hypr.MAX_MONITORS]bool = undefined;
    const n = hyprRects(&rects, &disabled);
    if (n == 0) return;
    mon.arrangeSideBySide(rects[0..n], disabled[0..n]);
    writeHyprPositions(rects[0..n]);
    _ = hypr.saveAll();
    rebuildMonitorsList();
    queueMonCanvasDraw();
}

fn onMonAlignTopsClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    var rects: [hypr.MAX_MONITORS]mon.ArrangeRect = undefined;
    var disabled: [hypr.MAX_MONITORS]bool = undefined;
    const n = hyprRects(&rects, &disabled);
    if (n == 0) return;
    mon.alignTops(rects[0..n], disabled[0..n]);
    // Align keeps x, normalizes y only — reuse finalize's normalize by hand:
    var mn_y: i32 = std.math.maxInt(i32);
    for (rects[0..n], 0..) |r, i| {
        if (disabled[i] or r.w <= 0) continue;
        mn_y = @min(mn_y, r.y);
    }
    if (mn_y != std.math.maxInt(i32)) {
        for (rects[0..n]) |*r| {
            if (r.w <= 0) continue;
            r.y -= mn_y;
        }
    }
    writeHyprPositions(rects[0..n]);
    _ = hypr.saveAll();
    rebuildMonitorsList();
    queueMonCanvasDraw();
}

fn onMonCapsRefreshClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    refreshHyprCaps();
    queueMonCanvasDraw();
}

fn rebuildMonitorsList() void {
    const listbox = g_monitors_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.monitors[0..hypr.state.monitors_len], 0..) |*m, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        const title: [*:0]const u8 = if (m.output.len != 0) zCopy(m.output.slice(), &tzb) else "New monitor";
        gtk.adw_preferences_row_set_title(@ptrCast(row), title);
        var sub: [MAX_ZBUF]u8 = undefined;
        const scale_txt = if (m.scale.len != 0) m.scale.slice() else "1";
        const vrr_txt: [:0]const u8 = if (m.vrr == 1) "on" else if (m.vrr == 2) "auto" else if (m.vrr == 0) "off" else "default";
        const sel_mark: [:0]const u8 = if (i == g_mon_selected) "● " else "";
        gtk.adw_action_row_set_subtitle(row, fmtZ(&sub, "{s}{s} @ {s} scale {s}  vrr {s}  T{d}", .{ sel_mark, m.mode.slice(), m.position.slice(), scale_txt, vrr_txt, m.transform }));

        addRowSwitch(row, m.enabled, @ptrCast(&onMonitorEnableChanged), @ptrCast(m));
        addRowButton(row, "Edit", @ptrCast(&onMonitorEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onMonitorRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onMonitorsDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildMonitorsList();
    queueMonCanvasDraw();
}

fn onResChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const m: *hypr.Monitor = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    const caps = capsForOutput(m.output.slice()) orelse return;
    if (idx >= caps.n_res) return;
    const new_res = caps.resolution(idx);
    var cur_res: []const u8 = "";
    var cur_hz: []const u8 = "";
    mon.splitHyprMode(m.mode.slice(), &cur_res, &cur_hz);
    var hz_buf: [16]u8 = undefined;
    var new_hz: []const u8 = "";
    // Snap the refresh rate to the first rate the new resolution offers.
    const list = caps.hzList(idx);
    if (list.len > 0) {
        new_hz = mon.formatHz(list[0], &hz_buf);
    } else {
        new_hz = cur_hz;
    }
    var mbuf: [40]u8 = undefined;
    m.mode.set(mon.joinHyprMode(new_res, new_hz, &mbuf));
    _ = hypr.saveAll();
    queueMonCanvasDraw();
}

fn onHzChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const m: *hypr.Monitor = @ptrCast(@alignCast(user_data.?));
    const idx: usize = @intCast(gtk.adw_combo_row_get_selected(row));
    const caps = capsForOutput(m.output.slice()) orelse return;
    var cur_res: []const u8 = "";
    var cur_hz: []const u8 = "";
    mon.splitHyprMode(m.mode.slice(), &cur_res, &cur_hz);
    const ri = caps.findResolution(cur_res) orelse 0;
    const list = caps.hzList(ri);
    if (idx >= list.len) return;
    var hz_buf: [16]u8 = undefined;
    const hz_s = mon.formatHz(list[idx], &hz_buf);
    var mbuf: [40]u8 = undefined;
    m.mode.set(mon.joinHyprMode(cur_res, hz_s, &mbuf));
    _ = hypr.saveAll();
    queueMonCanvasDraw();
}

fn onTransformChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const m: *hypr.Monitor = @ptrCast(@alignCast(user_data.?));
    const idx: i32 = @intCast(gtk.adw_combo_row_get_selected(row));
    m.transform = std.math.clamp(idx, 0, 7);
    _ = hypr.saveAll();
    queueMonCanvasDraw();
}

fn openMonitorDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.monitors_len) return;
    const m = &hypr.state.monitors[idx];
    g_mon_selected = idx;
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Output", &m.output, 180);
    const caps = capsForOutput(m.output.slice());
    if (caps != null and caps.?.n_res > 0) {
        const c = caps.?;
        var cur_res: []const u8 = "";
        var cur_hz: []const u8 = "";
        mon.splitHyprMode(m.mode.slice(), &cur_res, &cur_hz);
        var ri = c.findResolution(cur_res) orelse 0;
        if (ri >= c.n_res) ri = 0;
        // Resolution options.
        var rn: usize = 0;
        while (rn < c.n_res and rn < mon.MAX_RES) : (rn += 1) {
            const s = c.resolution(rn);
            const n = @min(s.len, 15);
            @memcpy(g_dlg_res_bufs[rn][0..n], s[0..n]);
            g_dlg_res_bufs[rn][n] = 0;
            g_dlg_res_ptrs[rn] = g_dlg_res_bufs[rn][0..n :0];
        }
        addComboRow(group, "Resolution", g_dlg_res_ptrs[0..rn], @intCast(ri), @ptrCast(&onResChanged), @ptrCast(m));
        // Refresh options for the current resolution.
        const list = c.hzList(ri);
        var hn: usize = 0;
        var sel: usize = 0;
        var hbufs: [mon.MAX_HZ][16]u8 = undefined;
        for (list, 0..) |hz, i| {
            if (hn >= mon.MAX_HZ) break;
            const s = mon.formatHz(hz, &hbufs[hn]);
            const n = @min(s.len, 15);
            @memcpy(g_dlg_hz_bufs[hn][0..n], s[0..n]);
            g_dlg_hz_bufs[hn][n] = 0;
            g_dlg_hz_ptrs[hn] = g_dlg_hz_bufs[hn][0..n :0];
            var cmp: [16]u8 = undefined;
            if (std.mem.eql(u8, mon.formatHz(hz, &cmp), cur_hz)) sel = hn;
            hn += 1;
            _ = i;
        }
        if (hn > 0) {
            addComboRow(group, "Refresh Rate", g_dlg_hz_ptrs[0..hn], @intCast(sel), @ptrCast(&onHzChanged), @ptrCast(m));
        } else {
            addTextRow(group, "Mode", &m.mode, 180);
        }
    } else {
        addTextRow(group, "Mode", &m.mode, 180);
    }
    addTextRow(group, "Position", &m.position, 180);
    addTextRow(group, "Scale", &m.scale, 80);
    addComboRow(group, "Transform", &TRANSFORM_LABELS, @intCast(std.math.clamp(m.transform, 0, 7)), @ptrCast(&onTransformChanged), @ptrCast(m));
    addComboRow(group, "VRR", &VRR_LABELS, vrrIndex(m.vrr), @ptrCast(&onVrrChanged), @ptrCast(&m.vrr));
    addSwitchRow(group, "Enabled", "Write this monitor to the config.", m.enabled, @ptrCast(&onBoolChanged), @ptrCast(&m.enabled));
    gtk.gtk_box_append(content, @ptrCast(group));
    presentDialog(parent, "Edit Monitor", content, @ptrCast(&onMonitorsDialogClosed));
}

fn onMonitorAddClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.monitors_len >= hypr.MAX_MONITORS) return;
    discoverMonitorsExternal();
    const m = pushAt(hypr.Monitor, &hypr.state.monitors, hypr.MAX_MONITORS, &hypr.state.monitors_len, .{ .enabled = true });
    if (m) |mm| {
        if (monitor_name_count > 0) mm.output.set(monitor_names[0].slice());
        _ = hypr.saveAll();
        g_mon_selected = hypr.state.monitors_len - 1;
        rebuildMonitorsList();
        queueMonCanvasDraw();
    }
}

/// Fills one monitor entry per connected display (name, mode, position,
/// scale, transform) from `hyprctl monitors -j`: existing entries match by
/// output name and are updated in place, new displays are appended. No-op
/// when hyprctl answers nothing. Caps are refreshed too so the new modes
/// are immediately selectable.
fn onMonitorsDetectClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (desk.detectHyprland() == 0) return;
    refreshHyprCaps();
    for (desk.detectedMonitors()) |*d| {
        if (d.name().len == 0 or d.width == 0 or d.height == 0) continue;
        var target: ?*hypr.Monitor = null;
        for (hypr.state.monitors[0..hypr.state.monitors_len]) |*m| {
            if (std.mem.eql(u8, m.output.slice(), d.name())) {
                target = m;
                break;
            }
        }
        if (target == null) {
            if (hypr.state.monitors_len >= hypr.MAX_MONITORS) continue;
            const m = pushAt(hypr.Monitor, &hypr.state.monitors, hypr.MAX_MONITORS, &hypr.state.monitors_len, .{ .enabled = true });
            if (m) |mm| {
                mm.output.set(d.name());
                target = mm;
            } else continue;
        }
        const t = target.?;
        var mbuf: [32]u8 = undefined;
        if (d.refresh != 0) {
            if (std.fmt.bufPrint(&mbuf, "{d}x{d}@{d}", .{ d.width, d.height, d.refresh }) catch null) |s| t.mode.set(s);
        } else if (std.fmt.bufPrint(&mbuf, "{d}x{d}", .{ d.width, d.height }) catch null) |s| {
            t.mode.set(s);
        }
        var pbuf: [32]u8 = undefined;
        if (std.fmt.bufPrint(&pbuf, "{d}x{d}", .{ d.x, d.y }) catch null) |s| t.position.set(s);
        var sbuf: [16]u8 = undefined;
        t.scale.set(desk.formatScale(d.scale, &sbuf));
    }
    _ = hypr.saveAll();
    rebuildMonitorsList();
    queueMonCanvasDraw();
}

pub fn buildMonitorsPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Monitors");
    gtk.adw_preferences_group_set_description(group, "Written via hl.monitor(). Drag cards on the canvas to arrange; Auto-detect fills name, mode, position, scale and transform from the connected displays. Resolution choices come from each display's availableModes.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    refreshHyprCaps();

    // Arrange canvas.
    g_mon_canvas = hg.gtk_drawing_area_new();
    hg.gtk_drawing_area_set_content_width(g_mon_canvas.?, MON_CANVAS_W);
    hg.gtk_drawing_area_set_content_height(g_mon_canvas.?, MON_CANVAS_H);
    hg.gtk_drawing_area_set_draw_func(g_mon_canvas.?, &onMonCanvasDraw, null, null);
    gtk.gtk_box_append(outer, @ptrCast(g_mon_canvas.?));

    const click = hg.gtk_gesture_click_new();
    _ = gtk.g_signal_connect_data(@ptrCast(click), "pressed", @ptrCast(&onMonCanvasPressed), g_mon_canvas.?, null, 0);
    gtk.gtk_widget_add_controller(@ptrCast(g_mon_canvas.?), @ptrCast(click));

    const drag = hg.gtk_gesture_drag_new();
    _ = gtk.g_signal_connect_data(@ptrCast(drag), "drag-begin", @ptrCast(&onMonDragBegin), null, null, 0);
    _ = gtk.g_signal_connect_data(@ptrCast(drag), "drag-update", @ptrCast(&onMonDragUpdate), null, null, 0);
    _ = gtk.g_signal_connect_data(@ptrCast(drag), "drag-end", @ptrCast(&onMonDragEnd), null, null, 0);
    gtk.gtk_widget_add_controller(@ptrCast(g_mon_canvas.?), @ptrCast(drag));

    g_monitors_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_monitors_list.?));
    if (g_mon_selected >= hypr.state.monitors_len and hypr.state.monitors_len > 0) g_mon_selected = 0;
    rebuildMonitorsList();

    appendActionButton(outer, "Add Monitor", @ptrCast(&onMonitorAddClicked), null);
    appendActionButton(outer, "Auto-detect Monitors", @ptrCast(&onMonitorsDetectClicked), null);
    appendActionButton(outer, "Arrange Side-by-Side", @ptrCast(&onMonArrangeClicked), null);
    appendActionButton(outer, "Align Tops", @ptrCast(&onMonAlignTopsClicked), null);
    appendActionButton(outer, "Refresh Modes", @ptrCast(&onMonCapsRefreshClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Animations page
// ---------------------------------------------------------------------

var g_curves_list: ?*gtk.GtkListBox = null;
var g_leaves_list: ?*gtk.GtkListBox = null;

const CURVE_TYPE_LABELS = [_][*:0]const u8{ "Bezier", "Spring" };

fn onCurveTypeChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const c: *hypr.Curve = @ptrCast(@alignCast(user_data.?));
    c.ctype = enumFromIntSafe(hypr.CurveType, gtk.adw_combo_row_get_selected(row)) orelse .bezier;
    _ = hypr.saveAll();
}

fn curveSubtitle(buf: []u8, c: *const hypr.Curve) [*:0]const u8 {
    return switch (c.ctype) {
        .bezier => fmtZ(buf, "bezier  x {d:.2} {d:.2}  y {d:.2} {d:.2}", .{ c.x1, c.x2, c.y1, c.y2 }),
        .spring => fmtZ(buf, "spring  mass {d:.2}  stiffness {d:.2}  dampening {d:.2}", .{ c.mass, c.stiffness, c.dampening }),
    };
}

fn onCurveEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openCurveDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onCurveRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.Curve, &hypr.state.anim.curves, &hypr.state.anim.curves_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildCurvesList();
}

fn rebuildCurvesList() void {
    const listbox = g_curves_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.anim.curves[0..hypr.state.anim.curves_len], 0..) |*c, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        gtk.adw_preferences_row_set_title(@ptrCast(row), zCopy(c.name.slice(), &tzb));
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, curveSubtitle(&sub, c));
        addRowButton(row, "Edit", @ptrCast(&onCurveEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onCurveRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onCurveDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildCurvesList();
}

fn openCurveDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.anim.curves_len) return;
    const c = &hypr.state.anim.curves[idx];
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Name", &c.name, 160);
    addComboRow(group, "Type", &CURVE_TYPE_LABELS, @backingInt(c.ctype), @ptrCast(&onCurveTypeChanged), @ptrCast(c));

    const bezier_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(bezier_group, "Bezier");
    addSpinRow(bezier_group, "Control Point 1 X", -2, 2, 0.05, c.x1, @ptrCast(&onFloatChanged), @ptrCast(&c.x1));
    addSpinRow(bezier_group, "Control Point 1 Y", -2, 2, 0.05, c.y1, @ptrCast(&onFloatChanged), @ptrCast(&c.y1));
    addSpinRow(bezier_group, "Control Point 2 X", -2, 2, 0.05, c.x2, @ptrCast(&onFloatChanged), @ptrCast(&c.x2));
    addSpinRow(bezier_group, "Control Point 2 Y", -2, 2, 0.05, c.y2, @ptrCast(&onFloatChanged), @ptrCast(&c.y2));

    const spring_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(spring_group, "Spring");
    addSpinRow(spring_group, "Mass", 0.1, 100, 0.5, c.mass, @ptrCast(&onFloatChanged), @ptrCast(&c.mass));
    addSpinRow(spring_group, "Stiffness", 0, 1000, 5, c.stiffness, @ptrCast(&onFloatChanged), @ptrCast(&c.stiffness));
    addSpinRow(spring_group, "Dampening", 0, 1000, 5, c.dampening, @ptrCast(&onFloatChanged), @ptrCast(&c.dampening));

    gtk.gtk_box_append(content, @ptrCast(group));
    gtk.gtk_box_append(content, @ptrCast(bezier_group));
    gtk.gtk_box_append(content, @ptrCast(spring_group));
    presentDialog(parent, "Edit Curve", content, @ptrCast(&onCurveDialogClosed));
}

fn onCurveAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.anim.curves_len >= hypr.MAX_CURVES) return;
    const c = pushAt(hypr.Curve, &hypr.state.anim.curves, hypr.MAX_CURVES, &hypr.state.anim.curves_len, .{});
    if (c) |cc| {
        cc.name.set("custom");
        _ = hypr.saveAll();
        rebuildCurvesList();
        openCurveDialog(@ptrCast(button), hypr.state.anim.curves_len - 1);
    }
}

// "default" + every named curve, as AdwComboRow labels.
fn leafCurveLabels(scratch: *[hypr.MAX_CURVES + 1][64]u8, out: [][*:0]const u8) usize {
    if (out.len == 0) return 0;
    out[0] = "default";
    var n: usize = 1;
    for (hypr.state.anim.curves[0..hypr.state.anim.curves_len], 0..) |*c, i| {
        if (n >= out.len) break;
        out[n] = zCopy(c.name.slice(), &scratch[i]);
        n += 1;
    }
    return n;
}

fn leafCurveIndex(curve: []const u8) c_uint {
    if (std.mem.eql(u8, curve, "default")) return 0;
    for (hypr.state.anim.curves[0..hypr.state.anim.curves_len], 0..) |*c, i| {
        if (std.mem.eql(u8, curve, c.name.slice())) return @intCast(i + 1);
    }
    return 0;
}

fn onLeafCurveChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const l: *hypr.Leaf = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    if (idx == 0) {
        l.curve.set("default");
    } else {
        const cidx = idx - 1;
        if (cidx < hypr.state.anim.curves_len) l.curve.set(hypr.state.anim.curves[cidx].name.slice());
    }
    _ = hypr.saveAll();
}

fn onLeafEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openLeafDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onLeafRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.Leaf, &hypr.state.anim.leaves, &hypr.state.anim.leaves_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildLeavesList();
}

fn rebuildLeavesList() void {
    const listbox = g_leaves_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.anim.leaves[0..hypr.state.anim.leaves_len], 0..) |*l, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        gtk.adw_preferences_row_set_title(@ptrCast(row), zCopy(l.leaf.slice(), &tzb));
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, fmtZ(&sub, "speed {d:.1}  curve {s}  style {s}", .{ l.speed, l.curve.slice(), l.style.slice() }));
        addRowSwitch(row, l.enabled, @ptrCast(&onBoolChanged), @ptrCast(&l.enabled));
        addRowButton(row, "Edit", @ptrCast(&onLeafEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onLeafRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onLeafDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildLeavesList();
}

fn openLeafDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.anim.leaves_len) return;
    const l = &hypr.state.anim.leaves[idx];
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Leaf", &l.leaf, 160);
    addSwitchRow(group, "Enabled", "Emit hl.animation() for this leaf.", l.enabled, @ptrCast(&onBoolChanged), @ptrCast(&l.enabled));
    addSpinRow(group, "Speed", 0, 20, 0.5, l.speed, @ptrCast(&onFloatChanged), @ptrCast(&l.speed));
    var scratch: [hypr.MAX_CURVES + 1][64]u8 = undefined;
    var labels: [hypr.MAX_CURVES + 1][*:0]const u8 = undefined;
    const n = leafCurveLabels(&scratch, &labels);
    addComboRow(group, "Curve", labels[0..n], leafCurveIndex(l.curve.slice()), @ptrCast(&onLeafCurveChanged), @ptrCast(l));
    addTextRow(group, "Style", &l.style, 200);
    gtk.gtk_box_append(content, @ptrCast(group));
    presentDialog(parent, "Edit Animation Leaf", content, @ptrCast(&onLeafDialogClosed));
}

fn onLeafAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.anim.leaves_len >= hypr.MAX_LEAVES) return;
    const l = pushAt(hypr.Leaf, &hypr.state.anim.leaves, hypr.MAX_LEAVES, &hypr.state.anim.leaves_len, .{ .enabled = true });
    if (l) |ll| {
        ll.leaf.set("customLeaf");
        ll.curve.set("default");
        _ = hypr.saveAll();
        rebuildLeavesList();
        openLeafDialog(@ptrCast(button), hypr.state.anim.leaves_len - 1);
    }
}

pub fn buildAnimationsPage() *gtk.GtkBox {
    const outer = pageBox();

    const anim_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(anim_group, "Animations");
    addSwitchRow(anim_group, "Enable Animations", "Master switch, sets hl.animation(\"global\", ...).", hypr.state.anim.enabled, @ptrCast(&onBoolChanged), @ptrCast(&hypr.state.anim.enabled));
    gtk.gtk_box_append(outer, @ptrCast(anim_group));

    sectionHeading(outer, "Curves");
    g_curves_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_curves_list.?));
    rebuildCurvesList();
    appendActionButton(outer, "Add Curve", @ptrCast(&onCurveAddClicked), null);

    sectionHeading(outer, "Animation Leaves");
    g_leaves_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_leaves_list.?));
    rebuildLeavesList();
    appendActionButton(outer, "Add Leaf", @ptrCast(&onLeafAddClicked), null);

    return outer;
}

// ---------------------------------------------------------------------
// Keybinds page
// ---------------------------------------------------------------------

const BIND_ACTION_LABELS = blk: {
    const Info = @typeInfo(hypr.BindAction).@"enum";
    var arr: [Info.field_names.len][*:0]const u8 = undefined;
    for (Info.field_names, 0..) |f, i| {
        arr[i] = @field(hypr.BindAction, f).displayName();
    }
    break :blk arr;
};

var g_binds_list: ?*gtk.GtkListBox = null;

fn onBindActionChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const b: *hypr.Bind = @ptrCast(@alignCast(user_data.?));
    b.action = enumFromIntSafe(hypr.BindAction, gtk.adw_combo_row_get_selected(row)) orelse .exec;
    _ = hypr.saveAll();
}

fn onBindEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openBindDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onBindRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.Bind, &hypr.state.binds, &hypr.state.binds_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildBindsList();
}

fn rebuildBindsList() void {
    const listbox = g_binds_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.binds[0..hypr.state.binds_len], 0..) |*b, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        const title: [*:0]const u8 = if (b.combo.len != 0) zCopy(b.combo.slice(), &tzb) else "Mouse bind";
        gtk.adw_preferences_row_set_title(@ptrCast(row), title);
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, fmtZ(&sub, "{s}{s}", .{ b.action.displayName(), if (b.arg.len != 0) b.arg.slice() else "" }));
        addRowSwitch(row, b.enabled, @ptrCast(&onBoolChanged), @ptrCast(&b.enabled));
        addRowButton(row, "Edit", @ptrCast(&onBindEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onBindRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onBindDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildBindsList();
}

fn openBindDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.binds_len) return;
    const b = &hypr.state.binds[idx];
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Combo", &b.combo, 200);
    addComboRow(group, "Action", &BIND_ACTION_LABELS, @backingInt(b.action), @ptrCast(&onBindActionChanged), @ptrCast(b));
    addTextRow(group, "Argument", &b.arg, 300);
    addSwitchRow(group, "Locked", "Binds while the keyboard is locked (e.g. screen blank).", b.locked, @ptrCast(&onBoolChanged), @ptrCast(&b.locked));
    addSwitchRow(group, "Repeating", "Repeats while held (e.g. workspace/move binds).", b.repeating, @ptrCast(&onBoolChanged), @ptrCast(&b.repeating));
    addSwitchRow(group, "Mouse", "Mouse bind: combo is a button like <code>BTN_LEFT</code>; leave Combo empty and enter the button here.", b.mouse, @ptrCast(&onBoolChanged), @ptrCast(&b.mouse));
    gtk.gtk_box_append(content, @ptrCast(group));
    presentDialog(parent, if (b.combo.len != 0) "Edit Keybind" else "Edit Mouse Bind", content, @ptrCast(&onBindDialogClosed));
}

fn onBindAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.binds_len >= hypr.MAX_BINDS) return;
    const b = pushAt(hypr.Bind, &hypr.state.binds, hypr.MAX_BINDS, &hypr.state.binds_len, .{ .enabled = true });
    if (b) |bb| {
        bb.combo.set("SUPER, A");
        _ = hypr.saveAll();
        rebuildBindsList();
        openBindDialog(@ptrCast(button), hypr.state.binds_len - 1);
    }
}

pub fn buildKeybindsPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Binds");
    gtk.adw_preferences_group_set_description(group, "One row per hl.bind() (combo, dispatcher, flags). Combo uses Hyprland syntax, e.g. SUPER, SHIFT, A. Empty combo = mouse bind.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_binds_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_binds_list.?));
    rebuildBindsList();
    appendActionButton(outer, "Add Keybind", @ptrCast(&onBindAddClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Window rules page
// ---------------------------------------------------------------------

var g_wrules_list: ?*gtk.GtkListBox = null;

fn winRuleSubtitle(scratch: []u8, r: *const hypr.WindowRule) [*:0]const u8 {
    var i: usize = 0;
    var first = true;
    const parts = [_]struct { tag: []const u8, v: []const u8 }{
        .{ .tag = "class", .v = r.class.slice() },
        .{ .tag = "title", .v = r.title.slice() },
        .{ .tag = "app_id", .v = r.app_id.slice() },
        .{ .tag = "workspace", .v = r.workspace.slice() },
        .{ .tag = "xwayland", .v = if (r.xwayland == 1) "yes" else if (r.xwayland == 0) "no" else "" },
        .{ .tag = "float", .v = if (r.float_state == 1) "yes" else if (r.float_state == 0) "no" else "" },
    };
    for (parts) |p| {
        if (p.v.len == 0) continue;
        const sep: [:0]const u8 = if (first) "" else ", ";
        const written = std.fmt.bufPrint(scratch[i..], "{s}{s} {s}", .{ sep, p.tag, p.v }) catch return "";
        i += written.len;
        first = false;
    }
    if (r.opts.len != 0) {
        const sep: [:0]const u8 = if (first) "" else "  =>  ";
        const written = std.fmt.bufPrint(scratch[i..], "{s}{s}", .{ sep, r.opts.slice() }) catch return "";
        i += written.len;
    }
    if (i == 0) {
        i = (std.fmt.bufPrint(scratch[0..], "no match fields", .{}) catch return "").len;
    }
    scratch[i] = 0;
    return scratch[0..i :0].ptr;
}

fn onWRuleEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openWindowRuleDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onWRuleRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.WindowRule, &hypr.state.wrules, &hypr.state.wrules_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildWRulesList();
}

fn rebuildWRulesList() void {
    const listbox = g_wrules_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.wrules[0..hypr.state.wrules_len], 0..) |*r, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        const title: [*:0]const u8 = if (r.name.len != 0) zCopy(r.name.slice(), &tzb) else "Window rule";
        gtk.adw_preferences_row_set_title(@ptrCast(row), title);
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, winRuleSubtitle(&sub, r));
        addRowSwitch(row, r.enabled, @ptrCast(&onBoolChanged), @ptrCast(&r.enabled));
        addRowButton(row, "Edit", @ptrCast(&onWRuleEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onWRuleRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onWRuleDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildWRulesList();
}

fn openWindowRuleDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.wrules_len) return;
    const r = &hypr.state.wrules[idx];
    const content = newDialogBox();
    const match_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(match_group, "Match");
    addTextRow(match_group, "Name", &r.name, 220);
    addTextRow(match_group, "Class", &r.class, 220);
    addTextRow(match_group, "Title", &r.title, 220);
    addTextRow(match_group, "App ID", &r.app_id, 220);
    addTextRow(match_group, "Workspace", &r.workspace, 120);
    addComboRow(match_group, "XWayland", &TRISTATE_LABELS, triStateIndex(r.xwayland), @ptrCast(&onTriStateChanged), @ptrCast(&r.xwayland));
    addComboRow(match_group, "Floating", &TRISTATE_LABELS, triStateIndex(r.float_state), @ptrCast(&onTriStateChanged), @ptrCast(&r.float_state));

    const opts_group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(opts_group, "Options");
    addTextRow(opts_group, "Rule Options", &r.opts, 300);
    gtk.gtk_box_append(content, @ptrCast(match_group));
    gtk.gtk_box_append(content, @ptrCast(opts_group));
    presentDialog(parent, "Edit Window Rule", content, @ptrCast(&onWRuleDialogClosed));
}

fn onWRuleAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.wrules_len >= hypr.MAX_RULES) return;
    const r = pushAt(hypr.WindowRule, &hypr.state.wrules, hypr.MAX_RULES, &hypr.state.wrules_len, .{ .enabled = true });
    if (r) |rr| {
        rr.name.set("New rule");
        _ = hypr.saveAll();
        rebuildWRulesList();
        openWindowRuleDialog(@ptrCast(button), hypr.state.wrules_len - 1);
    }
}

pub fn buildWindowRulesPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Window Rules");
    gtk.adw_preferences_group_set_description(group, "One row per hl.window_rule(). Fill only the match fields you want; leave others empty.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_wrules_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_wrules_list.?));
    rebuildWRulesList();
    appendActionButton(outer, "Add Window Rule", @ptrCast(&onWRuleAddClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Workspace rules page
// ---------------------------------------------------------------------

var g_wsrules_list: ?*gtk.GtkListBox = null;

fn monitorComboLabels(scratch: *[hypr.MAX_RULES + 1][64]u8, out: [][*:0]const u8) usize {
    if (out.len == 0) return 0;
    out[0] = "Default";
    var n: usize = 1;
    for (monitor_names[0..monitor_name_count], 0..) |*m, i| {
        if (n >= out.len) break;
        out[n] = zCopy(m.slice(), &scratch[i]);
        n += 1;
    }
    return n;
}

fn monitorIndex(sel: []const u8) c_uint {
    for (monitor_names[0..monitor_name_count], 0..) |*m, i| {
        if (std.mem.eql(u8, sel, m.slice())) return @intCast(i + 1);
    }
    return 0;
}

fn onRuleMonitorChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const r: *hypr.WorkspaceRule = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    if (idx == 0) {
        r.monitor.set("");
    } else {
        const midx = idx - 1;
        if (midx < monitor_name_count) r.monitor.set(monitor_names[midx].slice());
    }
    _ = hypr.saveAll();
}

fn onWSRuleEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openWorkspaceRuleDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onWSRuleRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.WorkspaceRule, &hypr.state.wsrules, &hypr.state.wsrules_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildWSRulesList();
}

fn rebuildWSRulesList() void {
    const listbox = g_wsrules_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.wsrules[0..hypr.state.wsrules_len], 0..) |*r, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        const title: [*:0]const u8 = if (r.workspace.len != 0) zCopy(r.workspace.slice(), &tzb) else "Workspace rule";
        gtk.adw_preferences_row_set_title(@ptrCast(row), title);
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, fmtZ(&sub, "monitor {s}{s}{s}", .{
            if (r.monitor.len != 0) r.monitor.slice() else "default",
            if (r.opts.len != 0) "  =>  " else "",
            r.opts.slice(),
        }));
        addRowSwitch(row, r.enabled, @ptrCast(&onBoolChanged), @ptrCast(&r.enabled));
        addRowButton(row, "Edit", @ptrCast(&onWSRuleEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onWSRuleRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onWSRuleDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildWSRulesList();
}

fn openWorkspaceRuleDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.wsrules_len) return;
    const r = &hypr.state.wsrules[idx];
    discoverMonitorsExternal();
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Workspace", &r.workspace, 120);
    var scratch: [hypr.MAX_RULES + 1][64]u8 = undefined;
    var labels: [hypr.MAX_RULES + 1][*:0]const u8 = undefined;
    const n = monitorComboLabels(&scratch, &labels);
    addComboRow(group, "Monitor", labels[0..n], monitorIndex(r.monitor.slice()), @ptrCast(&onRuleMonitorChanged), @ptrCast(r));
    addTextRow(group, "Options", &r.opts, 300);

    const group2 = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_description(group2, "Later rules override earlier ones for the same workspace.");
    gtk.gtk_box_append(content, @ptrCast(group));
    gtk.gtk_box_append(content, @ptrCast(group2));
    presentDialog(parent, "Edit Workspace Rule", content, @ptrCast(&onWSRuleDialogClosed));
}

fn onWSRuleAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.wsrules_len >= hypr.MAX_RULES) return;
    const r = pushAt(hypr.WorkspaceRule, &hypr.state.wsrules, hypr.MAX_RULES, &hypr.state.wsrules_len, .{ .enabled = true });
    if (r) |rr| {
        rr.workspace.set("1");
        _ = hypr.saveAll();
        rebuildWSRulesList();
        openWorkspaceRuleDialog(@ptrCast(button), hypr.state.wsrules_len - 1);
    }
}

pub fn buildWorkspaceRulesPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Workspace Rules");
    gtk.adw_preferences_group_set_description(group, "One row per hl.workspace_rule(), e.g. prefer monitor, gaps, rounding.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_wsrules_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_wsrules_list.?));
    rebuildWSRulesList();
    appendActionButton(outer, "Add Workspace Rule", @ptrCast(&onWSRuleAddClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Layer rules page
// ---------------------------------------------------------------------

var g_lrules_list: ?*gtk.GtkListBox = null;

fn onLRuleEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openLayerRuleDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onLRuleRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.LayerRule, &hypr.state.lrules, &hypr.state.lrules_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildLRulesList();
}

fn rebuildLRulesList() void {
    const listbox = g_lrules_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.lrules[0..hypr.state.lrules_len], 0..) |*r, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        const title: [*:0]const u8 = if (r.namespace.len != 0) zCopy(r.namespace.slice(), &tzb) else "Layer rule";
        gtk.adw_preferences_row_set_title(@ptrCast(row), title);
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, fmtZ(&sub, "{s}{s}{s}", .{
            if (r.name.len != 0) r.name.slice() else "",
            if (r.opts.len != 0) "  =>  " else "",
            r.opts.slice(),
        }));
        addRowSwitch(row, r.enabled, @ptrCast(&onBoolChanged), @ptrCast(&r.enabled));
        addRowButton(row, "Edit", @ptrCast(&onLRuleEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onLRuleRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onLRuleDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildLRulesList();
}

fn openLayerRuleDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.lrules_len) return;
    const r = &hypr.state.lrules[idx];
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Name", &r.name, 200);
    addTextRow(group, "Namespace", &r.namespace, 200);
    addTextRow(group, "Options", &r.opts, 300);
    gtk.gtk_box_append(content, @ptrCast(group));
    presentDialog(parent, "Edit Layer Rule", content, @ptrCast(&onLRuleDialogClosed));
}

fn onLRuleAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.lrules_len >= hypr.MAX_RULES) return;
    const r = pushAt(hypr.LayerRule, &hypr.state.lrules, hypr.MAX_RULES, &hypr.state.lrules_len, .{ .enabled = true, .name = .{}, .namespace = .{}, .opts = .{} });
    if (r) |rr| {
        rr.namespace.set("waybar");
        rr.opts.set("animation unset, noanim");
        _ = hypr.saveAll();
        rebuildLRulesList();
        openLayerRuleDialog(@ptrCast(button), hypr.state.lrules_len - 1);
    }
}

pub fn buildLayerRulesPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Layer Rules");
    gtk.adw_preferences_group_set_description(group, "One row per hl.layer_rule(), applied to bars and overlays by namespace.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_lrules_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_lrules_list.?));
    rebuildLRulesList();
    appendActionButton(outer, "Add Layer Rule", @ptrCast(&onLRuleAddClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Autostart page
// ---------------------------------------------------------------------

var g_autostart_list: ?*gtk.GtkListBox = null;

fn onAutostartChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const t: *hypr.Text = @ptrCast(@alignCast(user_data.?));
    t.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    _ = hypr.saveAll();
}

fn addAutostartRow(listbox: *gtk.GtkListBox, idx: usize) void {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), "Startup Command");
    const entry = gtk.gtk_entry_new();
    gtk.gtk_widget_set_size_request(@ptrCast(entry), 320, -1);
    gtk.gtk_widget_set_valign(@ptrCast(entry), gtk.ALIGN_CENTER);
    const buffer = gtk.gtk_entry_get_buffer(entry);
    setEntryZ(buffer, hypr.state.autostart[idx].slice());
    _ = gtk.g_signal_connect_data(@ptrCast(buffer), "notify::text", @ptrCast(&onAutostartChanged), @ptrCast(&hypr.state.autostart[idx]), null, 0);
    gtk.adw_action_row_add_suffix(row, @ptrCast(entry));
    addRowButton(row, "Remove", @ptrCast(&onAutostartRemoveClicked), @ptrFromInt(idx));
    gtk.gtk_list_box_append(listbox, @ptrCast(row));
}

fn onAutostartRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.Text, &hypr.state.autostart, &hypr.state.autostart_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildAutostartList();
}

fn rebuildAutostartList() void {
    const listbox = g_autostart_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (0..hypr.state.autostart_len) |i| addAutostartRow(listbox, i);
}

fn onAutostartAddClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.autostart_len >= hypr.MAX_AUTOSTART) return;
    const t = pushAt(hypr.Text, &hypr.state.autostart, hypr.MAX_AUTOSTART, &hypr.state.autostart_len, .{});
    if (t) |tt| {
        tt.set("sh -c \"\"");
        _ = hypr.saveAll();
        rebuildAutostartList();
    }
}

pub fn buildAutostartPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Autostart");
    gtk.adw_preferences_group_set_description(group, "Commands starting with Hyprland (exec'd in order). Keep them short and non-blocking.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_autostart_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_autostart_list.?));
    rebuildAutostartList();
    appendActionButton(outer, "Add Command", @ptrCast(&onAutostartAddClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Env page
// ---------------------------------------------------------------------

var g_envs_list: ?*gtk.GtkListBox = null;

fn onEnvEditClicked(button: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    openEnvDialog(@ptrCast(button), @intFromPtr(user_data.?));
}

fn onEnvRemoveClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    removeAt(hypr.EnvVar, &hypr.state.envs, &hypr.state.envs_len, @intFromPtr(user_data.?));
    _ = hypr.saveAll();
    rebuildEnvsList();
}

fn rebuildEnvsList() void {
    const listbox = g_envs_list orelse return;
    gtk.gtk_list_box_remove_all(listbox);
    for (hypr.state.envs[0..hypr.state.envs_len], 0..) |*e, i| {
        const row = gtk.adw_action_row_new();
        var tzb: [MAX_TITLE]u8 = undefined;
        const title: [*:0]const u8 = if (e.key.len != 0) zCopy(e.key.slice(), &tzb) else "env var";
        gtk.adw_preferences_row_set_title(@ptrCast(row), title);
        var sub: [MAX_ZBUF]u8 = undefined;
        gtk.adw_action_row_set_subtitle(row, zCopy(e.value.slice(), &sub));
        addRowButton(row, "Edit", @ptrCast(&onEnvEditClicked), @ptrFromInt(i));
        addRowButton(row, "Remove", @ptrCast(&onEnvRemoveClicked), @ptrFromInt(i));
        gtk.gtk_list_box_append(listbox, @ptrCast(row));
    }
}

fn onEnvDialogClosed(_: *hg.AdwDialog, _: ?*anyopaque) callconv(.c) void {
    rebuildEnvsList();
}

fn openEnvDialog(parent: *anyopaque, idx: usize) void {
    if (idx >= hypr.state.envs_len) return;
    const e = &hypr.state.envs[idx];
    const content = newDialogBox();
    const group = gtk.adw_preferences_group_new();
    addTextRow(group, "Variable", &e.key, 180);
    addTextRow(group, "Value", &e.value, 300);
    gtk.gtk_box_append(content, @ptrCast(group));
    presentDialog(parent, "Edit Environment Variable", content, @ptrCast(&onEnvDialogClosed));
}

fn onEnvAddClicked(button: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (hypr.state.envs_len >= hypr.MAX_ENV) return;
    const e = pushAt(hypr.EnvVar, &hypr.state.envs, hypr.MAX_ENV, &hypr.state.envs_len, .{ .key = .{}, .value = .{} });
    if (e) |ee| {
        ee.key.set("VARIABLE");
        _ = hypr.saveAll();
        rebuildEnvsList();
        openEnvDialog(@ptrCast(button), hypr.state.envs_len - 1);
    }
}

pub fn buildEnvPage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Environment Variables");
    gtk.adw_preferences_group_set_description(group, "hl.env() calls, applied before Hyprland starts.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_envs_list = newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_envs_list.?));
    rebuildEnvsList();
    appendActionButton(outer, "Add Environment Variable", @ptrCast(&onEnvAddClicked), null);
    return outer;
}

// ---------------------------------------------------------------------
// Public entry points
// ---------------------------------------------------------------------

pub fn init() void {
    g_mango = getenv("MANGO_INSTANCE_SIGNATURE") != null;
    if (g_mango) return; // nothing here applies under MangoWM; leave hypr.state alone
    hypr.loadOrInit();
    _ = hypr.ensureBootstrapped();
    discoverMonitorsExternal();
}

/// A placeholder page shown under MangoWM, where hyprland.lua settings have
/// no effect.
fn mangoNoticePage() *gtk.GtkBox {
    const outer = pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Hyprland settings (not available)");
    gtk.adw_preferences_group_set_description(group, "This section edits hyprland.lua, which MangoWM (mangowm) does not run. The bar's own settings live on the Bar pages; the desktop itself is configured from ~/.config/mango instead.");
    gtk.gtk_box_append(outer, @ptrCast(group));
    return outer;
}

pub const pages = struct {
    pub const names = [_][:0]const u8{ "General", "Monitors", "Animations", "Keybinds", "Window Rules", "Workspace Rules", "Layer Rules", "Autostart", "Environment" };
    pub const icons = [_][:0]const u8{ "emblem-system-symbolic", "video-display-symbolic", "media-playlist-repeat-symbolic", "input-keyboard-symbolic", "preferences-system-windows-symbolic", "gnome-panel-window-list-symbolic", "layer-group-symbolic", "system-run-symbolic", "preferences-system-symbolic" };

    pub fn widgets() [9]*gtk.GtkBox {
        // Under MangoWM none of the hyprland.lua pages apply — fill every
        // sidebar slot with the notice so the nav structure stays intact.
        if (g_mango) return .{
            mangoNoticePage(), mangoNoticePage(), mangoNoticePage(),
            mangoNoticePage(), mangoNoticePage(), mangoNoticePage(),
            mangoNoticePage(), mangoNoticePage(), mangoNoticePage(),
        };
        return .{
            buildGeneralPage(),
            buildMonitorsPage(),
            buildAnimationsPage(),
            buildKeybindsPage(),
            buildWindowRulesPage(),
            buildWorkspaceRulesPage(),
            buildLayerRulesPage(),
            buildAutostartPage(),
            buildEnvPage(),
        };
    }
};
