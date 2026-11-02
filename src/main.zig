//! Press - a fast, native video compressor.
//!
//! Drop a video (or click to browse). Pick a quality. Compress with ffmpeg.
//! Progress streams back through the effects channel as ordinary messages.

const std = @import("std");
const builtin = @import("builtin");
const runner = @import("runner");
const native_sdk = @import("native_sdk");

pub const panic = std.debug.FullPanic(native_sdk.debug.capturePanic);

const canvas = native_sdk.canvas;
const geometry = native_sdk.geometry;

const canvas_label = "main-canvas";
const window_width: f32 = 480;
const window_height: f32 = 700;
pub const window_min_width: f32 = 420;
pub const window_min_height: f32 = 580;
pub const header_natural_height: f32 = 52;

const max_path_bytes = 512;
const max_name_bytes = 128;
const max_note_bytes = 160;
const max_meta_bytes = 96;

// Effect keys - one concurrent op per identity.
pub const pick_key: u64 = 1;
pub const probe_key: u64 = 2;
pub const compress_key: u64 = 3;
pub const size_key: u64 = 4;
pub const reveal_key: u64 = 5;

const app_permissions = [_][]const u8{ native_sdk.security.permission_command, native_sdk.security.permission_view };
const shell_views = [_]native_sdk.ShellView{
    .{
        .label = canvas_label,
        .kind = .gpu_surface,
        .fill = true,
        .role = "Video compressor canvas",
        .accessibility_label = "Press video compressor",
        .gpu_backend = .metal,
        .gpu_pixel_format = .bgra8_unorm,
        .gpu_present_mode = .timer,
        .gpu_alpha_mode = .@"opaque",
        .gpu_color_space = .srgb,
        .gpu_vsync = true,
    },
};
const shell_windows = [_]native_sdk.ShellWindow{.{
    .label = "main",
    .title = "Press",
    .width = window_width,
    .height = window_height,
    .min_width = window_min_width,
    .min_height = window_min_height,
    .restore_state = false,
    .titlebar = .hidden_inset_tall,
    .views = &shell_views,
}};
pub const shell_scene: native_sdk.ShellConfig = .{ .windows = &shell_windows };

// ------------------------------------------------------------------ model

pub const Phase = enum {
    idle,
    probing,
    ready,
    compressing,
    done,
    failed,
};

pub const Quality = enum {
    lean,
    balanced,
    crisp,

    pub fn label(self: Quality) []const u8 {
        return switch (self) {
            .lean => "Lean",
            .balanced => "Balanced",
            .crisp => "Crisp",
        };
    }

    pub fn blurb(self: Quality) []const u8 {
        return switch (self) {
            .lean => "Share links, previews, chat",
            .balanced => "Everyday export default",
            .crisp => "Keep more fine detail",
        };
    }

    pub fn detail(self: Quality) []const u8 {
        return switch (self) {
            .lean => "CRF 32",
            .balanced => "CRF 28",
            .crisp => "CRF 23",
        };
    }

    pub fn crf(self: Quality) []const u8 {
        return switch (self) {
            .lean => "32",
            .balanced => "28",
            .crisp => "23",
        };
    }

    pub fn preset(self: Quality) []const u8 {
        return switch (self) {
            .lean => "veryfast",
            .balanced => "fast",
            .crisp => "medium",
        };
    }
};

pub const QualityChoice = struct {
    quality: Quality,
    name: []const u8,
    blurb: []const u8,
    detail: []const u8,
};

pub const Msg = union(enum) {
    browse,
    clear,
    compress,
    cancel,
    reveal,
    set_quality: Quality,
    /// Paths from OS file drop (host wrapper copies into model first).
    accept_dropped,
    pick_done: native_sdk.EffectExit,
    probe_done: native_sdk.EffectExit,
    compress_line: native_sdk.EffectLine,
    compress_done: native_sdk.EffectExit,
    size_done: native_sdk.EffectExit,
    reveal_done: native_sdk.EffectExit,
    chrome_changed: native_sdk.WindowChrome,
    system_scheme: canvas.ColorScheme,

    pub const view_unbound = .{
        "accept_dropped",
        "pick_done",
        "probe_done",
        "compress_line",
        "compress_done",
        "size_done",
        "reveal_done",
        "chrome_changed",
        "system_scheme",
    };
};

