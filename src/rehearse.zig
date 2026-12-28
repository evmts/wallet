//! Run a request on current contracts in a discarded simulation, then use the permission it leaves.
const std = @import("std");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const ex = @import("explain.zig");
const A = std.mem.Allocator;
const Str = []const u8;
const V = std.json.Value;
const Grant = ex.Grant;
const eq = rpc.eq;
const get = rpc.get;
const text = rpc.text;
const field = rpc.field;
const fmt = std.fmt.allocPrint;
const day = 86400;
const sink = "0x00000000000000000000000000000000f1e1d517";
const approval = "0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925";
const for_all = "0x17307eab39ab6107e8899845ad3d59bd9653f200f220920489ca2b5937696c31";
const transfer = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef";

/// How much authority remains after the request.
pub const Risk = enum { clear, limited, open, unclear };
pub const Outcome = enum { done, taken, refused, failed, skipped };
pub const Step = struct { when: Str, what: Str, result: Str, outcome: Outcome };
pub const Party = struct { role: Str, name: Str, address: Str };
/// Everything a person reads, worded once for the window, the terminal and agents.
pub const Report = struct {
    headline: Str,
    risk: Risk,
    warnings: []const Str = &.{},
    now: []const Str = &.{},
    stays: []const Str = &.{},
    ends: []const Str = &.{},
    steps: []const Step = &.{},
    limits: []const Str = &.{},
    parties: []const Party = &.{},
    source: Str,
    block: u64 = 0,
    /// Set when the request is one approval whose amount can be reduced.
    decimals: ?u8 = null,
    symbol: Str = "",
};

const Token = struct { address: Str, symbol: Str = "", decimals: ?u8 = null, supply: u256 = 0, slot: Str = "", balance: u256 = 0, nft: bool = false, nft_id: u256 = 0, nft_owner: Str = "", item: bool = false, separator: Str = "", nonce: u256 = 0 };
const Reply = struct { ok: bool, data: Str, logs: []const V };
const Fund = struct { address: Str, balance: ?u256 = null, slot: Str = "", value: u256 = 0 };

/// Builds one eth_simulateV1 request. Every value is hex that Field encoded or validated.
const Sim = struct {
    a: A,
    out: std.ArrayList(u8) = .empty,
    blocks: usize = 0,
    calls: usize = 0,
    /// Old tokens such as USDT burn all the gas of a refused call. A limit leaves some for the next call.
    gas: u32 = 4_000_000,
    /// Calls sent in each finished block, to compare with the reply.
    sent: std.ArrayList(usize) = .empty,
    fn block(s: *Sim, time: u64, funds: []const Fund) !void {
        try s.out.print(s.a, "{s}{{", .{if (s.blocks == 0) "" else "]},"});
        try s.next();
        if (time > 0) try s.out.print(s.a, "\"blockOverrides\":{{\"time\":\"0x{x}\"}},", .{time});
        try s.out.appendSlice(s.a, "\"stateOverrides\":{");
        for (funds, 0..) |f, i| {
            try s.out.print(s.a, "{s}\"{s}\":{{", .{ if (i == 0) "" else ",", f.address });
            if (f.balance) |b| try s.out.print(s.a, "\"balance\":\"0x{x}\"", .{b});
            if (f.slot.len > 0) try s.out.print(s.a, "\"stateDiff\":{{\"{s}\":\"0x{x:0>64}\"}}", .{ f.slot, f.value });
            try s.out.append(s.a, '}');
        }
        try s.out.appendSlice(s.a, "},\"calls\":[");
    }
    fn next(s: *Sim) !void {
        if (s.blocks > 0) try s.sent.append(s.a, s.calls);
        s.blocks += 1;
        s.calls = 0;
    }
    fn call(s: *Sim, from: Str, to: Str, value: u256, data: Str) !void {
        try s.out.print(s.a, "{s}{{\"from\":\"{s}\",\"to\":\"{s}\",\"value\":\"0x{x}\",\"gas\":\"0x{x}\",\"data\":\"{s}\"}}", .{ if (s.calls == 0) "" else ",", from, to, value, s.gas, data });
        s.calls += 1;
    }
    fn run(s: *Sim, c: anytype) ![]const Block {
        const body = try fmt(s.a, "[{{\"blockStateCalls\":[{s}]}}],\"traceTransfers\":true,\"validation\":false}},\"latest\"]", .{s.out.items});
        const reply = try c.call("eth_simulateV1", try rpc.parse(s.a, body));
        const list = rpc.list(reply);
        if (list.len != s.blocks) return error.BadSimulation;
        const result = try s.a.alloc(Block, list.len);
        for (list, result) |b, *r| {
            const calls = rpc.list(get(b, "calls"));
            const replies = try s.a.alloc(Reply, calls.len);
            for (calls, replies) |x, *y| {
                const status = field(x, "status");
                if (!eq(status, "0x1") and !eq(status, "0x0")) return error.BadSimulation;
                y.* = .{ .ok = eq(status, "0x1"), .data = field(x, "returnData"), .logs = rpc.list(get(x, "logs")) };
            }
            r.* = .{ .number = rpc.quantity(u64, field(b, "number")) catch return error.BadSimulation, .time = rpc.quantity(u40, field(b, "timestamp")) catch return error.BadSimulation, .calls = replies };
        }
        // A short reply would shift every later step onto the wrong result.
        try s.sent.append(s.a, s.calls);
        for (result, s.sent.items) |r, n| if (r.calls.len != n) return error.BadSimulation;
        return result;
    }
};
const Block = struct { number: u64, time: u64, calls: []const Reply };

fn encode(a: A, comptime signature: Str, words: []const u256) !Str {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "0x{s}", .{&ex.selector(signature)});
    for (words) |w| try out.print(a, "{x:0>64}", .{w});
    return out.items;
}
fn topic(a: A, comptime event: Str) !Str {
    return sign.hex(a, &sign.hash(event));
}
fn int(address: Str) u256 {
    return std.fmt.parseInt(u256, address[2..], 16) catch 0;
}
fn uintOf(r: Reply) ?u256 {
    if (!r.ok or r.data.len < 66) return null;
    return std.fmt.parseInt(u256, r.data[2..66], 16) catch null;
}
fn word32(v: u256) [32]u8 {
    var out: [32]u8 = undefined;
    std.mem.writeInt(u256, &out, v, .big);
    return out;
}
fn hashWords(words: []const u256) [32]u8 {
    var buf: [256]u8 = undefined;
    for (words, 0..) |w, i| buf[i * 32 ..][0..32].* = word32(w);
    return sign.hash(buf[0 .. words.len * 32]);
}
fn num(h: [32]u8) u256 {
    return std.mem.readInt(u256, &h, .big);
}

