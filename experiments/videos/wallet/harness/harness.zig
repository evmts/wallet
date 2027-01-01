//! Drives Field's own mcp.zig and work.zig on Linux, where the NanoUI window cannot be built.
//! Only the parts the GUI normally does (grant a lease, click Sync) are stood in for here.
const std = @import("std");
const mcp = @import("mcp.zig");
const work = @import("work.zig");
const DB = @import("store.zig").DB;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 3) return error.Usage;
    const cmd = args[1];
    const path = try a.dupeSentinel(u8, args[2], 0);
    const db = try DB.open(path);
    defer db.close();
    if (std.mem.eql(u8, cmd, "mcp")) return mcp.serve(db);
    if (std.mem.eql(u8, cmd, "grant")) return mcp.lease(db, true);
    if (std.mem.eql(u8, cmd, "revoke")) return mcp.lease(db, false);
    if (std.mem.eql(u8, cmd, "watch"))
        return db.exec("INSERT OR IGNORE INTO wallets(address,label,kind) VALUES(?,'Fixture','Watch only')", &.{args[3]});
    if (std.mem.eql(u8, cmd, "sync")) {
        // Same call the Sync button makes, in trusted mode so the URL is the fixture node.
        var job = work.Job{ .path = path, .url = args[4] };
        defer job.arena.deinit();
        try job.start(.sync, .{ .owner = args[3], .mode = .trusted }, null);
        job.join();
        std.debug.print("{s}\n", .{job.result});
        return;
    }
    return error.Usage;
}
