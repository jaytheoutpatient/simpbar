// Simpbar Config — Niri pages. Five focused pages cover the settings the
// installer ships and the ones users touch most: General, Monitors, Keybinds,
// Autostart and Environment. All edits write niri.json + simpbar.kdl through
// niri.zig and Niri live-reloads the managed file.
//
// Reuses hypr_pages.zig's page/list/row helpers (same GTK bindings, same
// "write on every change" convention) without touching hypr.state.

const std = @import("std");
const fmtz = @import("fmtz");
const gtk = @import("welcome_gtk.zig");
const hg = @import("hypr_gtk.zig");
const hp = @import("hypr_pages.zig");
const niri = @import("niri.zig");
const mon = @import("monitors.zig");

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

pub var g_niri: bool = false;

const TRANSFORM_LABELS = [_][:0]const u8{
    "Normal",
    "90°",
    "180°",
    "270°",
    "Flipped",
    "Flipped 90°",
    "Flipped 180°",
    "Flipped 270°",
};
const TRANSFORMS = [_]niri.Transform{
    .normal,  .rot90,     .rot180,     .rot270,
    .flipped, .flipped90, .flipped180, .flipped270,
};

var g_monitors_list: ?*gtk.GtkListBox = null;
var g_binds_list: ?*gtk.GtkListBox = null;
var g_startups_list: ?*gtk.GtkListBox = null;
var g_env_list: ?*gtk.GtkListBox = null;

fn save() void {
    _ = niri.saveAll();
}

// ---------------------------------------------------------------------
// General
// ---------------------------------------------------------------------

fn onGapsChanged(spin: *gtk.GtkSpinButton, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    niri.state.general.gaps = @intCast(@max(gtk.gtk_spin_button_get_value_as_int(spin), 0));
    save();
}

fn onBorderChanged(spin: *gtk.GtkSpinButton, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    niri.state.general.border_width = @intCast(@max(gtk.gtk_spin_button_get_value_as_int(spin), 0));
    save();
}

fn onRingChanged(spin: *gtk.GtkSpinButton, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    niri.state.general.focus_ring_width = @intCast(@max(gtk.gtk_spin_button_get_value_as_int(spin), 0));
    save();
}

fn onColorChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const target: *niri.Text = @ptrCast(@alignCast(user_data.?));
    target.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    save();
}

fn onPreferNoCsd(sw: *gtk.GtkSwitch, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    niri.state.general.prefer_no_csd = gtk.gtk_switch_get_active(sw) != 0;
    save();
}

fn onAnimations(sw: *gtk.GtkSwitch, _: *gtk.GParamSpec, _: ?*anyopaque) callconv(.c) void {
    niri.state.general.animations = gtk.gtk_switch_get_active(sw) != 0;
    save();
}

