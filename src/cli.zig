//! `field explain`: the same rehearsal in a terminal, for people and for agents.
const std = @import("std");
const rpc = @import("rpc.zig");
const ex = @import("explain.zig");
const rehearse = @import("rehearse.zig");
const A = std.mem.Allocator;
const Str = []const u8;
const eq = rpc.eq;
/// Supports eth_simulateV1 without an account. Checked 28 December 2026.
pub const endpoint = "https://eth.drpc.org";
extern fn read(c_int, [*]u8, usize) isize;

pub const help =
    \\Explain a wallet request and the permission it leaves behind, before you confirm it.
    \\
    \\  field explain '<request JSON>'     Rehearse on current Ethereum contracts
    \\  field explain '0xCONTRACT 0xDATA'  The two values that a wallet shows. Add 0.5 ETH if it
    \\                                     also shows an amount
    \\  field explain -                    Read the request from standard input
    \\  field explain --example            Rehearse an unlimited USDC approval
    \\  field explain --example-swap       Rehearse a swap whose signature outlasts it
    \\
    \\  --as 0x...     Use the balances of a public address instead of the practice wallet
    \\  --limit 100    Rewrite a token approval to this amount, print it, then rehearse it
    \\  --offline      Read the request without a network or a simulation
    \\  --json         Print one JSON object
    \\
    \\Accepts a transaction object, eth_sendTransaction, wallet_sendCalls,
    \\eth_signTypedData_v4 and EIP-712 typed data.
    \\Your keys are never used and nothing is broadcast. The request goes to the
    \\endpoint in FIELD_EXECUTION, which is https://eth.drpc.org by default.
    \\
    \\Exit status: 0 nothing stays behind or the permission is limited, 2 the request
    \\was not read or not rehearsed, which does not mean that it is safe, 3 the spender
    \\can take everything, 4 not fully read or it failed, 5 the trade has almost no
    \\minimum, buys a token with a borrowed name, or pays an address that may not be yours.
    \\
;
pub const Options = struct { source: Str = "", as: Str = "", limit: Str = "", offline: bool = false, json: bool = false };
pub const Result = struct { out: Str, code: u8 };

