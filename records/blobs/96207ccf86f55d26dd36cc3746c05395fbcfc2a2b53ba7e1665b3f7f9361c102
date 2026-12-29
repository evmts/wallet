//! Ethereum mainnet activity, protocol calls and transaction preparation.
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
const usdc = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48";
const comet = "0xc3d688b66703497daa19211eedff47f25384cdc3";
const quoter = "0x61ffe014ba17989e743c5f6cb21bf9697530b21e";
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
pub fn v2(c: Client, amount: Str) !Str {
    const router = "0x7a250d5630b4cf539739df2c5dacb4c659f2488d";
    const v = try sign.amount(amount);
    const selector = sign.hash("getAmountsOut(uint256,address[])");
    const data = try fmt(c.a, "0x{x}{x:0>64}{x:0>64}{x:0>64}{s}{s}", .{ selector[0..4], v, @as(u32, 64), @as(u32, 2), try word(c.a, sign.weth), try word(c.a, usdc) });
    const output = try c.ethCall(router, data, "latest");
    if (!sign.validHex(output, 128) or try qty(u256, output[0..66]) != 32 or try std.fmt.parseInt(u256, output[66..130], 16) != 2 or try std.fmt.parseInt(u256, output[130..194], 16) != v) return error.InvalidRoute;
    const out = try std.fmt.parseInt(u256, output[194..], 16);
    if (out == 0) return error.NoQuote;
    return fmt(c.a, "{s} WETH   →   {s} USDC   ·   0.30% pool", .{ amount, try sign.units(c.a, out, 6) });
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
fn saveSnapshot(db: DB, owner: Str, number: Str, eth: Str, usd: Str) !void {
    try db.exec("BEGIN IMMEDIATE", &.{});
    errdefer db.exec("ROLLBACK", &.{}) catch {};
    try db.exec("INSERT OR REPLACE INTO snapshots VALUES(?,?,?,?)", &.{ owner, number, eth, usd });
    try db.exec("UPDATE wallets SET balance=?,usdc=?,block=? WHERE address=?", &.{ eth, usd, number, owner });
    try db.exec("COMMIT", &.{});
}
// A local snap sync can leave a prefix without receipts. A genuinely empty block
// needs no receipt, but cannot tell us whether the next block has one.
// After the pivot receipts are continuous, so probe the first transaction.
fn hasReceipts(c: Client, range: Range) !bool {
    if (!std.mem.startsWith(u8, c.url, "http://127.0.0.1:")) return true;
    var number = range.from;
    while (true) {
        const block = try hexNum(c.a, number);
        const v = try c.call("eth_getBlockByNumber", .{ block, false });
        const transactions = get(v, "transactions");
        if (transactions != .array) return false;
        const txs = rpc.list(transactions);
        if (txs.len > 0) {
            const tx = text(txs[0]);
            if (!sign.validHex(tx, 32)) return false;
            const receipt = try c.call("eth_getTransactionReceipt", .{tx});
            return receipt == .object and std.ascii.eqlIgnoreCase(field(receipt, "transactionHash"), tx);
        }
        if (number == range.end) return true;
        number += 1;
    }
}
pub fn index(c: Client, db: DB, owner: Str, older: bool) !Str {
    const a = c.a;
    if (!sign.validHex(owner, 20)) return error.InvalidAddress;
    const prev = try db.rows(a, "SELECT block FROM wallets WHERE address=?", &.{owner});
    if (prev.len == 0) return error.UnknownAccount;
    // Light mode authenticates individual state reads. Keep its snapshots separate
    // from the log cursor so switching modes cannot silently skip any events.
    if (c.light) {
        if (older) return error.HistoryNeedsFullOrTrustedMode;
        const block = try height(c);
        const tag = try hexNum(a, block);
        const eth = try balance(c, owner, tag);
        const usd = try token(c, usdc, owner, tag);
        const number = try fmt(a, "{d}", .{block});
        try saveSnapshot(db, owner, number, eth, usd);
        return fmt(a, "Saved ZEVM balances at block {s}   ·   Full or trusted mode indexes logs", .{number});
    }
    const last_key = try fmt(a, "last:{s}", .{owner});
    const first_key = try fmt(a, "first:{s}", .{owner});
    const first = std.fmt.parseInt(u64, try db.get(a, first_key, ""), 10) catch null;
    const last = std.fmt.parseInt(u64, try db.get(a, last_key, ""), 10) catch null;
    const head = if (older) 0 else try height(c);
    const range = try window(head, last, first, older);
    if (!older) {
        // Nodes prune old state, so read balances at the head and not at the end of the window.
        // Save them first. They stay correct when the logs cannot be read.
        const at = try hexNum(a, head);
        const number = try fmt(a, "{d}", .{head});
        const eth = try balance(c, owner, at);
        const usd = try token(c, usdc, owner, at);
        try db.exec("UPDATE wallets SET balance=?,usdc=?,block=? WHERE address=? AND (block IS NULL OR block<=?)", &.{ eth, usd, number, owner, number });
    }
    const from = range.from;
    const end = range.end;
    const tag = try hexNum(a, end);
    const start = try hexNum(a, from);
    if (!try hasReceipts(c, range)) return error.HistoryNeedsTrustedMode;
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
    if (!older) try db.put(last_key, try fmt(a, "{d}", .{end}));
    try db.exec("COMMIT", &.{});
    if (older) return fmt(a, "Saved earlier blocks {d}–{d}", .{ from, end });
    return fmt(a, "Indexed Ethereum blocks {d}–{d}   ·   {d} left", .{ from, end, head - end });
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
    // Large block and receipt responses can terminate the pinned ZEVM light client.
    if (c.light) {
        if (sign.validHex(q, 32)) return error.ReceiptNeedsFullOrTrustedMode;
        const head = try height(c);
        if (!eq(q, "latest") and try std.fmt.parseInt(u64, q, 10) != head) return error.HistoryNeedsFullOrTrustedMode;
        const state = try c.call("zevm_lightSyncStatus", empty);
        return fmt(a, "Ethereum block {d}   ·   ZEVM light\nBeacon slot   {d}\nFinalized slot   {d}\nCheckpoint   {s}", .{ head, try qty(u64, field(state, "optimisticSlot")), try qty(u64, field(state, "finalizedSlot")), field(state, "lastCheckpoint") });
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
    try out.print(a, "Ethereum block {d}   ·   {d} transactions\n{s}\nGas used   {d}\n", .{ try qty(u64, field(v, "number")), txs.len, field(v, "hash"), try qty(u64, field(v, "gasUsed")) });
    for (txs[0..@min(40, txs.len)]) |tx| try out.print(a, "\n{s}", .{text(tx)});
    return out.items;
}
pub fn prepare(c: Client, from: Str, to: Str, amt: Str, wrap: bool) !sign.Tx {
    const a = c.a;
    const destination = if (wrap) sign.weth else try sign.address(a, to);
    const value = try sign.amount(amt);
    const price = try qty(u64, text(try c.call("eth_gasPrice", empty)));
    const tip = try qty(u64, text(try c.call("eth_maxPriorityFeePerGas", empty)));
    const nonce = try qty(u64, text(try c.call("eth_getTransactionCount", .{ from, if (c.light) "latest" else "pending" })));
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

test "light snapshots replace same-height observations and leave the log cursor untouched" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try db.exec("INSERT INTO wallets(address) VALUES('watch')", &.{});
    try db.put("last:watch", "99");
    try saveSnapshot(db, "watch", "120", "1", "2");
    try saveSnapshot(db, "watch", "120", "3", "4");
    const rows = try db.rows(a, "SELECT balance,usdc FROM snapshots WHERE owner='watch'", &.{});
    try std.testing.expectEqual(1, rows.len);
    try std.testing.expectEqualStrings("3", rows[0][0]);
    try std.testing.expectEqualStrings("4", rows[0][1]);
    try std.testing.expectEqualStrings("99", try db.get(a, "last:watch", ""));
}

/// Loopback JSON-RPC node with synthetic blocks. It follows ZEVM after a snap sync at `pivot`:
/// state reads below `state` fail, blocks below the pivot have no body, blocks up to the pivot
/// have no receipts, and eth_getLogs skips blocks without receipts instead of failing.
/// Balances equal the block they were read at. Every indexed block holds one transfer.
const TestNode = struct {
    server: std.Io.net.Server,
    head: u64,
    state: u64,
    pivot: u64,
    fn listen(head: u64, state: u64, pivot: u64) !TestNode {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .server = try address.listen(std.testing.io, .{}), .head = head, .state = state, .pivot = pivot };
    }
    fn client(n: *const TestNode, a: A) !Client {
        return .{ .a = a, .url = try fmt(a, "http://127.0.0.1:{d}", .{n.server.socket.address.getPort()}) };
    }
    fn serve(n: *TestNode) void {
        while (true) {
            const stream = n.server.accept(std.testing.io) catch return;
            defer stream.close(std.testing.io);
            n.answer(stream) catch return;
        }
    }
    fn answer(n: *TestNode, stream: std.Io.net.Stream) !void {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var in: [4096]u8 = undefined;
        var out: [4096]u8 = undefined;
        var reader = stream.reader(std.testing.io, &in);
        var writer = stream.writer(std.testing.io, &out);
        var http = std.http.Server.init(&reader.interface, &writer.interface);
        var request = try http.receiveHead();
        const input = try rpc.parse(a, try request.readerExpectNone(&.{}).allocRemaining(a, .limited(4096)));
        const reply = if (n.result(a, field(input, "method"), rpc.list(get(input, "params")))) |value|
            try rpc.json(a, .{ .jsonrpc = "2.0", .id = 1, .result = value })
        else |err|
            try rpc.json(a, .{ .jsonrpc = "2.0", .id = 1, .@"error" = .{ .code = -32602, .message = @errorName(err) } });
        try request.respond(reply, .{ .keep_alive = false });
    }
    fn result(n: *TestNode, a: A, method: Str, params: []const Val) !Val {
        if (eq(method, "eth_blockNumber")) return .{ .string = try hexNum(a, n.head) };
        if (eq(method, "eth_getBalance") or eq(method, "eth_call")) {
            const block = try qty(u64, text(params[1]));
            if (block < n.state or block > n.head) return error.StatePruned;
            const decimals: u256 = if (eq(method, "eth_call")) 1_000_000 else 1_000_000_000_000_000_000;
            return .{ .string = try fmt(a, "0x{x:0>64}", .{block * decimals}) };
        }
        // The hash of the only transaction in a block is the block number.
        if (eq(method, "eth_getBlockByNumber")) {
            const block = try qty(u64, text(params[0]));
            if (block < n.pivot) return .null;
            return rpc.parse(a, try fmt(a, "{{\"transactions\":[\"0x{x:0>64}\"]}}", .{block}));
        }
        if (eq(method, "eth_getTransactionReceipt"))
            return if (try qty(u64, text(params[0])) <= n.pivot) .null else rpc.parse(a, try rpc.json(a, .{ .status = "0x1", .transactionHash = text(params[0]) }));
        if (!eq(method, "eth_getLogs")) return error.UnknownMethod;
        const topics = rpc.list(get(params[0], "topics"));
        const incoming = topics.len == 3 and eq(text(topics[0]), try topic(a, transfer));
        const end = try qty(u64, field(params[0], "toBlock"));
        var found = std.json.Array.init(a);
        var block = @max(n.pivot + 1, try qty(u64, field(params[0], "fromBlock")));
        while (incoming and block <= end) : (block += 1) {
            const hash = try fmt(a, "0x{x:0>64}", .{block});
            try found.append(try rpc.parse(a, try rpc.json(a, .{ .address = sign.weth, .topics = [_]Str{ text(topics[0]), hash, text(topics[2]) }, .data = "0x", .blockNumber = try hexNum(a, block), .transactionHash = hash, .logIndex = "0x0" })));
        }
        return .{ .array = found };
    }
};
fn expectSaved(db: DB, a: A, expected: struct { balance: Str, first: Str, last: Str, events: Str }) !void {
    const row = (try db.rows(a, "SELECT balance,usdc,block,(SELECT count(*) FROM activity WHERE owner=address) FROM wallets", &.{}))[0];
    for (row[0..3]) |value| try std.testing.expectEqualStrings(expected.balance, value);
    try std.testing.expectEqualStrings(expected.first, try db.get(a, "first:" ++ sign.weth, ""));
    try std.testing.expectEqualStrings(expected.last, try db.get(a, "last:" ++ sign.weth, ""));
    try std.testing.expectEqualStrings(expected.events, row[3]);
}

test "an account idle for longer than the node keeps state catches up" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // ZEVM keeps 10,064 blocks of state by default. Its receipts are not pruned.
    var node = try TestNode.listen(12_000, 12_000 - 10_064, 0);
    defer node.server.deinit(std.testing.io);
    var serving = try std.testing.io.concurrent(TestNode.serve, .{&node});
    defer serving.cancel(std.testing.io);
    const c = try node.client(a);
    try db.exec("INSERT INTO wallets(address,balance,usdc,block) VALUES(?,'1000','1000',1000)", &.{sign.weth});
    try db.put("first:" ++ sign.weth, "901");
    try db.put("last:" ++ sign.weth, "1000");
    try std.testing.expectEqualStrings("Indexed Ethereum blocks 985–1084   ·   10916 left", try index(c, db, sign.weth, false));
    try expectSaved(db, a, .{ .balance = "12000", .first = "901", .last = "1084", .events = "100" });
    _ = try index(c, db, sign.weth, false);
    try expectSaved(db, a, .{ .balance = "12000", .first = "901", .last = "1168", .events = "184" });
}

