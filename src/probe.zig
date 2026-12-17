//! Explicit, read-only smoke test with a public Base contract and a memory database.
const std = @import("std");
const base = @import("base.zig");
const rpc = @import("rpc.zig");
const DB = @import("store.zig").DB;
pub fn run(a: std.mem.Allocator, url: []const u8) !void {
    const c = rpc.Client{ .a = a, .url = url };
    const db = try DB.open(":memory:");
    defer db.close();
    const owner = "0x4200000000000000000000000000000000000006";
    try db.exec("INSERT INTO wallets(address) VALUES(?)", &.{owner});
    try c.chain(8453);
    std.debug.print("chain 8453\n{s}\n", .{try base.explore(c, db, owner)});
    std.debug.print("{s}\n", .{try base.aero(c, "1")});
    const b = try base.explore(c, db, "latest");
    std.debug.print("{s}\n", .{b[0..@min(110, b.len)]});
    std.debug.print("{s}\n{s}\n", .{ try base.quote(c, "1"), try base.compound(c, owner) });
    std.debug.print("{s}\n", .{try base.index(c, db, owner, false)});
    std.debug.print("{s}\n", .{try base.index(c, db, owner, true)});
}
pub fn main(init: std.process.Init) !void {
    try run(init.arena.allocator(), "https://base.drpc.org");
}