fn buildGeneralPage() *gtk.GtkBox {
    const outer = hp.pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Layout");
    gtk.adw_preferences_group_set_description(group, "Niri writes these into ~/.config/niri/simpbar.kdl and reloads them live.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    hp.addSpinRow(group, "Window gaps", 0, 64, 1, @floatFromInt(niri.state.general.gaps), @ptrCast(&onGapsChanged), null);
    hp.addSpinRow(group, "Border width", 0, 32, 1, @floatFromInt(niri.state.general.border_width), @ptrCast(&onBorderChanged), null);
    hp.addSpinRow(group, "Focus-ring width", 0, 32, 1, @floatFromInt(niri.state.general.focus_ring_width), @ptrCast(&onRingChanged), null);
    hp.addEntryRow(group, "Active color", niri.state.general.active_color.slice(), 130, @ptrCast(&onColorChanged), @ptrCast(&niri.state.general.active_color));
    hp.addEntryRow(group, "Inactive color", niri.state.general.inactive_color.slice(), 130, @ptrCast(&onColorChanged), @ptrCast(&niri.state.general.inactive_color));
    hp.addSwitchRow(group, "Prefer no client-side decorations", "Ask windows to omit their own titlebars and shadows.", niri.state.general.prefer_no_csd, @ptrCast(&onPreferNoCsd), null);
    hp.addSwitchRow(group, "Animations", "Turning this off writes an animations { off } block.", niri.state.general.animations, @ptrCast(&onAnimations), null);
    return outer;
}

// ---------------------------------------------------------------------
// Monitors
// ---------------------------------------------------------------------

fn modeLabel(o: *const niri.Output, buf: []u8) [:0]const u8 {
    if (o.mode_w == 0 or o.mode_h == 0) return fmtz.bufPrintZ(buf, "auto", .{}) catch "auto";
    if (o.mode_hz > 0)
        return fmtz.bufPrintZ(buf, "{d}x{d}@{d:.0}", .{ o.mode_w, o.mode_h, o.mode_hz }) catch "auto";
    return fmtz.bufPrintZ(buf, "{d}x{d}", .{ o.mode_w, o.mode_h }) catch "auto";
}

fn applyModeIndex(o: *niri.Output, selected: usize) void {
    const caps = niri.capsFor(o.name.slice()) orelse return;
    var n: usize = 0;
    var ri: usize = 0;
    while (ri < caps.n_res) : (ri += 1) {
        const hz_list = caps.hzList(ri);
        const res = caps.resolution(ri);
        const x = std.mem.indexOfScalar(u8, res, 'x') orelse continue;
        if (hz_list.len == 0) {
            if (n == selected) {
                o.mode_w = std.fmt.parseInt(u32, res[0..x], 10) catch 0;
                o.mode_h = std.fmt.parseInt(u32, res[x + 1 ..], 10) catch 0;
                o.mode_hz = 0;
                return;
            }
            n += 1;
        } else {
            for (hz_list) |hz| {
                if (n == selected) {
                    o.mode_w = std.fmt.parseInt(u32, res[0..x], 10) catch 0;
                    o.mode_h = std.fmt.parseInt(u32, res[x + 1 ..], 10) catch 0;
                    o.mode_hz = hz;
                    return;
                }
                n += 1;
            }
        }
    }
}

fn onResolutionChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    applyModeIndex(o, @intCast(gtk.adw_combo_row_get_selected(row)));
    save();
}

fn onModeTextChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    const spec = mon.parseHyprModeString(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    if (spec.w > 0 and spec.h > 0) {
        o.mode_w = @intCast(spec.w);
        o.mode_h = @intCast(spec.h);
        o.mode_hz = spec.hz;
        save();
    }
}

fn onScaleChanged(spin: *gtk.GtkSpinButton, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    o.scale = @max(hg.gtk_spin_button_get_value(spin), 0.1);
    save();
}

fn onXChanged(spin: *gtk.GtkSpinButton, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    o.x = gtk.gtk_spin_button_get_value_as_int(spin);
    save();
}

fn onYChanged(spin: *gtk.GtkSpinButton, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    o.y = gtk.gtk_spin_button_get_value_as_int(spin);
    save();
}

fn onTransformChanged(row: *gtk.AdwComboRow, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    const idx = gtk.adw_combo_row_get_selected(row);
    if (idx < TRANSFORMS.len) o.transform = TRANSFORMS[idx];
    save();
}

fn onOutputEnabled(sw: *gtk.GtkSwitch, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    o.enabled = gtk.gtk_switch_get_active(sw) != 0;
    save();
}

fn outputIndex(o: *niri.Output) ?usize {
    for (niri.state.outputs[0..niri.state.outputs_len], 0..) |*candidate, i| {
        if (candidate == o) return i;
    }
    return null;
}

fn onRemoveOutputClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const o: *niri.Output = @ptrCast(@alignCast(user_data.?));
    if (outputIndex(o)) |idx| {
        niri.removeOutput(idx);
        save();
        rebuildMonitors();
    }
}

fn onDetectOutputs(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    _ = niri.refreshOutputs();
    save();
    rebuildMonitors();
}

fn onArrangeOutputs(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    var cursor: i32 = 0;
    for (niri.state.outputs[0..niri.state.outputs_len]) |*o| {
        o.x = cursor;
        o.y = 0;
        const logical_w: i32 = if (o.mode_w > 0 and o.scale > 0)
            @intFromFloat(@round(@as(f64, @floatFromInt(o.mode_w)) / o.scale))
        else
            1920;
        cursor += logical_w;
    }
    save();
    rebuildMonitors();
}