pub const Model = struct {
    phase: Phase = .idle,
    quality: Quality = .balanced,

    path_storage: [max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    name_storage: [max_name_bytes]u8 = undefined,
    name_len: usize = 0,
    out_path_storage: [max_path_bytes]u8 = undefined,
    out_path_len: usize = 0,

    /// Dropped path staging (host writes, update consumes).
    drop_storage: [max_path_bytes]u8 = undefined,
    drop_len: usize = 0,

    source_bytes: u64 = 0,
    output_bytes: u64 = 0,
    duration_ms: u64 = 0,
    width: u32 = 0,
    height: u32 = 0,

    progress: f32 = 0,
    note_storage: [max_note_bytes]u8 = undefined,
    note_len: usize = 0,
    meta_storage: [max_meta_bytes]u8 = undefined,
    meta_len: usize = 0,

    chrome_leading: f32 = 0,
    chrome_trailing: f32 = 0,
    header_height: f32 = header_natural_height,
    system_scheme: canvas.ColorScheme = .dark,

    /// Runtime-registered illustration pixels (0 until boot registers them).
    hero_image: u64 = 0,
    done_image: u64 = 0,

    pub const qualities = [_]QualityChoice{
        .{ .quality = .lean, .name = "Lean", .blurb = "Share links, previews, chat", .detail = "CRF 32" },
        .{ .quality = .balanced, .name = "Balanced", .blurb = "Everyday export default", .detail = "CRF 28" },
        .{ .quality = .crisp, .name = "Crisp", .blurb = "Keep more fine detail", .detail = "CRF 23" },
    };

    pub fn path(model: *const Model) []const u8 {
        return model.path_storage[0..model.path_len];
    }

    pub fn fileName(model: *const Model) []const u8 {
        return model.name_storage[0..model.name_len];
    }

    pub fn outPath(model: *const Model) []const u8 {
        return model.out_path_storage[0..model.out_path_len];
    }

    pub fn note(model: *const Model) []const u8 {
        return model.note_storage[0..model.note_len];
    }

    pub fn metaLine(model: *const Model) []const u8 {
        return model.meta_storage[0..model.meta_len];
    }

    pub fn isIdle(model: *const Model) bool {
        return model.phase == .idle;
    }

    pub fn isProbing(model: *const Model) bool {
        return model.phase == .probing;
    }

    pub fn isReady(model: *const Model) bool {
        return model.phase == .ready;
    }

    pub fn isCompressing(model: *const Model) bool {
        return model.phase == .compressing;
    }

    pub fn isDone(model: *const Model) bool {
        return model.phase == .done;
    }

    pub fn isFailed(model: *const Model) bool {
        return model.phase == .failed;
    }

    pub fn hasFile(model: *const Model) bool {
        return model.path_len > 0 and (model.phase == .ready or model.phase == .compressing or model.phase == .done or model.phase == .failed or model.phase == .probing);
    }

    pub fn canCompress(model: *const Model) bool {
        return model.path_len > 0 and (model.phase == .ready or model.phase == .failed or model.phase == .done);
    }

    pub fn canCancel(model: *const Model) bool {
        return model.phase == .compressing;
    }

    pub fn canReveal(model: *const Model) bool {
        return model.phase == .done and model.out_path_len > 0;
    }

    pub fn qualityBlurb(model: *const Model) []const u8 {
        return model.quality.blurb();
    }

    pub fn qualityName(model: *const Model) []const u8 {
        return model.quality.label();
    }

    pub fn qualityDetail(model: *const Model) []const u8 {
        return model.quality.detail();
    }

    pub fn outFileName(model: *const Model) []const u8 {
        return pathBasename(model.outPath());
    }

    pub fn phaseBadge(model: *const Model) []const u8 {
        return switch (model.phase) {
            .idle => "",
            .probing => "Reading",
            .ready => "Ready",
            .compressing => "Working",
            .done => "Done",
            .failed => "Failed",
        };
    }

    pub fn phaseDetail(model: *const Model) []const u8 {
        return switch (model.phase) {
            .compressing => "Encoding H.264 + AAC",
            .probing => "Inspecting streams",
            .done => "Finished",
            .failed => "Stopped",
            else => "",
        };
    }

    pub fn progressFraction(model: *const Model) f32 {
        if (model.phase == .done) return 1;
        if (model.phase != .compressing) return 0;
        return @min(1, @max(0, model.progress));
    }

    pub fn progressPercent(model: *const Model) u32 {
        return @intFromFloat(@round(model.progressFraction() * 100));
    }

    pub fn progressLabel(model: *const Model, arena: std.mem.Allocator) []const u8 {
        return std.fmt.allocPrint(arena, "{d}%", .{model.progressPercent()}) catch "";
    }

    pub fn sourceSizeLabel(model: *const Model, arena: std.mem.Allocator) []const u8 {
        return formatBytes(arena, model.source_bytes);
    }

    pub fn outputSizeLabel(model: *const Model, arena: std.mem.Allocator) []const u8 {
        return formatBytes(arena, model.output_bytes);
    }

    pub fn savingsLabel(model: *const Model, arena: std.mem.Allocator) []const u8 {
        if (model.source_bytes == 0 or model.output_bytes == 0) {
            return "Done";
        }
        if (model.output_bytes > model.source_bytes) {
            const grew = model.output_bytes - model.source_bytes;
            const pct = @as(u32, @intCast((grew * 100) / model.source_bytes));
            return std.fmt.allocPrint(arena, "Grew {d}%", .{pct}) catch "Grew larger";
        }
        if (model.output_bytes == model.source_bytes) {
            return "Same size";
        }
        const saved = model.source_bytes - model.output_bytes;
        const pct = @as(u32, @intCast((saved * 100) / model.source_bytes));
        return std.fmt.allocPrint(arena, "{d}% smaller", .{pct}) catch "Smaller";
    }

    pub fn savingsIsWin(model: *const Model) bool {
        return model.output_bytes > 0 and model.source_bytes > 0 and model.output_bytes < model.source_bytes;
    }

    pub fn savingsIsLoss(model: *const Model) bool {
        return model.output_bytes > 0 and model.source_bytes > 0 and model.output_bytes > model.source_bytes;
    }

    pub fn durationLabel(model: *const Model, arena: std.mem.Allocator) []const u8 {
        if (model.duration_ms == 0) return "";
        const total_s = model.duration_ms / 1000;
        const m = total_s / 60;
        const s = total_s % 60;
        return std.fmt.allocPrint(arena, "{d}:{d:0>2}", .{ m, s }) catch "";
    }

    pub fn resolutionLabel(model: *const Model, arena: std.mem.Allocator) []const u8 {
        if (model.width == 0 or model.height == 0) return "";
        return std.fmt.allocPrint(arena, "{d}x{d}", .{ model.width, model.height }) catch "";
    }

    pub fn statusLine(model: *const Model, arena: std.mem.Allocator) []const u8 {
        const n = model.note();
        if (n.len > 0) return n;
        return switch (model.phase) {
            .idle => "Drop a video or choose one",
            .probing => "Reading video...",
            .ready => std.fmt.allocPrint(arena, "{s}  /  {s}", .{ model.quality.label(), model.quality.detail() }) catch "Ready",
            .compressing => std.fmt.allocPrint(arena, "Encoding  /  {d}%", .{model.progressPercent()}) catch "Encoding",
            .done => std.fmt.allocPrint(arena, "Saved  /  {s}", .{pathBasename(model.outPath())}) catch "Saved",
            .failed => "Something went wrong",
        };
    }

    pub fn setNote(model: *Model, comptime fmt: []const u8, args: anytype) void {
        const written = std.fmt.bufPrint(&model.note_storage, fmt, args) catch {
            model.note_len = 0;
            return;
        };
        model.note_len = written.len;
    }

    pub fn clearNote(model: *Model) void {
        model.note_len = 0;
    }

    pub fn setDropPath(model: *Model, value: []const u8) void {
        const len = @min(value.len, max_path_bytes);
        @memcpy(model.drop_storage[0..len], value[0..len]);
        model.drop_len = len;
    }

    pub fn setPath(model: *Model, value: []const u8) void {
        const trimmed = std.mem.trim(u8, value, " \t\r\n");
        const len = @min(trimmed.len, max_path_bytes);
        @memcpy(model.path_storage[0..len], trimmed[0..len]);
        model.path_len = len;

        const base = pathBasename(model.path());
        const name_len = @min(base.len, max_name_bytes);
        @memcpy(model.name_storage[0..name_len], base[0..name_len]);
        model.name_len = name_len;

        model.buildOutPath();
    }

    pub fn clearFile(model: *Model) void {
        model.phase = .idle;
        model.path_len = 0;
        model.name_len = 0;
        model.out_path_len = 0;
        model.drop_len = 0;
        model.source_bytes = 0;
        model.output_bytes = 0;
        model.duration_ms = 0;
        model.width = 0;
        model.height = 0;
        model.progress = 0;
        model.meta_len = 0;
        model.clearNote();
    }

    fn buildOutPath(model: *Model) void {
        const src = model.path();
        if (src.len == 0) {
            model.out_path_len = 0;
            return;
        }
        // Strip extension(s), and any trailing ".press" so re-compressing
        // a previous Press export does not produce ".press.press.mp4".
        const stem = pathStemClean(src);
        var buffer: [max_path_bytes]u8 = undefined;
        var written = std.fmt.bufPrint(&buffer, "{s}.press.mp4", .{stem}) catch {
            model.out_path_len = 0;
            return;
        };
        // If that would overwrite the source, bump to .press2.mp4.
        if (std.mem.eql(u8, written, src)) {
            written = std.fmt.bufPrint(&buffer, "{s}.press2.mp4", .{stem}) catch {
                model.out_path_len = 0;
                return;
            };
        }
        const len = @min(written.len, max_path_bytes);
        @memcpy(model.out_path_storage[0..len], written[0..len]);
        model.out_path_len = len;
    }

    pub fn refreshMeta(model: *Model) void {
        var buffer: [max_meta_bytes]u8 = undefined;
        var len: usize = 0;

        const append = struct {
            fn go(buf: []u8, used: *usize, comptime fmt: []const u8, args: anytype) void {
                if (used.* >= buf.len) return;
                const written = std.fmt.bufPrint(buf[used.*..], fmt, args) catch return;
                used.* += written.len;
            }
        }.go;

        if (model.width > 0 and model.height > 0) {
            append(&buffer, &len, "{d}x{d}", .{ model.width, model.height });
        }
        if (model.duration_ms > 0) {
            if (len > 0) append(&buffer, &len, "  |  ", .{});
            const total_s = model.duration_ms / 1000;
            append(&buffer, &len, "{d}:{d:0>2}", .{ total_s / 60, total_s % 60 });
        }
        if (model.source_bytes > 0) {
            if (len > 0) append(&buffer, &len, "  |  ", .{});
            if (model.source_bytes >= 1024 * 1024 * 1024) {
                const gb = @as(f64, @floatFromInt(model.source_bytes)) / (1024.0 * 1024.0 * 1024.0);
                append(&buffer, &len, "{d:.2} GB", .{gb});
            } else if (model.source_bytes >= 1024 * 1024) {
                const mb = @as(f64, @floatFromInt(model.source_bytes)) / (1024.0 * 1024.0);
                append(&buffer, &len, "{d:.1} MB", .{mb});
            } else if (model.source_bytes >= 1024) {
                const kb = @as(f64, @floatFromInt(model.source_bytes)) / 1024.0;
                append(&buffer, &len, "{d:.0} KB", .{kb});
            } else {
                append(&buffer, &len, "{d} B", .{model.source_bytes});
            }
        }
        @memcpy(model.meta_storage[0..len], buffer[0..len]);
        model.meta_len = len;
    }
};

fn pathBasename(value: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, value, '/')) |index| {
        if (index + 1 < value.len) return value[index + 1 ..];
    }
    return value;
}

