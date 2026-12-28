//! Read what a trade can cost and what it must return. Bytes only: no network, keys or storage.
//!
//! Every number is a bound that the router itself enforces. `most` is the largest amount that can leave
//! the wallet. `least` is the smallest amount that must arrive, or the whole trade fails.
const std = @import("std");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const A = std.mem.Allocator;
const Str = []const u8;
const eq = rpc.eq;
const max = std.math.maxInt(u256);

/// An empty token is ETH. A null token is one that the router picks from a pool address.
/// An item number means one collectible and not an amount of money.
pub const Pay = struct { token: Str, most: u256, id: ?u256 = null };
/// An empty recipient is the sender.
pub const Gain = struct { token: ?Str, least: ?u256, to: Str = "", id: ?u256 = null };
pub const Fee = struct { token: Str, to: Str, millionths: u32 };
/// A Permit2 signature inside the calldata. The offsets let a practice wallet sign it again.
pub const Permit = struct { token: Str, spender: Str, amount: u256, expires: u64, deadline: u256, nonce_at: usize, sig_at: usize, sig_len: usize };
pub const Terms = struct {
    router: Str,
    pays: []const Pay = &.{},
    gains: []const Gain = &.{},
    fees: []const Fee = &.{},
    permits: []const Permit = &.{},
    /// Tokens reach this router through Permit2 and not through a direct approval.
    permit2: bool = false,
    /// The contract takes the sender's own balance and needs no approval.
    own: bool = false,
    deadline: u256 = 0,
    /// One side is a collectible and not an amount of money.
    goods: bool = false,
    /// The call skips this trade when it is no longer possible. Then it costs nothing.
    maybe: bool = false,
    /// The contract asks for the gains and does not check that they arrive.
    asks: bool = false,
    /// Parts of a known router's request that this module does not model.
    unread: u32 = 0,
};
const E = error{ BadCalldata, OutOfMemory };

const none = "0x0000000000000000000000000000000000000000";
const native = "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";
/// Several routers use this number to mean "all that the router holds".
const all_held: u256 = 1 << 255;
const Kind = enum { v2, v3, v3_02, universal, universal_21, inch, kyber, metaswap, holder };
pub const Router = struct { address: Str, name: Str, kind: Kind };
/// Source verified on Sourcify for each address on 28 December 2026.
pub const routers = [_]Router{
    .{ .address = "0x7a250d5630b4cf539739df2c5dacb4c659f2488d", .name = "Uniswap V2 Router", .kind = .v2 },
    .{ .address = "0xe592427a0aece92de3edee1f18e0157c05861564", .name = "Uniswap V3 Router", .kind = .v3 },
    .{ .address = "0x68b3465833fb72a70ecdf485e0e4c7bd8665fc45", .name = "Uniswap Router 02", .kind = .v3_02 },
    .{ .address = "0x3fc91a3afd70395cd496c647d5a6cc9d4b2b7fad", .name = "Uniswap Universal Router", .kind = .universal },
    .{ .address = "0x66a9893cc07d91d95644aedd05d03f95e1dba8af", .name = "Uniswap Universal Router", .kind = .universal },
    .{ .address = "0x23617e59a5925b2a4bf75d73ff6711cd0b29de85", .name = "Uniswap Universal Router", .kind = .universal_21 },
    .{ .address = "0x111111125421ca6dc452d289314280a0f8842a65", .name = "1inch Router", .kind = .inch },
    .{ .address = "0x6131b5fae19ea4f9d964eac0408e4408b66337b5", .name = "KyberSwap Router", .kind = .kyber },
    .{ .address = "0x881d40237659c251811cec9c364ef91dc08d300c", .name = "MetaMask Swaps", .kind = .metaswap },
    .{ .address = "0x0000000000001ff3684f28c67538d4d072c22734", .name = "0x AllowanceHolder", .kind = .holder },
};

