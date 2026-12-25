//! Drives Field's own, unmodified ethereum.zig, store.zig and mcp.zig outside the GUI.
//! bench/run.mjs copies this file beside the checkout's src/*.zig before compiling.
//!
//!   slice clicks DB URL OWNER FROM MAX   press Sync until caught up or MAX presses, starting after block FROM
//!   slice light DB URL OWNER             press Sync once in the default light mode
//!   slice import DB OWNER < ledger.json  store a proven ledger in Field's activity table
//!   slice show DB                        print what Field's MCP wallet_snapshot returns
const std = @import("std");
const ethereum = @import("ethereum.zig");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const mcp = @import("mcp.zig");
const DB = @import("store.zig").DB;
extern fn read(c_int, [*]u8, usize) isize;
extern fn write(c_int, [*]const u8, usize) isize;

fn emit(s: []const u8) void {
    var i: usize = 0;
    while (i < s.len) {
        const n = write(1, s[i..].ptr, s.len - i);
        if (n <= 0) return;
        i += @intCast(n);
    }
    _ = write(1, "\n", 1);
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const cmd = args[1];
    const db = try DB.open(try a.dupeSentinel(u8, args[2], 0));
    defer db.close();
    if (rpc.eq(cmd, "show")) return emit(try mcp.snapshot(db, a));
    if (rpc.eq(cmd, "import")) return import(a, db, args[3]);
    const owner = args[4];
    try db.exec("INSERT OR IGNORE INTO wallets(address) VALUES(?)", &.{owner});
    if (rpc.eq(cmd, "light")) {
        emit(try ethereum.index(.{ .a = a, .url = args[3], .light = true }, db, owner, false));
        const older = ethereum.index(.{ .a = a, .url = args[3], .light = true }, db, owner, true);
        return emit(if (older) |s| s else |e| @errorName(e));
    }
    try db.put(try std.fmt.allocPrint(a, "last:{s}", .{owner}), args[5]);
    const max = try std.fmt.parseInt(u32, args[6], 10);
    var clicks: u32 = 0;
    var errors: u32 = 0;
    var last: []const u8 = "";
    while (clicks < max) {
        clicks += 1;
        // Field resets the job arena on every press.
        var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
        defer arena.deinit();
        const msg = ethereum.index(.{ .a = arena.allocator(), .url = args[3] }, db, owner, false) catch |e| {
            errors += 1;
            last = @errorName(e);
            continue;
        };
        last = try a.dupe(u8, msg);
        if (std.mem.endsWith(u8, msg, "·   0 left")) break;
    }
    emit(try rpc.json(a, .{ .clicks = clicks, .errors = errors, .last = last }));
}

fn import(a: std.mem.Allocator, db: DB, owner: []const u8) !void {
    var input: std.ArrayList(u8) = .empty;
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = read(0, &buf, buf.len);
        if (n <= 0) break;
        try input.appendSlice(a, buf[0..@intCast(n)]);
    }
    const ledger = try rpc.parse(a, input.items);
    try db.exec("BEGIN IMMEDIATE", &.{});
    errdefer db.exec("ROLLBACK", &.{}) catch {};
    for (rpc.list(rpc.get(ledger, "rows")), 0..) |row, i| {
        const block = try std.fmt.allocPrint(a, "{d}", .{rpc.get(row, "block").integer});
        const tx = rpc.field(row, "tx");
        const amount = try sign.units(a, try std.fmt.parseInt(u256, rpc.field(row, "wei"), 10), 18);
        try db.exec("INSERT OR REPLACE INTO activity VALUES(?,?,?,?,?,?,'')", &.{ owner, if (tx.len > 0) tx else block, try std.fmt.allocPrint(a, "eth:{d}", .{i}), block, rpc.field(row, "kind"), try std.fmt.allocPrint(a, "{s} ETH", .{amount}) });
    }
    try db.exec("COMMIT", &.{});
}