fn pathStem(value: []const u8) []const u8 {
    const base_start = if (std.mem.lastIndexOfScalar(u8, value, '/')) |i| i + 1 else 0;
    const base = value[base_start..];
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        if (dot > 0) return value[0 .. base_start + dot];
    }
    return value;
}

/// Path without extension, and without a trailing ".press" segment so
/// re-exports stay `name.press.mp4` instead of `name.press.press.mp4`.
fn pathStemClean(value: []const u8) []const u8 {
    var stem = pathStem(value);
    while (std.mem.endsWith(u8, stem, ".press")) {
        stem = stem[0 .. stem.len - ".press".len];
    }
    // Also strip ".repress" if someone re-exports twice with old builds.
    while (std.mem.endsWith(u8, stem, ".repress")) {
        stem = stem[0 .. stem.len - ".repress".len];
    }
    return stem;
}

fn formatBytes(arena: std.mem.Allocator, bytes: u64) []const u8 {
    if (bytes >= 1024 * 1024 * 1024) {
        const gb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0 * 1024.0);
        return std.fmt.allocPrint(arena, "{d:.2} GB", .{gb}) catch "";
    }
    if (bytes >= 1024 * 1024) {
        const mb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0);
        return std.fmt.allocPrint(arena, "{d:.1} MB", .{mb}) catch "";
    }
    if (bytes >= 1024) {
        const kb = @as(f64, @floatFromInt(bytes)) / 1024.0;
        return std.fmt.allocPrint(arena, "{d:.0} KB", .{kb}) catch "";
    }
    return std.fmt.allocPrint(arena, "{d} B", .{bytes}) catch "";
}