/// ABI words and offsets over a slice of the original bytes.
pub const Abi = struct {
    b: []const u8,
    pub fn word(s: Abi, n: usize) E!u256 {
        if (n >= s.b.len / 32) return error.BadCalldata;
        return std.mem.readInt(u256, s.b[n * 32 ..][0..32], .big);
    }
    pub fn small(s: Abi, n: usize) E!usize {
        const v = try s.word(n);
        return if (v > s.b.len) error.BadCalldata else @intCast(v);
    }
    /// What the offset in word n points to.
    pub fn at(s: Abi, n: usize) E!Abi {
        return .{ .b = s.b[try s.small(n)..] };
    }
    pub fn bytes(s: Abi, n: usize) E!Abi {
        const x = try s.at(n);
        const len = try x.small(0);
        if (len > x.b.len - 32) return error.BadCalldata;
        return .{ .b = x.b[32..][0..len] };
    }
    /// The elements of a dynamic array and how many there are.
    pub fn array(s: Abi, n: usize) E!struct { Abi, usize } {
        const x = try s.at(n);
        const len = try x.small(0);
        if (len > 64) return error.BadCalldata;
        return .{ .{ .b = x.b[32..] }, len };
    }
    pub fn who(s: Abi, a: A, n: usize) E!Str {
        const v = try s.word(n);
        if (v >> 160 != 0) return error.BadCalldata;
        return address(a, v);
    }
    /// A token, with every spelling of ETH turned into an empty string.
    fn token(s: Abi, a: A, n: usize) E!Str {
        return coin(try s.who(a, n));
    }
};
fn address(a: A, v: u256) E!Str {
    return std.fmt.allocPrint(a, "0x{x:0>40}", .{@as(u160, @truncate(v))});
}
fn coin(s: Str) Str {
    return if (eq(s, none) or eq(s, native)) "" else s;
}
/// The two ends of a packed V3 path: a token, then a fee and a token for every pool.
fn ends(a: A, path: []const u8) E![2]Str {
    if (path.len < 43 or (path.len - 20) % 23 != 0) return error.BadCalldata;
    return .{ try address(a, std.mem.readInt(u160, path[0..20], .big)), try address(a, std.mem.readInt(u160, path[path.len - 20 ..][0..20], .big)) };
}

/// Follows money through a router's commands and keeps only what is certain.
const Book = struct {
    a: A,
    base: []const u8,
    spent: std.ArrayList(Pay) = .empty,
    held: std.ArrayList(Pay) = .empty,
    gains: std.ArrayList(Gain) = .empty,
    fees: std.ArrayList(Fee) = .empty,
    permits: std.ArrayList(Permit) = .empty,
    /// Uniswap V4 settles at the end of a batch, so credits and debts are kept apart until then.
    credit: std.ArrayList(Pay) = .empty,
    debt: std.ArrayList(Pay) = .empty,
    unread: u32 = 0,

    fn slot(b: *Book, list: *std.ArrayList(Pay), token: Str) E!*u256 {
        for (list.items) |*x| if (eq(x.token, token)) return &x.most;
        try list.append(b.a, .{ .token = token, .most = 0 });
        return &list.items[list.items.len - 1].most;
    }
    fn spend(b: *Book, token: Str, amount: u256) E!void {
        (try b.slot(&b.spent, token)).* +|= amount;
    }
    /// The router pays from what it holds.
    fn use(b: *Book, token: Str, amount: u256) E!void {
        (try b.slot(&b.held, token)).* -|= amount;
    }
    /// Take out everything the router holds of a token. At least `floor`, because less makes it fail.
    fn empty(b: *Book, token: Str, floor: u256) E!u256 {
        const x = try b.slot(&b.held, token);
        defer x.* = 0;
        return @max(x.*, floor);
    }
    const To = union(enum) { sender, router, other: Str };
    fn deliver(b: *Book, token: Str, to: To, amount: u256) E!void {
        const who = switch (to) {
            .router => {
                (try b.slot(&b.held, token)).* +|= amount;
                return;
            },
            .sender => "",
            .other => |x| x,
        };
        for (b.gains.items) |*g| if (eq(g.token.?, token) and eq(g.to, who)) {
            g.least = g.least.? +| amount;
            return;
        };
        try b.gains.append(b.a, .{ .token = token, .least = amount, .to = who });
    }
    fn fee(b: *Book, list: *std.ArrayList(Pay), token: Str, to: To, part: u256, whole: u256) E!void {
        if (part > whole) return error.BadCalldata;
        const x = try b.slot(list, token);
        const cut = std.math.mulWide(u256, x.*, part) / whole;
        // Round the cut up, so that the rest stays a lower bound.
        const taken: u256 = @min(x.*, @as(u256, @intCast(cut)) +| 1);
        if (part > 0) x.* -= taken;
        switch (to) {
            .other => |who| try b.fees.append(b.a, .{ .token = token, .to = who, .millionths = @intCast(std.math.mulWide(u256, part, 1_000_000) / whole) }),
            else => try b.deliver(token, to, if (part > 0) taken -| 1 else 0),
        }
    }
    fn terms(b: *Book, r: Router) E!Terms {
        var gains: std.ArrayList(Gain) = .empty;
        for (b.gains.items) |g| {
            // Change from an ETH payment is not what the trade buys.
            const change = g.to.len == 0 and for (b.spent.items) |s| {
                if (s.most > 0 and eq(s.token, g.token.?)) break true;
            } else false;
            if (!change or b.gains.items.len == 1) try gains.append(b.a, g);
        }
        var pays: std.ArrayList(Pay) = .empty;
        for (b.spent.items) |s| if (s.most > 0) try pays.append(b.a, s);
        return .{ .router = r.address, .pays = pays.items, .gains = gains.items, .fees = b.fees.items, .permits = b.permits.items, .unread = b.unread };
    }
};
/// Uniswap writes 1 for the sender and 2 for the router itself. Some apps write the router's address in full.
fn target(a: A, r: Router, v: u256) E!Book.To {
    if (v == 1) return .sender;
    if (v == 2) return .router;
    if (v >> 160 != 0) return error.BadCalldata;
    const who = try address(a, v);
    return if (eq(who, r.address)) .router else .{ .other = who };
}

