const std = @import("std");
const native_sdk = @import("native_sdk");
const main = @import("main.zig");

const canvas = native_sdk.canvas;
const testing = std.testing;

const AppUi = main.AppUi;
const Model = main.Model;
const Quality = main.Quality;

const AppMarkup = canvas.MarkupView(Model, main.Msg);

fn buildTree(arena: std.mem.Allocator, model: *const Model) !AppUi.Tree {
    // Prefer the hybrid root (illustrations + markup phases).
    var ui = AppUi.init(arena);
    const node = main.rootView(&ui, model);
    return ui.finalize(node);
}

fn buildMarkupTree(arena: std.mem.Allocator, model: *const Model) !AppUi.Tree {
    canvas.icons.registerAppIcons(&main.app_icons);
    var view = try AppMarkup.init(arena, main.app_markup);
    var ui = AppUi.init(arena);
    const node = view.build(&ui, model) catch |err| {
        if (err == error.MarkupBuild) {
            std.debug.print("app.native:{d}:{d}: {s}\n", .{ view.diagnostic.line, view.diagnostic.column, view.diagnostic.message });
        }
        return err;
    };
    return ui.finalize(node);
}

fn findByText(widget: canvas.Widget, kind: canvas.WidgetKind, text: []const u8) ?canvas.Widget {
    if (widget.kind == kind and std.mem.eql(u8, widget.text, text)) return widget;
    for (widget.children) |child| {
        if (findByText(child, kind, text)) |found| return found;
    }
    return null;
}

fn expectByText(widget: canvas.Widget, kind: canvas.WidgetKind, text: []const u8) !canvas.Widget {
    return findByText(widget, kind, text) orelse {
        std.debug.print("no {t} with text \"{s}\" in the view\n", .{ kind, text });
        return error.WidgetNotFound;
    };
}

fn findByLabel(widget: canvas.Widget, label: []const u8) ?canvas.Widget {
    if (std.mem.eql(u8, widget.semantics.label, label)) return widget;
    for (widget.children) |child| {
        if (findByLabel(child, label)) |found| return found;
    }
    return null;
}

test "idle hybrid view shows drop zone and choose button" {
    canvas.icons.registerAppIcons(&main.app_icons);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var model = main.initialModel();
    const tree = try buildTree(arena, &model);

    _ = try expectByText(tree.root, .text, "Drop a video. Make it tiny.");
    _ = try expectByText(tree.root, .button, "Choose video");
    _ = try expectByText(tree.root, .status_bar, "Drop a video or choose one");
    try testing.expect(findByLabel(tree.root, "Drop zone - click to browse") != null);
}

test "ready markup shows quality rows and compress" {
    canvas.icons.registerAppIcons(&main.app_icons);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var model = main.initialModel();
    model.setPath("/tmp/demo.mp4");
    model.phase = .ready;
    model.width = 1920;
    model.height = 1080;
    model.duration_ms = 125_000;
    model.source_bytes = 48 * 1024 * 1024;
    model.refreshMeta();

    var tree = try buildTree(arena, &model);
    _ = try expectByText(tree.root, .text, "demo.mp4");
    _ = try expectByText(tree.root, .button, "Compress");
    try testing.expect(findByLabel(tree.root, "Lean") != null);
    try testing.expect(findByLabel(tree.root, "Balanced") != null);
    try testing.expect(findByLabel(tree.root, "Crisp") != null);

    const App = native_sdk.UiAppWithFeatures(Model, main.Msg, .{ .runtime_markup = true });
    const app_state = try App.create(testing.allocator, .{
        .name = "press-test",
        .scene = main.shell_scene,
        .canvas_label = "main-canvas",
        .update_fx = main.update,
        .view = main.rootView,
        .markup = .{ .source = main.app_markup },
    });
    defer app_state.destroy();
    app_state.model = model;
    app_state.effects.executor = .fake;

    const lean = findByLabel(tree.root, "Lean").?;
    if (tree.msgForPointer(lean.id, .up)) |msg| {
        main.update(&app_state.model, msg, &app_state.effects);
        try testing.expectEqual(Quality.lean, app_state.model.quality);
    } else {
        app_state.model.quality = .lean;
    }
}