pub fn isVideoPath(path: []const u8) bool {
    const lower_ext = extensionLower(path);
    const exts = [_][]const u8{ ".mp4", ".mov", ".m4v", ".mkv", ".avi", ".webm", ".mpeg", ".mpg", ".wmv", ".flv", ".ts", ".mts", ".m2ts", ".3gp" };
    for (exts) |ext| {
        if (std.mem.eql(u8, lower_ext, ext)) return true;
    }
    return false;
}

fn extensionLower(path: []const u8) []const u8 {
    const base = pathBasename(path);
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        // Return a stack-ish view: callers only compare against short literals,
        // so we lowercase into a threadlocal buffer.
        const ext = base[dot..];
        const ExtBuf = struct {
            var buf: [16]u8 = undefined;
        };
        if (ext.len >= ExtBuf.buf.len) return ext;
        for (ext, 0..) |c, i| {
            ExtBuf.buf[i] = std.ascii.toLower(c);
        }
        return ExtBuf.buf[0..ext.len];
    }
    return "";
}

// ------------------------------------------------------------------ update

const CompressApp = native_sdk.UiAppWithFeatures(Model, Msg, .{ .runtime_markup = dev_markup_reload });
pub const Effects = CompressApp.Effects;

pub fn update(model: *Model, msg: Msg, fx: *Effects) void {
    switch (msg) {
        .browse => {
            if (model.phase == .compressing or model.phase == .probing) return;
            model.setNote("Opening file picker...", .{});
            // Native open panel via AppleScript - keeps the UiApp pure.
            fx.spawn(.{
                .key = pick_key,
                .argv = &.{
                    "osascript",
                    "-e",
                    "POSIX path of (choose file of type {\"public.movie\", \"public.mpeg-4\", \"com.apple.quicktime-movie\", \"public.avi\", \"org.webmproject.webm\", \"public.mpeg\"} with prompt \"Choose a video to compress\")",
                },
                .output = .collect,
                .on_exit = Effects.exitMsg(.pick_done),
            });
        },
        .clear => {
            if (model.phase == .compressing) {
                fx.cancel(compress_key);
            }
            model.clearFile();
        },
        .set_quality => |q| {
            if (model.phase == .compressing) return;
            model.quality = q;
            if (model.phase == .done or model.phase == .failed) {
                model.phase = .ready;
                model.progress = 0;
                model.output_bytes = 0;
                model.clearNote();
            }
        },
        .accept_dropped => {
            if (model.drop_len == 0) return;
            if (model.phase == .compressing) {
                model.setNote("Wait for the current job to finish", .{});
                return;
            }
            const dropped = model.drop_storage[0..model.drop_len];
            if (!isVideoPath(dropped)) {
                model.setNote("That doesn't look like a video file", .{});
                return;
            }
            beginProbe(model, fx, dropped);
        },
        .compress => {
            if (model.path_len == 0) return;
            if (model.phase != .ready and model.phase != .failed and model.phase != .done) return;
            startCompress(model, fx);
        },
        .cancel => {
            if (model.phase != .compressing) return;
            fx.cancel(compress_key);
            model.phase = .ready;
            model.progress = 0;
            model.setNote("Cancelled", .{});
        },
        .reveal => {
            if (!model.canReveal()) return;
            fx.spawn(.{
                .key = reveal_key,
                .argv = &.{ "open", "-R", model.outPath() },
                .output = .collect,
                .on_exit = Effects.exitMsg(.reveal_done),
            });
        },
        .pick_done => |exit| {
            if (exit.reason != .exited or exit.code != 0) {
                // User cancelled the panel, or osascript failed.
                if (model.phase == .idle or model.phase == .ready) model.clearNote();
                return;
            }
            const picked = std.mem.trim(u8, exit.output, " \t\r\n");
            if (picked.len == 0) {
                model.clearNote();
                return;
            }
            if (!isVideoPath(picked)) {
                model.setNote("That doesn't look like a video file", .{});
                return;
            }
            beginProbe(model, fx, picked);
        },
        .probe_done => |exit| {
            if (model.phase != .probing) return;
            if (exit.reason != .exited or exit.code != 0) {
                model.phase = .failed;
                const tail = std.mem.trim(u8, exit.stderr_tail, " \t\r\n");
                if (tail.len > 0) {
                    model.setNote("Couldn't read video", .{});
                } else {
                    model.setNote("Couldn't read video - is ffprobe installed?", .{});
                }
                return;
            }
            parseProbe(model, exit.output);
            model.refreshMeta();
            if (model.duration_ms == 0 and model.width == 0) {
                model.phase = .failed;
                model.setNote("No video stream found", .{});
                return;
            }
            model.phase = .ready;
            model.clearNote();
        },
        .compress_line => |line| {
            if (model.phase != .compressing) return;
            // COPY - line.line is drain scratch.
            applyProgressLine(model, line.line);
        },
        .compress_done => |exit| {
            if (model.phase != .compressing and exit.reason != .cancelled) {
                // Stale exit after clear/cancel already handled.
            }
            if (exit.reason == .cancelled) {
                if (model.phase == .compressing) {
                    model.phase = .ready;
                    model.progress = 0;
                    model.setNote("Cancelled", .{});
                }
                return;
            }
            if (exit.reason != .exited or exit.code != 0) {
                model.phase = .failed;
                model.progress = 0;
                if (exit.reason == .spawn_failed or exit.reason == .rejected or (exit.reason == .exited and exit.code == 127)) {
                    model.setNote("Couldn't start ffmpeg - is it installed?", .{});
                } else {
                    model.setNote("Compression failed", .{});
                }
                return;
            }
            model.progress = 1;
            model.setNote("Measuring result...", .{});
            fx.spawn(.{
                .key = size_key,
                .argv = &.{ "stat", "-f%z", model.outPath() },
                .output = .collect,
                .on_exit = Effects.exitMsg(.size_done),
            });
        },
        .size_done => |exit| {
            if (exit.reason == .exited and exit.code == 0) {
                const text = std.mem.trim(u8, exit.output, " \t\r\n");
                if (std.fmt.parseInt(u64, text, 10)) |bytes| {
                    model.output_bytes = bytes;
                } else |_| {}
            }
            model.phase = .done;
            model.progress = 1;
            if (model.output_bytes > 0 and model.source_bytes > model.output_bytes) {
                const saved = model.source_bytes - model.output_bytes;
                const pct = @as(u32, @intCast((saved * 100) / model.source_bytes));
                model.setNote("Saved {d}%", .{pct});
            } else {
                model.setNote("Compressed", .{});
            }
        },
        .reveal_done => {},
        .chrome_changed => |chrome| {
            model.chrome_leading = chrome.insets.left;
            model.chrome_trailing = chrome.insets.right;
            model.header_height = @max(header_natural_height, chrome.insets.top);
        },
        .system_scheme => |scheme| model.system_scheme = scheme,
    }
}