fn rebuildMonitors() void {
    const list = g_monitors_list orelse return;
    gtk.gtk_list_box_remove_all(list);
    if (niri.state.outputs_len == 0) {
        const label = gtk.gtk_label_new("No outputs detected yet. Press Auto-detect while Niri is running.");
        gtk.gtk_widget_set_margin_top(@ptrCast(label), 12);
        gtk.gtk_widget_set_margin_bottom(@ptrCast(label), 12);
        gtk.gtk_list_box_append(list, @ptrCast(label));
        return;
    }
    for (niri.state.outputs[0..niri.state.outputs_len]) |*o| {
        const group = gtk.adw_preferences_group_new();
        var title_buf: [96]u8 = undefined;
        const title = fmtz.bufPrintZ(&title_buf, "{s}", .{o.name.slice()}) catch "Output";
        gtk.adw_preferences_group_set_title(group, title);
        var sub_buf: [160]u8 = undefined;
        var mode_buf: [40]u8 = undefined;
        const sub = fmtz.bufPrintZ(&sub_buf, "Mode {s}  ·  scale {d:.2}", .{ modeLabel(o, &mode_buf), o.scale }) catch "Monitor output";
        gtk.adw_preferences_group_set_description(group, sub);

        hp.addSwitchRow(group, "Enabled", "Write this output to the managed config.", o.enabled, @ptrCast(&onOutputEnabled), o);
        if (niri.capsFor(o.name.slice())) |caps| {
            var label_bufs: [64][40:0]u8 = undefined;
            var labels: [64][*:0]const u8 = undefined;
            var count: usize = 0;
            var selected: c_uint = 0;
            var ri: usize = 0;
            while (ri < caps.n_res and count < labels.len) : (ri += 1) {
                const res = caps.resolution(ri);
                const x = std.mem.indexOfScalar(u8, res, 'x') orelse continue;
                const w = std.fmt.parseInt(u32, res[0..x], 10) catch 0;
                const h = std.fmt.parseInt(u32, res[x + 1 ..], 10) catch 0;
                const hz_list = caps.hzList(ri);
                if (hz_list.len == 0) {
                    const z = fmtz.bufPrintZ(&label_bufs[count], "{s}", .{res}) catch continue;
                    labels[count] = z.ptr;
                    if (w == o.mode_w and h == o.mode_h) selected = @intCast(count);
                    count += 1;
                } else {
                    for (hz_list) |hz| {
                        if (count >= labels.len) break;
                        const z = fmtz.bufPrintZ(&label_bufs[count], "{s} @ {d:.0} Hz", .{ res, hz }) catch continue;
                        labels[count] = z.ptr;
                        if (w == o.mode_w and h == o.mode_h and @abs(hz - o.mode_hz) < 0.75) selected = @intCast(count);
                        count += 1;
                    }
                }
            }
            if (count > 0) {
                hp.addComboRow(group, "Resolution / refresh", labels[0..count], selected, @ptrCast(&onResolutionChanged), o);
            }
        } else {
            var mode_buf2: [40]u8 = undefined;
            hp.addEntryRow(group, "Mode (WxH@Hz)", modeLabel(o, &mode_buf2), 170, @ptrCast(&onModeTextChanged), o);
        }
        hp.addSpinRow(group, "Scale", 0.5, 4.0, 0.25, o.scale, @ptrCast(&onScaleChanged), o);
        var transform_ptrs: [8][*:0]const u8 = undefined;
        for (TRANSFORM_LABELS, 0..) |label, ti| transform_ptrs[ti] = label.ptr;
        hp.addComboRow(group, "Transform", transform_ptrs[0..], switch (o.transform) {
            .normal => 0,
            .rot90 => 1,
            .rot180 => 2,
            .rot270 => 3,
            .flipped => 4,
            .flipped90 => 5,
            .flipped180 => 6,
            .flipped270 => 7,
        }, @ptrCast(&onTransformChanged), o);
        hp.addSpinRow(group, "Position X", -10000, 10000, 1, @floatFromInt(o.x), @ptrCast(&onXChanged), o);
        hp.addSpinRow(group, "Position Y", -10000, 10000, 1, @floatFromInt(o.y), @ptrCast(&onYChanged), o);

        const remove_row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(remove_row), "Remove this output");
        hp.addRowButton(remove_row, "Remove", @ptrCast(&onRemoveOutputClicked), o);
        gtk.adw_preferences_group_add(group, @ptrCast(remove_row));

        const row = gtk.gtk_list_box_row_new();
        gtk.gtk_list_box_row_set_child(row, @ptrCast(group));
        gtk.gtk_list_box_append(list, @ptrCast(row));
    }
}