const Run = struct {
    a: A,
    req: ex.Request,
    owner: Str,
    practice: ?sign.Practice,
    tokens: std.ArrayList(Token) = .empty,
    grants: std.ArrayList(Grant) = .empty,
    now: std.ArrayList(Str) = .empty,
    stays: std.ArrayList(Str) = .empty,
    ends: std.ArrayList(Str) = .empty,
    steps: std.ArrayList(Step) = .empty,
    warnings: std.ArrayList(Str) = .empty,
    limits: std.ArrayList(Str) = .empty,
    parties: std.ArrayList(Party) = .empty,
    block: u64 = 0,
    time: u64 = 0,
    /// A permission that still worked after the step that should have ended it.
    survives: ?Grant = null,

    fn name(r: *Run, address: Str) Str {
        // A delegation has no token.
        if (address.len != 42) return address;
        if (ex.known(address)) |n| return n.name;
        return r.print("{s}…{s}", .{ address[0..8], address[38..] });
    }
    fn print(r: *Run, comptime f: Str, args: anytype) Str {
        return fmt(r.a, f, args) catch "";
    }
    fn token(r: *Run, address: Str) *Token {
        for (r.tokens.items) |*t| if (eq(t.address, address)) return t;
        unreachable;
    }
    fn symbol(r: *Run, address: Str) Str {
        for (r.tokens.items) |t| if (eq(t.address, address)) return if (t.symbol.len > 0) t.symbol else r.name(address);
        return r.name(address);
    }
    fn show(r: *Run, address: Str, amount: u256) Str {
        if (address.len == 0) return r.print("{s} ETH", .{r.units(amount, 18)});
        for (r.tokens.items) |t| if (eq(t.address, address)) {
            const d = t.decimals orelse break;
            return r.print("{s} {s}", .{ r.units(amount, d), r.symbol(address) });
        };
        return r.print("{d} units of {s}", .{ amount, r.symbol(address) });
    }
    fn units(r: *Run, amount: u256, decimals: u8) Str {
        return amountText(r.a, amount, decimals) catch "";
    }
    /// Permit2 reads an end date of zero as "this block only".
    fn brief(g: Grant) bool {
        return g.kind == .permit2 and g.expires == 0;
    }
    fn endless(r: *Run, g: Grant) bool {
        if (g.kind == .collection or g.kind == .delegate) return true;
        if (g.kind == .nft) return false;
        const supply = for (r.tokens.items) |t| {
            if (eq(t.address, g.token)) break t.supply;
        } else 0;
        // More than every token in existence is unlimited, whatever number the site picked.
        return g.amount >= std.math.maxInt(u96) or (supply > 0 and g.amount >= supply);
    }
    fn step(r: *Run, when: Str, what: Str, result: Str, outcome: Outcome) !void {
        try r.steps.append(r.a, .{ .when = when, .what = what, .result = result, .outcome = outcome });
    }

    /// Read names and find where the token keeps balances, so the practice wallet can hold some.
    fn learn(r: *Run, c: anytype, address: Str) !void {
        for (r.tokens.items) |t| if (eq(t.address, address)) return;
        if (r.tokens.items.len >= 12) return error.TooManyTokens;
        const a = r.a;
        const owner = int(r.owner);
        var slots: std.ArrayList(Str) = .empty;
        for (0..24) |p| try slots.append(a, try sign.hex(a, &hashWords(&.{ owner, p })));
        for ([_]u256{ 51, 101, 151, 0x52c63247e1f47db19d5ce0460030c497f067ca4cebf71ba98eeadabe20bace00 }) |p| try slots.append(a, try sign.hex(a, &hashWords(&.{ owner, p })));
        for (0..12) |p| try slots.append(a, try sign.hex(a, &hashWords(&.{ p, owner })));
        // Solady packs the owner in front of a four byte seed.
        try slots.append(a, try sign.hex(a, &sign.hash(&word32(owner << 96 | 0x87a211a2))));
        var s = Sim{ .a = a };
        try s.block(0, &.{});
        const me = r.owner;
        try s.call(me, address, 0, try encode(a, "symbol()", &.{}));
        try s.call(me, address, 0, try encode(a, "decimals()", &.{}));
        try s.call(me, address, 0, try encode(a, "totalSupply()", &.{}));
        try s.call(me, address, 0, try encode(a, "balanceOf(address)", &.{owner}));
        try s.call(me, address, 0, try encode(a, "DOMAIN_SEPARATOR()", &.{}));
        try s.call(me, address, 0, try encode(a, "nonces(address)", &.{owner}));
        try s.call(me, address, 0, try encode(a, "supportsInterface(bytes4)", &.{@as(u256, 0x80ac58cd) << 224}));
        // Mark every likely slot with a different number and see which one the token reports.
        try s.out.appendSlice(a, "]},{\"stateOverrides\":{\"");
        try s.next();
        try s.out.print(a, "{s}\":{{\"stateDiff\":{{", .{address});
        for (slots.items, 0..) |slot, i| try s.out.print(a, "{s}\"{s}\":\"0x{x:0>64}\"", .{ if (i == 0) "" else ",", slot, 7_000_000 + i });
        try s.out.appendSlice(a, "}}},\"calls\":[");
        try s.call(me, address, 0, try encode(a, "balanceOf(address)", &.{owner}));
        const got = try s.run(c);
        const m = got[0].calls;
        if (m.len != 7) return error.BadSimulation;
        r.block = got[0].number;
        r.time = got[0].time;
        var t = Token{ .address = address, .supply = uintOf(m[2]) orelse 0, .balance = uintOf(m[3]) orelse 0, .nonce = uintOf(m[5]) orelse 0 };
        if (m[4].ok and sign.validHex(m[4].data, 32)) t.separator = m[4].data;
        if (uintOf(m[1])) |d| if (d <= 36) {
            t.decimals = @intCast(d);
        };
        t.nft = (uintOf(m[6]) orelse 0) == 1;
        t.symbol = if (ex.known(address)) |n| n.name else try abiText(a, m[0]);
        if (uintOf(got[1].calls[0])) |v| if (v >= 7_000_000 and v < 7_000_000 + slots.items.len) {
            t.slot = slots.items[@intCast(v - 7_000_000)];
        };
        try r.tokens.append(a, t);
        for (ex.names) |n| if (n.token and std.ascii.eqlIgnoreCase(n.name, t.symbol) and !eq(n.address, address))
            try r.warnings.append(a, r.print("This token calls itself {s}. It is not the {s} contract.", .{ t.symbol, n.name }));
    }
    /// Borrow a real token of the collection inside the simulation.
    fn findNft(r: *Run, c: anytype, t: *Token, wanted: ?u256) !void {
        const ids: []const u256 = if (wanted) |id| &.{id} else &.{ 1, 2, 10, 100, 1000, 5000 };
        var s = Sim{ .a = r.a };
        try s.block(0, &.{});
        for (ids) |id| try s.call(r.owner, t.address, 0, try encode(r.a, "ownerOf(uint256)", &.{id}));
        const got = try s.run(c);
        for (got[0].calls, ids) |x, id| {
            const owner = uintOf(x) orelse continue;
            if (owner == 0 or owner >> 160 != 0) continue;
            t.nft_owner = try ex.addr(r.a, owner);
            t.nft_id = id;
            return;
        }
    }
    fn person(r: *Run, c: anytype, g: Grant) !void {
        for (r.parties.items) |p| if (eq(p.address, g.spender)) return;
        try r.parties.append(r.a, .{ .role = if (g.kind == .delegate) "Code" else "Spender", .name = if (ex.known(g.spender)) |n| n.name else "Not known to Field", .address = g.spender });
        if (g.off()) return;
        const code = text(try c.call("eth_getCode", .{ g.spender, "latest" }));
        if (!std.mem.startsWith(u8, code, "0x")) {
            try r.warnings.append(r.a, r.print("Field could not check whether {s} is an app or an ordinary account.", .{r.name(g.spender)}));
        } else if (eq(code, "0x") or std.mem.startsWith(u8, code, "0xef0100"))
            try r.warnings.append(r.a, r.print("{s} is an ordinary account, not an app. Whoever holds its key gets this access. Sites have no reason to ask for it.", .{r.name(g.spender)}));
    }

    /// The request itself may use as much gas as Ethereum allows for one transaction, rounded down.
    fn ask(r: *Run, s: *Sim) !void {
        const usual = s.gas;
        s.gas = 16_000_000;
        for (r.req.calls) |x| try s.call(r.owner, x.to, x.value, x.data);
        s.gas = usual;
    }
    /// Run the request once. Balances and events decide what happened, not the decoder.
    fn confirm(r: *Run, c: anytype) !void {
        const a = r.a;
        if (r.req.calls.len == 0) return;
        var eth: u256 = 10 * std.math.pow(u256, 10, 18);
        for (r.req.calls) |x| eth +|= x.value;
        var funds: std.ArrayList(Fund) = .empty;
        if (r.practice != null) {
            try funds.append(a, .{ .address = r.owner, .balance = eth });
            for (r.tokens.items) |*t| if (t.slot.len > 0) {
                t.balance = r.plenty(t.*);
                try funds.append(a, .{ .address = t.address, .slot = t.slot, .value = t.balance });
            };
        }
        const watch = r.tokens.items.len;
        var s = Sim{ .a = a };
        try s.block(0, funds.items);
        const balance = try encode(a, "balanceOf(address)", &.{int(r.owner)});
        for (r.tokens.items) |t| try s.call(r.owner, t.address, 0, balance);
        for (r.tokens.items) |t| if (t.nft and t.nft_owner.len > 0) try s.call(t.nft_owner, t.address, 0, try encode(a, "transferFrom(address,address,uint256)", &.{ int(t.nft_owner), int(r.owner), t.nft_id }));
        const lead = s.calls;
        try r.ask(&s);
        for (r.tokens.items) |t| try s.call(r.owner, t.address, 0, balance);
        const got = (try s.run(c))[0];
        r.block = got.number;
        r.time = got.time;
        const mine = got.calls[lead .. lead + r.req.calls.len];
        for (mine) |x| if (!x.ok) {
            const why = if (r.practice != null) "It failed. The practice wallet may lack what this request needs. Rehearse with your own address." else "It would fail for this address right now. A deadline may have passed, or a balance or an earlier approval is missing.";
            return r.step("Now", "You confirm", why, .failed);
        };
        for (r.tokens.items[0..watch], 0..) |t, i| {
            if (t.nft) continue;
            const before = uintOf(got.calls[i]) orelse continue;
            const after = uintOf(got.calls[lead + mine.len + i]) orelse continue;
            if (after < before) try r.now.append(a, r.print("You lose {s}", .{r.show(t.address, before - after)}));
            if (after > before) try r.now.append(a, r.print("You gain {s}", .{r.show(t.address, after - before)}));
        }
        try r.events(c, mine, watch);
        if (r.now.items.len == 0) try r.now.append(a, "No tokens or ETH move, except the network fee");
        try r.step("Now", if (r.req.calls.len == 1) "You confirm" else r.print("You confirm {d} calls", .{r.req.calls.len}), r.now.items[0], .done);
    }
    fn events(r: *Run, c: anytype, replies: []const Reply, watch: usize) !void {
        const a = r.a;
        const me = int(r.owner);
        var out: u256 = 0;
        var in: u256 = 0;
        for (replies) |x| for (x.logs) |log| {
            const topics = rpc.list(get(log, "topics"));
            const from = try sign.address(a, field(log, "address"));
            if (topics.len < 3) continue;
            const kind = text(topics[0]);
            const one = rpc.quantity(u256, text(topics[1])) catch continue;
            const two = rpc.quantity(u256, text(topics[2])) catch continue;
            const data = field(log, "data");
            const amount = uintOf(.{ .ok = true, .data = data, .logs = &.{} }) orelse 0;
            if (eq(kind, transfer) and (one == me or two == me) and one != two) {
                if (int(from) == int("0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")) {
                    if (one == me) out +|= amount else in +|= amount;
                    continue;
                }
                const watched = for (r.tokens.items[0..watch]) |t| {
                    if (eq(t.address, from) and !t.nft) break true;
                } else false;
                if (watched) continue;
                try r.learn(c, from);
                const what = if (topics.len == 4) r.print("NFT #{d} of {s}", .{ rpc.quantity(u256, text(topics[3])) catch 0, r.symbol(from) }) else r.show(from, amount);
                // Any contract can emit a transfer event about anybody.
                try r.now.append(a, r.print("You {s} {s}, according to that contract", .{ if (one == me) "lose" else "gain", what }));
            }
            if (one != me) continue;
            var g: ?Grant = null;
            if (eq(kind, approval) and topics.len == 3) g = .{ .kind = .erc20, .token = from, .spender = try ex.addr(a, two), .amount = amount };
            if (eq(kind, approval) and topics.len == 4) for (r.tokens.items) |*t| {
                if (eq(t.address, from)) t.item = true;
            };
            if (eq(kind, approval) and topics.len == 4) g = .{ .kind = .nft, .token = from, .spender = try ex.addr(a, two), .amount = 1 };
            if (eq(kind, for_all)) g = .{ .kind = .collection, .token = from, .spender = try ex.addr(a, two), .amount = amount };
            // Permit2 also logs cancelled signatures in the same shape. Those grant nothing.
            const p2 = eq(from, ex.permit2) and topics.len == 4 and data.len >= 130 and
                (eq(kind, try topic(a, "Approval(address,address,address,uint160,uint48)")) or eq(kind, try topic(a, "Permit(address,address,address,uint160,uint48,uint48)")));
            if (p2) g = .{ .kind = .permit2, .token = try ex.addr(a, two), .spender = try ex.addr(a, rpc.quantity(u256, text(topics[3])) catch continue), .amount = amount, .expires = std.fmt.parseInt(u48, data[118..130], 16) catch continue };
            const found = g orelse continue;
            // Spending an approval can emit it again with a lower amount.
            if (int(found.spender) == 0) continue;
            const listed = for (r.grants.items) |*h| {
                // Permit2, the token and a whole collection keep separate permissions for the same spender.
                const one_item = (h.kind == .nft and found.kind == .erc20) or (h.kind == .erc20 and found.kind == .nft);
                if (eq(h.token, found.token) and eq(h.spender, found.spender) and (h.kind == found.kind or one_item)) break h;
            } else null;
            if (listed) |h| {
                // Only a collection that Field borrowed from can turn an amount into one item.
                const borrowed = for (r.tokens.items) |t| {
                    if (eq(t.address, h.token)) break t.nft_owner.len > 0;
                } else false;
                if (found.kind != .nft or borrowed) h.kind = found.kind;
                // The event is the token's claim. It can raise what the request asked for, never shrink it.
                h.amount = @max(h.amount, found.amount);
                h.expires = @max(h.expires, found.expires);
            } else if (!found.off()) {
                try r.grants.append(a, found);
                try r.warnings.append(a, r.print("The request also lets {s} spend your {s}. Field found this by running it.", .{ r.name(found.spender), r.symbol(found.token) }));
            }
        };
        if (out > in) try r.now.insert(a, 0, r.print("You send {s}", .{r.show("", out - in)}));
        if (in > out) try r.now.insert(a, 0, r.print("You receive {s}", .{r.show("", in - out)}));
    }
    fn many(t: Token, n: u256) u256 {
        return n *| std.math.pow(u256, 10, @min(t.decimals orelse 0, 36));
    }
    /// Enough to move what was asked for and still have something left to lose.
    fn plenty(r: *Run, t: Token) u256 {
        var need = many(t, 5000);
        for (r.req.moves) |m| if (eq(m.token, t.address)) {
            need = @max(need, m.amount *| 2);
        };
        for (r.grants.items) |g| if (eq(g.token, t.address) and !r.endless(g)) {
            need = @max(need, g.amount *| 2);
        };
        // Tokens often pack flags into the highest bits of a balance.
        return @min(need, std.math.maxInt(u96));
    }
    fn revoke(r: *Run, s: *Sim, g: Grant) !void {
        const spender = int(g.spender);
        switch (g.kind) {
            .erc20 => try s.call(r.owner, g.token, 0, try encode(r.a, "approve(address,uint256)", &.{ spender, 0 })),
            .permit2 => try s.call(r.owner, ex.permit2, 0, try encode(r.a, "approve(address,address,uint160,uint48)", &.{ int(g.token), spender, 0, 0 })),
            else => try s.call(r.owner, g.token, 0, try encode(r.a, "setApprovalForAll(address,bool)", &.{ spender, 0 })),
        }
    }
    fn take(r: *Run, s: *Sim, g: Grant, amount: u256) !void {
        const me = int(r.owner);
        if (g.kind == .permit2) return s.call(g.spender, ex.permit2, 0, try encode(r.a, "transferFrom(address,address,uint160,address)", &.{ me, int(sink), @min(amount, std.math.maxInt(u160)), int(g.token) }));
        try s.call(g.spender, g.token, 0, try encode(r.a, "transferFrom(address,address,uint256)", &.{ me, int(sink), amount }));
    }
    /// Sign the request with the practice key, exactly as a wallet would, and build the submission.
    fn submit(r: *Run, s: *Sim, g: Grant, t: Token, amount: u256) !void {
        const a = r.a;
        const me = int(r.owner);
        const spender = int(g.spender);
        const domain = if (r.req.typed.? == .permit2 or r.req.typed.? == .transfer_once) r.token(ex.permit2).separator else t.separator;
        if (domain.len == 0) return error.NoSeparator;
        const line = g.deadline;
        const nonce = if (r.req.typed.? == .transfer_once) r.req.nonce else 0;
        const body = switch (r.req.typed.?) {
            .permit => hashWords(&.{ num(sign.hash("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)")), me, spender, g.amount, t.nonce, line }),
            .dai => hashWords(&.{ num(sign.hash("Permit(address holder,address spender,uint256 nonce,uint256 expiry,bool allowed)")), me, spender, t.nonce, if (line == ex.max) 0 else line, @intFromBool(g.amount > 0) }),
            .permit2 => hashWords(&.{ num(sign.hash("PermitSingle(PermitDetails details,address spender,uint256 sigDeadline)PermitDetails(address token,uint160 amount,uint48 expiration,uint48 nonce)")), num(hashWords(&.{ num(sign.hash("PermitDetails(address token,uint160 amount,uint48 expiration,uint48 nonce)")), int(g.token), g.amount, g.expires, nonce })), spender, line }),
            .transfer_once => hashWords(&.{ num(sign.hash("PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)")), num(hashWords(&.{ num(sign.hash("TokenPermissions(address token,uint256 amount)")), int(g.token), g.amount })), spender, nonce, line }),
            .unread => return error.NoSeparator,
        };
        const digest = sign.hash(&("\x19\x01".* ++ word32(int(domain)) ++ body));
        const sig = try r.practice.?.sign65(digest);
        const rr = std.mem.readInt(u256, sig[0..32], .big);
        const ss = std.mem.readInt(u256, sig[32..64], .big);
        const tail = [_]u256{ 65, rr, ss, @as(u256, sig[64]) << 248 };
        switch (r.req.typed.?) {
            .permit => try s.call(g.spender, g.token, 0, try encode(a, "permit(address,address,uint256,uint256,uint8,bytes32,bytes32)", &.{ me, spender, g.amount, line, sig[64], rr, ss })),
            .dai => try s.call(g.spender, g.token, 0, try encode(a, "permit(address,address,uint256,uint256,bool,uint8,bytes32,bytes32)", &.{ me, spender, t.nonce, if (line == ex.max) 0 else line, @intFromBool(g.amount > 0), sig[64], rr, ss })),
            .permit2 => try s.call(g.spender, ex.permit2, 0, try encode(a, "permit(address,((address,uint160,uint48,uint48),address,uint256),bytes)", &([_]u256{ me, int(g.token), g.amount, g.expires, nonce, spender, line, 256 } ++ tail))),
            .transfer_once => try s.call(g.spender, ex.permit2, 0, try encode(a, "permitTransferFrom(((address,uint256),uint256,uint256),(address,uint256),address,bytes)", &([_]u256{ int(g.token), g.amount, nonce, line, int(sink), amount, me, 256 } ++ tail))),
            .unread => unreachable,
        }
    }

    /// Come back later as the spender. Every result is a balance difference.
    fn later(r: *Run, c: anytype, g: Grant) !void {
        const a = r.a;
        if (g.kind == .delegate) return r.step("Later", "The delegated code runs as your account", "Field explains delegation but cannot rehearse it", .skipped);
        const t = r.token(g.token).*;
        const who = r.name(g.spender);
        if (g.kind == .collection or g.kind == .nft) return r.collection(c, g, t);
        if (r.req.typed != null and r.req.typed.? == .unread) return r.step("Later", r.print("{s} submits your signature", .{who}), "Field can read this signature but cannot rehearse it", .skipped);
        const held = r.practice == null;
        if (t.slot.len == 0) {
            // Without a balance to move, a refused attempt would prove nothing.
            if (!held or t.balance == 0) return r.step("Later", r.print("{s} uses the permission", .{who}), "Not tested. Field could not give this wallet any of the token", .skipped);
        }
        if (g.amount == 0 and g.adds) return r.step("Later", r.print("{s} uses the permission", .{who}), "Not tested. The request adds nothing to what it may already have", .skipped);
        const start = if (held) t.balance else r.plenty(t);
        const more = @max(many(t, 1000), 1);
        const month = r.time + 30 * day;
        const ends_soon = g.kind == .permit2 and g.expires < month + 30 * day;
        const once = g.kind == .transfer_once;
        // Retry a single-use signature at once, so its nonce refuses it and not its deadline.
        const first = if (ends_soon or once) r.time + 60 else month;
        const second = if (ends_soon) @max(g.expires +| 1, r.time + 120) else month + 30 * day;
        const signed = g.signed;
        const usual = @min(start, g.amount);
        // Holding less than the limit leaves part of it for later deposits.
        const unused = if (r.endless(g)) ex.max else g.amount - usual;
        const next = if (unused == 0) more else @min(more, unused);
        const balance = try encode(a, "balanceOf(address)", &.{int(r.owner)});
        const give = Fund{ .address = g.token, .slot = t.slot, .value = start };
        const again = Fund{ .address = g.token, .slot = t.slot, .value = more };
        const can = t.slot.len > 0;
        var s = Sim{ .a = a };
        const eth = Fund{ .address = r.owner, .balance = 1000 * std.math.pow(u256, 10, 18) };
        try s.block(0, if (held) &.{} else &.{ eth, give });
        if (g.kind == .permit2 or once) try s.call(r.owner, g.token, 0, try encode(a, "approve(address,uint256)", &.{ int(ex.permit2), ex.max }));
        if (g.off()) {
            const full = Grant{ .kind = g.kind, .token = g.token, .spender = g.spender, .amount = ex.max };
            if (full.kind == .erc20) try s.call(r.owner, g.token, 0, try encode(a, "approve(address,uint256)", &.{ int(g.spender), start })) else try s.call(r.owner, ex.permit2, 0, try encode(a, "approve(address,address,uint160,uint48)", &.{ int(g.token), int(g.spender), std.math.maxInt(u160), std.math.maxInt(u48) }));
        }
        // Prove that clearing the approval does not cancel a signature that is still out there.
        const cancels = signed and g.kind == .erc20 and !g.off();
        if (cancels) try r.revoke(&s, g);
        const act = s.calls;
        if (signed) {
            r.submit(&s, g, t, usual) catch |e| switch (e) {
                error.NoSeparator => return r.step("Later", r.print("{s} submits your signature", .{who}), "Not tested. The contract does not publish a signing domain", .skipped),
                else => return e,
            };
        } else try r.ask(&s);
        const acted = s.calls;
        try s.call(r.owner, g.token, 0, balance);
        // Later: take what is there now.
        try s.block(first, &.{});
        if (once) try r.submit(&s, g, t, usual) else try r.take(&s, g, if (g.off()) start else usual);
        try s.call(r.owner, g.token, 0, balance);
        // Later still: new money arrives.
        try s.block(second, if (can) &.{again} else &.{});
        try s.call(r.owner, g.token, 0, balance);
        if (!once) try r.take(&s, g, next);
        try s.call(r.owner, g.token, 0, balance);
        // End it, then try again.
        try s.block(second + day, if (can) &.{again} else &.{});
        if (!once) try r.revoke(&s, g);
        try s.call(r.owner, g.token, 0, balance);
        if (!once) try r.take(&s, g, 1);
        try s.call(r.owner, g.token, 0, balance);
        const got = try s.run(c);
        for (got[0].calls[act..acted]) |x| if (!x.ok) {
            if (!signed) return r.step("Later", r.print("{s} uses the permission", .{who}), "Not tested. The request failed", .skipped);
            const expired = g.deadline < got[0].time;
            if (expired) try r.warnings.append(a, "This signature has already expired. Nobody can submit it.");
            return r.step("Now", r.print("{s} submits your signature", .{who}), if (expired) "Refused. The signature has expired" else "Refused by the contract. Field could not reproduce this signature", if (expired) .refused else .failed);
        };
        const left = uintOf(got[0].calls[acted]) orelse return error.BadSimulation;
        const n1 = got[1].calls;
        const after = uintOf(n1[n1.len - 1]) orelse return error.BadSimulation;
        const soon = if (ends_soon) "1 minute later" else "30 days later";
        const then = if (ends_soon) r.print("After {s}", .{date(a, g.expires)}) else "60 days later";
        if (signed) {
            try r.step("Now", "You sign", "Nothing appears on Ethereum or in your history", .done);
            if (cancels) try r.step("Now", "You set the approval to zero to cancel", "Done, but the signature still exists", .done);
            if (once) {
                try r.step("Before the deadline", r.print("{s} submits your signature", .{who}), r.print("Took {s}. You were not asked again", .{r.show(g.token, start -| left)}), .taken);
                try r.step("1 minute later", r.print("{s} submits it again", .{who}), if (after < left) r.print("Took {s}", .{r.show(g.token, left - after)}) else "Refused. It works once", if (after < left) .taken else .refused);
                return;
            }
            try r.step("Before the deadline", r.print("{s} submits your signature", .{who}), "Accepted. You were not asked again", .done);
        }
        if (g.off() and after < left) r.survives = g;
        if (g.off()) return r.step(soon, r.print("{s} tries to take {s}", .{ who, r.show(g.token, start) }), if (after < left) r.print("Took {s}", .{r.show(g.token, left - after)}) else "Refused. The access has ended", if (after < left) .taken else .refused);
        if (left == 0) {
            try r.step(soon, r.print("{s} takes what you hold", .{who}), "You hold none of this token now", .refused);
        } else try r.step(soon, r.print("{s} takes {s}", .{ who, r.show(g.token, @min(left, usual)) }), if (after < left) r.print("Took {s}. You were not asked again", .{r.show(g.token, left - after)}) else if (g.kind == .permit2 and g.expires < got[1].time) "Refused. The permission ran out" else "Refused", if (after < left) .taken else .refused);
        if (g.kind == .permit2 and g.expires == 0) return;
        if (!can) return r.step(then, r.print("You receive more {s}", .{r.symbol(g.token)}), "Not tested. Field could not add any of this token", .skipped);
        const a2 = uintOf(got[2].calls[0]) orelse return error.BadSimulation;
        const b2 = uintOf(got[2].calls[2]) orelse return error.BadSimulation;
        const taken = b2 < a2;
        try r.step(then, r.print("You receive {s}. {s} tries again", .{ r.show(g.token, more), who }), if (taken) r.print("Took {s}. {s}", .{ r.show(g.token, a2 - b2), if (r.endless(g)) "It can take later deposits too" else "The unused part of the limit covers later deposits" }) else if (ends_soon) "Refused. The permission ran out" else "Refused. The limit held", if (taken) .taken else .refused);
        if (ends_soon and !taken) return;
        const a3 = uintOf(got[3].calls[1]) orelse return error.BadSimulation;
        const b3 = uintOf(got[3].calls[3]) orelse return error.BadSimulation;
        if (!got[3].calls[0].ok) return r.step("After you revoke", "You set the approval to zero", "The contract rejected it", .failed);
        if (b3 < a3) try r.warnings.append(a, r.print("Revoking did not work in rehearsal. {s} could still take {s} afterwards.", .{ who, r.symbol(g.token) }));
        try r.step("After you revoke", r.print("{s} tries once more", .{who}), if (b3 < a3) r.print("Took {s}", .{r.show(g.token, a3 - b3)}) else "Refused", if (b3 < a3) .taken else .refused);
    }
    fn collection(r: *Run, c: anytype, g: Grant, t: Token) !void {
        const a = r.a;
        const who = r.name(g.spender);
        if (t.nft_owner.len == 0) return r.step("Later", r.print("{s} moves your NFTs", .{who}), "Not tested. Field could not borrow a token from this collection", .skipped);
        const me = int(r.owner);
        const lend = try encode(a, "transferFrom(address,address,uint256)", &.{ int(t.nft_owner), me, t.nft_id });
        const back = try encode(a, "transferFrom(address,address,uint256)", &.{ int(sink), me, t.nft_id });
        const holder = try encode(a, "ownerOf(uint256)", &.{t.nft_id});
        var s = Sim{ .a = a };
        try s.block(0, &.{});
        try s.call(t.nft_owner, g.token, 0, lend);
        if (g.off()) try s.call(r.owner, g.token, 0, try encode(a, "setApprovalForAll(address,bool)", &.{ int(g.spender), 1 }));
        try r.ask(&s);
        for ([_]u64{ 30, 60, 61 }, 0..) |n, i| {
            try s.block(r.time + n * day, &.{});
            if (i > 0) try s.call(sink, g.token, 0, back);
            if (i == 2) if (g.kind == .nft) try s.call(r.owner, g.token, 0, try encode(a, "approve(address,uint256)", &.{ 0, t.nft_id })) else try r.revoke(&s, .{ .kind = .collection, .token = g.token, .spender = g.spender });
            try s.call(r.owner, g.token, 0, holder);
            try s.call(g.spender, g.token, 0, try encode(a, "transferFrom(address,address,uint256)", &.{ me, int(sink), t.nft_id }));
            try s.call(r.owner, g.token, 0, holder);
        }
        const got = try s.run(c);
        for (got[0].calls) |x| if (!x.ok) return r.step("Later", r.print("{s} moves your NFTs", .{who}), "Not tested. The practice wallet could not set this up", .skipped);
        const item = r.print("{s} #{d}", .{ r.symbol(g.token), t.nft_id });
        const labels = [_]Str{ "30 days later", "60 days later", "After you revoke" };
        for (labels, 1..) |when, i| {
            const x = got[i].calls;
            const before = uintOf(x[x.len - 3]) orelse 0;
            const after = uintOf(x[x.len - 1]) orelse 0;
            const taken = before == me and after == int(sink);
            // The token has to come back before the next attempt means anything.
            if (before != me) {
                if (g.off() or i == 1) return r.step(when, r.print("{s} moves {s}", .{ who, item }), "Not tested. The token was not in the wallet", .skipped);
                break;
            }
            const what = if (i == 2) r.print("You get {s} back. {s} tries again", .{ item, who }) else if (i == 3) r.print("{s} tries once more", .{who}) else r.print("{s} takes {s}", .{ who, item });
            try r.step(when, what, if (taken) "Took it. You were not asked again" else "Refused", if (taken) .taken else .refused);
            if (g.off() and taken) r.survives = g;
            if (g.off()) return;
            if (i == 3 and taken) try r.warnings.append(a, r.print("Revoking did not work in rehearsal. {s} could still move {s} afterwards.", .{ who, item }));
            if (!taken) break;
        }
    }

    fn words(r: *Run, g: Grant) !void {
        const a = r.a;
        const who = r.name(g.spender);
        const what = r.symbol(g.token);
        if (g.off()) {
            try r.stays.append(a, if (g.kind == .delegate) "Your account goes back to having no delegated code" else r.print("{s} can no longer use your {s}", .{ who, what }));
            return;
        }
        switch (g.kind) {
            .erc20 => {
                if (r.endless(g)) {
                    try r.stays.append(a, r.print("{s} can take all your {s}, including any you receive later", .{ who, what }));
                } else try r.stays.append(a, r.print("{s} can take up to {s}, at any time and in any number of parts", .{ who, r.show(g.token, g.amount) }));
                if (g.adds) try r.stays.append(a, "This adds to any limit that it already has from you");
                try r.stays.append(a, "It has no end date");
                if (g.signed) {
                    try r.ends.append(a, if (far(g.deadline)) "The signature never expires. Neither does the permission it creates" else r.print("The deadline of {s} only limits when the signature can be submitted. The permission it creates has no end date", .{until(a, g.deadline)}));
                    try r.ends.append(a, r.print("Before it is used, setting the approval to zero does not cancel it. After it is used, approve {s} for zero {s}", .{ who, what }));
                } else try r.ends.append(a, r.print("Set the {s} limit of {s} to zero, in your wallet or on a site that revokes approvals. That costs a network fee", .{ what, who }));
                if (eq(g.spender, ex.permit2)) try r.stays.append(a, "Permit2 moves tokens for any app you later sign a Permit2 message for. Read those signatures as carefully as a payment");
            },
            .permit2 => {
                if (g.expires == 0) {
                    try r.stays.append(a, r.print("{s} can take {s} your {s} in the block that records this, and not after it", .{ who, if (r.endless(g)) "all" else "some of", what }));
                } else if (r.endless(g)) {
                    try r.stays.append(a, r.print("{s} can take all your {s}, including any you receive later", .{ who, what }));
                } else try r.stays.append(a, r.print("{s} can take up to {s}", .{ who, r.show(g.token, g.amount) }));
                if (g.expires > 0) try r.ends.append(a, if (far(g.expires)) "Its end date is so far away that it never stops by itself" else r.print("It stops by itself on {s}", .{until(a, g.expires)}));
                if (g.signed) try r.ends.append(a, r.print("Somebody can submit it until {s}. Before that, setting the approval to zero does not cancel it", .{until(a, g.deadline)}));
                try r.ends.append(a, if (g.expires == 0) "It ends with that block. Later attempts are refused" else "To end it sooner, revoke it in Permit2, which calls this a lockdown. Setting the token's own approval of Permit2 to zero also blocks it");
            },
            .transfer_once => {
                try r.stays.append(a, r.print("{s} can take up to {s}, once, and send it anywhere", .{ who, r.show(g.token, g.amount) }));
                try r.ends.append(a, r.print("It ends when used, or on {s}", .{until(a, g.deadline)}));
                try r.ends.append(a, "To cancel it before then, invalidate its nonce on Permit2");
            },
            .collection => {
                try r.stays.append(a, r.print("{s} can move every {s} token you own, including any you get later", .{ who, what }));
                try r.stays.append(a, "It has no end date");
                try r.ends.append(a, r.print("Revoke {s} for this collection, in your wallet or on a site that revokes approvals. That costs a network fee", .{who}));
            },
            .nft => {
                try r.stays.append(a, r.print("{s} can move one {s} token", .{ who, what }));
                try r.ends.append(a, "It ends when that token moves, or when you approve another address for it");
            },
            .delegate => {
                try r.stays.append(a, r.print("Code at {s} runs as your account. It can move everything you own", .{g.spender}));
                try r.stays.append(a, "It has no end date");
                try r.ends.append(a, "Delegate to the zero address. Existing token approvals stay in place");
            },
        }
    }
    fn finish(r: *Run, source: Str, ran: bool) !Report {
        const a = r.a;
        for (r.grants.items) |g| if (r.survives == null or !g.off()) try r.words(g);
        if (r.survives) |g| try r.stays.append(a, r.print("{s} kept its access to your {s} in rehearsal, although the request should end it", .{ r.name(g.spender), r.symbol(g.token) }));
        var live: usize = 0;
        var open: ?Grant = null;
        var some: ?Grant = null;
        for (r.grants.items) |g| if (!g.off()) {
            live += 1;
            some = some orelse g;
            // Report the longest access. One block is enough to take everything, but later deposits are safe.
            if (r.endless(g) and (open == null or brief(open.?))) open = g;
        };
        const failed = for (r.steps.items) |x| {
            if (x.outcome == .failed) break true;
        } else false;
        var vague = false;
        for (r.grants.items) |g| {
            if (g.kind == .delegate and g.off()) {
                vague = true;
                try r.warnings.append(a, "Field did not check the number (nonce) in this delegation. If it is wrong, an existing delegation stays in place.");
            }
            if (ran and g.off() and g.kind != .delegate and r.steps.items.len > 0) for (r.steps.items) |x| if (x.outcome == .skipped) {
                vague = true;
                try r.warnings.append(a, r.print("Field could not test that {s} loses its access.", .{r.name(g.spender)}));
                break;
            };
            if (g.adds and !r.endless(g)) {
                vague = true;
                try r.warnings.append(a, r.print("This adds to a limit that Field did not read. {s} could take more than this amount.", .{r.name(g.spender)}));
            }
            if (ran and !r.endless(g) and !g.off() and (g.kind == .erc20 or g.kind == .permit2 or g.kind == .transfer_once)) for (r.tokens.items) |t| if (eq(t.address, g.token) and t.supply == 0) {
                vague = true;
                try r.warnings.append(a, r.print("{s} did not report how many tokens exist. This limit could be more than you will ever own.", .{r.symbol(g.token)}));
            };
        }
        const unread = r.req.unread > 0 or failed or vague;
        const risk: Risk = if (open != null or r.survives != null) .open else if (unread) .unclear else if (live > 0) .limited else .clear;
        if (live == 0 and (r.req.unread > 0 or failed or r.grants.items.len == 0) and r.survives == null) try r.stays.append(a, if (unread) "Field found no token approval, but it could not read all of this request" else "Nothing. No permission stays behind");
        if (r.req.unread > 0) try r.warnings.append(a, if (r.req.typed != null) r.print("Field cannot read {s}. A signature you cannot read can hand over assets.", .{if (r.req.type_name.len > 0) r.req.type_name else "this message"}) else "Field cannot read part of this request. It shows only what one run did.");
        const moment = if (open orelse some) |g| brief(g) else false;
        const headline = if (r.survives != null and open == null) r.print("{s} can still take your {s} after this", .{ r.name(r.survives.?.spender), r.symbol(r.survives.?.token) }) else if (moment) r.print("Lets {s} take {s} your {s}, in one block only", .{ r.name((if (open) |x| x else some.?).spender), if (open != null) "all" else "some of", r.symbol((if (open) |x| x else some.?).token) }) else if (open orelse some) |g| switch (risk) {
            .open => switch (g.kind) {
                .collection => r.print("Lets {s} move every {s} you own, now and later", .{ r.name(g.spender), r.symbol(g.token) }),
                .delegate => "Hands control of your whole account to other code",
                else => if (g.kind == .permit2 and !far(g.expires)) r.print("Lets {s} take all your {s} until {s}", .{ r.name(g.spender), r.symbol(g.token), until(a, g.expires) }) else r.print("Lets {s} take all your {s}, now and later", .{ r.name(g.spender), r.symbol(g.token) }),
            },
            else => if (g.kind == .nft) r.print("Lets {s} move one {s}", .{ r.name(g.spender), r.symbol(g.token) }) else if (g.adds) r.print("Raises the {s} limit of {s}", .{ r.symbol(g.token), r.name(g.spender) }) else r.print("Lets {s} take up to {s}", .{ r.name(g.spender), r.show(g.token, g.amount) }),
        } else if (r.req.typed != null and r.req.unread > 0) "Field cannot read this signature. Do not sign what you cannot read" else if (failed) "This request failed in rehearsal" else if (unread) if (r.req.unread == 0 and r.grants.items.len > 0) r.print("Asks to end access for {s}. Field could not check that it works", .{r.name(r.grants.items[0].spender)}) else "Field cannot fully read this request" else if (r.grants.items.len > 0) r.print("Ends access for {s}", .{r.name(r.grants.items[0].spender)}) else if (r.req.moves.len == 1 and r.req.moves[0].token.len == 0 and eq(r.req.moves[0].to, sign.weth)) r.print("Turns {s} into WETH. Nothing stays behind", .{r.show("", r.req.moves[0].amount)}) else if (r.req.moves.len == 1) r.print("Sends {s}. Nothing stays behind", .{r.show(r.req.moves[0].token, r.req.moves[0].amount)}) else "Moves assets once. Nothing stays behind";
        for (r.req.moves) |m| {
            const listed = for (r.parties.items) |p| {
                if (eq(p.address, m.to)) break true;
            } else false;
            if (!listed) try r.parties.append(a, .{ .role = "Recipient", .name = if (ex.known(m.to)) |n| n.name else "Not known to Field", .address = m.to });
        }
        for (r.grants.items) |g| {
            const listed = for (r.parties.items) |p| {
                if (eq(p.address, g.spender) or eq(p.address, g.token)) break true;
            } else false;
            if (!ran and !listed) try r.parties.append(a, .{ .role = if (g.kind == .delegate) "Code" else "Spender", .name = if (ex.known(g.spender)) |n| n.name else "Not known to Field", .address = g.spender });
            if (g.token.len > 0) {
                const has = for (r.parties.items) |p| {
                    if (eq(p.address, g.token)) break true;
                } else false;
                if (!has) try r.parties.append(a, .{ .role = "Token", .name = r.symbol(g.token), .address = g.token });
            }
        }
        if (ran) {
            if (live > 0) try r.limits.append(a, "This shows what the token allows the spender to do. It does not show what the app intends to do");
            try r.limits.append(a, "Contracts, prices and balances can change before you confirm. A contract can also detect a simulation");
        } else {
            try r.limits.append(a, "Read from the request only. Nothing was simulated");
            if (risk == .limited) try r.limits.append(a, "Field did not compare the limit with how many tokens exist. Rehearse the request to check it");
        }
        var report = Report{ .headline = headline, .risk = risk, .warnings = r.warnings.items, .now = r.now.items, .stays = r.stays.items, .ends = r.ends.items, .steps = r.steps.items, .limits = r.limits.items, .parties = r.parties.items, .source = source, .block = r.block };
        if (r.grants.items.len == 1 and r.req.calls.len == 1 and r.req.grants.len == 1 and (r.grants.items[0].kind == .erc20 or r.grants.items[0].kind == .permit2) and live == 1) for (r.tokens.items) |t| if (eq(t.address, r.grants.items[0].token)) {
            report.decimals = t.decimals;
            report.symbol = r.symbol(t.address);
        };
        return report;
    }
};