/// GUI apps launched from Finder inherit launchd's minimal PATH, which
/// lacks Homebrew. Prepend the usual install locations.
const path_prefix = "PATH=/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:$PATH; ";

fn beginProbe(model: *Model, fx: *Effects, path: []const u8) void {
    model.setPath(path);
    model.phase = .probing;
    model.progress = 0;
    model.output_bytes = 0;
    model.source_bytes = 0;
    model.duration_ms = 0;
    model.width = 0;
    model.height = 0;
    model.meta_len = 0;
    model.setNote("Reading {s}...", .{model.fileName()});

    // sh -c keeps argv under the 16-slot budget; path is $1.
    fx.spawn(.{
        .key = probe_key,
        .argv = &.{
            "sh",
            "-c",
            path_prefix ++ "exec ffprobe -v error -select_streams v:0 -show_entries stream=width,height -show_entries format=duration,size -of default=noprint_wrappers=1:nokey=0 \"$1\"",
            "sh",
            model.path(),
        },
        .output = .collect,
        .on_exit = Effects.exitMsg(.probe_done),
    });
}

fn startCompress(model: *Model, fx: *Effects) void {
    model.phase = .compressing;
    model.progress = 0;
    model.output_bytes = 0;
    model.setNote("Compressing...", .{});

    // sh -c so PATH can be extended (Finder-launched apps get a bare
    // PATH without Homebrew). exec keeps cancel signals hitting ffmpeg.
    // -progress pipe:1 emits out_time_ms= / progress=end on stdout.
    fx.spawn(.{
        .key = compress_key,
        .argv = &.{
            "sh",
            "-c",
            path_prefix ++ "exec ffmpeg -y -i \"$1\" -c:v libx264 -crf \"$2\" -preset \"$3\" -c:a aac -progress pipe:1 \"$4\"",
            "sh",
            model.path(),
            model.quality.crf(),
            model.quality.preset(),
            model.outPath(),
        },
        .on_line = Effects.lineMsg(.compress_line),
        .on_exit = Effects.exitMsg(.compress_done),
    });
}

fn parseProbe(model: *Model, output: []const u8) void {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            const key = line[0..eq];
            const value = line[eq + 1 ..];
            if (std.mem.eql(u8, key, "width")) {
                model.width = std.fmt.parseInt(u32, value, 10) catch model.width;
            } else if (std.mem.eql(u8, key, "height")) {
                model.height = std.fmt.parseInt(u32, value, 10) catch model.height;
            } else if (std.mem.eql(u8, key, "duration")) {
                const seconds = std.fmt.parseFloat(f64, value) catch continue;
                if (seconds > 0 and std.math.isFinite(seconds)) {
                    model.duration_ms = @intFromFloat(seconds * 1000.0);
                }
            } else if (std.mem.eql(u8, key, "size")) {
                model.source_bytes = std.fmt.parseInt(u64, value, 10) catch model.source_bytes;
            }
        }
    }
}

fn applyProgressLine(model: *Model, line: []const u8) void {
    // ffmpeg -progress emits key=value lines. out_time_ms is microseconds
    // despite the name in older builds; out_time_us is unambiguous.
    if (std.mem.startsWith(u8, line, "out_time_ms=")) {
        const value = line["out_time_ms=".len..];
        const micros = std.fmt.parseInt(u64, value, 10) catch return;
        // Treat as microseconds (ffmpeg progress contract).
        const elapsed_ms = micros / 1000;
        if (model.duration_ms > 0) {
            model.progress = @min(0.99, @as(f32, @floatFromInt(elapsed_ms)) / @as(f32, @floatFromInt(model.duration_ms)));
        }
    } else if (std.mem.startsWith(u8, line, "out_time_us=")) {
        const value = line["out_time_us=".len..];
        const micros = std.fmt.parseInt(u64, value, 10) catch return;
        const elapsed_ms = micros / 1000;
        if (model.duration_ms > 0) {
            model.progress = @min(0.99, @as(f32, @floatFromInt(elapsed_ms)) / @as(f32, @floatFromInt(model.duration_ms)));
        }
    } else if (std.mem.eql(u8, line, "progress=end")) {
        model.progress = 1;
    }
}

// ------------------------------------------------------------------- theme