/// Null when the destination is not a router that Field knows, or when the call is not a trade.
pub fn read(a: A, to: Str, value: u256, data: Str) E!?Terms {
    const r = for (routers) |x| {
        if (eq(x.address, to)) break x;
    } else return null;
    if (data.len < 10 or data.len % 2 != 0) return null;
    const raw = try a.alloc(u8, (data.len - 2) / 2);
    _ = std.fmt.hexToBytes(raw, data[2..]) catch return error.BadCalldata;
    const s = Call{ .a = a, .r = r, .raw = raw, .value = value, .args = .{ .b = raw[4..] } };
    return switch (r.kind) {
        .v2 => s.v2(),
        .v3, .v3_02 => s.v3(),
        .universal, .universal_21 => s.universal(),
        .inch => s.inch(),
        .kyber => s.kyber(),
        .metaswap => s.metaswap(),
        .holder => s.holder(),
    };
}

const Call = struct {
    a: A,
    r: Router,
    raw: []const u8,
    value: u256,
    args: Abi,

    fn is(s: Call, comptime signature: Str) bool {
        return std.mem.eql(u8, s.raw[0..4], sign.hash(signature)[0..4]);
    }
    fn one(s: Call, pay: Str, most: u256, gain: ?Str, least: ?u256, to: Str) E!Terms {
        const pays = try s.a.dupe(Pay, &.{ .{ .token = pay, .most = if (pay.len == 0) s.value else most }, .{ .token = "", .most = s.value } });
        // ETH sent beside a token payment can be kept as a fee.
        const count: usize = if (pay.len > 0 and s.value > 0) 2 else 1;
        return .{ .router = s.r.address, .pays = pays[0..count], .gains = try s.a.dupe(Gain, &.{.{ .token = gain, .least = least, .to = to }}) };
    }

    fn v2(s: Call) E!?Terms {
        const Row = struct { Str, enum { tokens, from_eth, to_eth }, enum { in, out } };
        const rows = [_]Row{
            .{ "swapExactTokensForTokens(uint256,uint256,address[],address,uint256)", .tokens, .in },
            .{ "swapTokensForExactTokens(uint256,uint256,address[],address,uint256)", .tokens, .out },
            .{ "swapExactTokensForTokensSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)", .tokens, .in },
            .{ "swapExactTokensForETH(uint256,uint256,address[],address,uint256)", .to_eth, .in },
            .{ "swapTokensForExactETH(uint256,uint256,address[],address,uint256)", .to_eth, .out },
            .{ "swapExactTokensForETHSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)", .to_eth, .in },
            .{ "swapExactETHForTokens(uint256,address[],address,uint256)", .from_eth, .in },
            .{ "swapExactETHForTokensSupportingFeeOnTransferTokens(uint256,address[],address,uint256)", .from_eth, .in },
            .{ "swapETHForExactTokens(uint256,address[],address,uint256)", .from_eth, .out },
        };
        inline for (rows) |row| if (s.is(row[0])) {
            const shift: usize = if (row[1] == .from_eth) 0 else 1;
            const path, const n = try s.args.array(shift + 1);
            if (n < 2) return error.BadCalldata;
            const first = try s.args.word(0);
            const second = if (shift == 1) try s.args.word(1) else 0;
            const most = if (row[2] == .in) first else second;
            const least = if (shift == 0 or row[2] == .out) first else second;
            var t = try s.one(if (row[1] == .from_eth) "" else try path.who(s.a, 0), most, if (row[1] == .to_eth) "" else try path.who(s.a, n - 1), least, try s.args.who(s.a, shift + 2));
            t.deadline = try s.args.word(shift + 3);
            return t;
        };
        return null;
    }

    fn v3(s: Call) E!?Terms {
        var b = Book{ .a = s.a, .base = s.raw };
        try b.spend("", s.value);
        (try b.slot(&b.held, "")).* = s.value;
        var deadline: u256 = 0;
        const many = s.is("multicall(bytes[])");
        const timed = s.is("multicall(uint256,bytes[])");
        if (many or (s.r.kind == .v3_02 and (timed or s.is("multicall(bytes32,bytes[])")))) {
            if (timed) deadline = try s.args.word(0);
            const list, const n = try s.args.array(if (many) 0 else 1);
            for (0..n) |i| {
                const inner = try list.bytes(i);
                if (inner.b.len < 4) return error.BadCalldata;
                const sub = Call{ .a = s.a, .r = s.r, .raw = inner.b, .value = s.value, .args = .{ .b = inner.b[4..] } };
                if (!try sub.v3step(&b, &deadline)) b.unread += 1;
            }
        } else if (!try s.v3step(&b, &deadline)) return null;
        var t = try b.terms(s.r);
        t.deadline = deadline;
        return t;
    }
    fn v3step(s: Call, b: *Book, deadline: *u256) E!bool {
        const a = s.a;
        const x = s.args;
        const old = s.r.kind == .v3;
        const weth = sign.weth;
        const In = struct {
            /// The router pays WETH out of attached ETH when it holds enough. Otherwise it asks the wallet.
            fn pay(k: Call, book: *Book, token: Str, amount: u256) E!void {
                if (eq(token, weth) and k.value > 0 and k.value >= amount) return book.use("", amount);
                try book.spend(token, amount);
            }
            fn to(k: Call, v: u256) E!Book.To {
                // The first router wrote 0 for itself.
                if (k.r.kind != .v3) return target(k.a, k.r, v);
                // Without the shorthand, 1 and 2 are plain addresses.
                if (v == 0) return .router;
                if (v < 3) return .{ .other = try address(k.a, v) };
                return target(k.a, k.r, v);
            }
        };
        // Router 02 dropped the deadline from these structs.
        const skip: usize = if (old) 1 else 0;
        const single_in = if (old) s.is("exactInputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))") else s.is("exactInputSingle((address,address,uint24,address,uint256,uint256,uint160))");
        const single_out = if (old) s.is("exactOutputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))") else s.is("exactOutputSingle((address,address,uint24,address,uint256,uint256,uint160))");
        const path_in = if (old) s.is("exactInput((bytes,address,uint256,uint256,uint256))") else s.is("exactInput((bytes,address,uint256,uint256))");
        const path_out = if (old) s.is("exactOutput((bytes,address,uint256,uint256,uint256))") else s.is("exactOutput((bytes,address,uint256,uint256))");
        if (single_in or single_out) {
            if (old) deadline.* = try x.word(4);
            const first = try x.word(4 + skip);
            const second = try x.word(5 + skip);
            const pay = try x.who(a, 0);
            try if (single_in and first == 0 and !old) b.use(pay, max) else In.pay(s, b, pay, if (single_in) first else second);
            try b.deliver(try x.who(a, 1), try In.to(s, try x.word(3)), if (single_in) second else first);
        } else if (path_in or path_out) {
            const t = try x.at(0);
            if (old) deadline.* = try t.word(2);
            const first = try t.word(2 + skip);
            const second = try t.word(3 + skip);
            const pair = try ends(a, (try t.bytes(0)).b);
            const pay = if (path_in) pair[0] else pair[1];
            try if (path_in and first == 0 and !old) b.use(pay, max) else In.pay(s, b, pay, if (path_in) first else second);
            try b.deliver(if (path_in) pair[1] else pair[0], try In.to(s, try t.word(1)), if (path_in) second else first);
        } else if (!old and (s.is("swapExactTokensForTokens(uint256,uint256,address[],address)") or s.is("swapTokensForExactTokens(uint256,uint256,address[],address)"))) {
            const in = s.is("swapExactTokensForTokens(uint256,uint256,address[],address)");
            const path, const n = try x.array(2);
            if (n < 2) return error.BadCalldata;
            const first = try x.word(0);
            const second = try x.word(1);
            const pay = try path.who(a, 0);
            try if (in and first == 0) b.use(pay, max) else In.pay(s, b, pay, if (in) first else second);
            try b.deliver(try path.who(a, n - 1), try In.to(s, try x.word(3)), if (in) second else first);
        } else if (s.is("unwrapWETH9(uint256,address)")) {
            try b.deliver("", try In.to(s, try x.word(1)), try b.empty(weth, try x.word(0)));
        } else if (!old and s.is("unwrapWETH9(uint256)")) {
            try b.deliver("", .sender, try b.empty(weth, try x.word(0)));
        } else if (s.is("sweepToken(address,uint256,address)")) {
            const token = try x.who(a, 0);
            try b.deliver(token, try In.to(s, try x.word(2)), try b.empty(token, try x.word(1)));
        } else if (!old and s.is("sweepToken(address,uint256)")) {
            const token = try x.who(a, 0);
            try b.deliver(token, .sender, try b.empty(token, try x.word(1)));
        } else if (s.is("refundETH()")) {
            try b.deliver("", .sender, try b.empty("", 0));
        } else return false;
        return true;
    }

    fn universal(s: Call) E!?Terms {
        const timed = s.is("execute(bytes,bytes[],uint256)");
        if (!timed and !s.is("execute(bytes,bytes[])")) return null;
        var b = Book{ .a = s.a, .base = s.raw };
        try b.spend("", s.value);
        (try b.slot(&b.held, "")).* = s.value;
        const commands = try s.args.bytes(0);
        const inputs, const n = try s.args.array(1);
        if (n != commands.b.len) return error.BadCalldata;
        for (commands.b, 0..) |c, i| try s.command(&b, c, try inputs.bytes(i));
        var t = try b.terms(s.r);
        t.permit2 = true;
        if (timed) t.deadline = try s.args.word(2);
        return t;
    }
    fn command(s: Call, b: *Book, code: u8, x: Abi) E!void {
        const a = s.a;
        // The router carries on when a command with this flag fails, so it guarantees nothing.
        const sure = code & 0x80 == 0;
        switch (code & 0x7f) {
            0x00, 0x01, 0x08, 0x09 => |c| {
                const in = c & 1 == 0;
                const first = try x.word(1);
                const second = try x.word(2);
                var pair: [2]Str = undefined;
                if (c < 2) {
                    pair = try ends(a, (try x.bytes(3)).b);
                    if (!in) std.mem.swap(Str, &pair[0], &pair[1]);
                } else {
                    const path, const n = try x.array(3);
                    if (n < 2) return error.BadCalldata;
                    pair = .{ try path.who(a, 0), try path.who(a, n - 1) };
                }
                const amount = if (in) first else second;
                if (try x.word(4) != 0) try b.spend(pair[0], amount) else try b.use(pair[0], amount);
                try b.deliver(pair[1], try target(a, s.r, try x.word(0)), if (!sure) 0 else if (in) second else first);
            },
            0x02 => {
                const token = try x.token(a, 0);
                const amount = try x.word(2);
                try b.spend(token, amount);
                try b.deliver(token, try target(a, s.r, try x.word(1)), if (sure) amount else 0);
            },
            0x04 => {
                const token = try x.token(a, 0);
                const least = try b.empty(token, if (sure) try x.word(2) else 0);
                try b.deliver(token, try target(a, s.r, try x.word(1)), if (sure) least else 0);
            },
            0x05 => {
                const token = try x.token(a, 0);
                const asked = try x.word(2);
                const amount = if (asked == all_held) try b.empty(token, 0) else asked;
                try b.use(token, amount);
                try b.deliver(token, try target(a, s.r, try x.word(1)), if (sure) amount else 0);
            },
            0x06 => try b.fee(&b.held, try x.token(a, 0), try target(a, s.r, try x.word(1)), try x.word(2), 10_000),
            0x07 => if (s.r.kind == .universal_21) try b.fee(&b.held, try x.token(a, 0), try target(a, s.r, try x.word(1)), try x.word(2), 1_000_000_000_000_000_000) else {
                b.unread += 1;
            },
            0x0a => {
                const sig = try x.bytes(6);
                const amount = try x.word(1);
                const until = try x.word(2);
                if (amount >> 160 != 0 or until >> 48 != 0) return error.BadCalldata;
                const start = @intFromPtr(b.base.ptr);
                try b.permits.append(a, .{ .token = try x.who(a, 0), .amount = amount, .expires = @intCast(until), .spender = try x.who(a, 4), .deadline = try x.word(5), .nonce_at = @intFromPtr(x.b.ptr) - start + 3 * 32, .sig_at = @intFromPtr(sig.b.ptr) - start, .sig_len = sig.b.len });
            },
            0x0b => {
                const asked = try x.word(1);
                const amount = if (asked == all_held) try b.empty("", 0) else asked;
                try b.use("", amount);
                try b.deliver(sign.weth, try target(a, s.r, try x.word(0)), if (sure) amount else 0);
            },
            0x0c => {
                const least = try b.empty(sign.weth, if (sure) try x.word(1) else 0);
                try b.deliver("", try target(a, s.r, try x.word(0)), if (sure) least else 0);
            },
            // A balance check can only stop the trade.
            0x0e => {},
            0x10 => try s.v4(b, x, sure),
            else => b.unread += 1,
        }
    }
    fn v4(s: Call, b: *Book, x: Abi, sure: bool) E!void {
        const a = s.a;
        const actions = try x.bytes(0);
        const list, const n = try x.array(1);
        if (n != actions.b.len) return error.BadCalldata;
        // Newer routers put the price limits for each hop before the amounts.
        const extra: usize = if (s.r.kind == .universal_21) 1 else 0;
        b.credit = .empty;
        b.debt = .empty;
        for (actions.b, 0..) |act, i| {
            const p = try list.bytes(i);
            switch (act) {
                0x06, 0x08 => {
                    const t = try p.at(0);
                    const forward = try t.word(5) != 0;
                    const zero = try t.token(a, 0);
                    const one_ = try t.token(a, 1);
                    try s.v4swap(b, act == 0x06, if (forward) zero else one_, if (forward) one_ else zero, try t.word(6), try t.word(7));
                },
                0x07, 0x09 => {
                    const t = try p.at(0);
                    const path, const hops = try t.array(1);
                    if (hops == 0) return error.BadCalldata;
                    const named = try t.token(a, 0);
                    const far = try (try path.at(if (act == 0x07) hops - 1 else 0)).token(a, 0);
                    try s.v4swap(b, act == 0x07, if (act == 0x07) named else far, if (act == 0x07) far else named, try t.word(2 + extra), try t.word(3 + extra));
                },
                0x0b, 0x0c => {
                    const token = try p.token(a, 0);
                    const asked = try p.word(1);
                    const owed = try b.slot(&b.debt, token);
                    const whole = act == 0x0c or asked == 0;
                    const amount = if (!whole) asked else if (act == 0x0c) @min(asked, owed.*) else owed.*;
                    // Paying more than is owed leaves a credit that the next swap uses.
                    const ahead = if (whole or asked == all_held) 0 else asked -| owed.*;
                    owed.* -|= amount;
                    (try b.slot(&b.credit, token)).* +|= ahead;
                    if ((act == 0x0c or try p.word(2) != 0) and token.len > 0) try b.spend(token, amount) else try b.use(token, amount);
                },
                0x0e, 0x0f => {
                    const token = try p.token(a, 0);
                    const credit = try b.slot(&b.credit, token);
                    const asked = try p.word(if (act == 0x0e) 2 else 1);
                    const whole = act == 0x0f or asked == 0;
                    const amount = if (whole) @max(credit.*, asked) else asked;
                    credit.* = if (whole) 0 else credit.* -| amount;
                    try b.deliver(token, if (act == 0x0f) .sender else try target(a, s.r, try p.word(1)), if (sure) amount else 0);
                },
                0x10 => try b.fee(&b.credit, try p.token(a, 0), try target(a, s.r, try p.word(1)), try p.word(2), 10_000),
                else => b.unread += 1,
            }
        }
    }
    fn v4swap(_: Call, b: *Book, in: bool, pay: Str, gain: Str, first: u256, second: u256) E!void {
        const amount = if (in) first else second;
        // Zero means "use all the credit", which cannot add a debt.
        if (in and first == 0) {
            (try b.slot(&b.credit, pay)).* = 0;
        } else {
            const credit = try b.slot(&b.credit, pay);
            const covered = @min(credit.*, amount);
            credit.* -= covered;
            (try b.slot(&b.debt, pay)).* +|= amount - covered;
        }
        const sure = if (in) second else first;
        const owed = try b.slot(&b.debt, gain);
        const repaid = @min(owed.*, sure);
        owed.* -= repaid;
        (try b.slot(&b.credit, gain)).* +|= sure - repaid;
    }

    fn inch(s: Call) E!?Terms {
        const a = s.a;
        const x = s.args;
        const weth_out: u256 = 1 << 252;
        if (s.is("swap(address,(address,address,address,address,uint256,uint256,uint256),bytes)")) {
            const to = try x.who(a, 4);
            // A partial fill keeps the price and returns the rest, so the minimum is not a fixed number.
            const partial = try x.word(7) & 1 != 0;
            return try s.one(try x.token(a, 1), try x.word(5), try x.token(a, 2), if (partial) null else try x.word(6), if (eq(to, none)) "" else to);
        }
        inline for (.{ .{ "", ",uint256" }, .{ "2", ",uint256,uint256" }, .{ "3", ",uint256,uint256,uint256" } }, 1..) |form, pools| {
            const suffix, const more = form;
            inline for (.{ false, true }) |named| {
                const lead = if (named) "uint256," else "";
                const from_token = "unoswap" ++ (if (named) "To" else "") ++ suffix ++ "(" ++ lead ++ "uint256,uint256,uint256" ++ more ++ ")";
                const from_eth = "ethUnoswap" ++ (if (named) "To" else "") ++ suffix ++ "(" ++ lead ++ "uint256" ++ more ++ ")";
                const at: usize = if (named) 1 else 0;
                const to = if (named) try address(a, try x.word(0)) else "";
                if (s.is(from_token)) {
                    const last = try x.word(at + 2 + pools);
                    var t = try s.one(try address(a, try x.word(at)), try x.word(at + 1), if (last & weth_out != 0) "" else null, try x.word(at + 2), to);
                    t.permit2 = try x.word(at + 3) & (1 << 250) != 0;
                    return t;
                }
                if (s.is(from_eth)) return try s.one("", s.value, if (try x.word(at + pools) & weth_out != 0) "" else null, try x.word(at), to);
            }
        }
        return null;
    }
    fn kyber(s: Call) E!?Terms {
        const a = s.a;
        const desc = "(address,address,address[],uint256[],address[],uint256[],address,uint256,uint256,uint256,bytes)";
        const d = if (s.is("swap((address,address,bytes," ++ desc ++ ",bytes))")) try (try s.args.at(0)).at(3) else if (s.is("swapSimpleMode(address," ++ desc ++ ",bytes,bytes)")) try s.args.at(1) else return null;
        const to = try d.who(a, 6);
        const partial = try d.word(9) & 1 != 0;
        var t = try s.one(try d.token(a, 0), try d.word(7), try d.token(a, 1), if (partial) null else try d.word(8), if (eq(to, none)) "" else to);
        // An embedded permit would leave an approval behind.
        if ((try d.bytes(10)).b.len > 0) t.unread += 1;
        return t;
    }
    /// The amount is enforced here. The minimum sits in data for one of many adapters, so it stays unknown.
    fn metaswap(s: Call) E!?Terms {
        if (!s.is("swap(string,address,uint256,bytes)")) return null;
        return try s.one(try s.args.token(s.a, 1), try s.args.word(2), null, null, "");
    }
    /// The contract lends one amount of one token for one transaction. Its target decides the rest.
    fn holder(s: Call) E!?Terms {
        if (!s.is("exec(address,address,uint256,address,bytes)")) return null;
        return try s.one(try s.args.token(s.a, 1), try s.args.word(2), null, null, "");
    }
};