pub fn amountText(a: A, amount: u256, decimals: u8) !Str {
    const digits = try fmt(a, "{d}", .{amount});
    const d: usize = decimals;
    const whole = if (digits.len > d) digits[0 .. digits.len - d] else "0";
    var out: std.ArrayList(u8) = .empty;
    for (whole, 0..) |x, i| {
        if (i > 0 and (whole.len - i) % 3 == 0) try out.append(a, ',');
        try out.append(a, x);
    }
    const tail = digits[digits.len -| d..];
    const part = try fmt(a, ".{s}{s}", .{ try zeros(a, d - tail.len), tail });
    const short = std.mem.trimEnd(u8, part, "0");
    if (short.len > 1) try out.appendSlice(a, short);
    return out.items;
}
fn zeros(a: A, n: usize) !Str {
    const s = try a.alloc(u8, n);
    @memset(s, '0');
    return s;
}
/// Read a person's limit in token units. Extra decimals are an error, never rounded.
pub fn amountOf(s: Str, decimals: u8) !u256 {
    if (s.len == 0 or s.len > 60 or decimals > 36) return error.InvalidAmount;
    var v: u256 = 0;
    var seen: ?u8 = null;
    var digits: usize = 0;
    for (s) |x| {
        if (x == '.') {
            if (seen != null) return error.InvalidAmount;
            seen = 0;
            continue;
        }
        if (!std.ascii.isDigit(x)) return error.InvalidAmount;
        digits += 1;
        if (seen) |*n| n.* += 1;
        v = std.math.add(u256, std.math.mul(u256, v, 10) catch return error.InvalidAmount, x - '0') catch return error.InvalidAmount;
    }
    const n = seen orelse 0;
    if (digits == 0 or n > decimals or (seen != null and n == 0)) return error.InvalidAmount;
    for (n..decimals) |_| v = std.math.mul(u256, v, 10) catch return error.InvalidAmount;
    return v;
}
fn date(a: A, seconds: u64) Str {
    const d = (std.time.epoch.EpochSeconds{ .secs = seconds }).getEpochDay().calculateYearDay();
    const m = d.calculateMonthDay();
    return fmt(a, "{d}-{d:0>2}-{d:0>2}", .{ d.year, m.month.numeric(), m.day_index + 1 }) catch "";
}
fn until(a: A, seconds: u256) Str {
    return if (far(seconds)) "a date it never reaches" else date(a, @intCast(seconds));
}
/// Year 2200. Anything later is a site's way of writing never.
fn far(seconds: u256) bool {
    return seconds > 7_258_118_400;
}
/// Token symbols are either a string or, in older tokens, 32 raw bytes.
fn abiText(a: A, r: Reply) !Str {
    if (!r.ok or r.data.len < 66 or r.data.len % 2 != 0 or r.data.len > 20_000) return "";
    const raw = try a.alloc(u8, (r.data.len - 2) / 2);
    _ = std.fmt.hexToBytes(raw, r.data[2..]) catch return "";
    if (raw.len == 32) return ex.clean(a, std.mem.sliceTo(raw, 0), 16);
    if (raw.len < 64) return "";
    const len = std.mem.readInt(u256, raw[32..64], .big);
    if (len > raw.len - 64) return "";
    return ex.clean(a, raw[64..][0..@intCast(len)], 16);
}