/// Neon cinema: hot pink + electric violet + teal. Follows system light/dark.
pub fn pressTokens(model: *const Model) canvas.DesignTokens {
    const scheme = model.system_scheme;
    var tokens = canvas.DesignTokens.theme(.{ .color_scheme = scheme });
    tokens.colors = switch (scheme) {
        .light => .{
            .background = canvas.Color.rgb8(244, 240, 255),
            .surface = canvas.Color.rgb8(255, 255, 255),
            .surface_subtle = canvas.Color.rgb8(234, 228, 255),
            .surface_pressed = canvas.Color.rgb8(220, 210, 255),
            .text = canvas.Color.rgb8(26, 16, 51),
            .text_muted = canvas.Color.rgb8(100, 88, 130),
            .border = canvas.Color.rgb8(210, 200, 240),
            .accent = canvas.Color.rgb8(255, 45, 107),
            .accent_text = canvas.Color.rgb8(255, 250, 252),
            .destructive = canvas.Color.rgb8(230, 40, 70),
            .destructive_text = canvas.Color.rgb8(255, 250, 252),
            .success = canvas.Color.rgb8(0, 180, 150),
            .success_text = canvas.Color.rgb8(255, 255, 255),
            .warning = canvas.Color.rgb8(255, 170, 30),
            .warning_text = canvas.Color.rgb8(40, 24, 0),
            .info = canvas.Color.rgb8(124, 92, 255),
            .info_text = canvas.Color.rgb8(255, 255, 255),
            .focus_ring = canvas.Color.rgb8(255, 45, 107),
            .shadow = canvas.Color.rgba8(80, 40, 160, 35),
            .disabled = canvas.Color.rgb8(234, 228, 255),
        },
        .dark => .{
            .background = canvas.Color.rgb8(12, 8, 24),
            .surface = canvas.Color.rgb8(28, 20, 48),
            .surface_subtle = canvas.Color.rgb8(40, 30, 68),
            .surface_pressed = canvas.Color.rgba8(255, 80, 140, 40),
            .text = canvas.Color.rgb8(246, 240, 255),
            .text_muted = canvas.Color.rgb8(160, 148, 190),
            .border = canvas.Color.rgba8(180, 140, 255, 40),
            .accent = canvas.Color.rgb8(255, 70, 130),
            .accent_text = canvas.Color.rgb8(20, 8, 24),
            .destructive = canvas.Color.rgb8(255, 90, 110),
            .destructive_text = canvas.Color.rgb8(20, 8, 16),
            .success = canvas.Color.rgb8(40, 230, 190),
            .success_text = canvas.Color.rgb8(8, 24, 20),
            .warning = canvas.Color.rgb8(255, 196, 60),
            .warning_text = canvas.Color.rgb8(32, 20, 0),
            .info = canvas.Color.rgb8(167, 139, 250),
            .info_text = canvas.Color.rgb8(16, 8, 32),
            .focus_ring = canvas.Color.rgb8(255, 70, 130),
            .shadow = canvas.Color.rgba8(0, 0, 0, 180),
            .disabled = canvas.Color.rgb8(40, 30, 68),
        },
    };
    tokens.radius = .{ .sm = 8, .md = 14, .lg = 20, .xl = 28 };
    return tokens;
}

pub const hero_image_id: u64 = 1;
pub const done_image_id: u64 = 2;

const hero_png = @embedFile("hero.png");
const done_png = @embedFile("done.png");

// App-registered stroke icons (markup reaches them as app:bolt, etc.).
const icon_bolt = canvas.svg_icon.parseComptime(@embedFile("icons/bolt.svg"));
const icon_spark = canvas.svg_icon.parseComptime(@embedFile("icons/spark.svg"));
const icon_film = canvas.svg_icon.parseComptime(@embedFile("icons/film.svg"));
const icon_compress = canvas.svg_icon.parseComptime(@embedFile("icons/compress.svg"));

pub const app_icons = [_]canvas.icons.Entry{
    .{ .name = "bolt", .icon = &icon_bolt },
    .{ .name = "spark", .icon = &icon_spark },
    .{ .name = "film", .icon = &icon_film },
    .{ .name = "compress", .icon = &icon_compress },
};

/// Boot: register art, then open a CLI video path if one was staged.
pub fn boot(model: *Model, fx: *Effects) void {
    if (fx.registerImageBytes(hero_image_id, hero_png)) |_| {
        model.hero_image = hero_image_id;
    } else |_| {}
    if (fx.registerImageBytes(done_image_id, done_png)) |_| {
        model.done_image = done_image_id;
    } else |_| {}

    if (model.drop_len == 0) return;
    const dropped = model.drop_storage[0..model.drop_len];
    if (!isVideoPath(dropped)) {
        model.setNote("That does not look like a video file", .{});
        model.drop_len = 0;
        return;
    }
    beginProbe(model, fx, dropped);
}

pub fn onAppearance(appearance: native_sdk.Appearance) ?Msg {
    return .{ .system_scheme = switch (appearance.color_scheme) {
        .light => .light,
        .dark => .dark,
    } };
}

pub fn onChrome(chrome: native_sdk.WindowChrome) ?Msg {
    return .{ .chrome_changed = chrome };
}

// ------------------------------------------------------------------- view

pub const AppUi = canvas.Ui(Msg);
pub const app_markup = @embedFile("app.native");
pub const CompiledAppView = canvas.CompiledMarkupView(Model, Msg, app_markup);

const dev_markup_reload = builtin.mode == .Debug;

pub fn initialModel() Model {
    return .{};
}

/// Hybrid root: illustrated idle + done screens, markup for the working flow.
pub fn rootView(ui: *AppUi, model: *const Model) AppUi.Node {
    if (model.isIdle()) return idleView(ui, model);
    if (model.isDone()) return doneView(ui, model);
    return CompiledAppView.build(ui, model);
}

fn badge(ui: *AppUi, label: []const u8) AppUi.Node {
    var node = ui.el(.badge, .{
        .style_tokens = .{ .background = .surface_subtle, .foreground = .accent, .radius = .md },
    }, .{});
    node.widget.text = label;
    return node;
}

fn chromeHeader(ui: *AppUi, model: *const Model, trailing: AppUi.Node) AppUi.Node {
    return ui.row(.{
        .height = model.header_height,
        .padding = 12,
        .gap = 10,
        .cross = .center,
        .window_drag = true,
        .semantics = .{ .label = "Header" },
        .style_tokens = .{ .background = .background },
    }, .{
        ui.el(.stack, .{ .width = model.chrome_leading }, .{}),
        ui.row(.{ .gap = 8, .cross = .center, .grow = 1 }, .{
            ui.appIcon(.{ .width = 18, .height = 18, .style_tokens = .{ .foreground = .accent } }, "bolt"),
            ui.paragraph(.{}, &.{
                .{ .text = "Press", .weight = .bold, .scale = 1.2 },
            }),
        }),
        trailing,
        ui.el(.stack, .{ .width = model.chrome_trailing }, .{}),
    });
}