fn buildMonitorsPage() *gtk.GtkBox {
    const outer = hp.pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Outputs");
    gtk.adw_preferences_group_set_description(group, "Resolution, refresh, scale, transform and position are written as Niri output blocks. Auto-detect fills them from `niri msg --json outputs`.");
    gtk.gtk_box_append(outer, @ptrCast(group));

    g_monitors_list = hp.newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_monitors_list.?));
    rebuildMonitors();
    hp.appendActionButton(outer, "Auto-detect Monitors", @ptrCast(&onDetectOutputs), null);
    hp.appendActionButton(outer, "Arrange Side-by-Side", @ptrCast(&onArrangeOutputs), null);
    return outer;
}

// ---------------------------------------------------------------------
// Keybinds
// ---------------------------------------------------------------------

fn onBindKeyChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const b: *niri.Bind = @ptrCast(@alignCast(user_data.?));
    b.key.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    save();
}

fn onBindActionChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const b: *niri.Bind = @ptrCast(@alignCast(user_data.?));
    b.action.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    save();
}

fn bindIndex(b: *niri.Bind) ?usize {
    for (niri.state.binds[0..niri.state.binds_len], 0..) |*candidate, i| {
        if (candidate == b) return i;
    }
    return null;
}

fn onRemoveBind(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const b: *niri.Bind = @ptrCast(@alignCast(user_data.?));
    if (bindIndex(b)) |idx| {
        niri.removeBind(idx);
        save();
        rebuildBinds();
    }
}

fn onAddBind(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    niri.addBindRow();
    save();
    rebuildBinds();
}

fn rebuildBinds() void {
    const list = g_binds_list orelse return;
    gtk.gtk_list_box_remove_all(list);
    for (niri.state.binds[0..niri.state.binds_len]) |*b| {
        const row = gtk.gtk_list_box_row_new();
        const box = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 8);
        gtk.gtk_widget_set_margin_top(@ptrCast(box), 6);
        gtk.gtk_widget_set_margin_bottom(@ptrCast(box), 6);
        gtk.gtk_widget_set_margin_start(@ptrCast(box), 8);
        gtk.gtk_widget_set_margin_end(@ptrCast(box), 8);

        const key_entry = gtk.gtk_entry_new();
        gtk.gtk_widget_set_size_request(@ptrCast(key_entry), 160, -1);
        gtk.gtk_entry_set_placeholder_text(key_entry, "Mod+Return");
        hp.setEntryZ(gtk.gtk_entry_get_buffer(key_entry), b.key.slice());
        _ = gtk.g_signal_connect_data(@ptrCast(gtk.gtk_entry_get_buffer(key_entry)), "notify::text", @ptrCast(&onBindKeyChanged), b, null, 0);
        gtk.gtk_box_append(box, @ptrCast(key_entry));

        const action_entry = gtk.gtk_entry_new();
        gtk.gtk_widget_set_hexpand(@ptrCast(action_entry), 1);
        gtk.gtk_entry_set_placeholder_text(action_entry, "spawn \"foot\"");
        hp.setEntryZ(gtk.gtk_entry_get_buffer(action_entry), b.action.slice());
        _ = gtk.g_signal_connect_data(@ptrCast(gtk.gtk_entry_get_buffer(action_entry)), "notify::text", @ptrCast(&onBindActionChanged), b, null, 0);
        gtk.gtk_box_append(box, @ptrCast(action_entry));

        const remove = gtk.gtk_button_new_from_icon_name("user-trash-symbolic");
        _ = gtk.g_signal_connect_data(@ptrCast(remove), "clicked", @ptrCast(&onRemoveBind), b, null, 0);
        gtk.gtk_box_append(box, @ptrCast(remove));

        gtk.gtk_list_box_row_set_child(row, @ptrCast(box));
        gtk.gtk_list_box_append(list, @ptrCast(row));
    }
}