fn begin(a: A, req: ex.Request, owner: Str, practice: ?sign.Practice) !Run {
    var r = Run{ .a = a, .req = req, .owner = owner, .practice = practice };
    try r.grants.appendSlice(a, req.grants);
    return r;
}
/// A report plus the edited request, when the person set a limit.
pub const Result = struct { report: Report, limited: Str = "", rehearsed: bool = true };
/// The one entry point for the window, the terminal and tests. If the endpoint fails, say so and still
/// show what the request itself reveals.
pub fn answer(a: A, c: anytype, source: Str, as: Str, most: Str) !Result {
    var req = try ex.parse(a, source);
    if (as.len > 0 and req.typed != null) return error.PracticeNeedsNoAddress;
    var edited: Str = "";
    return network(a, c, &req, as, most, &edited) catch |e| switch (@as(anyerror, e)) {
        error.RpcUnavailable, error.RpcRejected, error.Transport, error.BadResponse, error.BadSimulation, error.WrongNetwork, error.BadQuantity => {
            if (most.len > 0) return e;
            var report = try read(a, req);
            report.warnings = try std.mem.concat(a, Str, &.{ &.{try fmt(a, "Not rehearsed. {s}", .{ex.problem(e)})}, report.warnings });
            return .{ .report = report, .rehearsed = false };
        },
        else => return e,
    };
}
fn network(a: A, c: anytype, req: *ex.Request, as: Str, most: Str, edited: *Str) !Result {
    try c.chain(1);
    if (most.len > 0) {
        if (req.grants.len != 1 or req.calls.len != 1) return error.NothingToLimit;
        const from = req.from;
        edited.* = try ex.limit(a, req.*, try amountOf(most, try decimalsOf(a, c, req.grants[0].token)));
        req.* = try ex.parse(a, edited.*);
        req.from = from;
    }
    return .{ .report = try run(a, c, req.*, as), .limited = edited.* };
}
/// Decimals decide what a typed limit means, so they come from the token itself.
pub fn decimalsOf(a: A, c: anytype, address: Str) !u8 {
    const data = try encode(a, "decimals()", &.{});
    const reply = Reply{ .ok = true, .data = text(try c.call("eth_call", .{ .{ .to = address, .data = data }, "latest" })), .logs = &.{} };
    const d = uintOf(reply) orelse return error.NothingToLimit;
    return if (d > 36) error.NothingToLimit else @intCast(d);
}
/// Explain the request without a network.
pub fn read(a: A, req: ex.Request) !Report {
    var r = try begin(a, req, req.from, null);
    for (req.moves) |m| try r.now.append(a, r.print("You send {s} to {s}", .{ r.show(m.token, m.amount), r.name(m.to) }));
    if (r.now.items.len == 0) try r.now.append(a, if (req.typed != null) "Nothing happens on Ethereum yet" else "No transfer in the readable part of the request");
    return r.finish("Read offline. Nothing was simulated, signed or sent.", false);
}
/// Rehearse with a disposable wallet, or with the balances of a public address in `as`.
pub fn run(a: A, c: anytype, req: ex.Request, as: Str) !Report {
    if (as.len > 0 and req.typed != null) return error.PracticeNeedsNoAddress;
    var practice: ?sign.Practice = if (as.len > 0) null else try sign.Practice.init(a);
    defer if (practice) |*p| p.deinit();
    return rehearse(a, c, req, if (as.len > 0) try sign.address(a, as) else practice.?.address, practice);
}
fn rehearse(a: A, c: anytype, given: ex.Request, owner: Str, practice: ?sign.Practice) !Report {
    var req = given;
    if (practice != null and req.from.len > 0) {
        // Calls often name the sender. Point those words at the practice wallet.
        const calls = try a.dupe(ex.Call, req.calls);
        for (calls) |*x| x.data = try std.mem.replaceOwned(u8, a, x.data, try fmt(a, "000000000000000000000000{s}", .{req.from[2..]}), try fmt(a, "000000000000000000000000{s}", .{owner[2..]}));
        req.calls = calls;
    }
    var r = try begin(a, req, owner, practice);
    defer if (r.practice) |*p| p.deinit();
    for (req.grants) |g| if (g.token.len > 0) try r.learn(c, g.token);
    for (req.moves) |m| if (m.token.len > 0) try r.learn(c, m.token);
    for (req.calls) |x| if (eq(x.to, sign.weth)) try r.learn(c, x.to);
    if (req.typed) |t| if (t == .permit2 or t == .transfer_once) try r.learn(c, ex.permit2);
    for (r.grants.items) |*g| if (g.token.len > 0) {
        const t = r.token(g.token);
        if (!t.nft) continue;
        // approve(address,uint256) names one token of a collection instead of an amount.
        if (g.kind == .erc20) {
            try r.findNft(c, t, g.amount);
            // Any contract can claim to be a collection. Without a real owner for this number, it stays an amount.
            if (t.nft_owner.len == 0 and !eq(g.spender, ex.zero)) {
                t.nft = false;
                continue;
            }
            g.kind = .nft;
            g.amount = if (eq(g.spender, ex.zero)) 0 else 1;
        } else try r.findNft(c, t, null);
    };
    for (r.grants.items) |g| if (g.token.len > 0 and !eq(g.token, ex.permit2)) {
        if (!g.off() and !r.token(g.token).nft and g.kind == .collection) try r.limits.append(a, "This collection does not say it follows ERC-721. Field could not test it");
    };
    try r.confirm(c);
    // A collection logs the item that it approved. Without that log, the number is an amount.
    for (req.grants, r.grants.items[0..req.grants.len]) |asked, *g| if (g.kind == .nft and !g.off() and !r.token(g.token).item) {
        r.token(g.token).nft = false;
        g.kind = asked.kind;
        g.amount = asked.amount;
    };
    if (req.typed != null) try r.now.append(a, "Nothing happens on Ethereum yet. The signature leaves your wallet");
    const ok = for (r.steps.items) |x| {
        if (x.outcome == .failed) break false;
    } else true;
    for (r.grants.items, 0..) |g, i| {
        try r.person(c, g);
        if (g.token.len > 0) try r.learn(c, g.token);
        if (!ok) continue;
        if (i >= 4) {
            try r.step("Later", "More permissions", "Not tested. Field rehearses the first four", .skipped);
            break;
        }
        try r.later(c, g);
    }
    {
        const setup = for (r.grants.items) |g| {
            if (g.kind == .permit2 or g.kind == .transfer_once) break true;
        } else false;
        if (setup) try r.limits.append(a, "The rehearsal assumes that this wallet already lets Permit2 use the token, because sites ask for that first");
    }
    const source = if (practice != null) r.print("Simulated on Ethereum block {d} with a practice wallet. No key of yours was used and nothing was sent.", .{r.block}) else r.print("Simulated on Ethereum block {d} with the balances of {s}. Nothing was signed or sent.", .{ r.block, owner });
    return r.finish(source, true);
}

