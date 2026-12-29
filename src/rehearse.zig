//! Run a request on current contracts in a discarded simulation, then use the permission it leaves.
const std = @import("std");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const ex = @import("explain.zig");
const trade = @import("trade.zig");
const order = @import("order.zig");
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

/// How much authority remains after the request. A `bad_trade` leaves none, but it can return far less than it
/// costs, or it pays an address that Field cannot tie to the reader.
pub const Risk = enum { clear, limited, open, unclear, bad_trade };
/// One side of a trade. `amount` is in the token's smallest unit, as text, because JSON readers round large numbers.
pub const Side = struct { token: Str, symbol: Str, amount: ?Str, text: Str, to: Str = "" };
/// The limits that a known router enforces, whatever happens to the price.
/// What one run moved, for agents and tests that compare it with a receipt.
pub const Moved = struct { token: Str, amount: Str, lost: bool };
pub const Deal = struct { router: Str, most: []const Side, least: []const Side, deadline: u64 = 0 };
/// One item of a signed marketplace order. `least` and `most` differ when the amount changes over time.
pub const Thing = struct { kind: order.Kind, token: Str, id: Str, least: Str, most: Str, to: Str = "" };
pub const Offer = struct { gives: []const Thing, gets: []const Thing, start: u64, end: u64, mover: Str };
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
    trades: []const Deal = &.{},
    changes: []const Moved = &.{},
    orders: []const Offer = &.{},
    source: Str,
    block: u64 = 0,
    /// Set when the request is one approval whose amount can be reduced.
    decimals: ?u8 = null,
    symbol: Str = "",
};

const Token = struct { address: Str, symbol: Str = "", decimals: ?u8 = null, supply: u256 = 0, slot: Str = "", balance: u256 = 0, nft: bool = false, nft_id: u256 = 0, nft_owner: Str = "", item: bool = false, separator: Str = "", nonce: u256 = 0, poses: Str = "" };
const Reply = struct { ok: bool, data: Str, logs: []const V };
const Change = struct { token: Str, amount: u256, lost: bool, text: Str, item: bool = false };
/// An allowance to read after the request ran: one that it asks for, or an earlier one that a trade relies on.
const Check = struct { grant: ?usize, token: Str, spender: Str, permit2: bool, at: usize = 0 };
/// What a market pays for a whole order, and what its rate for a small amount would give.
const Quote = struct { pays: u256 = 0, rate: u256 = 0 };
const Paid = struct { token: Str, to: Str, amount: u256 = 0, at: usize = 0 };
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
                const data = field(x, "returnData");
                y.* = .{ .ok = eq(status, "0x1"), .data = if (data.len > 2) data else field(get(x, "error"), "data"), .logs = rpc.list(get(x, "logs")) };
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
fn permitSingle(token: Str, amount: u256, expires: u64, nonce: u256, spender: u256, deadline: u256) [32]u8 {
    return hashWords(&.{ num(sign.hash("PermitSingle(PermitDetails details,address spender,uint256 sigDeadline)PermitDetails(address token,uint160 amount,uint48 expiration,uint48 nonce)")), num(hashWords(&.{ num(sign.hash("PermitDetails(address token,uint160 amount,uint48 expiration,uint48 nonce)")), int(token), amount, expires, nonce })), spender, deadline });
}
fn num(h: [32]u8) u256 {
    return std.mem.readInt(u256, &h, .big);
}

