const std = @import("std");
const ethereum = @import("ethereum.zig");
const sign = @import("sign.zig");
const rpc = @import("rpc.zig");
const node = @import("node.zig");
const explain = @import("explain.zig");
const rehearse = @import("rehearse.zig");
const DB = @import("store.zig").DB;
const A = std.mem.Allocator;
const Str = []const u8;
pub const Action = enum { status, sync, older, explore, quote, v2, compound, review, wrap, broadcast, rehearse };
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
    /// One rehearsal as JSON, so the window can keep it after this arena is reset.
    outcome: Str = "",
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
        j.outcome = "";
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
        if (j.action == .rehearse) {
            // ZEVM light mode has no eth_simulateV1. The window names this endpoint before anything is sent.
            const r = rehearse.answer(a, rpc.Client{ .a = a, .url = j.url }, in.value, in.owner, in.dest) catch |e| return explain.problem(e);
            j.outcome = try rpc.json(a, r);
            return if (r.rehearsed) "Rehearsed. Nothing was signed or sent" else "Not rehearsed";
        }
        const db = try DB.open(j.path);
        defer db.close();
        const c = client(a, in.mode, j.url);
        try c.chain(1);
        if (c.light and !try node.ready(c)) return error.LightSyncing;
        switch (j.action) {
            .status, .rehearse => unreachable,
            .older => return ethereum.index(c, db, in.owner, true),
            .sync => return ethereum.index(c, db, in.owner, false),
            .explore => {
                const detail = try ethereum.explore(c, db, in.value);
                try db.exec("INSERT OR REPLACE INTO history VALUES(?,?)", &.{ in.value, detail });
                return "Saved to local explorer history";
            },
            .v2 => {
                try db.put("v2", try ethereum.v2(c, in.value));
                return "Updated from Ethereum";
            },
            .quote, .compound => {
                const q = if (j.action == .quote) try ethereum.quote(c, in.value) else try ethereum.compound(c, in.owner);
                try db.put(if (j.action == .quote) "quote" else try std.fmt.allocPrint(a, "compound:{s}", .{in.owner}), q);
                return "Updated from Ethereum";
            },
            .review, .wrap => {
                j.tx = try ethereum.prepare(c, in.owner, in.dest, in.value, j.action == .wrap);
                return "Review in the native window";
            },
            .broadcast => return ethereum.publish(c, j.signed.?),
        }
    }
};
fn client(a: A, mode: node.Mode, upstream: Str) rpc.Client {
    return .{ .a = a, .url = if (mode == .trusted) upstream else node.local, .light = mode == .light };
}
test "only explicit trusted mode routes wallet requests directly upstream" {
    const upstream = "https://example.com";
    for ([_]node.Mode{ .light, .full, .trusted }) |mode| {
        const c = client(std.testing.allocator, mode, upstream);
        try std.testing.expectEqualStrings(if (mode == .trusted) upstream else node.local, c.url);
        try std.testing.expectEqual(mode == .light, c.light);
    }
}