fn buildKeybindsPage() *gtk.GtkBox {
    const outer = hp.pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Keybinds");
    gtk.adw_preferences_group_set_description(group, "Each row is `KEY { ACTION; }` in Niri's binds block. Use Niri's action syntax, e.g. spawn \"foot\" or focus-workspace 2.");
    gtk.gtk_box_append(outer, @ptrCast(group));
    g_binds_list = hp.newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_binds_list.?));
    rebuildBinds();
    hp.appendActionButton(outer, "Add Keybind", @ptrCast(&onAddBind), null);
    return outer;
}

// ---------------------------------------------------------------------
// Autostart
// ---------------------------------------------------------------------

fn onStartupChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const t: *niri.Text = @ptrCast(@alignCast(user_data.?));
    t.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    save();
}

fn startupIndex(t: *niri.Text) ?usize {
    for (niri.state.startups[0..niri.state.startups_len], 0..) |*candidate, i| {
        if (candidate == t) return i;
    }
    return null;
}

fn onRemoveStartup(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const t: *niri.Text = @ptrCast(@alignCast(user_data.?));
    if (startupIndex(t)) |idx| {
        niri.removeStartup(idx);
        save();
        rebuildStartups();
    }
}

fn onAddStartup(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    niri.addStartupRow();
    save();
    rebuildStartups();
}

fn rebuildStartups() void {
    const list = g_startups_list orelse return;
    gtk.gtk_list_box_remove_all(list);
    for (niri.state.startups[0..niri.state.startups_len]) |*t| {
        const row = gtk.gtk_list_box_row_new();
        const box = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 8);
        gtk.gtk_widget_set_margin_top(@ptrCast(box), 6);
        gtk.gtk_widget_set_margin_bottom(@ptrCast(box), 6);
        gtk.gtk_widget_set_margin_start(@ptrCast(box), 8);
        gtk.gtk_widget_set_margin_end(@ptrCast(box), 8);
        const entry = gtk.gtk_entry_new();
        gtk.gtk_widget_set_hexpand(@ptrCast(entry), 1);
        gtk.gtk_entry_set_placeholder_text(entry, "command --flag");
        hp.setEntryZ(gtk.gtk_entry_get_buffer(entry), t.slice());
        _ = gtk.g_signal_connect_data(@ptrCast(gtk.gtk_entry_get_buffer(entry)), "notify::text", @ptrCast(&onStartupChanged), t, null, 0);
        gtk.gtk_box_append(box, @ptrCast(entry));
        const remove = gtk.gtk_button_new_from_icon_name("user-trash-symbolic");
        _ = gtk.g_signal_connect_data(@ptrCast(remove), "clicked", @ptrCast(&onRemoveStartup), t, null, 0);
        gtk.gtk_box_append(box, @ptrCast(remove));
        gtk.gtk_list_box_row_set_child(row, @ptrCast(box));
        gtk.gtk_list_box_append(list, @ptrCast(row));
    }
}

fn buildAutostartPage() *gtk.GtkBox {
    const outer = hp.pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Autostart");
    gtk.adw_preferences_group_set_description(group, "Commands written as spawn-sh-at-startup. These run once when Niri starts.");
    gtk.gtk_box_append(outer, @ptrCast(group));
    g_startups_list = hp.newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_startups_list.?));
    rebuildStartups();
    hp.appendActionButton(outer, "Add Startup Command", @ptrCast(&onAddStartup), null);
    return outer;
}

// ---------------------------------------------------------------------
// Environment
// ---------------------------------------------------------------------

fn onEnvKeyChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const e: *niri.EnvVar = @ptrCast(@alignCast(user_data.?));
    e.key.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    save();
}

fn onEnvValueChanged(buffer: *gtk.GtkEntryBuffer, _: *gtk.GParamSpec, user_data: ?*anyopaque) callconv(.c) void {
    const e: *niri.EnvVar = @ptrCast(@alignCast(user_data.?));
    e.value.set(std.mem.span(gtk.gtk_entry_buffer_get_text(buffer)));
    save();
}

fn envIndex(e: *niri.EnvVar) ?usize {
    for (niri.state.env[0..niri.state.env_len], 0..) |*candidate, i| {
        if (candidate == e) return i;
    }
    return null;
}