const Run = struct {
    a: A,
    req: ex.Request,
    owner: Str,
    practice: ?sign.Practice,
    /// The wallet holds practice money. False when the run uses the real balances of a public address.
    lend: bool,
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
    /// What one run moved in and out of the wallet.
    changes: std.ArrayList(Change) = .empty,
    /// What one run paid to somebody else.
    paid: std.ArrayList(Paid) = .empty,
    /// The address that a request pays, taken to be the reader's own.
    assumed: Str = "",
    /// What Uniswap pays for each signed order, in the same order.
    quotes: []const Quote = &.{},
    /// The known name that a bought token borrows.
    posed: Str = "",
    /// The router took less than its own minimum, or a call sends part of the result on.
    lax: bool = false,
    parts: bool = false,
    keeps: bool = false,
    /// Approvals from before the request remain.
    before: bool = false,
    /// A minimum that Field found by raising it until the trade failed.
    proven: ?struct { token: Str, least: u256 } = null,
    /// The router checked the price before the token kept part of the transfer.
    taxed: bool = false,
    /// Tokens that an unread request names. The practice wallet lets its destination use them.
    lent: std.ArrayList(Grant) = .empty,
    /// Approvals that Field gave on behalf of the practice wallet, or that the address had before.
    earlier: std.ArrayList(Grant) = .empty,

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
        if (r.tokens.items.len == 0) if (ex.known(address)) |n| if (n.token) return r.print("{s} {s}", .{ r.units(amount, n.decimals), n.name });
        for (r.tokens.items) |t| if (t.nft and eq(t.address, address)) return r.print("{d} {s}", .{ amount, r.symbol(address) });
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
        t.symbol = if (ex.known(address)) |n| n.name else try abiText(a, m[0], 16, "");
        if (uintOf(got[1].calls[0])) |v| if (v >= 7_000_000 and v < 7_000_000 + slots.items.len) {
            t.slot = slots.items[@intCast(v - 7_000_000)];
        };
        for (ex.names) |n| if (n.token and std.ascii.eqlIgnoreCase(n.name, t.symbol) and !eq(n.address, address)) {
            try r.warnings.append(a, r.print("This token calls itself {s}. It is not the {s} contract.", .{ t.symbol, n.name }));
            t.poses = n.name;
        };
        if (t.poses.len > 0) t.symbol = r.print("unofficial {s}", .{t.poses});
        try r.tokens.append(a, t);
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
    /// Everything that a practice wallet needs before a trade: its tokens and the approvals that a site asks for first.
    fn stock(r: *Run, funds: *std.ArrayList(Fund)) !void {
        if (!r.lend) return;
        var eth: u256 = 10 * std.math.pow(u256, 10, 18);
        for (r.req.calls) |x| eth +|= x.value;
        try funds.append(r.a, .{ .address = r.owner, .balance = eth });
        for (r.tokens.items) |*t| if (t.slot.len > 0) {
            t.balance = r.plenty(t.*);
            try funds.append(r.a, .{ .address = t.address, .slot = t.slot, .value = t.balance });
        };
    }
    fn asks(r: *Run, kind: ex.Kind, address: Str, spender: Str) bool {
        for (r.req.grants) |g| if (g.kind == kind and eq(g.token, address) and eq(g.spender, spender)) return true;
        return false;
    }
    /// An approval that the request itself asks for is left out, so the run shows whether the request is complete.
    fn prepare(r: *Run, s: *Sim) !void {
        if (!r.lend) return;
        for (r.req.trades) |t| {
            if (t.own) continue;
            for (t.pays) |p| if (p.token.len > 0) try r.allow(s, p.token, t.router, t.permit2);
        }
        for (r.lent.items) |g| {
            try r.allow(s, g.token, g.spender, false);
            try r.allow(s, g.token, g.spender, true);
        }
    }
    fn allow(r: *Run, s: *Sim, address: Str, spender: Str, by_permit2: bool) !void {
        if (r.token(address).nft) return s.call(r.owner, address, 0, try encode(r.a, "setApprovalForAll(address,bool)", &.{ int(spender), 1 }));
        const direct = if (by_permit2) ex.permit2 else spender;
        if (!r.asks(.erc20, address, direct)) try r.earlier.append(r.a, .{ .kind = .erc20, .token = address, .spender = direct, .amount = ex.max });
        if (!r.asks(.erc20, address, direct)) try s.call(r.owner, address, 0, try encode(r.a, "approve(address,uint256)", &.{ int(direct), ex.max }));
        if (by_permit2 and !r.asks(.permit2, address, spender)) try s.call(r.owner, ex.permit2, 0, try encode(r.a, "approve(address,address,uint160,uint48)", &.{ int(address), int(spender), std.math.maxInt(u160), std.math.maxInt(u48) }));
    }
    fn pays(r: *Run, address: Str, to: Str) !void {
        for (r.paid.items) |x| if (eq(x.token, address) and eq(x.to, to)) return;
        try r.paid.append(r.a, .{ .token = address, .to = to });
    }
    /// A plain transfer to somebody else. Wrapping ETH only changes its form.
    fn leaves(r: *Run, m: ex.Move) bool {
        return m.id == null and r.holds(m) and !r.mine(m.to) and !(m.token.len == 0 and eq(m.to, sign.weth));
    }
    fn sent(r: *Run, address: Str) u256 {
        var sum: u256 = 0;
        for (r.req.moves) |m| if (r.leaves(m) and eq(m.token, address)) {
            sum +|= m.amount;
        };
        return sum;
    }
    /// Whether a transfer takes the reader's own assets.
    fn holds(r: *Run, m: ex.Move) bool {
        return m.from.len == 0 or r.mine(m.from);
    }
    fn cargo(r: *Run, m: ex.Move) Str {
        if (m.id) |id| return r.piece(m.token, id, m.amount);
        // Without a run, only a known token says whether this number is an amount.
        if (m.either and ex.known(m.token) == null) return r.print("{s} {s} (or that many units)", .{ r.symbol(m.token), r.tag(m.amount) });
        return r.show(m.token, m.amount);
    }
    fn sends(r: *Run) Str {
        const all = r.req.moves;
        const m = all[0];
        if (!r.holds(m) and all.len == 1) return r.print("Moves {s} from {s} to {s}. Nothing stays behind", .{ r.cargo(m), r.name(m.from), r.name(m.to) });
        var what: Str = "";
        for (all) |x| {
            if (!eq(x.to, m.to) or !r.holds(x)) return "Moves assets once. Nothing stays behind";
            what = r.join(what, r.cargo(x));
        }
        return r.print("Sends {s} to {s}. Nothing stays behind", .{ if (all.len > 3) r.print("{d} assets", .{all.len}) else what, r.name(m.to) });
    }
    fn mine(r: *Run, to: Str) bool {
        return to.len == 0 or eq(to, if (r.practice != null and r.req.from.len > 0) r.req.from else r.owner);
    }
    /// Run the request once. Balances and events decide what happened, not the decoder.
    fn confirm(r: *Run, c: anytype) !void {
        const a = r.a;
        if (r.req.calls.len == 0) return;
        var funds: std.ArrayList(Fund) = .empty;
        try r.stock(&funds);
        const watch = r.tokens.items.len;
        var checks: std.ArrayList(Check) = .empty;
        for (r.req.trades) |t| {
            for (t.gains) |g| if (!r.mine(g.to) and g.token != null) try r.pays(g.token.?, g.to);
            for (t.fees) |f| if (!r.mine(f.to)) try r.pays(f.token, f.to);
        }
        if (r.req.trades.len > 0) for (r.req.moves) |m| if (r.leaves(m)) try r.pays(m.token, m.to);
        if (r.req.trades.len > 0) for (r.req.grants, 0..) |g, i| if ((g.kind == .erc20 or g.kind == .permit2) and !g.off()) try checks.append(a, .{ .grant = i, .token = g.token, .spender = g.spender, .permit2 = g.kind == .permit2 });
        if (!r.lend) for (r.req.trades) |t| if (!t.own) {
            for (t.pays) |p| if (p.token.len > 0 and !r.asks(if (t.permit2) .permit2 else .erc20, p.token, t.router)) try checks.append(a, .{ .grant = null, .token = p.token, .spender = t.router, .permit2 = t.permit2 });
        };
        var s = Sim{ .a = a };
        try s.block(0, funds.items);
        const balance = try encode(a, "balanceOf(address)", &.{int(r.owner)});
        for (r.tokens.items) |t| try s.call(r.owner, t.address, 0, balance);
        for (r.tokens.items) |t| if (t.nft and t.nft_owner.len > 0) try s.call(t.nft_owner, t.address, 0, try encode(a, "transferFrom(address,address,uint256)", &.{ int(t.nft_owner), int(r.owner), t.nft_id }));
        for (r.paid.items) |*x| {
            x.at = s.calls;
            if (x.token.len > 0) try s.call(r.owner, x.token, 0, try encode(a, "balanceOf(address)", &.{int(x.to)}));
        }
        try r.prepare(&s);
        const lead = s.calls;
        try r.ask(&s);
        for (r.tokens.items) |t| try s.call(r.owner, t.address, 0, balance);
        const paid = s.calls;
        for (r.paid.items) |x| if (x.token.len > 0) try s.call(r.owner, x.token, 0, try encode(a, "balanceOf(address)", &.{int(x.to)}));
        for (checks.items) |*x| {
            x.at = s.calls;
            try s.call(r.owner, x.token, 0, try encode(a, "allowance(address,address)", &.{ int(r.owner), int(if (x.permit2) ex.permit2 else x.spender) }));
            if (x.permit2) try s.call(r.owner, ex.permit2, 0, try encode(a, "allowance(address,address,address)", &.{ int(r.owner), int(x.token), int(x.spender) }));
        }
        const got = (try s.run(c))[0];
        r.block = got.number;
        r.time = got.time;
        const did = got.calls[lead .. lead + r.req.calls.len];
        for (did) |x| if (!x.ok) return r.step("Now", "You confirm", try r.failure(x), .failed);
        for (r.tokens.items[0..watch], 0..) |t, i| {
            if (t.nft) continue;
            const before = uintOf(got.calls[i]) orelse continue;
            const after = uintOf(got.calls[lead + did.len + i]) orelse continue;
            if (after < before) try r.moved(t.address, before - after, true);
            if (after > before) try r.moved(t.address, after - before, false);
        }
        var next = paid;
        for (r.paid.items) |*x| if (x.token.len > 0) {
            const before = uintOf(got.calls[x.at]) orelse 0;
            x.amount = (uintOf(got.calls[next]) orelse 0) -| before;
            next += 1;
        };
        try r.events(c, did, watch);
        for (checks.items) |x| try r.remains(x, got.calls);
        for (r.paid.items) |x| if (x.amount > 0) try r.now.append(a, r.print("{s} receives {s}", .{ r.name(x.to), r.show(x.token, x.amount) }));
        for (r.req.moves) |m| if (!r.holds(m)) try r.now.append(a, r.print("{s} moves from {s} to {s}", .{ r.cargo(m), r.name(m.from), r.name(m.to) }));
        if (r.now.items.len == 0) try r.now.append(a, "No tokens or ETH move, except the network fee");
        try r.step("Now", if (r.req.calls.len == 1) "You confirm" else r.print("You confirm {d} calls", .{r.req.calls.len}), if (r.changes.items.len == 2 and r.changes.items[0].lost != r.changes.items[1].lost) r.print("{s}. {s}", .{ r.now.items[0], r.now.items[1] }) else r.now.items[0], .done);
    }
    fn moved(r: *Run, address: Str, amount: u256, lost: bool) !void {
        const what = r.show(address, amount);
        try r.changes.append(r.a, .{ .token = address, .amount = amount, .lost = lost, .text = what });
        const verb = if (address.len == 0) (if (lost) "You send" else "You receive") else if (lost) "You lose" else "You gain";
        const line = r.print("{s} {s}", .{ verb, what });
        if (address.len == 0) try r.now.insert(r.a, 0, line) else try r.now.append(r.a, line);
    }
    /// The end date of a trade that is already over.
    fn overdue(r: *Run) u64 {
        for (r.req.trades) |t| if (t.deadline > 0 and t.deadline < r.time) return @intCast(t.deadline);
        return 0;
    }
    /// Why the request failed, in the contract's own words when it gave any.
    fn failure(r: *Run, x: Reply) !Str {
        if (r.overdue() > 0) return r.print("It fails. The request ran out on {s}", .{until(r.a, r.overdue())});
        inline for (.{ "V2TooLittleReceived()", "V3TooLittleReceived()", "V4TooLittleReceived(uint256,uint256)", "V3TooMuchRequested()", "V2TooMuchRequested()", "V4TooMuchRequested(uint256,uint256)", "TooMuchSlippage(address,uint256,uint256)", "ReturnAmountIsNotEnough(uint256,uint256)" }) |e|
            if (x.data.len >= 10 and eq(x.data[2..10], &ex.selector(e))) return "It fails. The price moved past the limit in the request. Go back to the site for a new price";
        var said: Str = "";
        if (x.data.len > 10 and eq(x.data[2..10], &ex.selector("Error(string)"))) said = try abiText(r.a, .{ .ok = true, .data = try std.mem.concat(r.a, u8, &.{ "0x", x.data[10..] }), .logs = &.{} }, 60, ":()/,");
        if (r.lend) for (r.req.trades) |t| for (t.pays) |p| if (p.token.len > 0 and p.most > 0 and r.token(p.token).slot.len == 0)
            return r.print("It failed. Field could not give the practice wallet any {s}. Rehearse with your own address", .{r.symbol(p.token)});
        const why = if (r.lend) "It failed. The practice wallet may lack what this request needs. Rehearse with your own address." else "It would fail for this address right now. A deadline may have passed, or a balance or an earlier approval is missing.";
        return if (said.len > 0) r.print("{s} The contract said: {s}", .{ why, said }) else why;
    }
    /// Compare an allowance after the trade with what the request asked for.
    fn remains(r: *Run, x: Check, calls: []const Reply) !void {
        var left = uintOf(calls[x.at]) orelse return;
        var expires: u64 = 0;
        var exact: u256 = ex.max;
        if (x.permit2) {
            const p = calls[x.at + 1];
            if (!p.ok or p.data.len < 2 + 3 * 64) return;
            exact = uintOf(p) orelse return;
            left = @min(left, exact);
            expires = std.math.cast(u64, std.fmt.parseInt(u256, p.data[66..130], 16) catch return) orelse return;
        }
        if (x.grant) |i| {
            // The trade may use up what the request approves. The token says so, and `used` tests it. Permit2 keeps
            // its own count, which is the only one that may lower a permission without a test.
            const g = &r.grants.items[i];
            if (left == 0) g.spent = true else g.amount = @min(g.amount, exact);
            if (left > 0 and !x.permit2 and left < g.amount and !r.endless(g.*)) try r.stays.append(r.a, r.print("{s} reports that {s} of this approval is left after the trade", .{ r.symbol(x.token), r.show(x.token, left) }));
            return;
        }
        if (left == 0 or (x.permit2 and expires < r.time)) return;
        const g = Grant{ .kind = .erc20, .token = x.token, .spender = x.spender, .amount = left };
        const end = if (x.permit2) r.print(" until {s}", .{until(r.a, expires)}) else "";
        r.before = true;
        try r.stays.append(r.a, if (r.endless(g)) r.print("From before: {s} can still take all your {s}{s}. This request does not change that", .{ r.name(x.spender), r.symbol(x.token), end }) else r.print("From before: {s} can still take up to {s}{s}. This request does not change that", .{ r.name(x.spender), r.show(x.token, left), end }));
    }
    fn events(r: *Run, c: anytype, replies: []const Reply, watch: usize) !void {
        const a = r.a;
        const me = int(r.owner);
        var out: u256 = 0;
        var in: u256 = 0;
        var items: std.ArrayList(Grant) = .empty;
        for (replies) |x| for (x.logs) |log| {
            const topics = rpc.list(get(log, "topics"));
            const from = try sign.address(a, field(log, "address"));
            if (topics.len < 3) continue;
            const kind = text(topics[0]);
            const one = rpc.quantity(u256, text(topics[1])) catch continue;
            const two = rpc.quantity(u256, text(topics[2])) catch continue;
            const data = field(log, "data");
            const amount = uintOf(.{ .ok = true, .data = data, .logs = &.{} }) orelse 0;
            const ether = eq(kind, transfer) and int(from) == int("0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee");
            if (ether) for (r.paid.items) |*p| if (p.token.len == 0 and int(p.to) == two) {
                p.amount +|= amount;
            };
            if (eq(kind, transfer) and (one == me or two == me) and one != two) {
                if (ether) {
                    if (one == me) out +|= amount else in +|= amount;
                    continue;
                }
                const watched = for (r.tokens.items[0..watch]) |t| {
                    if (eq(t.address, from) and !t.nft) break true;
                } else false;
                if (watched) continue;
                try r.learn(c, from);
                const what = if (topics.len == 4) r.print("{s} {s}", .{ r.symbol(from), r.tag(rpc.quantity(u256, text(topics[3])) catch 0) }) else r.show(from, amount);
                try r.changes.append(a, .{ .token = from, .amount = if (topics.len == 4) 1 else amount, .lost = one == me, .text = what, .item = topics.len == 4 });
                // Any contract can emit a transfer event about anybody.
                try r.now.append(a, r.print("You {s} {s}, according to that contract", .{ if (one == me) "lose" else "gain", what }));
            }
            // ERC-1155 logs who acted first, then the two sides. The data holds the item and the amount.
            if (eq(kind, try topic(a, "TransferSingle(address,address,address,uint256,uint256)")) and topics.len == 4 and data.len == 130) {
                const other = rpc.quantity(u256, text(topics[3])) catch continue;
                const count = std.fmt.parseInt(u256, data[66..130], 16) catch continue;
                const number = std.fmt.parseInt(u256, data[2..66], 16) catch continue;
                if (two == other or (two != me and other != me)) continue;
                try r.learn(c, from);
                const what = if (count == 1) r.print("{s} {s}", .{ r.symbol(from), r.tag(number) }) else r.print("{d} of {s} {s}", .{ count, r.symbol(from), r.tag(number) });
                try r.changes.append(a, .{ .token = from, .amount = count, .lost = two == me, .text = what, .item = true });
                try r.now.append(a, r.print("You {s} {s}, according to that contract", .{ if (two == me) "lose" else "gain", what }));
                continue;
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
            // The call that a later one replaced logs its own event. An item is different: each one keeps its approval.
            const replaced = for (r.req.replaced) |h| {
                if (eq(h.token, found.token) and eq(h.spender, found.spender) and (h.kind == found.kind or found.kind == .nft)) break h;
            } else null;
            if (replaced) |h| if (found.kind == .nft) {
                // The first item belongs to the call that is still listed.
                const second = for (items.items) |y| {
                    if (eq(y.token, found.token) and eq(y.spender, found.spender)) break true;
                } else false;
                try (if (second) &r.grants else &items).append(a, found);
                if (second) continue;
            } else if (found.amount == h.amount) continue;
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
                // Many tokens log the approval again whenever somebody uses it. That is not a new permission.
                if (found.kind == .erc20 and try r.old(c, found)) continue;
                try r.grants.append(a, found);
                try r.warnings.append(a, r.print("The request also lets {s} spend your {s}. Field found this by running it.", .{ r.name(found.spender), r.symbol(found.token) }));
            }
        };
        if (out != in) try r.moved("", if (out > in) out - in else in - out, out > in);
    }
    /// Whether this approval was there before the request and the request did not raise it.
    fn old(r: *Run, c: anytype, g: Grant) !bool {
        for (r.earlier.items) |x| if (eq(x.token, g.token) and eq(x.spender, g.spender)) return g.amount <= x.amount;
        // A practice wallet is new, so a token that reports an earlier approval is lying.
        if (r.practice != null) return false;
        var s = Sim{ .a = r.a };
        try s.block(0, &.{});
        try s.call(r.owner, g.token, 0, try encode(r.a, "allowance(address,address)", &.{ int(r.owner), int(g.spender) }));
        const before = uintOf((try s.run(c))[0].calls[0]) orelse return false;
        if (before == 0 or before < g.amount) return false;
        const from_trade = for (r.req.trades) |t| {
            if (!t.permit2 and eq(t.router, g.spender)) break true;
        } else false;
        try r.earlier.append(r.a, .{ .kind = .erc20, .token = g.token, .spender = g.spender, .amount = before });
        // A trade reads this approval again after it ran and reports what is left.
        r.before = true;
        if (!from_trade) try r.stays.append(r.a, r.print("From before: {s} can still take {s}{s}. This request does not change that", .{ r.name(g.spender), if (r.endless(g)) "all your " else "up to ", if (r.endless(g)) r.symbol(g.token) else r.show(g.token, g.amount) }));
        return true;
    }
    fn many(t: Token, n: u256) u256 {
        return n *| std.math.pow(u256, 10, @min(t.decimals orelse 0, 36));
    }
    /// Enough to move what was asked for and still have something left to lose.
    fn plenty(r: *Run, t: Token) u256 {
        var need = many(t, 5000);
        for (r.req.moves) |m| if (m.id == null and eq(m.token, t.address)) {
            need = @max(need, m.amount *| 2);
        };
        for (r.grants.items) |g| if (eq(g.token, t.address) and !r.endless(g)) {
            need = @max(need, g.amount *| 2);
        };
        var asked: u256 = 0;
        for (r.req.trades) |x| for (x.pays) |p| if (eq(p.token, t.address)) {
            asked = @max(asked, p.most);
        };
        // Tokens often pack flags into the highest bits of a balance. Go there only when the trade needs it.
        return @max(@min(@max(need, asked *| 2), std.math.maxInt(u96)), @min(asked, @max(t.supply, std.math.maxInt(u96))));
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
            .permit2 => permitSingle(g.token, g.amount, g.expires, nonce, spender, line),
            .transfer_once => hashWords(&.{ num(sign.hash("PermitTransferFrom(TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline)TokenPermissions(address token,uint256 amount)")), num(hashWords(&.{ num(sign.hash("TokenPermissions(address token,uint256 amount)")), int(g.token), g.amount })), spender, nonce, line }),
            .order, .unread => return error.NoSeparator,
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
            .order, .unread => unreachable,
        }
    }

    /// Some trades carry a Permit2 signature. The practice wallet signs the same permission in its place.
    fn resign(r: *Run) !void {
        if (r.practice == null) return;
        const calls = @constCast(r.req.calls);
        var n: usize = 0;
        for (calls) |*x| {
            const t = (trade.read(r.a, x.to, x.value, x.data) catch continue) orelse continue;
            for (t.permits) |p| {
                if (p.sig_len != 65 and p.sig_len != 64) return error.NoSeparator;
                const domain = r.token(ex.permit2).separator;
                if (domain.len == 0) return error.NoSeparator;
                const body = permitSingle(p.token, p.amount, p.expires, 0, int(p.spender), p.deadline);
                var sig = try r.practice.?.sign65(sign.hash(&("\x19\x01".* ++ word32(int(domain)) ++ body)));
                // The 64 byte form keeps the parity in the highest bit of s.
                if (p.sig_len == 64 and sig[64] == 28) sig[32] |= 0x80;
                const data = try r.a.dupe(u8, x.data);
                @memset(data[2 + 2 * p.nonce_at ..][0..64], '0');
                const hex = std.fmt.bytesToHex(sig, .lower);
                @memcpy(data[2 + 2 * p.sig_at ..][0 .. 2 * p.sig_len], hex[0 .. 2 * p.sig_len]);
                x.data = data;
                n += 1;
            }
        }
        if (n > 0) try r.limits.append(r.a, "The request carries a Permit2 signature. The practice wallet signed the same permission in its place");
    }
    /// An unread request often names the tokens that it moves. Let its destination use them, so that it can run.
    fn guess(r: *Run, c: anytype) !void {
        if (!r.lend) return;
        const a = r.a;
        for (r.req.moves) |m| if (m.why != .send and m.token.len > 0 and r.holds(m) and !r.asks(.erc20, m.token, m.to)) try r.lent.append(a, .{ .kind = .erc20, .token = m.token, .spender = m.to });
        if (r.req.unread > 0) for (r.req.calls) |x| {
            const known_trade = for (r.req.trades) |t| {
                if (eq(t.router, x.to) and t.unread == 0) break true;
            } else false;
            if (known_trade or x.data.len < 74) continue;
            var found: std.ArrayList(Str) = .empty;
            // Nested calldata starts four bytes later, after its own selector.
            for ([_]usize{ 10, 18 }) |start| {
                var at = start;
                while (at + 64 <= x.data.len and found.items.len < 12) : (at += 64) {
                    if (!std.mem.allEqual(u8, x.data[at..][0..24], '0')) continue;
                    const v = std.fmt.parseInt(u256, x.data[at..][0..64], 16) catch continue;
                    if (v >> 96 == 0 or v == int(r.owner)) continue;
                    const address = try ex.addr(a, v);
                    for (found.items) |f| {
                        if (eq(f, address)) break;
                    } else try found.append(a, address);
                }
            }
            if (found.items.len == 0) continue;
            var s = Sim{ .a = a };
            try s.block(0, &.{});
            for (found.items) |f| {
                try s.call(r.owner, f, 0, try encode(a, "decimals()", &.{}));
                try s.call(r.owner, f, 0, try encode(a, "balanceOf(address)", &.{int(r.owner)}));
            }
            const got = (try s.run(c))[0].calls;
            for (found.items, 0..) |f, i| {
                if (r.lent.items.len >= 4 or r.tokens.items.len >= 10) break;
                if ((uintOf(got[2 * i]) orelse 99) > 36 or uintOf(got[2 * i + 1]) == null) continue;
                try r.learn(c, f);
                if (r.token(f).slot.len > 0) try r.lent.append(a, .{ .kind = .erc20, .token = f, .spender = x.to });
            }
        };
        if (r.lent.items.len > 0) try r.limits.append(a, "The practice wallet let this contract use the tokens that the request names. A real wallet needs an earlier approval for that");
    }
    /// Some routers bury the minimum in data for one of many adapters. Find a number near the result, then test it.
    /// A minimum equal to the result changes nothing. One unit more must make the trade fail.
    fn prove(r: *Run, c: anytype) !void {
        const a = r.a;
        const t = for (r.req.trades) |t| {
            if (t.gains.len == 1 and r.mine(t.gains[0].to)) break t;
        } else return;
        var only: ?Change = null;
        for (r.changes.items) |x| if (!x.lost) {
            if (only != null) return;
            only = x;
        };
        const gain = only orelse return;
        const n = for (r.req.calls, 0..) |x, i| {
            if (eq(x.to, t.router)) break i;
        } else return;
        const data = r.req.calls[n].data;
        if (t.gains[0].least) |least| {
            // A result that is sent on does not show what the router paid.
            if (least == 0 or r.sent(gain.token) > 0) return;
            // The request says where the minimum is. Check that it holds for what arrives, not for what was sent.
            const same = try fmt(a, "{x:0>64}", .{least});
            var from: usize = 10;
            var tried: usize = 0;
            while (tried < 4) : (tried += 1) {
                const spot = std.mem.indexOfPos(u8, data, from, same) orelse break;
                if (try r.trial(c, n, spot, gain.amount +| 1, gain.token) == null) return;
                from = spot + 64;
            }
            // A minimum split over several routes is not one number in the request, so there is nothing to test.
            if (tried == 0) return;
            // A token's cut explains a small gap. A router that accepts twice the result enforces nothing.
            r.lax = gain.token.len == 0 or try r.trial(c, n, from - 64, gain.amount *| 2 +| 1, gain.token) != null;
            r.taxed = !r.lax;
            return;
        }
        const Spot = struct { at: usize, value: u256 };
        var spots: std.ArrayList(Spot) = .empty;
        var at: usize = 10;
        while (at + 64 <= data.len) : (at += 2) {
            if (!std.mem.allEqual(u8, data[at..][0..16], '0')) continue;
            const v = std.fmt.parseInt(u256, data[at..][0..64], 16) catch continue;
            if (v <= gain.amount and v > gain.amount / 20 and spots.items.len < 32) try spots.append(a, .{ .at = at, .value = v });
        }
        std.mem.sort(Spot, spots.items, {}, struct {
            fn more(_: void, x: Spot, y: Spot) bool {
                return x.value > y.value;
            }
        }.more);
        for (spots.items[0..@min(spots.items.len, 8)]) |x| {
            if (try r.trial(c, n, x.at, gain.amount, gain.token) != gain.amount) continue;
            // A fee taken after the check moves the limit a little. Then report a lower number that still holds.
            const sharp = try r.trial(c, n, x.at, gain.amount +| 1, gain.token) == null;
            if (!sharp and try r.trial(c, n, x.at, gain.amount +| gain.amount / 20 +| 1, gain.token) != null) continue;
            r.proven = .{ .token = gain.token, .least = if (sharp) x.value else x.value - x.value / 20 };
            return r.limits.append(a, "The app does not publish where this minimum is. Field found it by raising it until the trade failed");
        }
    }
    /// Run the request with one number changed. Returns what the wallet gained, or null when it failed.
    fn trial(r: *Run, c: anytype, n: usize, at: usize, value: u256, address: Str) !?u256 {
        const a = r.a;
        const calls = r.req.calls;
        defer r.req.calls = calls;
        const next = try a.dupe(ex.Call, calls);
        next[n].data = try fmt(a, "{s}{x:0>64}{s}", .{ calls[n].data[0..at], value, calls[n].data[at + 64 ..] });
        r.req.calls = next;
        var funds: std.ArrayList(Fund) = .empty;
        try r.stock(&funds);
        // Multicall3 reads an ETH balance from inside the simulation.
        const reader = if (address.len == 0) "0xca11bde05977b3631167028862be2a173976ca11" else address;
        const read_it = if (address.len == 0) try encode(a, "getEthBalance(address)", &.{int(r.owner)}) else try encode(a, "balanceOf(address)", &.{int(r.owner)});
        var s = Sim{ .a = a };
        try s.block(0, funds.items);
        try r.prepare(&s);
        try s.call(r.owner, reader, 0, read_it);
        const first = s.calls;
        try r.ask(&s);
        const last = s.calls;
        try s.call(r.owner, reader, 0, read_it);
        const got = (try s.run(c))[0].calls;
        for (got[first..last]) |x| if (!x.ok) return null;
        const before = uintOf(got[first - 1]) orelse return error.BadSimulation;
        const after = uintOf(got[last]) orelse return error.BadSimulation;
        return after -| before;
    }
    /// A trade can use up the approval that comes with it. Try to take one more unit.
    fn used(r: *Run, c: anytype, g: *Grant) !void {
        const a = r.a;
        const t = r.token(g.token).*;
        const what = r.print("{s} tries to take more {s}", .{ r.name(g.spender), r.symbol(g.token) });
        if (t.slot.len == 0) {
            g.spent = false;
            return r.step("30 days later", what, "Not tested. Field could not give this wallet any of the token", .skipped);
        }
        var funds: std.ArrayList(Fund) = .empty;
        try r.stock(&funds);
        const balance = try encode(a, "balanceOf(address)", &.{int(r.owner)});
        var s = Sim{ .a = a };
        try s.block(0, funds.items);
        try r.prepare(&s);
        const from = s.calls;
        try r.ask(&s);
        const end = s.calls;
        try s.block(if (g.expires > r.time) @min(g.expires, r.time + 30 * day) else r.time + 30 * day, &.{.{ .address = g.token, .slot = t.slot, .value = many(t, 1000) }});
        try s.call(r.owner, g.token, 0, balance);
        try r.take(&s, g.*, 1);
        try s.call(r.owner, g.token, 0, balance);
        const got = try s.run(c);
        for (got[0].calls[from..end]) |x| if (!x.ok) {
            g.spent = false;
            return r.step("30 days later", what, "Not tested. The request failed", .skipped);
        };
        const before = uintOf(got[1].calls[0]) orelse return error.BadSimulation;
        const after = uintOf(got[1].calls[2]) orelse return error.BadSimulation;
        if (after < before) {
            g.spent = false;
            return r.step("30 days later", what, "It worked. The token reported that nothing was left", .taken);
        }
        try r.step("30 days later", what, "Refused. The trade used up the approval", .refused);
    }

    /// Come back later as the spender. Every result is a balance difference.
    fn later(r: *Run, c: anytype, g: Grant) !void {
        const a = r.a;
        if (g.kind == .delegate) return r.step("Later", "The delegated code runs as your account", "Field explains delegation but cannot rehearse it", .skipped);
        const t = r.token(g.token).*;
        const who = r.name(g.spender);
        if (g.kind == .collection or g.kind == .nft) return r.collection(c, g, t);
        if (r.req.typed != null and r.req.typed.? == .unread) return r.step("Later", r.print("{s} submits your signature", .{who}), "Field can read this signature but cannot rehearse it", .skipped);
        const held = !r.lend;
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
        const can = t.slot.len > 0;
        // A trade spends part of the balance first, so give the wallet something to lose again.
        const refill = r.req.trades.len > 0 and can;
        const base = if (refill and held) more else start;
        const usual = @min(base, g.amount);
        // Holding less than the limit leaves part of it for later deposits.
        const unused = if (r.endless(g)) ex.max else g.amount - usual;
        const next = if (unused == 0) more else @min(more, unused);
        const balance = try encode(a, "balanceOf(address)", &.{int(r.owner)});
        const give = Fund{ .address = g.token, .slot = t.slot, .value = start };
        const again = Fund{ .address = g.token, .slot = t.slot, .value = more };
        var s = Sim{ .a = a };
        const eth = Fund{ .address = r.owner, .balance = 1000 * std.math.pow(u256, 10, 18) };
        var funds: std.ArrayList(Fund) = .empty;
        if (refill) try r.stock(&funds) else if (!held) try funds.appendSlice(a, &.{ eth, give });
        try s.block(0, funds.items);
        if (refill) try r.prepare(&s);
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
        try s.block(first, if (refill) &.{.{ .address = g.token, .slot = t.slot, .value = base }} else &.{});
        if (refill) try s.call(r.owner, g.token, 0, balance);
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
        const n1 = got[1].calls;
        const left = uintOf(if (refill) n1[0] else got[0].calls[acted]) orelse return error.BadSimulation;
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
        if (g.spent) return r.stays.append(a, r.print("The trade uses up the {s} approval that comes with it. {s} can take nothing more with it", .{ what, who }));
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
    /// Some collections number items with 256-bit hashes.
    fn tag(r: *Run, id: u256) Str {
        const s = r.print("{d}", .{id});
        return if (s.len <= 12) r.print("#{s}", .{s}) else r.print("#{s}…{s}", .{ s[0..5], s[s.len - 4 ..] });
    }
    fn thing(r: *Run, i: order.Item, amount: u256) Str {
        const label = if (i.token.len == 0) "" else r.symbol(i.token);
        return switch (i.kind) {
            .eth, .token => r.show(i.token, amount),
            .item, .items => r.piece(i.token, i.id, amount),
            .any_item, .any_items => if (i.id != 0) r.print("{d} {s} from a list that Field cannot read", .{ amount, label }) else r.print("any {d} {s}", .{ amount, label }),
        };
    }
    fn piece(r: *Run, token_: Str, id: u256, amount: u256) Str {
        return if (amount == 1) r.print("{s} {s}", .{ r.symbol(token_), r.tag(id) }) else r.print("{d} of {s} {s}", .{ amount, r.symbol(token_), r.tag(id) });
    }
    fn join(r: *Run, all: Str, next: Str) Str {
        return if (all.len == 0) next else r.print("{s} and {s}", .{ all, next });
    }
    /// The money and the items that reach the signer, or everybody else.
    fn sums(r: *Run, o: order.Order, own: bool) ![]const Side_ {
        var out: std.ArrayList(Side_) = .empty;
        for (o.gets) |i| if (eq(i.to, o.signer) == own) {
            const merged = for (out.items) |*x| {
                if (!i.unique() and !x.item.unique() and eq(x.item.token, i.token) and (own or eq(x.item.to, i.to))) break x;
            } else null;
            if (merged) |x| {
                x.item.least +|= i.least;
                x.item.most +|= i.most;
            } else try out.append(r.a, .{ .item = i });
        };
        return out.items;
    }
    const Side_ = struct { item: order.Item };
    const Read = struct { bad: bool = false, blind: bool = false, headline: Str };
    /// A signed order waits for anybody. The marketplace enforces the terms, so the terms decide what it is.
    fn offer(r: *Run, given: order.Order, solo: bool, ran: bool, market: Quote) !Read {
        const a = r.a;
        var o = given;
        if (o.signer.len == 0) {
            o.signer = if (ran and r.practice == null and r.req.calls.len > 0) r.owner else if (r.req.from.len > 0) r.req.from else if (ran and r.practice == null) r.owner else "";
            // The message names one address and nobody says whose it is.
            if (o.signer.len == 0 and o.gets[0].to.len > 0) {
                r.assumed = o.gets[0].to;
                o.signer = r.assumed;
            }
            if (o.gets[0].to.len == 0) {
                const own_ = try a.dupe(order.Item, o.gets);
                own_[0].to = o.signer;
                o.gets = own_;
            }
        }
        if (r.time > 0 and o.end <= r.time) return .{ .blind = true, .headline = r.print("This order ended on {s}. Nobody can accept it", .{until(a, o.end)}) };
        const wrong = ran and r.practice == null and !eq(o.signer, r.owner);
        if (wrong) try r.warnings.append(a, r.print("{s} must sign this, not the address that you gave.", .{o.signer}));
        var gives: Str = "";
        var goods = false;
        var open = false;
        var blind = false;
        for (o.gives) |i| {
            goods = goods or i.unique();
            open = open or ((i.kind == .any_item or i.kind == .any_items) and i.id == 0);
            blind = blind or ((i.kind == .any_item or i.kind == .any_items) and i.id != 0);
            gives = r.join(gives, r.thing(i, i.most));
        }
        const own = try r.sums(o, true);
        const others = try r.sums(o, false);
        var gets: Str = "";
        var falls = false;
        for (own) |x| if (x.item.least > 0) {
            falls = falls or x.item.least != x.item.most;
            gets = r.join(gets, r.thing(x.item, x.item.least));
        };
        const end = if (far(o.end)) "" else r.print(" until {s}", .{until(r.a, o.end)});
        var bad = false;
        var buyer: Str = "";
        var fees: std.ArrayList(Str) = .empty;
        for (others) |x| {
            // An item that goes back out to a named address reserves the order for that address.
            const same_item = for (o.gives) |g| {
                if (g.unique() and x.item.unique() and eq(g.token, x.item.token) and g.id == x.item.id) break true;
            } else false;
            if (same_item) {
                buyer = x.item.to;
                continue;
            }
            const kept = for (own) |m| {
                if (eq(m.item.token, x.item.token)) break m.item.least;
            } else 0;
            const price = kept +| x.item.most;
            if (price == 0) continue;
            // What a buyer pays on top of an offer for an item does not cost the signer anything.
            if (!goods and !o.swap) continue;
            try fees.append(a, r.print("{s} receives {s}{s}, {s} of the {s}", .{ r.name(x.item.to), r.thing(x.item, x.item.most), if (o.swap and own.len > 0) " on top of that" else "", r.share(x.item.most, price), if (o.swap) "result" else "price" }));
            if (x.item.most > price / 4 and !(o.swap and own.len == 0)) {
                bad = true;
                try r.warnings.append(a, r.print("{s} of the {s} goes to {s}, not to you.", .{ r.share(x.item.most, price), if (o.swap) "result" else "price", x.item.to }));
            }
        }
        const who = if (o.swap) r.name(o.filler) else if (buyer.len > 0) r.name(buyer) else if (o.zone.len > 0) r.print("Anyone that {s} approves", .{r.name(o.zone)}) else "Anyone";
        try r.stays.append(a, r.print("{s} can {s} this{s}. You are not asked again", .{ who, if (o.swap) "fill" else "accept", end }));
        if (o.parts) try r.stays.append(a, "It can be filled in parts, each at this price or better");
        if (gets.len > 0 and solo) try r.stays.append(a, r.print("You then receive {s}{s}", .{ if (falls or (o.swap and !o.exact)) "at least " else "", gets }));
        try r.stays.appendSlice(a, fees.items);
        if (far(o.end)) try r.stays.append(a, "It has no end date");
        // Without a run there is no clock, so the start is always worth stating.
        if (o.start > r.time) try r.stays.append(a, r.print("It starts on {s}", .{until(r.a, o.start)}));
        if (falls) try r.warnings.append(a, "The amount you receive changes over time. Field shows the lowest one.");
        for (own) |x| for (r.tokens.items) |t| if (eq(t.address, x.item.token) and t.poses.len > 0) {
            bad = true;
        };
        if (o.swap and own.len == 0) {
            try r.warnings.append(a, r.print("At least {s} goes to {s}, not to you.", .{ r.thing(o.gets[0], o.gets[0].least), o.gets[0].to }));
            return .{ .bad = true, .headline = r.print("Swaps {s}, but somebody else gets the result", .{gives}) };
        }
        if (gets.len == 0) {
            try r.warnings.append(a, r.print("You receive nothing for {s}. Do not sign this unless it is a gift.", .{gives}));
            return .{ .bad = true, .headline = r.print("Gives away {s} for nothing", .{gives}) };
        }
        if (open) {
            try r.warnings.append(a, "The buyer picks the item. They will pick your most valuable one.");
            bad = true;
        }
        if (blind) try r.warnings.append(a, "The buyer picks the item from a list that Field cannot read. They will pick your most valuable one on it.");
        var poor = false;
        if (!goods and own.len == 1 and !own[0].item.unique()) if (market.pays > 0) {
            // A small amount barely moves a pool. When the whole order would, the pool is too small to price it.
            const thin = market.rate > 0 and market.pays < market.rate - market.rate / 5;
            const now = if (thin) market.rate else market.pays;
            const least = own[0].item.least;
            const better = least >= now;
            poor = least < now - now / 5;
            bad = bad or poor;
            try r.now.append(a, r.print("{s} about {s}{s}. This order {s}", .{ if (thin) "Uniswap holds too little for this order. At its rate for a small amount, the same tokens give" else "Uniswap pays", r.show(own[0].item.token, now), if (thin) "" else " for the same tokens right now", if (least == now) "asks for the same" else if (better) "asks for more" else r.print("accepts {s} less", .{r.share(now - least, now)}) }));
            if (r.limits.items.len == 0) try r.limits.append(a, "The price comes from Uniswap v2 and v3. Other markets can pay more");
            if (poor) try r.warnings.append(a, r.print("{s} is far below what Uniswap pays now. Whoever fills the order can keep the difference.", .{gets}));
        } else if (ran) try r.limits.append(a, "Field has no price to compare this order with. Compare the amounts yourself");
        // 0.00001 ETH was under two cents in December 2026. An honest gift says zero, so a price like this hides one.
        const dust = goods and own.len == 1 and (own[0].item.token.len == 0 or eq(own[0].item.token, sign.weth)) and own[0].item.least < 10_000_000_000_000;
        if (dust) {
            bad = true;
            try r.warnings.append(a, r.print("{s} is almost nothing. Do not sign this unless it is a gift.", .{gets}));
        }
        const verb = if (o.swap) "Swaps" else if (goods) "Sells" else "Offers";
        const line = if (o.exact) r.print("Buys {s} for at most {s}{s}", .{ gets, gives, if (solo) end else "" }) else r.print("{s} {s} for {s}{s}{s}", .{ verb, gives, if (dust) "" else if (falls or o.swap) "at least " else "", if (dust) "almost nothing" else gets, if (solo) end else "" });
        if (r.assumed.len > 0 and !poor) {
            try r.warnings.append(a, r.print("The result goes to {s}. Field took this to be your address. If it is not, do not confirm.", .{r.assumed}));
            return .{ .bad = true, .headline = r.print("{s}. Check that {s} is your address", .{ line, r.name(r.assumed) }) };
        }
        return .{ .bad = bad, .blind = blind or wrong, .headline = if (poor) r.print("{s}, far below the price now", .{line}) else line };
    }
    fn places(r: *Run, c: anytype) !bool {
        var s = Sim{ .a = r.a };
        try s.block(0, if (r.lend) &.{.{ .address = r.owner, .balance = std.math.maxInt(u128) }} else &.{});
        try r.ask(&s);
        const got = (try s.run(c))[0];
        r.block = got.number;
        r.time = got.time;
        return got.calls[0].ok;
    }
    /// What Uniswap pays for the tokens of each order at this moment. The best of the direct pools and one step
    /// through WETH. A pool that does not exist refuses, and a refusal is no price.
    fn quote(r: *Run, c: anytype) ![]const Quote {
        const a = r.a;
        const tiers = [_]u256{ 100, 500, 3000, 10000 };
        const out = try a.alloc(Quote, @min(r.req.orders.len, 8));
        const from = try a.alloc(usize, out.len + 1);
        var s = Sim{ .a = a };
        try s.block(0, &.{});
        for (out, from[0..out.len], r.req.orders[0..out.len]) |*q, *at, o| {
            q.* = .{};
            at.* = s.calls;
            if (o.gives.len != 1 or o.gives[0].unique() or o.gets.len == 0 or o.gets[0].unique()) continue;
            const weth = int(sign.weth);
            const sells = if (o.gives[0].token.len == 0) weth else int(o.gives[0].token);
            const buys = if (o.gets[0].token.len == 0) weth else int(o.gets[0].token);
            const whole = o.gives[0].most;
            if (sells == buys) {
                q.* = .{ .pays = whole };
                continue;
            }
            // Ask for the whole order and for a thousandth of it.
            for ([_]u256{ whole, whole / small }) |amount| {
                const quoter = "0x61ffe014ba17989e743c5f6cb21bf9697530b21e";
                for (tiers) |fee| try s.call(r.owner, quoter, 0, try encode(a, "quoteExactInputSingle((address,address,uint256,uint24,uint160))", &.{ sells, buys, amount, fee, 0 }));
                const router = "0x7a250d5630b4cf539739df2c5dacb4c659f2488d";
                try s.call(r.owner, router, 0, try encode(a, "getAmountsOut(uint256,address[])", &.{ amount, 64, 2, sells, buys }));
                if (sells == weth or buys == weth) continue;
                try s.call(r.owner, router, 0, try encode(a, "getAmountsOut(uint256,address[])", &.{ amount, 64, 3, sells, weth, buys }));
                for (tiers) |one| for (tiers) |two| {
                    // token, fee, WETH, fee, token: 66 packed bytes.
                    const path = r.print("{x:0>40}{x:0>6}{x:0>40}{x:0>6}{x:0>40}", .{ sells, one, weth, two, buys });
                    try s.call(r.owner, quoter, 0, r.print("0x{s}{x:0>64}{x:0>64}{x:0>64}{s:0<192}", .{ &ex.selector("quoteExactInput(bytes,uint256)"), @as(u256, 64), amount, @as(u256, 66), path }));
                };
            }
        }
        from[out.len] = s.calls;
        if (s.calls == 0) return out;
        const got = (try s.run(c))[0];
        for (out, from[0..out.len], from[1..]) |*q, first, end| {
            const half = (end - first) / 2;
            for (got.calls[first..][0..half], got.calls[first + half ..][0..half], 0..) |x, y, n| {
                const paid = arrives(x, n) orelse continue;
                // The rate comes from the pool that pays the most for the whole order. A forgotten pool can have any rate.
                if (paid > q.pays) q.* = .{ .pays = paid, .rate = (arrives(y, n) orelse 0) *| small };
            }
        }
        return out;
    }
    const small = 1000;
    /// The router lists every amount along the path, and the last one arrives. The quoter puts it first.
    fn arrives(x: Reply, n: usize) ?u256 {
        if (n != 4 and n != 5) return uintOf(x);
        if (!x.ok or x.data.len < 2 + 64 * 4) return null;
        return std.fmt.parseInt(u256, x.data[x.data.len - 64 ..], 16) catch null;
    }
    fn offers(r: *Run, ran: bool) !Report {
        const a = r.a;
        const all = r.req.orders;
        var worst: ?Read = null;
        const out = try a.alloc(Offer, all.len);
        r.now.clearRetainingCapacity();
        const placed = r.req.calls.len > 0;
        try r.now.append(a, if (placed) r.print("You send {s} to {s}", .{ r.show("", r.req.calls[0].value), r.name(r.req.checker) }) else "Nothing happens on Ethereum yet. The signature leaves your wallet");
        var blind = false;
        for (all, out, 1..) |o, *x, n| {
            const from = r.stays.items.len;
            const then = r.now.items.len;
            const warned = r.warnings.items.len;
            const one = try r.offer(o, all.len == 1, ran, if (n <= r.quotes.len) r.quotes[n - 1] else .{});
            blind = blind or one.blind;
            if (worst == null or (one.bad and !worst.?.bad) or (one.blind and !worst.?.bad and !worst.?.blind)) worst = one;
            // One signature agrees to every order, so every order gets its own line.
            if (all.len > 1) {
                for ([_][]Str{ r.stays.items[from..], r.now.items[then..], r.warnings.items[warned..] }) |lines| for (lines) |*line| {
                    line.* = r.print("Order {d}: {s}", .{ n, line.* });
                };
                try r.stays.insert(a, from, r.print("Order {d}: {s}", .{ n, one.headline }));
            }
            x.* = .{ .gives = try r.things(o.gives), .gets = try r.things(o.gets), .start = std.math.cast(u64, o.start) orelse std.math.maxInt(u64), .end = std.math.cast(u64, o.end) orelse std.math.maxInt(u64), .mover = o.mover };
        }
        const first = worst.?;
        if (placed) try r.ends.append(a, "After the end date, the contract returns unfilled ETH to you");
        try r.ends.append(a, if (eq(all[0].filler, order.cow) and !placed) "Cancelling on the site is free but can come too late. Cancelling on Ethereum is certain and costs a network fee" else "To end it sooner, cancel the order on Ethereum. That costs a network fee");
        if (all[0].gives.len > 0 and all[0].gives[0].unique()) try r.ends.append(a, "Moving the item away only pauses the order. It works again if the item comes back");
        try r.party("App", r.req.checker);
        for (all) |o| {
            try r.party("Moves", o.mover);
            if (o.zone.len > 0) try r.party("Approves", o.zone);
            for (o.gives) |i| if (i.token.len > 0) try r.party("Token", i.token);
            for (o.gets) |i| if (i.token.len > 0) try r.party("Token", i.token);
            for (o.gets) |i| if (i.to.len > 0 and !eq(i.to, if (o.signer.len > 0) o.signer else r.req.from)) try r.party("Pays", i.to);
        }
        try r.limits.append(a, "The contract enforces these terms exactly. Field read them and did not fill the order in a run");
        for (all) |o| if (o.gives.len > 0 and o.gives[0].unique()) {
            try r.limits.append(a, "Field does not know what an item is worth. Compare the price with recent sales");
            break;
        };
        return .{
            .headline = if (all.len == 1) first.headline else r.print("{s}, and signs {d} more order{s}", .{ first.headline, all.len - 1, if (all.len == 2) "" else "s" }),
            .risk = if (first.bad) .bad_trade else if (blind) .unclear else .limited,
            .warnings = r.warnings.items,
            .now = r.now.items,
            .stays = r.stays.items,
            .ends = r.ends.items,
            .limits = r.limits.items,
            .parties = r.parties.items,
            .orders = out,
            .block = r.block,
            .source = if (ran) r.print("Names and decimals come from Ethereum block {d}. Nothing was signed or sent.", .{r.block}) else "Read offline. Nothing was simulated, signed or sent.",
        };
    }
    fn things(r: *Run, list: []const order.Item) ![]const Thing {
        const out = try r.a.alloc(Thing, list.len);
        for (list, out) |i, *x| x.* = .{ .kind = i.kind, .token = i.token, .id = r.print("{d}", .{i.id}), .least = r.print("{d}", .{i.least}), .most = r.print("{d}", .{i.most}), .to = i.to };
        return out;
    }
    fn party(r: *Run, role: Str, address: Str) !void {
        for (r.parties.items) |p| if (eq(p.address, address)) return;
        const is_token = for (r.tokens.items) |t| {
            if (eq(t.address, address)) break true;
        } else false;
        try r.parties.append(r.a, .{ .role = role, .name = if (ex.known(address)) |n| n.name else if (is_token and r.symbol(address).len > 0) r.symbol(address) else "Not known to Field", .address = address });
    }
    /// What a trade does in one phrase. A run gives real amounts. Without one, the router's own limits have to do.
    fn exchange(r: *Run, both: bool) Str {
        const own = for (r.req.trades) |t| {
            if (!t.own) break false;
        } else true;
        const goods = r.req.trades.len > 0 and r.req.trades[0].goods;
        const verb = if (own) "Turns" else "Swaps";
        if (r.changes.items.len > 0) {
            const out = r.total(true);
            const in = r.total(false);
            if (out.len == 0) return r.print("Brings you {s}", .{in});
            if (own) return r.print("Turns {s} into {s}", .{ out, in });
            // A price is exact. Nothing about it moves between this run and the real one.
            if (goods) return if (in.len == 0) r.print("Pays {s}", .{out}) else r.print("Gives {s} for {s}", .{ out, in });
            return if (!both or in.len == 0) r.print("{s} {s}", .{ verb, out }) else r.print("{s} {s} for about {s}", .{ verb, out, in });
        }
        var out: Str = "";
        if (goods) {
            const t = r.req.trades[0];
            var in: Str = "";
            for (t.pays) |p| out = r.join(out, if (p.id) |id| r.piece(p.token, id, p.most) else r.show(p.token, p.most));
            for (t.gains) |g| in = r.join(in, if (g.id) |id| r.piece(g.token.?, id, g.least.?) else if (t.asks) r.print("{d} {s} item{s}", .{ g.least.?, r.symbol(g.token.?), if (g.least.? == 1) "" else "s" }) else r.show(g.token.?, g.least.?));
            if (t.asks and out.len == 0) return r.print("Asks for {s}", .{in});
            if (r.req.trades.len > 1) {
                // A cart: what it can cost in total, and how many orders it holds.
                var due: std.ArrayList(trade.Pay) = .empty;
                for (r.req.trades) |x| for (x.pays) |p| {
                    for (due.items) |*y| {
                        if (p.id == null and y.id == null and eq(y.token, p.token)) {
                            y.most +|= p.most;
                            break;
                        }
                    } else due.append(r.a, p) catch {};
                };
                var cost: Str = "";
                for (due.items) |p| cost = r.join(cost, if (p.id) |id| r.piece(p.token, id, p.most) else r.show(p.token, p.most));
                var gain: u256 = 0;
                for (r.req.trades) |x| for (x.gains) |g| {
                    if (g.id == null and eq(g.token.?, t.gains[0].token.?)) gain +|= g.least.?;
                };
                if (t.gains.len > 0 and t.gains[0].id == null) return r.print("Sells up to {d} items for at most {s}", .{ r.req.trades.len, r.show(t.gains[0].token.?, gain) });
                return r.print("Buys up to {d} items for at most {s}", .{ r.req.trades.len, if (cost.len == 0) "nothing" else cost });
            }
            return r.print("Gives {s} for {s}", .{ if (out.len == 0) "nothing" else out, if (in.len == 0) "nothing" else in });
        }
        for (r.req.trades) |t| {
            const pay = if (t.pays.len > 0) r.spends(t.pays[0]) else "tokens";
            out = if (out.len > 0) r.print("{s}, then {s}", .{ out, pay }) else r.print("{s} {s}", .{ verb, pay });
        }
        return if (own) r.print("{s} into ETH", .{out}) else out;
    }
    fn spends(r: *Run, p: trade.Pay) Str {
        if (p.id) |id| return r.piece(p.token, id, p.most);
        return if (p.most >= std.math.maxInt(u96)) r.print("any amount of {s}", .{r.symbol(p.token)}) else r.print("up to {s}", .{r.show(p.token, p.most)});
    }
    fn total(r: *Run, lost: bool) Str {
        var out: Str = "";
        for (r.changes.items, 0..) |x, n| if (x.lost == lost) {
            // A cart can hold dozens of items. A headline counts them, and the lines below it name each one.
            var same: usize = 0;
            var first = n;
            if (x.item) for (r.changes.items, 0..) |y, k| if (y.item and y.lost == lost and eq(y.token, x.token)) {
                same += 1;
                first = @min(first, k);
            };
            if (same > 3 and first != n) continue;
            const one = if (same > 3) r.print("{d} {s} items", .{ same, r.symbol(x.token) }) else headlineAmount(r.a, x.text);
            out = if (out.len == 0) one else r.print("{s} and {s}", .{ out, one });
        };
        return out;
    }
    /// A router can also just pay people. Nothing is swapped when the same token leaves and arrives.
    fn payout(r: *Run) bool {
        if (r.changes.items.len != 1 or !r.changes.items[0].lost or r.paid.items.len == 0) return false;
        for (r.paid.items) |x| if (x.amount == 0 or !eq(x.token, r.changes.items[0].token)) return false;
        return true;
    }
    fn gained(r: *Run, address: Str) u256 {
        var sum: u256 = 0;
        for (r.changes.items) |x| if (!x.lost and eq(x.token, address)) {
            sum +|= x.amount;
        };
        return sum;
    }
    const Verdict = enum { fair, posing, unread, loose, elsewhere, unproven, nothing };
    /// Compare what a trade did with what its router enforces. The price can move. The limits cannot.
    fn judge(r: *Run, ran: bool) !Verdict {
        const a = r.a;
        var elsewhere = false;
        for (r.paid.items) |x| {
            // A small share of the same token is a fee. Anything larger is somebody else's trade.
            const fee = x.amount <= (r.gained(x.token) +| x.amount) / 20;
            if (x.amount == 0) continue;
            if (!fee) elsewhere = true;
            if (!fee) try r.warnings.append(a, r.print("{s} goes to {s}, not to you.", .{ r.show(x.token, x.amount), x.to }));
        }
        var bound = false;
        var loose = false;
        var hidden = false;
        // Without a run, the shares in the request are all there is.
        if (!ran) for (r.req.trades) |t| for (t.fees) |f| if (!r.mine(f.to) and f.millionths > 0) {
            const part = r.share(f.millionths, 1_000_000);
            if (f.millionths > 50_000) elsewhere = true;
            if (f.millionths > 50_000) try r.warnings.append(a, r.print("{s} of the result goes to {s}, not to you.", .{ part, f.to })) else try r.now.append(a, r.print("{s} keeps {s} of the result as a fee", .{ r.name(f.to), part }));
        };
        for (r.req.moves) |m| if (m.id != null and r.holds(m) and !r.mine(m.to)) {
            elsewhere = true;
            try r.warnings.append(a, r.print("{s} goes to {s}, not to you.", .{ r.cargo(m), m.to }));
        };
        if (!ran) for (r.req.moves) |m| if (r.leaves(m)) {
            elsewhere = true;
            try r.warnings.append(a, r.print("{s} goes to {s}, not to you.", .{ r.show(m.token, m.amount), m.to }));
        };
        var seen: std.ArrayList(Str) = .empty;
        for (r.req.trades) |t| for (t.gains) |g| {
            // A request without a sender can name the reader's own address.
            if (!ran and r.req.from.len == 0 and g.to.len > 0 and r.assumed.len == 0) r.assumed = g.to;
            if (!r.mine(g.to) and !eq(g.to, r.assumed)) {
                // A run measures what a named token pays. A pool that hides its token is not measured.
                if (!ran or g.token == null) elsewhere = true;
                if (!ran or g.token == null) try r.warnings.append(a, r.print("The result goes to {s}. Check that this is your address.", .{g.to}));
                if (!ran) if (g.least) |n| if (g.token) |x| try r.now.append(a, r.print("{s} gets at least {s}, or it fails", .{ r.name(g.to), r.show(x, n) }));
                continue;
            }
            r.keeps = true;
            const one = r.floor(g) orelse {
                hidden = true;
                continue;
            };
            const address = r.goal(g) orelse {
                hidden = true;
                continue;
            };
            if (!ran) {
                if (one == 0) loose = true else bound = true;
                if (t.asks) {
                    try r.now.append(a, unchecked);
                    continue;
                }
                if (t.maybe and g.id == null) {
                    var given: Str = "";
                    for (t.pays) |p| given = r.join(given, if (p.id) |id| r.piece(p.token, id, p.most) else r.show(p.token, p.most));
                    try r.now.append(a, r.print("You get {s} for {s}, or keep it", .{ r.show(address, one), given }));
                    continue;
                }
                if (g.id) |id| {
                    try r.now.append(a, r.print("You get {s}, or {s}", .{ r.piece(address, id, one), if (t.maybe) "you do not pay for it" else "it fails" }));
                    continue;
                }
                try r.now.append(a, if (one == 0) r.print("No minimum. The trade can go through even if you get no {s}", .{if (address.len == 0) "ETH" else r.symbol(address)}) else r.print("You get at least {s}, or it fails", .{r.show(address, one)}));
                continue;
            }
            // Several trades can bring the same asset. The run shows one sum, so compare it with the sum of their limits.
            const again = for (seen.items) |x| {
                if (eq(x, address)) break true;
            } else false;
            if (again) continue;
            try seen.append(a, address);
            var least: u256 = 0;
            for (r.req.trades) |o| for (o.gains) |h| if (r.mine(h.to)) if (r.goal(h)) |x| if (eq(x, address)) {
                least +|= r.floor(h) orelse 0;
            };
            const got = r.gained(address) +| r.sent(address);
            if (got == 0) {
                // An asset that another step spends again never shows up as a gain.
                const passed = again: for (r.req.trades) |o| {
                    for (o.pays) |p| if (eq(p.token, address)) break :again true;
                } else false;
                if (least == 0 or passed or t.maybe) continue;
                hidden = true;
                try r.warnings.append(a, r.print("The request promises {s}, but this run did not bring the {s}.", .{ r.show(address, least), if (address.len == 0) "ETH" else r.symbol(address) }));
                continue;
            }
            // Allowing a fifth less than the price of this moment is far more than normal movement.
            if (least < got - got / 5) loose = true else bound = true;
            if (r.lax) {
                hidden = true;
                try r.warnings.append(a, r.print("{s} did not enforce its minimum of {s} in this run.", .{ r.name(t.router), r.show(address, least) }));
                continue;
            }
            if (r.taxed) {
                try r.now.append(a, r.print("The app checks for at least {s} before {s} keeps its cut. You can get less", .{ r.show(address, least), r.symbol(address) }));
                try r.warnings.append(a, r.print("{s} keeps part of what you buy. The minimum in this request does not count that.", .{r.symbol(address)}));
                continue;
            }
            if (t.maybe) {
                if (r.parts) continue;
                r.parts = true;
                try r.now.append(a, "An item that is already gone is skipped, and you do not pay for it");
                bound = true;
                continue;
            }
            if (t.asks and got >= least) {
                try r.now.append(a, unchecked);
                continue;
            }
            if (t.goods and least == got) {
                try r.now.append(a, "The order is all or nothing. You get exactly this, or it fails");
                continue;
            }
            try r.now.append(a, if (least == 0) r.print("No minimum. The trade goes through even if you get no {s}", .{if (address.len == 0) "ETH" else r.symbol(address)}) else r.print("You get at least {s}, or it fails. That is {s} less than in this run", .{ r.show(address, least), r.share(got -| least, got) }));
        };
        for (r.req.trades) |t| for (t.pays) |p| {
            const spent = for (r.changes.items) |x| {
                if (x.lost and eq(x.token, p.token)) break x.amount;
            } else 0;
            if (ran and p.most > spent and spent > 0 and p.most - spent > spent / 1000) try r.now.append(a, if (p.most >= std.math.maxInt(u96)) r.print("No maximum. It can use all the {s} that the app may take", .{r.symbol(p.token)}) else r.print("It can cost up to {s}", .{r.show(p.token, p.most)}));
        };
        if (elsewhere) return .elsewhere;
        const back = for (r.changes.items) |x| {
            if (!x.lost) break true;
        } else false;
        if (ran and !back and r.changes.items.len > 0) {
            try r.warnings.append(a, "Nothing came back to this address on Ethereum. A bridge can pay you on another chain, but Field cannot check that.");
            return .nothing;
        }
        for (r.changes.items) |x| if (!x.lost) for (r.tokens.items) |t| if (eq(t.address, x.token) and t.poses.len > 0) {
            r.posed = t.poses;
            return .posing;
        };
        if (loose and !bound) {
            try r.warnings.append(a, "This trade accepts a price far below the current one. Bots watch for that and take the difference. Lower the slippage setting on the site.");
            return .loose;
        }
        if (r.assumed.len > 0) {
            try r.warnings.append(a, r.print("The result goes to {s}. Field took this to be your address. If it is not, do not confirm.", .{r.assumed}));
            return .unproven;
        }
        if (hidden or !bound) {
            try r.warnings.append(a, "Field could not read the smallest amount that this trade must return. Compare the site's minimum with this run.");
            return .unread;
        }
        return .fair;
    }
    const unchecked = "The collection creates these items. The mint contract does not check that they arrive";
    /// The enforced minimum, read from the request or found by testing.
    fn floor(r: *Run, g: trade.Gain) ?u256 {
        // The test covers one trade. It says nothing about a second one.
        return g.least orelse if (r.req.trades.len > 1) null else if (r.proven) |x| x.least else null;
    }
    /// Some routers name a pool and not the token it pays. Then the run says which token arrived.
    fn goal(r: *Run, g: trade.Gain) ?Str {
        if (g.token) |x| return x;
        var only: ?Str = null;
        for (r.changes.items) |x| if (!x.lost) {
            if (only != null) return null;
            only = x.token;
        };
        return only;
    }
    fn moves(r: *Run) ![]const Moved {
        const out = try r.a.alloc(Moved, r.changes.items.len);
        for (r.changes.items, out) |x, *y| y.* = .{ .token = x.token, .amount = try fmt(r.a, "{d}", .{x.amount}), .lost = x.lost };
        return out;
    }
    fn share(r: *Run, part: u256, whole: u256) Str {
        const tenths: u256 = @intCast(std.math.mulWide(u256, part, 1000) / @max(whole, 1));
        return if (tenths == 0) "under 0.1%" else r.print("{d}.{d}%", .{ tenths / 10, tenths % 10 });
    }
    fn deals(r: *Run) ![]const Deal {
        const a = r.a;
        const out = try a.alloc(Deal, r.req.trades.len);
        for (r.req.trades, out) |t, *d| {
            const most = try a.alloc(Side, t.pays.len);
            for (t.pays, most) |p, *x| x.* = .{ .token = p.token, .symbol = if (p.token.len == 0) "ETH" else r.symbol(p.token), .amount = try fmt(a, "{d}", .{p.most}), .text = r.show(p.token, p.most) };
            const least = try a.alloc(Side, t.gains.len);
            for (t.gains, least) |g, *x| {
                const goal_ = r.goal(g);
                const least_ = r.floor(g);
                const address = goal_ orelse "";
                x.* = .{ .token = address, .symbol = if (goal_ == null) "" else if (address.len == 0) "ETH" else r.symbol(address), .amount = if (least_) |n| try fmt(a, "{d}", .{n}) else null, .text = if (goal_ == null or least_ == null) "Not read" else r.show(address, least_.?), .to = g.to };
            }
            d.* = .{ .router = t.router, .most = most, .least = least, .deadline = std.math.cast(u64, t.deadline) orelse std.math.maxInt(u64) };
        }
        return out;
    }
    fn finish(r: *Run, source: Str, ran: bool) !Report {
        const a = r.a;
        if (r.req.orders.len > 0) return r.offers(ran);
        const ends_orders = r.req.cancels > 0 or r.req.cancels_all;
        for (r.grants.items) |g| if (r.survives == null or !g.off()) try r.words(g);
        if (r.survives) |g| try r.stays.append(a, r.print("{s} kept its access to your {s} in rehearsal, although the request should end it", .{ r.name(g.spender), r.symbol(g.token) }));
        var live: usize = 0;
        var open: ?Grant = null;
        var some: ?Grant = null;
        for (r.grants.items) |g| if (!g.off() and !g.spent) {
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
            if (ran and !r.endless(g) and !g.off() and !g.spent and (g.kind == .erc20 or g.kind == .permit2 or g.kind == .transfer_once)) for (r.tokens.items) |t| if (eq(t.address, g.token) and t.supply == 0) {
                vague = true;
                try r.warnings.append(a, r.print("{s} did not report how many tokens exist. This limit could be more than you will ever own.", .{r.symbol(g.token)}));
            };
        }
        if (ran and !failed) for (r.req.moves) |m| if (m.id != null and r.holds(m) and !r.mine(m.to)) {
            const left = for (r.changes.items) |x| {
                if (x.lost and eq(x.token, m.token)) break true;
            } else false;
            if (left) continue;
            vague = true;
            try r.warnings.append(a, r.print("The contract did not report that {s} moved. It did something else.", .{r.cargo(m)}));
        };
        const parked = for (r.req.moves) |m| {
            if (m.why != .send) break m;
        } else null;
        var astray = false;
        if (!failed) for (r.req.moves) |m| if (m.why != .send) {
            vague = true;
            const own = m.credit.len == 0 or (r.owner.len > 0 and r.mine(m.credit) and !(r.practice != null and r.req.from.len == 0));
            const unsure = r.owner.len == 0 or (r.practice != null and r.req.from.len == 0);
            if (m.why == .bridge) {
                try r.warnings.append(a, "Relay pays you later, usually on another chain. The request holds an order number, not the amount, the chain or the address. No contract on Ethereum makes Relay pay. Compare all three with the site.");
                if (!own) try r.warnings.append(a, if (unsure) r.print("The deposit is in the name of {s}. Check that this is your address.", .{m.credit}) else r.print("The deposit is in the name of {s}, not yours. A refund could go there.", .{m.credit}));
            } else if (eq(m.credit, ex.zero)) try r.warnings.append(a, "Withdrawals from this stake belong to a key, not to an address. Field cannot tell whose key it is.") else {
                if (!own) try r.warnings.append(a, if (unsure) r.print("Withdrawals from this stake go to {s}. Check that this is your address.", .{m.credit}) else r.print("Withdrawals from this stake go to {s}, not to you.", .{m.credit}));
                try r.warnings.append(a, "If this validator already exists, its first withdrawal address counts, not the one in this request. Field cannot check that.");
            }
            if (m.why == .stake) try r.ends.append(a, "The ETH comes back only after the validator leaves the network. Nobody can cancel the deposit");
            astray = astray or (!own and !unsure and !eq(m.credit, ex.zero));
        };
        const foreign = !ran and r.req.canceler.len > 0 and r.req.from.len > 0 and !eq(r.req.canceler, r.req.from);
        if (foreign) vague = true;
        const unread = r.req.unread > 0 or failed or vague;
        const deal: Verdict = if (r.req.trades.len > 0 and !failed) try r.judge(ran) else .fair;
        const risk: Risk = if (open != null or r.survives != null) .open else if (astray and r.req.unread == 0) .bad_trade else if (unread) .unclear else if (deal == .loose or deal == .elsewhere or deal == .unproven or deal == .posing) .bad_trade else if (deal == .unread or deal == .nothing) .unclear else if (live > 0) .limited else .clear;
        if (live == 0 and (r.req.unread > 0 or failed or r.grants.items.len == 0) and r.survives == null) try r.stays.append(a, if (failed and r.req.unread == 0) "Field could not test what stays, because the request failed" else if (r.req.unread == 0 and parked != null) "This request adds no permission" else if (unread) "Field found no token approval, but it could not read all of this request" else if (r.before) "This request adds no permission" else "Nothing. No permission stays behind");
        for (r.req.replaced) |g| if (!g.off() and ex.known(g.spender) == null and for (r.grants.items) |x| {
            if (eq(x.token, g.token) and eq(x.spender, g.spender) and x.off()) break true;
        } else false) try r.warnings.append(a, r.print("An earlier call lets {s} take your {s}, and a later one ends that. If your wallet sends the calls one by one, it can act in between.", .{ r.name(g.spender), r.symbol(g.token) }));
        if (r.req.unread > 0) try r.warnings.append(a, if (r.req.typed != null) r.print("Field cannot read {s}. A signature you cannot read can hand over assets.", .{if (r.req.type_name.len > 0) r.req.type_name else "this message"}) else "Field cannot read part of this request. It shows only what one run did.");
        const moment = if (open orelse some) |g| brief(g) else false;
        const permission = if (r.survives != null and open == null) r.print("{s} can still take your {s} after this", .{ r.name(r.survives.?.spender), r.symbol(r.survives.?.token) }) else if (moment) r.print("Lets {s} take {s} your {s}, in one block only", .{ r.name((if (open) |x| x else some.?).spender), if (open != null) "all" else "some of", r.symbol((if (open) |x| x else some.?).token) }) else if (open orelse some) |g| switch (risk) {
            .open => switch (g.kind) {
                .collection => r.print("Lets {s} move every {s} you own, now and later", .{ r.name(g.spender), r.symbol(g.token) }),
                .delegate => "Hands control of your whole account to other code",
                else => if (g.kind == .permit2 and !far(g.expires)) r.print("Lets {s} take all your {s} until {s}", .{ r.name(g.spender), r.symbol(g.token), until(a, g.expires) }) else r.print("Lets {s} take all your {s}, now and later", .{ r.name(g.spender), r.symbol(g.token) }),
            },
            else => if (g.kind == .nft) r.print("Lets {s} move one {s}", .{ r.name(g.spender), r.symbol(g.token) }) else if (g.adds) r.print("Raises the {s} limit of {s}", .{ r.symbol(g.token), r.name(g.spender) }) else r.print("Lets {s} take up to {s}", .{ r.name(g.spender), r.show(g.token, g.amount) }),
        } else if (r.req.typed != null and r.req.unread > 0) "Field cannot read this signature. Do not sign what you cannot read" else if (foreign) r.print("Cancels nothing. Only {s} can cancel this order", .{r.name(r.req.canceler)}) else if (failed) "This request failed in rehearsal" else if (unread) if (r.req.unread == 0 and r.grants.items.len > 0) r.print("Asks to end access for {s}. Field could not check that it works", .{r.name(r.grants.items[0].spender)}) else "Field cannot fully read this request" else if (r.grants.items.len > 0) r.print("Ends access for {s}", .{r.name(r.grants.items[0].spender)}) else if (r.req.moves.len == 1 and r.req.moves[0].token.len == 0 and eq(r.req.moves[0].to, sign.weth)) r.print("Turns {s} into WETH. Nothing stays behind", .{r.show("", r.req.moves[0].amount)}) else if (ends_orders and r.req.moves.len == 0) (if (r.req.cancels_all) "Cancels every marketplace order you signed so far. Nothing stays behind" else r.print("Cancels {d} marketplace order{s}. Nothing stays behind", .{ r.req.cancels, if (r.req.cancels == 1) "" else "s" })) else if (r.req.moves.len > 0) r.sends() else "Moves assets once. Nothing stays behind";
        const traded = r.req.trades.len > 0 and !failed and r.req.unread == 0 and r.survives == null;
        const late: u64 = if (failed) r.overdue() else 0;
        const lone = if (parked != null and r.req.moves.len == 1 and r.req.trades.len == 0 and live == 0 and !failed and r.req.unread == 0 and r.survives == null) parked else null;
        const headline = if (lone) |m| (if (m.why == .bridge and astray) r.print("Sends {s} to Relay in the name of {s}", .{ headlineAmount(a, r.cargo(m)), r.name(m.credit) }) else if (m.why == .bridge) r.print("Sends {s} to Relay. The request does not say what you get", .{headlineAmount(a, r.cargo(m))}) else if (astray) r.print("Stakes {s}, but {s} gets the withdrawals", .{ r.cargo(m), r.name(m.credit) }) else r.print("Stakes {s}. It stays locked until the validator leaves", .{r.cargo(m)})) else if (late > 0) r.print("This request ran out on {s}. Go back to the site and start again", .{until(a, late)}) else if (!traded) permission else if (live > 0 and std.mem.startsWith(u8, permission, "Lets ")) r.print("{s}, and lets {s}", .{ r.exchange(false), permission[5..] }) else if (live > 0 or vague) permission else switch (deal) {
            .fair => r.print("{s}. Nothing {s}stays behind", .{ r.exchange(true), if (r.before) "new " else "" }),
            .posing => r.print("{s}. This is not the real {s}", .{ r.exchange(true), r.posed }),
            .unread => r.print("{s}. Field could not read the minimum", .{r.exchange(true)}),
            .nothing => r.print("Sends {s}. Nothing comes back on Ethereum", .{r.total(true)}),
            .loose => r.print("{s}, with almost no minimum", .{r.exchange(true)}),
            .elsewhere => if (r.payout()) r.print("Sends {s} to {d} other address{s}", .{ r.total(true), r.paid.items.len, if (r.paid.items.len == 1) "" else "es" }) else if (r.keeps and (!ran or r.total(false).len > 0)) r.print("{s}, and somebody else is paid", .{r.exchange(true)}) else r.print("{s}, but somebody else gets the result", .{r.exchange(false)}),
            .unproven => r.print("{s}. Check that {s} is your address", .{ r.exchange(true), r.name(r.assumed) }),
        };
        for (r.req.calls) |x| if (order.market(x.to) != null) try r.party("App", x.to);
        for (r.req.trades) |t| if (!t.own) try r.party("App", t.router);
        for (r.req.trades) |t| if (t.goods) try r.limits.append(a, "Field does not know what an item is worth. Compare the price with recent sales");
        if (r.assumed.len > 0) try r.party("Pays", r.assumed);
        for (r.paid.items) |x| if (x.amount > 0 or !ran) try r.party("Also pays", x.to);
        for (r.req.trades) |t| {
            for (t.pays) |x| if (x.token.len > 0) try r.party("Token", x.token);
            for (t.gains) |x| if (x.token) |y| if (y.len > 0) try r.party("Token", y);
        }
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
        var report = Report{ .headline = headline, .risk = risk, .warnings = r.warnings.items, .now = r.now.items, .stays = r.stays.items, .ends = r.ends.items, .steps = r.steps.items, .limits = r.limits.items, .parties = r.parties.items, .trades = try r.deals(), .changes = try r.moves(), .source = source, .block = r.block };
        if (r.grants.items.len == 1 and r.req.calls.len == 1 and r.req.inside.len == 0 and r.req.grants.len == 1 and (r.grants.items[0].kind == .erc20 or r.grants.items[0].kind == .permit2) and live == 1) for (r.tokens.items) |t| if (eq(t.address, r.grants.items[0].token)) {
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
/// Six significant digits are enough for a headline. The full amount is in the list below it.
fn headlineAmount(a: A, s: Str) Str {
    const end = std.mem.indexOfScalar(u8, s, ' ') orelse s.len;
    const dot = std.mem.indexOfScalar(u8, s[0..end], '.') orelse return s;
    var digits: usize = 0;
    for (s[0..dot]) |x| if (std.ascii.isDigit(x) and (digits > 0 or x != '0')) {
        digits += 1;
    };
    var at = dot + 1;
    while (at < end and digits < 6) : (at += 1) if (digits > 0 or s[at] != '0') {
        digits += 1;
    };
    const number = std.mem.trimEnd(u8, std.mem.trimEnd(u8, s[0..at], "0"), ".");
    return fmt(a, "{s}{s}", .{ if (at == dot + 1) s[0..dot] else number, s[end..] }) catch s;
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
fn abiText(a: A, r: Reply, most: usize, also: Str) !Str {
    if (!r.ok or r.data.len < 66 or r.data.len % 2 != 0 or r.data.len > 20_000) return "";
    const raw = try a.alloc(u8, (r.data.len - 2) / 2);
    _ = std.fmt.hexToBytes(raw, r.data[2..]) catch return "";
    if (raw.len == 32) return ex.cleaner(a, std.mem.sliceTo(raw, 0), most, also);
    if (raw.len < 64) return "";
    const len = std.mem.readInt(u256, raw[32..64], .big);
    if (len > raw.len - 64) return "";
    return ex.cleaner(a, raw[64..][0..@intCast(len)], most, also);
}

fn begin(a: A, req: ex.Request, owner: Str, practice: ?sign.Practice) !Run {
    var r = Run{ .a = a, .req = req, .owner = owner, .practice = practice, .lend = practice != null };
    try r.grants.appendSlice(a, req.grants);
    return r;
}
/// A report plus the edited request, when the person set a limit.
pub const Result = struct { report: Report, limited: Str = "", rehearsed: bool = true };
/// The one entry point for the window, the terminal and tests. If the endpoint fails, say so and still
/// show what the request itself reveals.
pub fn answer(a: A, c: anytype, source: Str, as: Str, most: Str) !Result {
    var req = try ex.parse(a, source);
    if (as.len > 0 and req.typed != null and req.typed.? != .order) return error.PracticeNeedsNoAddress;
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
    const said = c.call("eth_call", .{ .{ .to = address, .data = data }, "latest" }) catch |e| return if (e == error.RpcRejected) error.NoDecimals else e;
    const d = uintOf(.{ .ok = true, .data = text(said), .logs = &.{} }) orelse return error.NoDecimals;
    return if (d > 36) error.NoDecimals else @intCast(d);
}
/// Explain the request without a network.
pub fn read(a: A, req: ex.Request) !Report {
    var asked = req;
    // The same bytes approve an amount or one item. Without a run, only a known token tells them apart.
    var grants: std.ArrayList(Grant) = .empty;
    for (req.replaced) |g| if (g.kind == .erc20 and ex.known(g.token) == null) try grants.append(a, g);
    const unsure = grants.items.len > 0;
    try grants.appendSlice(a, req.grants);
    asked.grants = grants.items;
    if (asked.from.len == 0) asked.from = donor(req);
    var r = try begin(a, asked, asked.from, null);
    if (unsure) try r.warnings.append(a, "This request approves the same address more than once. For most tokens only the last approval counts. Rehearse online to be sure.");
    for (req.moves) |m| try r.now.append(a, if (r.holds(m)) r.print("You send {s} to {s}", .{ r.cargo(m), r.name(m.to) }) else r.print("{s} moves from {s} to {s}", .{ r.cargo(m), r.name(m.from), r.name(m.to) }));
    for (req.trades) |t| for (t.pays) |p| try r.now.append(a, r.print("You send {s}", .{r.spends(p)}));
    if (r.now.items.len == 0 and (req.cancels > 0 or req.cancels_all) and req.unread == 0) try r.now.append(a, "Nobody can accept these orders any more");
    if (r.now.items.len == 0) try r.now.append(a, if (req.typed != null) "Nothing happens on Ethereum yet" else "No transfer in the readable part of the request");
    return r.finish("Read offline. Nothing was simulated, signed or sent.", false);
}
/// Rehearse with a disposable wallet, or with the balances of a public address in `as`.
pub fn run(a: A, c: anytype, req: ex.Request, as: Str) !Report {
    if (as.len > 0 and req.typed != null and req.typed.? != .order) return error.PracticeNeedsNoAddress;
    var practice: ?sign.Practice = if (as.len > 0) null else try sign.Practice.init(a);
    defer if (practice) |*p| p.deinit();
    const first = try rehearse(a, c, req, if (as.len > 0) try sign.address(a, as) else practice.?.address, practice, practice != null);
    const from = if (req.from.len > 0) req.from else payee(req);
    if (practice == null or from.len == 0 or !failedNow(first)) return first;
    // Some routers check data that names the sender. Run the request unchanged, as that address with practice money.
    const second = rehearse(a, c, req, from, null, true) catch return first;
    return if (failedNow(second)) first else second;
}
fn failedNow(r: Report) bool {
    for (r.steps) |x| if (x.outcome == .failed) return true;
    return false;
}
/// A transfer names whose assets leave. When every transfer names the same address, that is almost always the sender.
fn donor(req: ex.Request) Str {
    var only: Str = "";
    for (req.moves) |m| if (m.from.len > 0) {
        if (only.len > 0 and !eq(only, m.from)) return "";
        only = m.from;
    };
    return only;
}
/// Older routers name the address to pay. When there is only one, take it to be the reader and say so.
fn payee(req: ex.Request) Str {
    // Only the signer can cancel an order.
    if (req.canceler.len > 0) return req.canceler;
    const own = donor(req);
    if (own.len > 0) return own;
    var only: Str = "";
    for (req.trades) |t| for (t.gains) |g| if (g.to.len > 0) {
        if (only.len > 0 and !eq(only, g.to)) return "";
        only = g.to;
    };
    return only;
}
fn rehearse(a: A, c: anytype, given: ex.Request, owner: Str, practice: ?sign.Practice, lend: bool) !Report {
    var req = given;
    const assumed = if (lend and req.from.len == 0) payee(req) else "";
    if (assumed.len > 0) req.from = assumed;
    if (practice != null and req.from.len > 0) {
        // Calls often name the sender. Point those words at the practice wallet.
        const calls = try a.dupe(ex.Call, req.calls);
        for (calls) |*x| x.data = try std.mem.replaceOwned(u8, a, x.data, try fmt(a, "000000000000000000000000{s}", .{req.from[2..]}), try fmt(a, "000000000000000000000000{s}", .{owner[2..]}));
        req.calls = calls;
    }
    var r = try begin(a, req, owner, practice);
    defer if (r.practice) |*p| p.deinit();
    if (req.trades.len > 0) r.assumed = assumed;
    r.lend = lend;
    for (req.grants) |g| if (g.token.len > 0) try r.learn(c, g.token);
    for (req.trades) |t| {
        if (t.permits.len > 0) try r.learn(c, ex.permit2);
        for (t.pays) |p| if (p.token.len > 0) try r.learn(c, p.token);
        for (t.gains) |g| if (g.token) |x| if (x.len > 0) try r.learn(c, x);
        for (t.fees) |f| if (f.token.len > 0) try r.learn(c, f.token);
    }
    for (req.orders) |o| for ([_][]const order.Item{ o.gives, o.gets }) |list| for (list) |i| if (i.token.len > 0) try r.learn(c, i.token);
    if (req.orders.len > 0) {
        // An order that a transaction places must be accepted by its contract first.
        const placed = req.calls.len == 0 or try r.places(c);
        if (placed) {
            r.quotes = r.quote(c) catch &.{};
            return r.finish("", true);
        }
        r.req.orders = &.{};
    }
    for (req.moves) |m| if (m.token.len > 0) try r.learn(c, m.token);
    const moves = try a.dupe(ex.Move, req.moves);
    for (moves) |*m| if (m.either) {
        m.either = false;
        if (!r.token(m.token).nft) continue;
        m.id = m.amount;
        m.amount = 1;
    };
    r.req.moves = moves;
    r.resign() catch |e| switch (e) {
        error.NoSeparator => try r.limits.append(a, "Field could not replace the signature in this request with one from the practice wallet. Rehearse with your own address"),
        else => return e,
    };
    try r.guess(c);
    for ([_][]const ex.Call{ req.calls, req.inside }) |list| for (list) |x| if (eq(x.to, sign.weth)) try r.learn(c, x.to);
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
    try r.prove(c);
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
    for (r.grants.items, 0..) |*slot, i| {
        const g = slot.*;
        try r.person(c, g);
        if (g.token.len > 0) try r.learn(c, g.token);
        if (!ok) continue;
        if (i >= 4) {
            try r.step("Later", "More permissions", "Not tested. Field rehearses the first four", .skipped);
            break;
        }
        if (g.spent) try r.used(c, slot);
        if (!slot.spent) try r.later(c, slot.*);
    }
    {
        const setup = for (r.grants.items) |g| {
            if (g.kind == .permit2 or g.kind == .transfer_once) break true;
        } else false;
        if (lend) for (r.req.trades) |t| if (!t.own and !t.permit2) for (t.pays) |p| if (p.token.len > 0 and !r.asks(.erc20, p.token, t.router))
            try r.limits.append(a, r.print("The rehearsal assumes that this wallet already lets {s} use {s}. If it does not, the site asks for that first", .{ r.name(t.router), r.symbol(p.token) }));
        if (setup) try r.limits.append(a, "The rehearsal assumes that this wallet already lets Permit2 use the token, because sites ask for that first");
    }
    const source = if (practice == null and lend) r.print("Simulated on Ethereum block {d} as {s}, with practice money that exists only in this run. No key was used and nothing was sent.", .{ r.block, owner }) else if (practice != null) r.print("Simulated on Ethereum block {d} with a practice wallet. No key of yours was used and nothing was sent.", .{r.block}) else r.print("Simulated on Ethereum block {d} with the balances of {s}. Nothing was signed or sent.", .{ r.block, owner });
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
    return rehearse(a, &tape, try ex.parse(a, source), owner, try sign.Practice.init(a), true);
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