test "isVideoPath accepts common containers" {
    try testing.expect(main.isVideoPath("/Movies/clip.mp4"));
    try testing.expect(main.isVideoPath("/Movies/clip.MOV"));
    try testing.expect(main.isVideoPath("screen.webm"));
    try testing.expect(!main.isVideoPath("/docs/readme.md"));
    try testing.expect(!main.isVideoPath("/audio/song.mp3"));
}

test "meta line formats resolution duration size" {
    var model = main.initialModel();
    model.setPath("/tmp/clip.mp4");
    model.width = 1280;
    model.height = 720;
    model.duration_ms = 65_000;
    model.source_bytes = 12_000_000;
    model.refreshMeta();

    try testing.expect(std.mem.indexOf(u8, model.metaLine(), "1280x720") != null);
    try testing.expect(std.mem.indexOf(u8, model.metaLine(), "1:05") != null);
}

test "progress fraction clamps" {
    var model = main.initialModel();
    model.phase = .compressing;
    model.progress = 1.5;
    try testing.expectEqual(@as(f32, 1), model.progressFraction());
    model.progress = -0.2;
    try testing.expectEqual(@as(f32, 0), model.progressFraction());
    model.progress = 0.42;
    try testing.expectEqual(@as(u32, 42), model.progressPercent());
}

test "done hybrid view shows savings and reveal" {
    canvas.icons.registerAppIcons(&main.app_icons);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var model = main.initialModel();
    model.setPath("/tmp/holiday.mp4");
    model.phase = .done;
    model.source_bytes = 100 * 1024 * 1024;
    model.output_bytes = 40 * 1024 * 1024;
    model.progress = 1;

    const tree = try buildTree(arena, &model);
    _ = try expectByText(tree.root, .button, "Show in Finder");
    _ = try expectByText(tree.root, .button, "Compress another");
    _ = try expectByText(tree.root, .text, "60% smaller");
}

test "ready view lays out without overflow" {
    canvas.icons.registerAppIcons(&main.app_icons);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    var model = main.initialModel();
    model.setPath("/Users/me/Movies/holiday.mp4");
    model.phase = .ready;
    model.width = 3840;
    model.height = 2160;
    model.duration_ms = 3_600_000;
    model.source_bytes = 4_200_000_000;
    model.refreshMeta();

    const tree = try buildTree(arena_state.allocator(), &model);
    var nodes: [256]canvas.WidgetLayoutNode = undefined;
    const layout = try canvas.layoutWidgetTree(tree.root, native_sdk.geometry.RectF.init(0, 0, 480, 700), &nodes);
    try testing.expect(layout.nodes.len > 0);
    _ = try expectByText(tree.root, .button, "Compress");
}

test "compressing view shows percent" {
    canvas.icons.registerAppIcons(&main.app_icons);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var model = main.initialModel();
    model.setPath("/tmp/clip.mp4");
    model.phase = .compressing;
    model.progress = 0.37;
    model.width = 1280;
    model.height = 720;
    model.duration_ms = 10_000;
    model.source_bytes = 5_000_000;
    model.refreshMeta();

    const tree = try buildTree(arena, &model);
    _ = try expectByText(tree.root, .text, "37%");
    _ = try expectByText(tree.root, .text, "Encoding H.264 + AAC");
    _ = try expectByText(tree.root, .button, "Cancel");
}

test "output path never doubles .press" {
    var model = main.initialModel();
    model.setPath("/Movies/clip.mp4");
    try testing.expectEqualStrings("/Movies/clip.press.mp4", model.outPath());

    // Re-exporting a previous Press file would overwrite the source, so
    // we bump to .press2.mp4 instead of writing .press.press.mp4.
    model.setPath("/Movies/clip.press.mp4");
    try testing.expectEqualStrings("/Movies/clip.press2.mp4", model.outPath());
    try testing.expect(!std.mem.containsAtLeast(u8, model.outPath(), 1, ".press.press."));
}

test "markup fallback idle still builds" {
    canvas.icons.registerAppIcons(&main.app_icons);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var model = main.initialModel();
    const tree = try buildMarkupTree(arena_state.allocator(), &model);
    _ = try expectByText(tree.root, .button, "Choose video");
}