test "blocks without receipts are never recorded as indexed" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var node = try TestNode.listen(5_099, 5_000, 5_000);
    defer node.server.deinit(std.testing.io);
    var serving = try std.testing.io.concurrent(TestNode.serve, .{&node});
    defer serving.cancel(std.testing.io);
    const c = try node.client(a);
    try db.exec("INSERT INTO wallets(address) VALUES(?)", &.{sign.weth});
    // A first sync reaches back to the pivot. Balances do not depend on it.
    try std.testing.expectError(error.HistoryNeedsTrustedMode, index(c, db, sign.weth, false));
    try expectSaved(db, a, .{ .balance = "5099", .first = "", .last = "", .events = "0" });
    // One block later the whole window has receipts, but the page before it does not.
    node.head += 1;
    _ = try index(c, db, sign.weth, false);
    try std.testing.expectError(error.HistoryNeedsTrustedMode, index(c, db, sign.weth, true));
    try expectSaved(db, a, .{ .balance = "5100", .first = "5001", .last = "5100", .events = "100" });
    // An account last synced elsewhere before the pivot must not skip the gap.
    try db.put("last:" ++ sign.weth, "4000");
    node.head += 1;
    try std.testing.expectError(error.HistoryNeedsTrustedMode, index(c, db, sign.weth, false));
    try expectSaved(db, a, .{ .balance = "5101", .first = "5001", .last = "4000", .events = "100" });
}
