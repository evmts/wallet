//! Trusted Base reads. The Ethereum node cannot establish Base finality.
const std = @import("std");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const DB = @import("store.zig").DB;
const A = std.mem.Allocator;
const Str = []const u8;
const Val = std.json.Value;
const fmt = std.fmt.allocPrint;
const eq = rpc.eq;
const field = rpc.field;
const get = rpc.get;
const text = rpc.text;
const qty = rpc.quantity;
const Client = rpc.Client;
const usdc = "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913";
const comet = "0xb125e6687d4313864e53df431d5425969c15eb2f";
const quoter = "0x3d4e44eb1374240ce5f1b871ab261cd16335b76a";
const entrypoints = [_]Str{ "0x5ff137d4b0fdcd49dca30c7cf57e578a026d2789", "0x0000000071727de22e5e9d8baf0edac6f37da032", "0x4337084d9e255ff0702461cf8895ce9e3b5ff108", "0x433709009b8330fda32311df1c2afa402ed8d009" };
const opEvent = "UserOperationEvent(bytes32,address,address,uint256,bool,uint256,uint256)";
const transfer = "Transfer(address,address,uint256)";
const empty = [0]Str{};
fn topic(a: A, s: Str) !Str {
    return sign.hex(a, &sign.hash(s));
}
fn word(a: A, address: Str) !Str {
    return fmt(a, "000000000000000000000000{s}", .{address[2..]});
}
fn balance(c: Client, addr: Str, tag: Str) !Str {
    return sign.units(c.a, try qty(u256, text(try c.call("eth_getBalance", .{ addr, tag }))), 18);
}
fn token(c: Client, contract: Str, addr: Str, tag: Str) !Str {
    const data = try fmt(c.a, "0x70a08231{s}", .{try word(c.a, addr)});
    const value = try c.ethCall(contract, data, tag);
    if (!sign.validHex(value, 32)) return error.TokenResponse;
    return sign.units(c.a, try qty(u256, value), 6);
}
fn hexNum(a: A, n: u64) !Str {
    return fmt(a, "0x{x}", .{n});
}
fn height(c: Client) !u64 {
    return qty(u64, text(try c.call("eth_blockNumber", empty)));
}
pub fn quote(c: Client, amount: Str) !Str {
    const v = try sign.amount(amount);
    const selector = sign.hash("quoteExactInputSingle((address,address,uint256,uint24,uint160))");
    const data = try fmt(c.a, "0x{x}{s}{s}{x:0>64}{x:0>64}{x:0>64}", .{ selector[0..4], try word(c.a, sign.weth), try word(c.a, usdc), v, @as(u32, 500), @as(u32, 0) });
    const output = try c.ethCall(quoter, data, "latest");
    if (!sign.validHex(output, 128)) return error.NoQuote;
    return fmt(c.a, "{s} WETH   →   {s} USDC   ·   0.05% pool", .{ amount, try sign.units(c.a, try qty(u256, output[0..66]), 6) });
}
pub fn aero(c: Client, amount: Str) !Str {
    const router = "0xcf77a3ba9a5ca399b7c97c74d54e5b1beb874e43";
    const factory = "0x420dd381b31aef6683db6b902084cb0ffece40da";
    const v = try sign.amount(amount);
    const selector = sign.hash("getAmountsOut(uint256,(address,address,bool,address)[])");
    const data = try fmt(c.a, "0x{x}{x:0>64}{x:0>64}{x:0>64}{s}{s}{x:0>64}{s}", .{ selector[0..4], v, @as(u32, 64), @as(u32, 1), try word(c.a, sign.weth), try word(c.a, usdc), @as(u32, 0), try word(c.a, factory) });
    const output = try c.ethCall(router, data, "latest");
    if (!sign.validHex(output, 128) or try qty(u256, output[0..66]) != 32 or try std.fmt.parseInt(u256, output[66..130], 16) != 2 or try std.fmt.parseInt(u256, output[130..194], 16) != v) return error.InvalidRoute;
    const out = try std.fmt.parseInt(u256, output[194..], 16);
    if (out == 0) return error.NoQuote;
    return fmt(c.a, "{s} WETH   →   {s} USDC   ·   Volatile pool", .{ amount, try sign.units(c.a, out, 6) });
}
pub fn compound(c: Client, addr: Str) !Str {
    const tag = try hexNum(c.a, try height(c));
    const supplied = try token(c, comet, addr, tag);
    const selector = sign.hash("borrowBalanceOf(address)");
    const data = try fmt(c.a, "0x{x}{s}", .{ selector[0..4], try word(c.a, addr) });
    const debt = try qty(u256, try c.ethCall(comet, data, tag));
    return fmt(c.a, "Supplied   {s} USDC     /     Borrowed   {s} USDC", .{ supplied, try sign.units(c.a, debt, 6) });
}
const Event = struct { kind: Str, detail: Str, op: Str = "" };
fn decode(a: A, v: Val) !?Event {
    const topics = rpc.list(get(v, "topics"));
    if (topics.len < 3) return null;
    const contract = field(v, "address");
    const data = field(v, "data");
    const one = text(topics[1]);
    const two = text(topics[2]);
    if (!sign.validHex(one, 32) or !sign.validHex(two, 32) or !sign.validHex(contract, 20)) return null;
    if (eq(text(topics[0]), try topic(a, opEvent)) and topics.len == 4 and sign.validHex(data, 128)) {
        var known = false;
        for (entrypoints) |ep| if (std.ascii.eqlIgnoreCase(contract, ep)) {
            known = true;
            break;
        };
        if (!known) return null;
        const success = try std.fmt.parseInt(u256, data[66..130], 16);
        const cost = try std.fmt.parseInt(u256, data[130..194], 16);
        return .{ .kind = if (success == 1) "UserOp succeeded" else "UserOp failed", .op = one, .detail = try fmt(a, "0x{s}   ·   {s} ETH gas", .{ two[26..], try sign.units(a, cost, 18) }) };
    }
    if (!eq(text(topics[0]), try topic(a, transfer))) return null;
    const usdc_event = std.ascii.eqlIgnoreCase(contract, usdc);
    const label = if (topics.len == 4) "NFT transfer" else if (usdc_event) "USDC transfer" else "Transfer";
    const asset = if (usdc_event and sign.validHex(data, 32)) try sign.units(a, try qty(u256, data), 6) else contract;
    return .{ .kind = label, .detail = try fmt(a, "{s}\nFrom   0x{s}\nTo        0x{s}", .{ asset, one[26..], two[26..] }) };
}
fn logs(c: Client, from: Str, to: Str, topics: []const ?Str) ![]const Val {
    const result = try c.call("eth_getLogs", .{.{ .fromBlock = from, .toBlock = to, .topics = topics }});
    if (result != .array) return error.InvalidLogs;
    return result.array.items;
}
const Range = struct { from: u64, end: u64 };
fn window(head: u64, last: ?u64, first: ?u64, older: bool) !Range {
    if (older) {
        const n = first orelse return error.SyncFirst;
        if (n == 0) return error.AtGenesis;
        return .{ .from = n -| 100, .end = n - 1 };
    }
    if (last != null and last.? > head) return error.StaleNode;
    // Replay 16 blocks to handle shallow reorganizations. Requests stay within a 100-block cap.
    const from = if (last) |n| n -| 15 else head -| 99;
    return .{ .from = from, .end = @min(head, from +| 99) };
}
pub fn index(c: Client, db: DB, owner: Str, older: bool) !Str {
    const a = c.a;
    if (!sign.validHex(owner, 20)) return error.InvalidAddress;
    const prev = try db.rows(a, "SELECT block FROM wallets WHERE address=?", &.{owner});
    if (prev.len == 0) return error.UnknownAccount;
    const first_key = try fmt(a, "first:{s}", .{owner});
    const first = std.fmt.parseInt(u64, try db.get(a, first_key, ""), 10) catch null;
    const last = std.fmt.parseInt(u64, prev[0][0], 10) catch null;
    const head = if (older) 0 else try height(c);
    const range = try window(head, last, first, older);
    const from = range.from;
    const end = range.end;
    const tag = try hexNum(a, end);
    const start = try hexNum(a, from);
    const bal = if (older) "" else try balance(c, owner, tag);
    const usd = if (older) "" else try token(c, usdc, owner, tag);
    const who = try fmt(a, "0x{s}", .{try word(a, owner)});
    const tr = try topic(a, transfer);
    const groups = [_][]const Val{
        try logs(c, start, tag, &.{ tr, who }),
        try logs(c, start, tag, &.{ tr, null, who }),
        try logs(c, start, tag, &.{ try topic(a, opEvent), null, who }),
    };
    try db.exec("BEGIN IMMEDIATE", &.{});
    errdefer db.exec("ROLLBACK", &.{}) catch {};
    try db.exec("DELETE FROM activity WHERE owner=? AND block BETWEEN ? AND ?", &.{ owner, try fmt(a, "{d}", .{from}), try fmt(a, "{d}", .{end}) });
    for (groups) |group| for (group) |v| {
        const event = try decode(a, v) orelse continue;
        const block = try qty(u64, field(v, "blockNumber"));
        const tx = field(v, "transactionHash");
        if (block < from or block > end or !sign.validHex(tx, 32)) return error.InvalidLogs;
        try db.exec("INSERT OR REPLACE INTO activity VALUES(?,?,?,?,?,?,?)", &.{ owner, tx, field(v, "logIndex"), try fmt(a, "{d}", .{block}), event.kind, event.detail, event.op });
    };
    if (first == null or from < first.?) try db.put(first_key, try fmt(a, "{d}", .{from}));
    if (!older) try db.exec("UPDATE wallets SET balance=?,usdc=?,block=? WHERE address=?", &.{ bal, usd, try fmt(a, "{d}", .{end}), owner });
    try db.exec("COMMIT", &.{});
    if (older) return fmt(a, "Saved earlier blocks {d}–{d}", .{ from, end });
    return fmt(a, "Indexed Base blocks {d}–{d}   ·   {d} left", .{ from, end, head - end });
}
fn inspectReceipt(a: A, v: Val) !Str {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "Transaction   {s}\nBlock   {d}   ·   {s}\nFrom   {s}\nTo       {s}\n", .{ field(v, "transactionHash"), try qty(u64, field(v, "blockNumber")), if (eq(field(v, "status"), "0x1")) "Success" else "Reverted", field(v, "from"), field(v, "to") });
    for (rpc.list(get(v, "logs"))) |log| {
        const event = try decode(a, log) orelse continue;
        try out.print(a, "\n{s}   {s}\n{s}\n", .{ event.kind, event.op, event.detail });
    }
    return out.items;
}
pub fn explore(c: Client, db: DB, q: Str) !Str {
    const a = c.a;
    if (sign.validHex(q, 20)) {
        const addr = try sign.address(a, q);
        const tag = try hexNum(a, try height(c));
        const code = text(try c.call("eth_getCode", .{ addr, tag }));
        if (!std.mem.startsWith(u8, code, "0x")) return error.InvalidCode;
        const kind = if (eq(code, "0x")) "No deployed code" else if (std.mem.startsWith(u8, code, "0xef0100")) "EIP-7702 delegated account" else "Contract / possible smart account";
        return fmt(a, "{s}\n{s}\n{s} ETH    /    {s} USDC\nNonce   {d}   ·   Block {d}", .{ addr, kind, try balance(c, addr, tag), try token(c, usdc, addr, tag), try qty(u256, text(try c.call("eth_getTransactionCount", .{ addr, tag }))), try qty(u64, tag) });
    }
    if (sign.validHex(q, 32)) {
        const indexed = try db.rows(a, "SELECT tx FROM activity WHERE op=? COLLATE NOCASE LIMIT 1", &.{q});
        const tx = if (indexed.len > 0) indexed[0][0] else q;
        var receipt = try c.call("eth_getTransactionReceipt", .{tx});
        if (receipt == .null) {
            const head = try height(c);
            for (try logs(c, try hexNum(a, head -| 99), try hexNum(a, head), &.{ try topic(a, opEvent), q })) |log| {
                if (try decode(a, log) == null) continue;
                receipt = try c.call("eth_getTransactionReceipt", .{field(log, "transactionHash")});
                break;
            }
        }
        if (receipt == .null) return error.NoReceiptOrRecentUserOp;
        return inspectReceipt(a, receipt);
    }
    const block = if (eq(q, "latest")) q else try hexNum(a, try std.fmt.parseInt(u64, q, 10));
    const v = try c.call("eth_getBlockByNumber", .{ block, false });
    const txs = rpc.list(get(v, "transactions"));
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "Base block {d}   ·   {d} transactions\n{s}\nGas used   {d}\n", .{ try qty(u64, field(v, "number")), txs.len, field(v, "hash"), try qty(u64, field(v, "gasUsed")) });
    for (txs[0..@min(40, txs.len)]) |tx| try out.print(a, "\n{s}", .{text(tx)});
    return out.items;
}
pub fn prepare(c: Client, from: Str, to: Str, amt: Str, wrap: bool) !sign.Tx {
    const a = c.a;
    const destination = if (wrap) sign.weth else try sign.address(a, to);
    const value = try sign.amount(amt);
    const price = try qty(u64, text(try c.call("eth_gasPrice", empty)));
    const tip = try qty(u64, text(try c.call("eth_maxPriorityFeePerGas", empty)));
    const nonce = try qty(u64, text(try c.call("eth_getTransactionCount", .{ from, "pending" })));
    var t = sign.Tx{ .from = from, .to = destination, .wrap = wrap, .value = value, .nonce = nonce, .tip = tip, .fee = price *| 2 +| tip, .gas = 0 };
    const request = .{ .from = from, .to = destination, .value = try fmt(a, "0x{x}", .{value}), .data = t.data() };
    const gas = try qty(u64, text(try c.call("eth_estimateGas", .{request})));
    t.gas = gas +| gas / 5;
    _ = try t.digest(a);
    return t;
}
pub fn publish(c: Client, s: sign.Signed) !Str {
    const id = text(try c.call("eth_sendRawTransaction", .{s.raw}));
    if (!std.ascii.eqlIgnoreCase(id, s.txid)) return error.CheckTransactionStatus;
    return id;
}
test "ERC-4337 event requires known EntryPoint and reports inner failure" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const z = "0x" ++ @as([64]u8, @splat('0'));
    const topics = [_]Str{ try topic(a, opEvent), z, z, z };
    for ([_]Str{ entrypoints[1], comet }, 0..) |ep, i| {
        const log = try rpc.parse(a, try rpc.json(a, .{ .address = ep, .topics = topics, .data = "0x" ++ @as([256]u8, @splat('0')) }));
        const event = try decode(a, log);
        if (i == 0) try std.testing.expectEqualStrings("UserOp failed", event.?.kind) else try std.testing.expect(event == null);
    }
}

test "cursor overlaps recent blocks and pages back without losing the head" {
    try std.testing.expectEqual(Range{ .from = 901, .end = 1000 }, try window(1000, null, null, false));
    try std.testing.expectEqual(Range{ .from = 985, .end = 1084 }, try window(1200, 1000, 901, false));
    try std.testing.expectEqual(Range{ .from = 801, .end = 900 }, try window(0, 1084, 901, true));
    try std.testing.expectEqual(Range{ .from = 0, .end = 42 }, try window(0, 1084, 43, true));
    try std.testing.expectError(error.StaleNode, window(9, 10, 1, false));
}