fn idleView(ui: *AppUi, model: *const Model) AppUi.Node {
    const hero: AppUi.Node = if (model.hero_image != 0)
        ui.image(.{
            .image = model.hero_image,
            .width = 360,
            .height = 260,
            .semantics = .{ .label = "Video compression illustration" },
        })
    else
        ui.row(.{ .gap = 10, .cross = .center }, .{
            ui.appIcon(.{ .width = 36, .height = 36, .style_tokens = .{ .foreground = .info } }, "film"),
            ui.appIcon(.{ .width = 36, .height = 36, .style_tokens = .{ .foreground = .accent } }, "compress"),
            ui.appIcon(.{ .width = 36, .height = 36, .style_tokens = .{ .foreground = .success } }, "spark"),
        });

    const drop = ui.panel(.{
        .grow = 1,
        .padding = 16,
        .style_tokens = .{ .background = .surface, .border_color = .info, .radius = .xl },
        .on_press = .browse,
        .semantics = .{ .label = "Drop zone - click to browse" },
    }, .{
        ui.column(.{ .grow = 1, .main = .center, .cross = .center, .gap = 14 }, .{
            hero,
            ui.paragraph(.{ .text_alignment = .center }, &.{
                .{ .text = "Drop a video. Make it tiny.", .weight = .bold, .scale = 1.35 },
            }),
            ui.text(.{ .style_tokens = .{ .foreground = .text_muted }, .text_alignment = .center }, "Squash MP4s, MOVs, and more in one hit"),
            ui.row(.{ .gap = 6, .cross = .center }, .{
                badge(ui, "MP4"),
                badge(ui, "MOV"),
                badge(ui, "MKV"),
                badge(ui, "WebM"),
                badge(ui, "AVI"),
            }),
            ui.row(.{ .gap = 8, .cross = .center }, .{
                ui.appIcon(.{ .width = 14, .height = 14, .style_tokens = .{ .foreground = .warning } }, "spark"),
                ui.text(.{ .style_tokens = .{ .foreground = .text_muted } }, "Fast H.264 encode  /  live progress"),
                ui.appIcon(.{ .width = 14, .height = 14, .style_tokens = .{ .foreground = .info } }, "spark"),
            }),
        }),
    });

    return ui.column(.{ .grow = 1, .style_tokens = .{ .background = .background } }, .{
        chromeHeader(ui, model, ui.row(.{}, .{})),
        ui.column(.{ .grow = 1, .padding = 18, .gap = 14 }, .{
            drop,
            ui.button(.{
                .variant = .primary,
                .size = .lg,
                .icon = "folder-open",
                .on_press = .browse,
            }, "Choose video"),
        }),
        ui.statusBar(.{}, "Drop a video or choose one"),
    });
}

fn doneView(ui: *AppUi, model: *const Model) AppUi.Node {
    const art: AppUi.Node = if (model.done_image != 0)
        ui.image(.{
            .image = model.done_image,
            .width = 320,
            .height = 140,
            .semantics = .{ .label = "Success illustration" },
        })
    else
        ui.appIcon(.{ .width = 36, .height = 36, .style_tokens = .{ .foreground = .success } }, "spark");

    var savings_buf: [32]u8 = undefined;
    const savings, const hero_color: canvas.TextSpanColor, const result_color: canvas.TextSpanColor, const border_token: canvas.ColorTokenName = blk: {
        if (model.source_bytes > 0 and model.output_bytes > model.source_bytes) {
            const grew = model.output_bytes - model.source_bytes;
            const pct = @as(u32, @intCast((grew * 100) / model.source_bytes));
            const text = std.fmt.bufPrint(&savings_buf, "Grew {d}%", .{pct}) catch "Grew larger";
            break :blk .{ text, .warning, .warning, .warning };
        }
        if (model.source_bytes > 0 and model.output_bytes > 0 and model.output_bytes < model.source_bytes) {
            const pct = @as(u32, @intCast(((model.source_bytes - model.output_bytes) * 100) / model.source_bytes));
            const text = std.fmt.bufPrint(&savings_buf, "{d}% smaller", .{pct}) catch "Smaller";
            break :blk .{ text, .success, .success, .success };
        }
        break :blk .{ "Same size", .info, .info, .info };
    };

    var src_buf: [32]u8 = undefined;
    var out_buf: [32]u8 = undefined;
    const src_label = formatBytesBuf(&src_buf, model.source_bytes);
    const out_label = formatBytesBuf(&out_buf, model.output_bytes);

    return ui.column(.{ .grow = 1, .style_tokens = .{ .background = .background } }, .{
        chromeHeader(ui, model, ui.button(.{
            .variant = .ghost,
            .size = .sm,
            .icon = "x",
            .on_press = .clear,
            .semantics = .{ .label = "Clear" },
        }, "")),
        ui.column(.{ .grow = 1, .padding = 18, .gap = 14 }, .{
            ui.column(.{
                .gap = 10,
                .padding = 16,
                .cross = .center,
                .style_tokens = .{ .background = .surface, .border_color = border_token, .radius = .xl },
            }, .{
                art,
                ui.paragraph(.{ .text_alignment = .center }, &.{
                    .{ .text = savings, .weight = .bold, .scale = 1.5, .color = hero_color },
                }),
                ui.text(.{ .style_tokens = .{ .foreground = .text_muted }, .text_alignment = .center, .wrap = true }, model.fileName()),
            }),
            ui.row(.{ .gap = 10 }, .{
                ui.column(.{ .grow = 1, .gap = 6, .padding = 14, .style_tokens = .{ .background = .surface_subtle, .radius = .lg } }, .{
                    ui.text(.{ .style_tokens = .{ .foreground = .text_muted } }, "Original"),
                    ui.paragraph(.{}, &.{.{ .text = src_label, .monospace = true, .scale = 1.4 }}),
                }),
                ui.column(.{ .grow = 1, .gap = 6, .padding = 14, .style_tokens = .{ .background = .surface, .border_color = border_token, .radius = .lg } }, .{
                    ui.text(.{ .style_tokens = .{ .foreground = .text_muted } }, "Pressed"),
                    ui.paragraph(.{}, &.{.{ .text = out_label, .monospace = true, .scale = 1.4, .color = result_color }}),
                }),
            }),
            ui.column(.{ .gap = 6, .padding = 12, .style_tokens = .{ .background = .surface_subtle, .radius = .md } }, .{
                ui.row(.{ .gap = 6, .cross = .center }, .{
                    ui.appIcon(.{ .width = 14, .height = 14, .style_tokens = .{ .foreground = .accent } }, "spark"),
                    ui.text(.{ .style_tokens = .{ .foreground = .text_muted } }, "Saved as"),
                }),
                ui.text(.{ .wrap = true, .style_tokens = .{ .foreground = .text } }, model.outFileName()),
            }),
            ui.spacer(1),
            ui.column(.{ .gap = 8 }, .{
                ui.button(.{
                    .variant = .primary,
                    .size = .lg,
                    .icon = "folder-open",
                    .on_press = .reveal,
                }, "Show in Finder"),
                ui.button(.{
                    .variant = .secondary,
                    .on_press = .clear,
                }, "Compress another"),
            }),
        }),
        ui.statusBar(.{}, savings),
    });
}

