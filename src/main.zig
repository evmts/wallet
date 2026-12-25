const std = @import("std");
const nano = @import("nanoui");
const store = @import("store.zig");
const rpc = @import("rpc.zig");
const view = @import("view.zig");
const mcp = @import("mcp.zig");
const node = @import("node.zig");
const State = view.State;
const execution_url = "https://eth.drpc.org";

fn close(ctx: *anyopaque, _: *nano.Window) void {
    const state: *State = @ptrCast(@alignCast(ctx));
    state.window = null;
    state.app.?.quit();
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const cmd = if (args.len > 1) args[1] else "";
    const url = init.environ_map.get("FIELD_EXECUTION") orelse execution_url;
    if (rpc.eq(cmd, "probe")) return @import("probe.zig").run(a, url);
    if (rpc.eq(cmd, "preview")) return preview(a);
    const path = try store.location(a, init.environ_map.get("HOME") orelse return error.NoHome);
    const db = try store.DB.open(path);
    defer db.close();
    if (rpc.eq(cmd, "mcp")) return mcp.serve(db);
    if (rpc.eq(cmd, "node-probe")) {
        var n = try node.Node.init(init, path[0 .. path.len - "/ethereum.sqlite".len]);
        try n.start(if (args.len == 3 and rpc.eq(args[2], "trusted")) .trusted else .light);
        defer n.stop();
        for (0..20) |_| {
            try std.Io.sleep(init.io, .fromSeconds(1), .awake);
            if (!n.alive()) return error.NodeExited;
            const status = node.status(a, n.mode) catch continue;
            std.debug.print("{s}\n", .{status});
            if (rpc.eq(status, "Light · synced") and args.len == 3 and rpc.eq(args[2], "balances"))
                return @import("probe.zig").check(.{ .a = a, .url = node.local, .light = true });
            if (!rpc.eq(status, "Light · syncing")) return;
        }
        return error.NodeNotReady;
    }
    // Keep NanoUI development playback flags away from the signing window.
    for (args[1..]) |arg| if (std.mem.startsWith(u8, arg, "--nanoui")) return error.UnsupportedOption;
    const app = try nano.App.create(init, .{ .name = @import("product.zig").title });
    defer app.destroy();
    var client = try node.Node.init(init, path[0 .. path.len - "/ethereum.sqlite".len]);
    defer client.stop();
    var state = State{ .alloc = a, .db = db, .app = app, .client = &client, .job = .{ .path = path, .url = url } };
    defer state.deinit();
    defer mcp.lease(db, false) catch {};
    state.begin() catch |e| {
        state.msg = @errorName(e);
    };
    state.window = try app.newWindow(.{ .title = @import("product.zig").title ++ "   /   Ethereum", .width = 1110, .height = 794, .min_width = 970, .min_height = 670, .on_close = .{ .ctx = &state, .func = close }, .theme = view.theme, .content = .{ .view = .init(&state, State.view) } });
    nano.App.after(350, &state, State.tick);
    if (rpc.eq(cmd, "window-probe")) {
        try state.open("Studio smoke test", "/", "<!doctype html><title>Local test</title><h1>Local preview</h1>", false);
        nano.App.after(3500, app, finishProbe);
    }
    try app.run();
}

fn finishProbe(ctx: ?*anyopaque) callconv(.c) void {
    const app: *nano.App = @ptrCast(@alignCast(ctx.?));
    app.quit();
}
fn preview(a: std.mem.Allocator) !void {
    const db = try store.DB.open(":memory:");
    defer db.close();
    var state = State{ .alloc = a, .db = db, .job = .{ .path = ":memory:", .url = execution_url }, .status = "Light · offline" };
    defer state.deinit();
    var t: nano.ui.Tester = undefined;
    try t.init(std.heap.c_allocator, .init(&state, State.view), .{ .width = 1110, .height = 794, .scale = 1, .theme = view.theme });
    defer t.deinit();
    t.settle(0.12);
    try t.screenshot("field.png");
}
test {
    _ = @import("ethereum.zig");
    _ = @import("sign.zig");
    _ = store;
    _ = mcp;
}
test "native Metal navigation, local watch list, Studio and agent toggle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const db = try store.DB.open(":memory:");
    defer db.close();
    var state = State{ .alloc = a, .db = db, .job = .{ .path = ":memory:", .url = execution_url } };
    defer state.deinit();
    var t: nano.ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&state, State.view), .{ .width = 1010, .height = 730, .scale = 1, .theme = view.theme });
    defer t.deinit();
    t.settle(0.2);
    try t.clickText("Accounts");
    t.settle(0.15);
    state.b.address.set("0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2");
    try t.clickText("Watch address");
    t.settle(0.15);
    try std.testing.expect(t.hasText("Assets"));
    try std.testing.expect(!t.hasText("Review transfer"));
    try t.clickText("Apps");
    t.settle(0.15);
    try std.testing.expect(t.containsText("Uniswap v3"));
    try t.clickText("Studio");
    t.settle(0.15);
    state.b.appname.set("Tiny app");
    state.b.html.set("<h1>Field</h1>");
    try t.clickText("Save locally");
    t.settle(0.15);
    try std.testing.expectEqual(1, (try db.rows(a, "SELECT * FROM apps", &.{})).len);
    try t.clickText("Agents");
    t.settle(0.15);
    try t.clickText("Enable for this session");
    t.settle(0.15);
    try std.testing.expect(state.agents);
    try t.clickText("Disable agents");
    t.settle(0.15);
    try std.testing.expect(!state.agents);
}
test "local modes refuse work without their own node" {
    const db = try store.DB.open(":memory:");
    defer db.close();
    try db.exec("INSERT INTO wallets(address) VALUES(?)", &.{"0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2"});
    var client = node.Node{ .io = std.testing.io, .bin = "/bin/sh", .dir = "/", .beacon = "", .execution = "", .checkpoint = null };
    var state = State{ .alloc = std.testing.allocator, .db = db, .client = &client, .mode = .full, .status = "Full · #1000", .job = .{ .path = ":memory:", .url = execution_url } };
    defer state.deinit();
    var t: nano.ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&state, State.view), .{ .width = 1010, .height = 730, .scale = 1, .theme = view.theme });
    defer t.deinit();
    t.settle(0.2);
    try t.clickText("Sync");
    t.settle(0.15);
    try std.testing.expect(state.job.thread == null);
    try std.testing.expectEqualStrings("NodeOffline", state.msg);
    try std.testing.expectEqualStrings("Node offline", state.status);
}