fn onRemoveEnv(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const e: *niri.EnvVar = @ptrCast(@alignCast(user_data.?));
    if (envIndex(e)) |idx| {
        niri.removeEnv(idx);
        save();
        rebuildEnv();
    }
}

fn onAddEnv(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    niri.addEnvRow();
    save();
    rebuildEnv();
}

fn rebuildEnv() void {
    const list = g_env_list orelse return;
    gtk.gtk_list_box_remove_all(list);
    for (niri.state.env[0..niri.state.env_len]) |*e| {
        const row = gtk.gtk_list_box_row_new();
        const box = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 8);
        gtk.gtk_widget_set_margin_top(@ptrCast(box), 6);
        gtk.gtk_widget_set_margin_bottom(@ptrCast(box), 6);
        gtk.gtk_widget_set_margin_start(@ptrCast(box), 8);
        gtk.gtk_widget_set_margin_end(@ptrCast(box), 8);
        const key_entry = gtk.gtk_entry_new();
        gtk.gtk_widget_set_size_request(@ptrCast(key_entry), 180, -1);
        gtk.gtk_entry_set_placeholder_text(key_entry, "KEY");
        hp.setEntryZ(gtk.gtk_entry_get_buffer(key_entry), e.key.slice());
        _ = gtk.g_signal_connect_data(@ptrCast(gtk.gtk_entry_get_buffer(key_entry)), "notify::text", @ptrCast(&onEnvKeyChanged), e, null, 0);
        gtk.gtk_box_append(box, @ptrCast(key_entry));
        const value_entry = gtk.gtk_entry_new();
        gtk.gtk_widget_set_hexpand(@ptrCast(value_entry), 1);
        gtk.gtk_entry_set_placeholder_text(value_entry, "value");
        hp.setEntryZ(gtk.gtk_entry_get_buffer(value_entry), e.value.slice());
        _ = gtk.g_signal_connect_data(@ptrCast(gtk.gtk_entry_get_buffer(value_entry)), "notify::text", @ptrCast(&onEnvValueChanged), e, null, 0);
        gtk.gtk_box_append(box, @ptrCast(value_entry));
        const remove = gtk.gtk_button_new_from_icon_name("user-trash-symbolic");
        _ = gtk.g_signal_connect_data(@ptrCast(remove), "clicked", @ptrCast(&onRemoveEnv), e, null, 0);
        gtk.gtk_box_append(box, @ptrCast(remove));
        gtk.gtk_list_box_row_set_child(row, @ptrCast(box));
        gtk.gtk_list_box_append(list, @ptrCast(row));
    }
}

fn buildEnvPage() *gtk.GtkBox {
    const outer = hp.pageBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Environment");
    gtk.adw_preferences_group_set_description(group, "Written into Niri's environment block. PATH and Qt theme are seeded by the installer.");
    gtk.gtk_box_append(outer, @ptrCast(group));
    g_env_list = hp.newListBox();
    gtk.gtk_box_append(outer, @ptrCast(g_env_list.?));
    rebuildEnv();
    hp.appendActionButton(outer, "Add Environment Variable", @ptrCast(&onAddEnv), null);
    return outer;
}

// ---------------------------------------------------------------------
// Public entry points
// ---------------------------------------------------------------------

pub fn init() void {
    g_niri = getenv("NIRI_SOCKET") != null;
    if (!g_niri) return;
    niri.loadOrInit();
    _ = niri.ensureBootstrapped();
    _ = niri.refreshOutputs();
}

pub fn reload() void {
    _ = niri.reloadNiri();
}

pub const pages = struct {
    pub const names = [_][:0]const u8{ "General", "Monitors", "Keybinds", "Autostart", "Environment" };
    pub const icons = [_][:0]const u8{ "emblem-system-symbolic", "video-display-symbolic", "input-keyboard-symbolic", "system-run-symbolic", "preferences-system-symbolic" };

    pub fn widgets() [5]*gtk.GtkBox {
        return .{
            buildGeneralPage(),
            buildMonitorsPage(),
            buildKeybindsPage(),
            buildAutostartPage(),
            buildEnvPage(),
        };
    }
};
