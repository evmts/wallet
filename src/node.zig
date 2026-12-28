const std = @import("std");
const rpc = @import("rpc.zig");
const A = std.mem.Allocator;
const Str = []const u8;
const fmt = std.fmt.allocPrint;
pub const Mode = enum { light, full, trusted };
pub const local = "http://127.0.0.1:18545";
pub const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(18545) };
// Mainnet finalized epoch 496521, checked against PublicNode and ChainSafe Lodestar.
const anchor = "0x383de8ea9f5aebfe42b3f39fe60c8d250d43ad1b72a75f7fee99a908f49ded79";
pub const Node = struct {
    io: std.Io,
    bin: Str,
    dir: Str,
    beacon: Str,
    execution: Str,
    checkpoint: ?Str,
    child: ?std.process.Child = null,
    mode: Mode = .light,
    pub fn init(p: std.process.Init, dir: Str) !Node {
        const a = p.arena.allocator();
        return .{ .io = p.io, .dir = dir, .bin = p.environ_map.get("FIELD_ZEVM") orelse try fmt(a, "{s}/zevm", .{try std.process.executableDirPathAlloc(p.io, a)}), .beacon = p.environ_map.get("FIELD_BEACON") orelse "https://ethereum-beacon-api.publicnode.com", .execution = p.environ_map.get("FIELD_EXECUTION") orelse "https://eth.drpc.org", .checkpoint = p.environ_map.get("FIELD_CHECKPOINT") };
    }
    pub fn stop(n: *Node) void {
        if (n.child) |*child| child.kill(n.io);
        n.child = null;
    }
    /// Reaps an exited child, so a stale process never counts as running.
    pub fn alive(n: *Node) bool {
        const child = n.child orelse return false;
        var term: c_int = 0;
        if (std.c.waitpid(child.id.?, &term, std.c.W.NOHANG) == 0) return true;
        n.child = null;
        return false;
    }
    pub fn start(n: *Node, mode: Mode) !void {
        n.stop();
        n.mode = mode;
        var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        if (!std.mem.startsWith(u8, n.bin, "/")) return error.NeedAbsoluteZevmPath;
        try std.Io.Dir.accessAbsolute(n.io, n.bin, .{});
        const dir = try fmt(a, "{s}/checkpoints", .{n.dir});
        const persisted = if (std.Io.Dir.accessAbsolute(n.io, try fmt(a, "{s}/checkpoint", .{dir}), .{})) true else |_| false;
        var args: std.ArrayList(Str) = .empty;
        try args.appendSlice(a, &.{ n.bin, "--host", "127.0.0.1", "--port", "18545" });
        switch (mode) {
            .light => {
                try args.appendSlice(a, &.{ "--mode", "light", "--network", "mainnet", "--execution-rpc-url", n.execution, "--consensus-rpc-url", n.beacon, "--strict-checkpoint-age", "--checkpoint-dir", dir });
                if (n.checkpoint != null or !persisted) try args.appendSlice(a, &.{ "--checkpoint", n.checkpoint orelse anchor });
            },
            .trusted => try args.appendSlice(a, &.{ "--mode", "trusted", "--chain-id", "1", "--fork-url", n.execution, "--fork-follow" }),
            .full => try args.appendSlice(a, &.{ "--mode", "trusted", "--network", "mainnet", "--datadir", try fmt(a, "{s}/mainnet", .{n.dir}), "--storage-engine", "flat_lsm", "--sync-mode", "snap", "--snap", "--p2p-port", "30303", "--engine-host", "127.0.0.1", "--engine-port", "18551" }),
        }
        // ZEVM listens with SO_REUSEPORT, so a second node would share the port
        // with a leftover one instead of failing to bind.
        if (address.connect(n.io, .{ .mode = .stream })) |stream| {
            stream.close(n.io);
            return error.NodePortInUse;
        } else |err| if (err != error.ConnectionRefused) return err;
        n.child = try std.process.spawn(n.io, .{ .argv = args.items, .cwd = .{ .path = n.dir }, .stdin = .ignore, .stdout = .ignore });
    }
};
pub fn ready(c: rpc.Client) !bool {
    const state = try c.call("zevm_lightSyncStatus", [0]Str{});
    const flag = rpc.get(state, "ready");
    return flag == .bool and flag.bool and rpc.eq(rpc.field(state, "network"), "mainnet");
}
pub fn status(a: A, mode: Mode) !Str {
    const c = rpc.Client{ .a = a, .url = local };
    try c.chain(1);
    if (mode == .light) return if (try ready(c)) "Light · synced" else "Light · syncing";
    const h = try rpc.quantity(u64, rpc.text(try c.call("eth_blockNumber", [0]Str{})));
    return fmt(a, "{s} · #{d}", .{ if (mode == .full) "Full" else "Trusted", h });
}
fn testNode(bin: Str) Node {
    return .{ .io = std.testing.io, .bin = bin, .dir = "/", .beacon = "", .execution = "", .checkpoint = null };
}
test "refuse to start while another process serves the node port" {
    const io = std.testing.io;
    var server = try address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    var n = testNode("/bin/sh");
    defer n.stop();
    try std.testing.expectError(error.NodePortInUse, n.start(.full));
    try std.testing.expect(!n.alive());
}
test "an exited node is not alive" {
    const io = std.testing.io;
    var n = testNode("/bin/sh");
    defer n.stop();
    try std.testing.expect(!n.alive());
    n.child = try std.process.spawn(io, .{ .argv = &.{ "/bin/sleep", "30" } });
    try std.testing.expect(n.alive());
    n.stop();
    try std.testing.expect(!n.alive());
    // The shell rejects ZEVM's arguments and exits at once.
    try n.start(.trusted);
    for (0..100) |_| {
        if (!n.alive()) break;
        try std.Io.sleep(io, .fromMilliseconds(20), .awake);
    }
    try std.testing.expect(n.child == null);
}