fn formatBytesBuf(buf: []u8, bytes: u64) []const u8 {
    if (bytes >= 1024 * 1024 * 1024) {
        const gb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0 * 1024.0);
        return std.fmt.bufPrint(buf, "{d:.2} GB", .{gb}) catch "";
    }
    if (bytes >= 1024 * 1024) {
        const mb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0);
        return std.fmt.bufPrint(buf, "{d:.1} MB", .{mb}) catch "";
    }
    if (bytes >= 1024) {
        const kb = @as(f64, @floatFromInt(bytes)) / 1024.0;
        return std.fmt.bufPrint(buf, "{d:.0} KB", .{kb}) catch "";
    }
    return std.fmt.bufPrint(buf, "{d} B", .{bytes}) catch "";
}

// --------------------------------------------------------------- host wrap
//
// UiApp ignores OS file-drop events today. A thin host wraps the UiApp
// App, intercepts `files_dropped`, stages the path on the model, and
// dispatches `accept_dropped` through the ordinary update path.

const Host = struct {
    ui: *CompressApp,

    fn app(self: *Host) native_sdk.App {
        const inner = self.ui.app();
        return .{
            .context = self,
            .name = inner.name,
            .source = inner.source,
            .source_fn = inner.source_fn,
            .scene_fn = sceneFn,
            .start_fn = startFn,
            .event_fn = eventFn,
            .stop_fn = stopFn,
            .replay_fn = replayFn,
        };
    }

    fn sceneFn(context: *anyopaque) anyerror!native_sdk.ShellConfig {
        const self: *Host = @ptrCast(@alignCast(context));
        return (try self.ui.app().scene()) orelse shell_scene;
    }

    fn startFn(context: *anyopaque, runtime: *native_sdk.Runtime) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(context));
        const inner = self.ui.app();
        try inner.start(runtime);
    }

    fn stopFn(context: *anyopaque, runtime: *native_sdk.Runtime) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(context));
        try self.ui.app().stop(runtime);
    }

    fn replayFn(context: *anyopaque, control: native_sdk.runtime.ReplayControl) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(context));
        try self.ui.app().replayControl(control);
    }

    fn eventFn(context: *anyopaque, runtime: *native_sdk.Runtime, event_value: native_sdk.Event) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(context));
        switch (event_value) {
            .files_dropped => |drop| {
                if (drop.paths.len == 0) return;
                // Prefer the first video-looking path if several land.
                var chosen: ?[]const u8 = null;
                for (drop.paths) |p| {
                    if (isVideoPath(p)) {
                        chosen = p;
                        break;
                    }
                }
                if (chosen == null) chosen = drop.paths[0];
                self.ui.model.setDropPath(chosen.?);
                try self.ui.dispatch(runtime, drop.window_id, .accept_dropped);
            },
            else => {
                // Forward everything else to UiApp's private event path.
                try self.ui.app().event(runtime, event_value);
            },
        }
    }
};

// -------------------------------------------------------------------- app

pub fn main(init: std.process.Init) !void {
    canvas.icons.registerAppIcons(&app_icons);

    const app_state = try CompressApp.create(std.heap.page_allocator, .{
        .name = "press",
        .scene = shell_scene,
        .canvas_label = canvas_label,
        .update_fx = update,
        .init_fx = boot,
        .tokens_fn = pressTokens,
        .on_appearance = onAppearance,
        .on_chrome = onChrome,
        .view = rootView,
        .markup = if (dev_markup_reload)
            .{ .source = app_markup, .watch_path = "src/app.native", .io = init.io }
        else
            null,
    });
    defer app_state.destroy();

    var model = initialModel();
    // Optional: open a video passed as a CLI argument (handy for demos & scripts).
    var args_it = std.process.Args.Iterator.init(init.minimal.args);
    _ = args_it.skip(); // executable
    while (args_it.next()) |arg| {
        if (arg.len == 0 or arg[0] == '-') continue;
        if (isVideoPath(arg)) {
            model.setDropPath(arg);
            break;
        }
    }
    app_state.model = model;

    var host = Host{ .ui = app_state };

    try runner.runWithOptions(host.app(), .{
        .app_name = "press",
        .window_title = "Press",
        .bundle_id = "dev.native_sdk.press",
        .icon_path = "assets/icon.png",
        .default_frame = geometry.RectF.init(0, 0, window_width, window_height),
        .restore_state = false,
        .js_window_api = false,
        .security = .{
            .permissions = &app_permissions,
            .navigation = .{ .allowed_origins = &.{ "zero://inline", "zero://app" } },
        },
    }, init);
}

test {
    _ = @import("tests.zig");
}