/// Stands for the swap example until its dates are filled in.
const swap = "--example-swap";
pub fn options(args: []const Str) !Options {
    var o = Options{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (eq(x, "--json")) o.json = true else if (eq(x, "--offline")) o.offline = true else if (eq(x, "--example")) {
            if (o.source.len > 0) return error.Usage;
            o.source = ex.example;
        } else if (eq(x, "--example-swap")) {
            if (o.source.len > 0) return error.Usage;
            o.source = swap;
        } else if (eq(x, "--as") or eq(x, "--limit")) {
            i += 1;
            if (i == args.len or args[i].len == 0) return error.Usage;
            if (eq(x, "--as")) o.as = args[i] else o.limit = args[i];
        } else {
            if (o.source.len > 0 or (x.len > 1 and x[0] == '-')) return error.Usage;
            o.source = x;
        }
    }
    if (o.source.len == 0 or (o.offline and (o.as.len > 0 or o.limit.len > 0))) return error.Usage;
    return o;
}
pub fn explain(a: A, c: anytype, o: Options) Result {
    return work(a, c, o) catch |e| .{
        .out = if (o.json) rpc.json(a, .{ .@"error" = ex.problem(e) }) catch "{}" else std.fmt.allocPrint(a, "{s}\n", .{ex.problem(e)}) catch "",
        .code = 2,
    };
}
fn work(a: A, c: anytype, o: Options) !Result {
    const r = if (o.offline) rehearse.Result{ .report = try rehearse.read(a, try ex.parse(a, o.source)), .rehearsed = false } else try rehearse.answer(a, c, o.source, o.as, o.limit);
    const code: u8 = if (!r.rehearsed and !o.offline) 2 else switch (r.report.risk) {
        .clear, .limited => 0,
        .open => 3,
        .unclear => 4,
        .bad_trade => 5,
    };
    return .{ .out = if (o.json) try std.fmt.allocPrint(a, "{s}\n", .{try rpc.json(a, r)}) else try words(a, r.report, r.limited), .code = code };
}
/// The headline first, then what a person can act on. No color, so it can be piped.
pub fn words(a: A, r: rehearse.Report, edited: Str) !Str {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{s}\n{s}\n", .{ r.headline, level(r.risk) });
    for (r.warnings) |x| try out.print(a, "\n! {s}\n", .{x});
    for ([_]Str{ "If you confirm", "What stays", "How it ends" }, [_][]const Str{ r.now, r.stays, r.ends }) |title, items| {
        if (items.len == 0) continue;
        try out.print(a, "\n{s}\n", .{title});
        for (items) |x| try out.print(a, "  {s}\n", .{x});
    }
    if (r.steps.len > 0) {
        try out.appendSlice(a, "\nRehearsal\n");
        for (r.steps) |x| try out.print(a, "  {s: <20} {s}\n  {s: <20} {s} {s}\n", .{ x.when, x.what, "", mark(x.outcome), x.result });
    }
    if (r.parties.len > 0) {
        try out.appendSlice(a, "\nCompare these addresses\n");
        for (r.parties) |x| try out.print(a, "  {s: <10} {s}\n  {s: <10} {s}\n", .{ x.role, x.address, "", x.name });
    }
    if (edited.len > 0) try out.print(a, "\nLimited request\n  {s}\n", .{edited});
    try out.print(a, "\n{s}\n", .{r.source});
    for (r.limits) |x| try out.print(a, "{s}.\n", .{x});
    return out.items;
}
pub fn level(r: rehearse.Risk) Str {
    return switch (r) {
        .clear => "NOTHING STAYS",
        .limited => "LIMITED PERMISSION",
        .open => "CAN TAKE IT ALL",
        .unclear => "NOT FULLY CHECKED",
        .bad_trade => "CHECK THIS TRADE",
    };
}
fn mark(o: rehearse.Outcome) Str {
    return switch (o) {
        .done => "-",
        .taken => "TAKEN  ",
        .refused => "REFUSED",
        .failed => "FAILED ",
        .skipped => "UNKNOWN",
    };
}
pub fn command(init: std.process.Init, args: []const Str, url: Str) !u8 {
    const a = init.arena.allocator();
    const out = std.Io.File.stdout();
    if (args.len == 0 or eq(args[0], "--help") or eq(args[0], "-h")) {
        try out.writeStreamingAll(init.io, help);
        return 0;
    }
    var o = options(args) catch {
        try std.Io.File.stderr().writeStreamingAll(init.io, "Pass one request. --offline does not combine with --as or --limit, and those two need a value.\n\n");
        try std.Io.File.stderr().writeStreamingAll(init.io, help);
        return 2;
    };
    if (eq(o.source, "-")) o.source = try input(a);
    if (eq(o.source, swap)) o.source = try ex.exampleSwap(a);
    const r = explain(a, rpc.Client{ .a = a, .url = url }, o);
    try out.writeStreamingAll(init.io, r.out);
    return r.code;
}
fn input(a: A) !Str {
    var all: std.ArrayList(u8) = .empty;
    var buf: [8192]u8 = undefined;
    while (all.items.len <= 1024 * 1024) {
        const n = read(0, &buf, buf.len);
        if (n <= 0) break;
        try all.appendSlice(a, buf[0..@intCast(n)]);
    }
    return all.items;
}
/// Stand-alone build for machines without the Mac app.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var list: std.ArrayList(Str) = .empty;
    for (args[1..]) |x| try list.append(init.arena.allocator(), x);
    const skip: usize = if (list.items.len > 0 and eq(list.items[0], "explain")) 1 else 0;
    return command(init, list.items[skip..], init.environ_map.get("FIELD_EXECUTION") orelse endpoint);
}

test "options, exit statuses and plain text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = try options(&.{ "--json", "--example" });
    try std.testing.expect(o.json and eq(o.source, ex.example));
    for ([_][]const Str{ &.{}, &.{"--limit"}, &.{ "{}", "{}" }, &.{ "--offline", "--as", "0x1", "{}" }, &.{ "--nope", "{}" } }) |bad| try std.testing.expectError(error.Usage, options(bad));
    const c = rpc.Client{ .a = a, .url = "http://127.0.0.1:1" };
    const open = explain(a, c, try options(&.{ "--offline", "--example" }));
    try std.testing.expectEqual(3, open.code);
    try std.testing.expect(std.mem.startsWith(u8, open.out, "Lets Uniswap V2 Router take all your USDC, now and later\nCAN TAKE IT ALL\n"));
    try std.testing.expectEqual(2, explain(a, c, .{ .source = "sign this", .offline = true }).code);
    // No endpoint: explain what the request says, and say that nothing was rehearsed.
    const down = explain(a, c, .{ .source = ex.example });
    try std.testing.expectEqual(2, down.code);
    try std.testing.expect(std.mem.indexOf(u8, down.out, "! Not rehearsed. Could not reach the Ethereum endpoint") != null);
    try std.testing.expect(std.mem.indexOf(u8, try words(a, try rehearse.recorded(a), ""), "REFUSED Refused") != null);
}
