const std = @import("std");
const base = @import("base.zig");
const sign = @import("sign.zig");
const rpc = @import("rpc.zig");
const node = @import("node.zig");
const DB = @import("store.zig").DB;
const A = std.mem.Allocator;
const Str = []const u8;
pub const Action = enum { status, sync, older, explore, quote, aero, compound, review, wrap, broadcast };
pub const Input = struct { owner: Str = "", value: Str = "", dest: Str = "", mode: node.Mode = .light };
pub const Job = struct {
    path: [:0]const u8,
    url: Str,
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.c_allocator),
    action: Action = .status,
    input: Input = .{},
    result: Str = "",
    tx: ?sign.Tx = null,
    signed: ?sign.Signed = null,
    done: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    pub fn join(j: *Job) void {
        if (j.thread) |thread| thread.join();
        j.thread = null;
    }
    pub fn start(j: *Job, action: Action, input: Input, signed: ?sign.Signed) !void {
        if (j.thread != null) return error.Busy;
        _ = j.arena.reset(.free_all);
        const a = j.arena.allocator();
        j.input = .{ .owner = try a.dupe(u8, input.owner), .value = try a.dupe(u8, input.value), .dest = try a.dupe(u8, input.dest), .mode = input.mode };
        j.action = action;
        j.tx = null;
        j.signed = null;
        if (signed) |s| j.signed = .{ .raw = try a.dupe(u8, s.raw), .txid = try a.dupe(u8, s.txid), .digest = "", .signature = "", .pubkey = "" };
        j.done.store(false, .release);
        j.thread = try std.Thread.spawn(.{}, run, .{j});
    }
    fn run(j: *Job) void {
        defer j.done.store(true, .release);
        j.result = j.execute() catch |err| @errorName(err);
    }
    fn execute(j: *Job) !Str {
        const a = j.arena.allocator();
        const in = j.input;
        if (j.action == .status) return node.status(a, in.mode);
        const db = try DB.open(j.path);
        defer db.close();
        const c = rpc.Client{ .a = a, .url = j.url };
        try c.chain(8453);
        switch (j.action) {
            .status => unreachable,
            .older => return base.index(c, db, in.owner, true),
            .sync => {
                const result = try base.index(c, db, in.owner, false);
                const l1 = rpc.Client{ .a = a, .url = node.local };
                if (l1.chain(1)) {
                    const read = l1.call("eth_getBalance", .{ in.owner, "latest" }) catch return result;
                    const wei = rpc.quantity(u256, rpc.text(read)) catch return result;
                    try db.exec("UPDATE wallets SET l1=? WHERE address=?", &.{ try sign.units(a, wei, 18), in.owner });
                } else |_| {}
                return result;
            },
            .explore => {
                const detail = try base.explore(c, db, in.value);
                try db.exec("INSERT OR REPLACE INTO history VALUES(?,?)", &.{ in.value, detail });
                return "Saved to local explorer history";
            },
            .aero => {
                try db.put("aero", try base.aero(c, in.value));
                return "Updated from Base";
            },
            .quote, .compound => {
                const q = if (j.action == .quote) try base.quote(c, in.value) else try base.compound(c, in.owner);
                try db.put(if (j.action == .quote) "quote" else try std.fmt.allocPrint(a, "compound:{s}", .{in.owner}), q);
                return "Updated from Base";
            },
            .review, .wrap => {
                j.tx = try base.prepare(c, in.owner, in.dest, in.value, j.action == .wrap);
                return "Review in the native window";
            },
            .broadcast => return base.publish(c, j.signed.?),
        }
    }
};