/// Replies that Ethereum mainnet gave to one rehearsal on 28 December 2026, trimmed to the fields Field reads.
/// The owner is the disposable address of that run.
pub const Tape = struct {
    a: A,
    owner: Str,
    replies: []const Str,
    at: usize = 0,
    pub fn call(t: *Tape, _: Str, _: anytype) !V {
        if (t.at == t.replies.len) return error.BadSimulation;
        defer t.at += 1;
        return rpc.parse(t.a, t.replies[t.at]);
    }
};
const example_owner = "0x28721668fc82cca65c55b7aade9c50817237ce86";
const example_replies = [_]Str{
    \\[{"number":"0x197df2f","timestamp":"0x6b329aff","calls":[{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000045553444300000000000000000000000000000000000000000000000000000000","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000006","logs":[]},{"status":"0x1","returnData":"0x00000000000000000000000000000000000000000000000000a6232c5d98acf4","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]},{"status":"0x1","returnData":"0x06c37168a7db5138defc7866392bb87a741f9b3d104deb5094588ce041cae335","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]},{"status":"0x0","returnData":"0x","logs":[]}]},{"number":"0x197df30","timestamp":"0x6b329b0b","calls":[{"status":"0x1","returnData":"0x00000000000000000000000000000000000000000000000000000000006acfc9","logs":[]}]}]
    ,
    \\[{"number":"0x197df2f","timestamp":"0x6b329aff","calls":[{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000012a05f200","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925","0x00000000000000000000000028721668fc82cca65c55b7aade9c50817237ce86","0x0000000000000000000000007a250d5630b4cf539739df2c5dacb4c659f2488d"],"data":"0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"}]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000012a05f200","logs":[]}]}]
    ,
    \\"0x6080"
    ,
    \\[{"number":"0x197df2f","timestamp":"0x6b329aff","calls":[{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925","0x00000000000000000000000028721668fc82cca65c55b7aade9c50817237ce86","0x0000000000000000000000007a250d5630b4cf539739df2c5dacb4c659f2488d"],"data":"0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"}]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000012a05f200","logs":[]}]},{"number":"0x197df30","timestamp":"0x6b5a27ff","calls":[{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef","0x00000000000000000000000028721668fc82cca65c55b7aade9c50817237ce86","0x00000000000000000000000000000000000000000000000000000000f1e1d517"],"data":"0x000000000000000000000000000000000000000000000000000000012a05f200"}]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]}]},{"number":"0x197df31","timestamp":"0x6b81b4ff","calls":[{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000003b9aca00","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef","0x00000000000000000000000028721668fc82cca65c55b7aade9c50817237ce86","0x00000000000000000000000000000000000000000000000000000000f1e1d517"],"data":"0x000000000000000000000000000000000000000000000000000000003b9aca00"}]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]}]},{"number":"0x197df32","timestamp":"0x6b83067f","calls":[{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925","0x00000000000000000000000028721668fc82cca65c55b7aade9c50817237ce86","0x0000000000000000000000007a250d5630b4cf539739df2c5dacb4c659f2488d"],"data":"0x0000000000000000000000000000000000000000000000000000000000000000"}]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000003b9aca00","logs":[]},{"status":"0x0","returnData":"0x","logs":[]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000003b9aca00","logs":[]}]}]
    ,
};
/// The example without a network, for previews and tests.
pub fn recorded(a: A) !Report {
    return replay(a, ex.example, example_owner, &example_replies);
}
fn replay(a: A, source: Str, owner: Str, replies: []const Str) !Report {
    var tape = Tape{ .a = a, .owner = owner, .replies = replies };
    return rehearse(a, &tape, try ex.parse(a, source), owner, try sign.Practice.init(a));
}
const permit_owner = "0x58ab0df85c1993ba072214bf037a0784f2fde758";
const permit_replies = [_]Str{
    \\[{"number":"0x197df2f","timestamp":"0x6b329aff","calls":[{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000045553444300000000000000000000000000000000000000000000000000000000","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000006","logs":[]},{"status":"0x1","returnData":"0x00000000000000000000000000000000000000000000000000a6232c5d98acf4","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]},{"status":"0x1","returnData":"0x06c37168a7db5138defc7866392bb87a741f9b3d104deb5094588ce041cae335","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]},{"status":"0x0","returnData":"0x","logs":[]}]},{"number":"0x197df30","timestamp":"0x6b329b0b","calls":[{"status":"0x1","returnData":"0x00000000000000000000000000000000000000000000000000000000006acfc9","logs":[]}]}]
    ,
    \\"0xef01008a67b5020ee254ef48e3b6a04927f39baf7e408a"
    ,
    \\[{"number":"0x197df2f","timestamp":"0x6b329aff","calls":[{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925","0x00000000000000000000000058ab0df85c1993ba072214bf037a0784f2fde758","0x0000000000000000000000002b5ad5c4795c026514f8317c7a215e218dccd6cf"],"data":"0x0000000000000000000000000000000000000000000000000000000000000000"}]},{"status":"0x1","returnData":"0x","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925","0x00000000000000000000000058ab0df85c1993ba072214bf037a0784f2fde758","0x0000000000000000000000002b5ad5c4795c026514f8317c7a215e218dccd6cf"],"data":"0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"}]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000012a05f200","logs":[]}]},{"number":"0x197df30","timestamp":"0x6b5a27ff","calls":[{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef","0x00000000000000000000000058ab0df85c1993ba072214bf037a0784f2fde758","0x00000000000000000000000000000000000000000000000000000000f1e1d517"],"data":"0x000000000000000000000000000000000000000000000000000000012a05f200"}]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]}]},{"number":"0x197df31","timestamp":"0x6b81b4ff","calls":[{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000003b9aca00","logs":[]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef","0x00000000000000000000000058ab0df85c1993ba072214bf037a0784f2fde758","0x00000000000000000000000000000000000000000000000000000000f1e1d517"],"data":"0x000000000000000000000000000000000000000000000000000000003b9aca00"}]},{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000000","logs":[]}]},{"number":"0x197df32","timestamp":"0x6b83067f","calls":[{"status":"0x1","returnData":"0x0000000000000000000000000000000000000000000000000000000000000001","logs":[{"address":"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48","topics":["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925","0x00000000000000000000000058ab0df85c1993ba072214bf037a0784f2fde758","0x0000000000000000000000002b5ad5c4795c026514f8317c7a215e218dccd6cf"],"data":"0x0000000000000000000000000000000000000000000000000000000000000000"}]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000003b9aca00","logs":[]},{"status":"0x0","returnData":"0x","logs":[]},{"status":"0x1","returnData":"0x000000000000000000000000000000000000000000000000000000003b9aca00","logs":[]}]}]
    ,
};
const permit_request = "{\"primaryType\":\"Permit\",\"domain\":{\"chainId\":1,\"verifyingContract\":\"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48\"},\"types\":{\"Permit\":[{\"name\":\"owner\",\"type\":\"address\"},{\"name\":\"spender\",\"type\":\"address\"},{\"name\":\"value\",\"type\":\"uint256\"},{\"name\":\"nonce\",\"type\":\"uint256\"},{\"name\":\"deadline\",\"type\":\"uint256\"}]},\"message\":{\"owner\":\"0x7e5f4552091a69125d5dfcb7b8c2659029395bdf\",\"spender\":\"0x2b5ad5c4795c026514f8317c7a215e218dccd6cf\",\"value\":\"115792089237316195423570985008687907853269984665640564039457584007913129639935\",\"nonce\":0,\"deadline\":\"1900000000\"}}";

fn expectOutcomes(want: []const Outcome, steps: []const Step) !void {
    try std.testing.expectEqual(want.len, steps.len);
    for (want, steps) |w, s| try std.testing.expectEqual(w, s.outcome);
}
test "recorded mainnet approval: taken twice, then refused after revoking" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try recorded(arena.allocator());
    try std.testing.expectEqual(Risk.open, r.risk);
    try expectOutcomes(&.{ .done, .taken, .taken, .refused }, r.steps);
    try std.testing.expectEqualStrings("Lets Uniswap V2 Router take all your USDC, now and later", r.headline);
    try std.testing.expectEqualStrings("Took 5,000 USDC. You were not asked again", r.steps[1].result);
    try std.testing.expectEqual(6, r.decimals.?);
}
test "recorded mainnet permit: an approval of zero does not cancel the signature" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try replay(arena.allocator(), permit_request, permit_owner, &permit_replies);
    try expectOutcomes(&.{ .done, .done, .done, .taken, .taken, .refused }, r.steps);
    try std.testing.expectEqualStrings("Done, but the signature still exists", r.steps[1].result);
    // This public test address has no contract code at the recorded block.
    try std.testing.expect(std.mem.indexOf(u8, r.warnings[0], "ordinary account") != null);
}
test "a truncated or altered recording never produces a result" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..example_replies.len) |n| try std.testing.expectError(error.BadSimulation, replay(a, ex.example, example_owner, example_replies[0..n]));
    var short = example_replies;
    short[3] = try std.mem.replaceOwned(u8, a, short[3], "\"status\":\"0x1\"", "\"status\":\"\"");
    try std.testing.expectError(error.BadSimulation, replay(a, ex.example, example_owner, &short));
}
test "reading offline is honest about what it did not do" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try read(a, try ex.parse(a, ex.example));
    try std.testing.expectEqual(Risk.open, r.risk);
    try std.testing.expectEqual(0, r.steps.len);
    try std.testing.expectEqualStrings("Read from the request only. Nothing was simulated", r.limits[0]);
    const other = try read(a, try ex.parse(a, "{\"to\":\"0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48\",\"data\":\"0xdeadbeef\"}"));
    try std.testing.expectEqual(Risk.unclear, other.risk);
}
test "a delegation is explained offline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try read(a, try ex.parse(a, "{\"to\":\"0x0000000000000000000000000000000000000001\",\"authorizationList\":[{\"chainId\":\"0x1\",\"address\":\"0x2222222222222222222222222222222222222222\"}]}"));
    try std.testing.expectEqual(Risk.open, r.risk);
    try std.testing.expectEqualStrings("Hands control of your whole account to other code", r.headline);
}
test "a Permit2 signature for one block can still take everything" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var req = ex.Request{ .typed = .permit2, .grants = &.{.{ .kind = .permit2, .token = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48", .spender = "0x2222222222222222222222222222222222222222", .amount = std.math.maxInt(u160), .signed = true, .deadline = 1900000000 }} };
    const all = try read(a, req);
    try std.testing.expectEqual(Risk.open, all.risk);
    try std.testing.expect(std.mem.indexOf(u8, all.headline, "take all your USDC, in one block only") != null);
    // A longer permission in the same request decides the headline.
    req.grants = &.{ req.grants[0], .{ .kind = .erc20, .token = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48", .spender = "0x3333333333333333333333333333333333333333", .amount = std.math.maxInt(u256) } };
    try std.testing.expect(std.mem.endsWith(u8, (try read(a, req)).headline, "now and later"));
}
test "Permit2 and the token keep separate permissions for one spender" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const usdc = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48";
    const app = "0x2222222222222222222222222222222222222222";
    const me = "0x3333333333333333333333333333333333333333";
    const word = "000000000000000000000000";
    var r = try begin(a, .{ .grants = &.{.{ .kind = .erc20, .token = usdc, .spender = app, .amount = 5 }} }, me, null);
    const log = try rpc.parse(a, try fmt(a, "[{{\"address\":\"{s}\",\"topics\":[\"{s}\",\"0x{s}{s}\",\"0x{s}{s}\",\"0x{s}{s}\"],\"data\":\"0x{x:0>64}{x:0>64}\"}}]", .{ ex.permit2, try topic(a, "Approval(address,address,address,uint160,uint48)"), word, me[2..], word, usdc[2..], word, app[2..], 9, 0 }));
    try r.events(rpc.Client{ .a = a, .url = "http://127.0.0.1:1" }, &.{.{ .ok = true, .data = "0x", .logs = rpc.list(log) }}, 0);
    try std.testing.expectEqual(2, r.grants.items.len);
    try std.testing.expectEqual(ex.Kind.erc20, r.grants.items[0].kind);
    try std.testing.expectEqual(5, r.grants.items[0].amount);
}
test "event names hash to the topics that Ethereum logs use" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(approval, try topic(a, "Approval(address,address,uint256)"));
    try std.testing.expectEqualStrings(for_all, try topic(a, "ApprovalForAll(address,address,bool)"));
    try std.testing.expectEqualStrings(transfer, try topic(a, "Transfer(address,address,uint256)"));
}
test "amounts read and print exactly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("1,234,567.89", try amountText(a, 1234567890000, 6));
    try std.testing.expectEqualStrings("0.000001", try amountText(a, 1, 6));
    try std.testing.expectEqualStrings("12", try amountText(a, 12, 0));
    var prng = std.Random.DefaultPrng.init(7);
    for (0..2000) |_| {
        const v = prng.random().int(u128);
        const d = prng.random().uintAtMost(u8, 36);
        const s = try std.mem.replaceOwned(u8, a, try amountText(a, v, d), ",", "");
        try std.testing.expectEqual(v, try amountOf(s, d));
    }
    for ([_]Str{ "", ".", "1.", "-1", "1e6", "1,000", "0.0000001", "1.1.1" }) |s| try std.testing.expectError(error.InvalidAmount, amountOf(s, 6));
}
