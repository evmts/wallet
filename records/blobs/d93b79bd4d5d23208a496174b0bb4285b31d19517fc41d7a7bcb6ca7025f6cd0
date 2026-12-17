//! Explicit, read-only smoke test with a public Ethereum contract and a memory database.
const std = @import("std");
const ethereum = @import("ethereum.zig");
const rpc = @import("rpc.zig");
const DB = @import("store.zig").DB;
pub fn run(a: std.mem.Allocator, url: []const u8) !void {
    return check(.{ .a = a, .url = url });
}
pub fn check(c: rpc.Client) !void {
    const db = try DB.open(":memory:");
    defer db.close();
    const owner = "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2";
    try db.exec("INSERT INTO wallets(address) VALUES(?)", &.{owner});
    try c.chain(1);
    std.debug.print("chain 1\n{s}\n", .{try ethereum.explore(c, db, owner)});
    std.debug.print("{s}\n", .{try ethereum.v2(c, "1")});
    const b = try ethereum.explore(c, db, "latest");
    std.debug.print("{s}\n", .{b[0..@min(110, b.len)]});
    std.debug.print("{s}\n{s}\n", .{ try ethereum.quote(c, "1"), try ethereum.compound(c, owner) });
    std.debug.print("{s}\n", .{try ethereum.index(c, db, owner, false)});
    if (!c.light) std.debug.print("{s}\n", .{try ethereum.index(c, db, owner, true)});
}
pub fn main(init: std.process.Init) !void {
    try run(init.arena.allocator(), "https://eth.drpc.org");
}
