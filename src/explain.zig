//! Read a wallet request as untrusted bytes. No network, keys or storage.
const std = @import("std");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const trade = @import("trade.zig");
const order = @import("order.zig");
const A = std.mem.Allocator;
const Str = []const u8;
const V = std.json.Value;
const eq = rpc.eq;
const get = rpc.get;
const text = rpc.text;
const field = rpc.field;
const fmt = std.fmt.allocPrint;

pub const max = std.math.maxInt(u256);
pub const permit2 = "0x000000000022d473030f116ddee9f6b43ac78ba3";
const usdc = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48";
const router = "0x7a250d5630b4cf539739df2c5dacb4c659f2488d";
/// The request behind "Try an approval": an unlimited USDC approval, as many swap sites still ask for.
pub const example = "{\"method\":\"eth_sendTransaction\",\"params\":[{\"to\":\"" ++ usdc ++ "\",\"data\":\"0x095ea7b3000000000000000000000000" ++ router[2..] ++ repeat("f", 64) ++ "\"}]}";

extern fn time(?*i64) i64;
/// The request behind "Try a swap": 100 USDC for USDT, with the signature that Uniswap asks for. The swap ends in a
/// minute. The signature lasts for 30 days and covers every USDC in the wallet.
pub fn exampleSwap(a: A) !Str {
    return swapAt(a, @intCast(@max(time(null), 0)));
}
fn swapAt(a: A, now: u64) !Str {
    const universal = 0x66a9893cc07d91d95644aedd05d03f95e1dba8af;
    const from = 0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48;
    const to = 0xdac17f958d2ee523a2206206994597c13d831ec7;
    var data: std.ArrayList(u8) = .empty;
    try data.appendSlice(a, "0x" ++ selector("execute(bytes,bytes[],uint256)"));
    for ([_]u256{
        96,  160,  now + 1200,            2,                                 0x0a00 << 240,               2,         64,          448,
        // Permit2 signature: token, amount, end date, number, app, deadline, then a blank signature.
        352, from, std.math.maxInt(u160), now + 30 * 86400,                  0,                           universal, now + 1800,  224,
        65,  0,    0,                     27 << 248,
            // Swap: pay the sender, 100 USDC, at least 99 USDT, through the 0.01% pool.
                                256,                         1,         100_000_000, 99_000_000,
        160, 1,    43,                    from << 96 | 100 << 72 | to >> 88, (to & (1 << 88) - 1) << 168,
    }) |x| try data.print(a, "{x:0>64}", .{x});
    return rpc.json(a, .{ .to = fmt(a, "0x{x:0>40}", .{universal}) catch "", .data = data.items });
}

fn repeat(comptime s: Str, comptime n: usize) *const [n]u8 {
    return &@as([n]u8, @splat(s[0]));
}

pub const Name = struct { address: Str, name: Str, token: bool = false, decimals: u8 = 18 };
/// Verified against Ethereum mainnet. An address outside this list is always shown as unknown.
pub const names = [_]Name{
    .{ .address = usdc, .name = "USDC", .token = true, .decimals = 6 },
    .{ .address = "0xdac17f958d2ee523a2206206994597c13d831ec7", .name = "USDT", .token = true, .decimals = 6 },
    .{ .address = "0x6b175474e89094c44da98b954eedeac495271d0f", .name = "DAI", .token = true },
    .{ .address = sign.weth, .name = "WETH", .token = true },
    .{ .address = "0x2260fac5e5542a773aa44fbcfedf7c193bc2c599", .name = "WBTC", .token = true, .decimals = 8 },
    .{ .address = "0xae7ab96520de3a18e5e111b5eaab095312d7fe84", .name = "stETH", .token = true },
    .{ .address = permit2, .name = "Permit2" },
    .{ .address = "0x87870bca3f3fd6335c3f4ce8392d69350b4fa4e2", .name = "Aave V3 Pool" },
};
pub fn known(address: Str) ?Name {
    for (names) |n| if (eq(n.address, address)) return n;
    if (eq(address, relay)) return .{ .address = relay, .name = "Relay" };
    if (eq(address, beacon)) return .{ .address = beacon, .name = "Ethereum staking" };
    if (eq(address, order.conduit)) return .{ .address = order.conduit, .name = "OpenSea conduit" };
    if (eq(address, order.zone)) return .{ .address = order.zone, .name = "OpenSea" };
    if (eq(address, order.cow)) return .{ .address = order.cow, .name = "CoW Swap" };
    if (eq(address, order.relayer)) return .{ .address = order.relayer, .name = "CoW Swap's token mover" };
    if (eq(address, order.reactor)) return .{ .address = order.reactor, .name = "UniswapX" };
    if (eq(address, order.flow)) return .{ .address = order.flow, .name = "CoW Swap" };
    if (eq(address, order.drop)) return .{ .address = order.drop, .name = "OpenSea SeaDrop" };
    if (order.market(address)) |n| return .{ .address = n.address, .name = n.name };
    for (trade.routers) |n| if (eq(n.address, address)) return .{ .address = n.address, .name = n.name };
    return null;
}

pub const Kind = enum { erc20, nft, collection, permit2, transfer_once, delegate };
/// Authority that outlives the confirmation.
pub const Grant = struct {
    kind: Kind,
    token: Str = "",
    spender: Str,
    amount: u256 = 0,
    /// Unix time after which the permission itself stops. Zero means it has no end date.
    expires: u64 = 0,
    /// Set for a signature: the last time somebody can submit it.
    deadline: u256 = 0,
    signed: bool = false,
    /// increaseAllowance adds to whatever the spender already has.
    adds: bool = false,
    /// The same request uses all of it.
    spent: bool = false,
    /// Removing a permission is a grant of nothing.
    pub fn off(g: Grant) bool {
        return if (g.kind == .delegate) eq(g.spender, zero) else g.amount == 0 and !g.adds;
    }
};
/// Its source is RelayDepository.sol, verified on Sourcify.
pub const relay = "0x4cd00e387622c35bddb9b4c962c136462338bc31";
/// Ethereum's own deposit contract.
pub const beacon = "0x00000000219ab540356cbb839cbe05303d7705fa";
pub const zero = "0x0000000000000000000000000000000000000000";
/// `from` is empty when the sender's own assets leave. `id` names one item of a collection. The bytes of transferFrom
/// are the same for an amount and an item, so `either` waits for the token to tell them apart.
pub const Move = struct { token: Str = "", from: Str = "", to: Str, amount: u256, id: ?u256 = null, either: bool = false, why: Why = .send, credit: Str = "" };
/// Why assets leave. A bridge or a stake owes something later, and no Ethereum contract enforces it in this request.
/// `credit` is who gets the bridge's refund or the stake's withdrawals. For a transfer it is empty.
pub const Why = enum { send, bridge, stake };
pub const Call = struct { to: Str, value: u256 = 0, data: Str = "0x", odd: bool = false };
pub const Typed = enum { permit, dai, permit2, transfer_once, order, unread };
pub const Request = struct {
    from: Str = "",
    calls: []const Call = &.{},
    /// What a smart account runs when `calls` is one batch that it sends to itself.
    inside: []const Call = &.{},
    typed: ?Typed = null,
    type_name: Str = "",
    /// Contract that will check the signature.
    checker: Str = "",
    nonce: u256 = 0,
    grants: []const Grant = &.{},
    moves: []const Move = &.{},
    trades: []const trade.Terms = &.{},
    /// Marketplace orders that a signature creates, and how many a call ends.
    orders: []const order.Order = &.{},
    cancels: u32 = 0,
    cancels_all: bool = false,
    /// Who signed the orders that a call ends.
    canceler: Str = "",
    /// Calls or fields that Field could not read.
    unread: u32 = 0,
    /// Approvals that a later call in the same request replaces.
    replaced: []const Grant = &.{},
};

pub fn problem(e: anyerror) Str {
    return switch (e) {
        error.NotARequest => "Paste the request JSON from the site's console, or the contract address and hex data that your wallet shows.",
        error.OnlyData => "This is only the data. Add the contract address that it goes to, before or after it.",
        error.OnlyAddress => "This is only an address. Add the hex data that your wallet shows.",
        error.OtherChain => "This request is for another chain. Field rehearses Ethereum mainnet only.",
        error.ConflictingData => "The request has two different data fields. A wallet could run either one. Do not confirm it.",
        error.BlindSignature => "eth_sign signs a bare hash. It can authorize anything, including a transaction. Do not sign it.",
        error.NoDestination => "The request creates a contract or has no destination. Field cannot rehearse it.",
        error.TooManyCalls => "The request has more than 16 calls. Field cannot explain it safely.",
        error.TooManyTokens => "The request names more than 12 tokens. Field cannot rehearse it. Do not confirm what you cannot check.",
        error.InvalidAddress, error.BadChecksum => "An address in the request is malformed or fails its checksum.",
        error.BadQuantity, error.BadCalldata, error.BadTypedData => "A number or data field in the request is malformed.",
        error.TwoSigners => "This one signature holds orders from more than one account. Do not sign it.",
        error.PracticeNeedsNoAddress => "A signature can only be rehearsed with the practice wallet. Remove the address.",
        error.UnreadPart => "Field cannot read part of this request, so it cannot change the amount safely.",
        error.NothingToLimit => "This request has no token approval that a limit could change.",
        error.NoDecimals => "This token does not say how many decimals it has, so Field cannot turn a limit into an exact amount.",
        error.InvalidAmount => "Enter a limit such as 100 or 25.5, within the token's decimals.",
        error.RpcRejected => "The endpoint refused the simulation. The address may not hold enough ETH for this request, or the endpoint may not support eth_simulateV1. To change the endpoint, set FIELD_EXECUTION.",
        error.RpcUnavailable, error.Transport => "Could not reach the Ethereum endpoint. Nothing was sent. Try again.",
        error.WrongNetwork => "The endpoint is not Ethereum mainnet.",
        error.BadSimulation, error.BadResponse => "The endpoint returned an incomplete simulation. Nothing was sent. Try again.",
        else => @errorName(e),
    };
}

fn number(v: V) !u256 {
    switch (v) {
        .integer => |n| return if (n < 0) error.BadQuantity else @intCast(n),
        .number_string => |s| return std.fmt.parseInt(u256, s, 10) catch error.BadQuantity,
        .string => |s| {
            if (std.mem.startsWith(u8, s, "0x")) return rpc.quantity(u256, s) catch error.BadQuantity;
            if (s.len == 0) return error.BadQuantity;
            for (s) |x| if (!std.ascii.isDigit(x)) return error.BadQuantity;
            return std.fmt.parseInt(u256, s, 10) catch error.BadQuantity;
        },
        else => return error.BadQuantity,
    }
}
fn chain(v: V) !void {
    if (v != .null and try number(v) != 1) return error.OtherChain;
}
fn calldata(v: V) !Str {
    const s = text(v);
    if (s.len < 2 or s.len % 2 != 0 or !sign.validHex(s, s.len / 2 - 1)) return error.BadCalldata;
    return s;
}
fn call(a: A, v: V) !Call {
    if (v != .object) return error.NotARequest;
    try chain(get(v, "chainId"));
    const to = get(v, "to");
    if (to == .null) return error.NoDestination;
    const data = get(v, "data");
    const input = get(v, "input");
    var bytes: Str = "0x";
    if (data != .null) bytes = try calldata(data);
    if (input != .null) {
        const other = try calldata(input);
        if (data != .null and !std.ascii.eqlIgnoreCase(bytes, other)) return error.ConflictingData;
        bytes = other;
    }
    // A misspelled or new field may be the part that matters. Never drop one silently.
    const odd = for (v.object.keys()) |k| {
        const usual = for ([_]Str{ "from", "to", "value", "data", "input", "gas", "gasLimit", "gasPrice", "maxFeePerGas", "maxPriorityFeePerGas", "nonce", "chainId", "type", "accessList", "authorizationList" }) |u| {
            if (eq(k, u)) break true;
        } else false;
        if (!usual) break true;
    } else false;
    return .{ .odd = odd, .to = try sign.address(a, text(to)), .value = if (get(v, "value") == .null) 0 else try number(get(v, "value")), .data = try std.ascii.allocLowerString(a, bytes) };
}
pub fn selector(comptime signature: Str) [8]u8 {
    const h = sign.hash(signature);
    return std.fmt.bytesToHex(h[0..4].*, .lower);
}
fn is(data: Str, comptime signature: Str) bool {
    return data.len >= 10 and eq(data[2..10], &selector(signature));
}
/// ABI word n after the selector.
pub fn word(data: Str, n: usize) !u256 {
    const at = 10 + n * 64;
    if (data.len < at + 64) return error.BadCalldata;
    return std.fmt.parseInt(u256, data[at..][0..64], 16) catch error.BadCalldata;
}
fn who(a: A, data: Str, n: usize) !Str {
    const v = try word(data, n);
    if (v >> 160 != 0) return error.BadCalldata;
    return addr(a, v);
}
pub fn addr(a: A, v: u256) !Str {
    return fmt(a, "0x{x:0>40}", .{@as(u160, @truncate(v))});
}
const Lists = struct { grants: std.ArrayList(Grant) = .empty, moves: std.ArrayList(Move) = .empty, trades: std.ArrayList(trade.Terms) = .empty, unread: u32 = 0, cancels: u32 = 0, all: bool = false, canceler: Str = "" };

fn read(a: A, out: *Lists, c: Call) !void {
    if (c.odd) out.unread += 1;
    const deal = order.read(a, c.to, c.data) catch |e| switch (e) {
        error.BadCalldata => null,
        else => return e,
    };
    if (deal) |d| {
        try out.trades.appendSlice(a, d.trades);
        out.cancels +|= d.cancels;
        out.all = out.all or d.all;
        if (d.signer.len > 0) out.canceler = d.signer;
        if (d.trades.len == 0 and c.value > 0) try out.moves.append(a, .{ .to = c.to, .amount = c.value });
        return;
    }
    if (order.mint(a, c.to, c.value, c.data) catch |e| switch (e) {
        error.BadCalldata => null,
        else => return e,
    }) |t| return out.trades.append(a, t);
    // A known router says what the ETH is for.
    const terms = trade.read(a, c.to, c.value, c.data) catch |e| switch (e) {
        error.BadCalldata => null,
        else => return e,
    };
    if (terms) |t| {
        out.unread += t.unread;
        for (t.permits) |p| try out.grants.append(a, .{ .kind = .permit2, .token = p.token, .spender = p.spender, .amount = p.amount, .expires = p.expires });
        return out.trades.append(a, t);
    }
    if (deposit(a, c) catch |e| switch (e) {
        error.BadCalldata => null,
        else => return e,
    }) |m| return out.moves.append(a, m);
    if (c.value > 0) try out.moves.append(a, .{ .to = c.to, .amount = c.value });
    if (c.data.len == 2) return;
    readData(a, out, c) catch |e| switch (e) {
        error.BadCalldata => out.unread += 1,
        else => return e,
    };
}
/// Money that leaves for something outside this request. The caller is credited when the first word is zero.
fn deposit(a: A, c: Call) !?Move {
    if (eq(c.to, relay)) {
        const eth = is(c.data, "depositNative(address,bytes32)") and c.value > 0;
        if (!eth and !(is(c.data, "depositErc20(address,address,uint256,bytes32)") and c.value == 0)) return null;
        _ = try word(c.data, if (eth) 1 else 3);
        const whom = try who(a, c.data, 0);
        return .{ .token = if (eth) "" else try who(a, c.data, 1), .to = relay, .amount = if (eth) c.value else try word(c.data, 2), .why = .bridge, .credit = if (eq(whom, zero)) "" else whom };
    }
    if (!eq(c.to, beacon) or !is(c.data, "deposit(bytes,bytes,bytes,bytes32)") or c.data.len % 2 != 0) return null;
    const bytes = try a.alloc(u8, c.data.len / 2 - 1);
    _ = std.fmt.hexToBytes(bytes, c.data[2..]) catch return null;
    const to = (try (trade.Abi{ .b = bytes[4..] }).bytes(1)).b;
    if (to.len != 32) return error.BadCalldata;
    const v = std.mem.readInt(u256, to[0..32], .big);
    // The first byte is the kind. Kinds 1 and 2 name an address. Kind 0 is the hash of a key.
    const kind = v >> 248;
    return .{ .to = beacon, .amount = c.value, .why = .stake, .credit = if ((kind == 1 or kind == 2) and (v << 8) >> 168 == 0) try addr(a, v) else zero };
}
/// The calls in a batch that a smart account sends to itself: ERC-7821 `execute`, or the older `executeBatch`.
fn own_batch(a: A, c: Call) !?[]const Call {
    const modern = is(c.data, "execute(bytes32,bytes)");
    if (!modern and !is(c.data, "executeBatch((address,uint256,bytes)[])")) return null;
    if (c.data.len % 2 != 0) return null;
    const bytes = try a.alloc(u8, c.data.len / 2 - 1);
    _ = std.fmt.hexToBytes(bytes, c.data[2..]) catch return null;
    const args = trade.Abi{ .b = bytes[4..] };
    return unpack(a, c.to, args, modern) catch |e| switch (e) {
        error.BadCalldata => null,
        else => return e,
    };
}
fn unpack(a: A, self: Str, args: trade.Abi, modern: bool) !?[]const Call {
    // The first byte of the mode asks for a batch. The second one is zero when any failure stops all of it.
    if (modern and try args.word(0) >> 240 != 0x0100) return null;
    const list, const n = try (if (modern) try args.bytes(1) else args).array(0);
    if (n == 0 or n > 16) return null;
    const out = try a.alloc(Call, n);
    for (out, 0..) |*x, i| {
        const one = try list.at(i);
        const to = try one.who(a, 0);
        x.* = .{ .to = if (eq(to, zero)) self else to, .value = try one.word(1), .data = try fmt(a, "0x{x}", .{(try one.bytes(2)).b}) };
    }
    return out;
}
fn readData(a: A, out: *Lists, c: Call) !void {
    const d = c.data;
    if (is(d, "approve(address,uint256)") or is(d, "increaseAllowance(address,uint256)")) {
        // The same bytes approve one NFT. The rehearsal tells them apart from the emitted event.
        try out.grants.append(a, .{ .kind = .erc20, .token = c.to, .spender = try who(a, d, 0), .amount = try word(d, 1), .adds = !is(d, "approve(address,uint256)") });
    } else if (is(d, "setApprovalForAll(address,bool)")) {
        const on = try word(d, 1);
        if (on > 1) return error.BadCalldata;
        try out.grants.append(a, .{ .kind = .collection, .token = c.to, .spender = try who(a, d, 0), .amount = on });
    } else if (is(d, "approve(address,address,uint160,uint48)") and eq(c.to, permit2)) {
        const amount = try word(d, 2);
        const until = try word(d, 3);
        if (amount >> 160 != 0 or until >> 48 != 0) return error.BadCalldata;
        try out.grants.append(a, .{ .kind = .permit2, .token = try who(a, d, 0), .spender = try who(a, d, 1), .amount = amount, .expires = @intCast(until) });
    } else if (is(d, "transfer(address,uint256)")) {
        try out.moves.append(a, .{ .token = c.to, .to = try who(a, d, 0), .amount = try word(d, 1) });
    } else if (is(d, "transferFrom(address,address,uint256)")) {
        try out.moves.append(a, .{ .token = c.to, .from = try who(a, d, 0), .to = try who(a, d, 1), .amount = try word(d, 2), .either = true });
    } else if (is(d, "safeTransferFrom(address,address,uint256)") or is(d, "safeTransferFrom(address,address,uint256,bytes)")) {
        try out.moves.append(a, .{ .token = c.to, .from = try who(a, d, 0), .to = try who(a, d, 1), .amount = 1, .id = try word(d, 2) });
    } else if (is(d, "safeTransferFrom(address,address,uint256,uint256,bytes)")) {
        try out.moves.append(a, .{ .token = c.to, .from = try who(a, d, 0), .to = try who(a, d, 1), .amount = try word(d, 3), .id = try word(d, 2) });
    } else if (is(d, "safeBatchTransferFrom(address,address,uint256[],uint256[],bytes)")) {
        const bytes = try a.alloc(u8, d.len / 2 - 1);
        _ = std.fmt.hexToBytes(bytes, d[2..]) catch return error.BadCalldata;
        const args = trade.Abi{ .b = bytes[4..] };
        const ids, const n = try args.array(2);
        const counts, const m = try args.array(3);
        if (n == 0 or n != m or n > 16) return error.BadCalldata;
        for (0..n) |i| try out.moves.append(a, .{ .token = c.to, .from = try who(a, d, 0), .to = try who(a, d, 1), .amount = try counts.word(i), .id = try ids.word(i) });
    } else if (is(d, "deposit()") and eq(c.to, sign.weth)) {
        // The ETH movement is already listed. WETH comes back one for one.
    } else if (is(d, "withdraw(uint256)") and eq(c.to, sign.weth)) {
        // WETH burns the sender's own balance, so it needs no approval.
        const amount = try word(d, 0);
        try out.trades.append(a, .{ .router = c.to, .own = true, .pays = try a.dupe(trade.Pay, &.{.{ .token = sign.weth, .most = amount }}), .gains = try a.dupe(trade.Gain, &.{.{ .token = "", .least = amount }}) });
    } else out.unread += 1;
}

pub fn parse(a: A, source: Str) !Request {
    const s = std.mem.trim(u8, source, " \t\r\n");
    if (s.len == 0 or s.len > 1024 * 1024) return error.NotARequest;
    if (s[0] != '{' and s[0] != '[') return pair(a, s);
    return request(a, rpc.parse(a, s) catch return error.NotARequest, 0);
}
/// Wallets show the contract, the hex data and often an ETH amount as separate values. Accept them in any order.
fn pair(a: A, s: Str) !Request {
    var to: Str = "";
    var data: Str = "";
    var value: ?u128 = null;
    var parts = std.mem.tokenizeAny(u8, s, " \t\r\n,;");
    while (parts.next()) |x| {
        if (std.ascii.eqlIgnoreCase(x, "ETH") and value != null) continue;
        if (std.ascii.isDigit(x[0]) and !std.mem.startsWith(u8, x, "0x") and value == null) {
            value = sign.amount(x) catch return error.NotARequest;
            continue;
        }
        if (!std.mem.startsWith(u8, x, "0x")) return error.NotARequest;
        if (x.len == 42 and to.len == 0) to = x else if (x.len != 42 and data.len == 0) data = x else return error.NotARequest;
    }
    if (to.len == 0) return error.OnlyData;
    if (data.len == 0) return error.OnlyAddress;
    return request(a, try rpc.parse(a, try rpc.json(a, .{ .to = to, .data = data, .value = try fmt(a, "0x{x}", .{value orelse 0}) })), 0);
}
fn account(v: V) bool {
    return v == .string and v.string.len == 42 and std.mem.startsWith(u8, v.string, "0x");
}
fn request(a: A, v: V, depth: u8) !Request {
    if (depth > 4) return error.NotARequest;
    if (v == .array) {
        if (v.array.items.len == 0) return error.NotARequest;
        // Typed data requests list the account first.
        const at: usize = if (v.array.items.len > 1 and account(v.array.items[0])) 1 else 0;
        var r = try request(a, v.array.items[at], depth + 1);
        // A wallet reads one request. Anything after it must not vanish from the explanation.
        for (v.array.items[at + 1 ..]) |x| if (x != .null and !account(x)) {
            r.unread += 1;
        };
        // A signed swap does not say who signs it. The address next to it does.
        if (at == 1 and r.typed != null and r.typed.? == .order and r.from.len == 0) r.from = try sign.address(a, text(v.array.items[0]));
        return r;
    }
    if (v == .string) return request(a, rpc.parse(a, v.string) catch return error.NotARequest, depth + 1);
    if (v != .object) return error.NotARequest;
    const method = field(v, "method");
    if (method.len > 0) {
        if (eq(method, "eth_sign")) return error.BlindSignature;
        for ([_]Str{ "eth_sendTransaction", "eth_signTransaction", "wallet_sendCalls", "eth_signTypedData_v4", "eth_signTypedData_v3" }) |m| {
            if (eq(method, m)) return request(a, get(v, "params"), depth + 1);
        }
        return .{ .type_name = try clean(a, method, 40), .unread = 1 };
    }
    if (get(v, "primaryType") != .null) return typed(a, v);
    try chain(get(v, "chainId"));
    var out = Lists{};
    var calls: std.ArrayList(Call) = .empty;
    const auth = get(v, "authorizationList");
    if (auth != .null and auth != .array) return error.NotARequest;
    for (rpc.list(auth)) |item| {
        // Zero is valid on every chain, including this one.
        if (try number(get(item, "chainId")) > 1) {
            out.unread += 1;
            continue;
        }
        try out.grants.append(a, .{ .kind = .delegate, .spender = try sign.address(a, field(item, "address")), .amount = 1 });
    }
    if (get(v, "calls") == .array) {
        const items = rpc.list(get(v, "calls"));
        // A batch with its own destination could be read two ways.
        if (get(v, "to") != .null or get(v, "data") != .null) out.unread += 1;
        if (items.len == 0) return error.NotARequest;
        if (items.len > 16) return error.TooManyCalls;
        for (items) |item| {
            if (get(item, "authorizationList") != .null) out.unread += 1;
            try calls.append(a, try call(a, item));
        }
    } else {
        try calls.append(a, try call(a, v));
    }
    const from = get(v, "from");
    var sender = if (from == .null) "" else try sign.address(a, text(from));
    // A smart account sends a batch to itself. The sender is then the account, even when nobody says so.
    const inside: []const Call = if (calls.items.len == 1 and (sender.len == 0 or eq(sender, calls.items[0].to))) try own_batch(a, calls.items[0]) orelse &.{} else &.{};
    if (inside.len > 0) sender = calls.items[0].to;
    // A batch can hold more than the order, so only a lone call is read as one.
    if (calls.items.len == 1 and out.grants.items.len == 0 and out.unread == 0) {
        const c = calls.items[0];
        if (try order.sells(a, c.to, c.value, c.data)) |orders| return .{ .from = sender, .calls = calls.items, .checker = order.flow, .orders = orders };
    }
    for (if (inside.len > 0) inside else calls.items) |c| try read(a, &out, c);
    var grants: std.ArrayList(Grant) = .empty;
    var replaced: std.ArrayList(Grant) = .empty;
    for (out.grants.items, 1..) |g, i| {
        const again = for (out.grants.items[i..]) |h| {
            if ((g.kind == .erc20 or g.kind == .collection) and h.kind == g.kind and !h.adds and eq(h.token, g.token) and eq(h.spender, g.spender)) break true;
        } else false;
        try (if (again) &replaced else &grants).append(a, g);
    }
    return .{ .from = sender, .calls = calls.items, .inside = inside, .grants = grants.items, .replaced = replaced.items, .moves = out.moves.items, .trades = out.trades.items, .cancels = out.cancels, .cancels_all = out.all, .canceler = out.canceler, .unread = out.unread };
}

const Field = struct { Str, Str };
fn matches(types: V, name: Str, want: []const Field, more: bool) bool {
    const have = rpc.list(get(types, name));
    if (have.len < want.len or (!more and have.len != want.len)) return false;
    for (want, have[0..want.len]) |w, h| if (!eq(field(h, "name"), w[0]) or !eq(field(h, "type"), w[1])) return false;
    return true;
}
const details = [_]Field{ .{ "token", "address" }, .{ "amount", "uint160" }, .{ "expiration", "uint48" }, .{ "nonce", "uint48" } };
const permitted = [_]Field{ .{ "token", "address" }, .{ "amount", "uint256" } };
fn typed(a: A, v: V) !Request {
    const domain = get(v, "domain");
    try chain(get(domain, "chainId"));
    const types = get(v, "types");
    const m = get(v, "message");
    const primary = field(v, "primaryType");
    const name = try clean(a, primary, 40);
    const blank = Request{ .typed = .unread, .type_name = name, .unread = 1 };
    if (m != .object or types != .object) return error.BadTypedData;
    const target = field(domain, "verifyingContract");
    if (!sign.validHex(target, 20)) return blank;
    const checker = try sign.address(a, target);
    if (try order.typed(a, v)) |orders| {
        for (orders[1..]) |o| if (!eq(o.signer, orders[0].signer)) return error.TwoSigners;
        return .{ .typed = .order, .type_name = name, .checker = if (orders[0].filler.len > 0) orders[0].filler else checker, .from = orders[0].signer, .orders = orders };
    }
    var out: std.ArrayList(Grant) = .empty;
    var result = Request{ .type_name = name, .checker = checker };
    if (eq(primary, "Permit") and matches(types, "Permit", &.{ .{ "owner", "address" }, .{ "spender", "address" }, .{ "value", "uint256" }, .{ "nonce", "uint256" }, .{ "deadline", "uint256" } }, false)) {
        result.typed = .permit;
        result.from = try sign.address(a, field(m, "owner"));
        result.nonce = try number(get(m, "nonce"));
        try out.append(a, .{ .kind = .erc20, .signed = true, .token = checker, .spender = try sign.address(a, field(m, "spender")), .amount = try number(get(m, "value")), .deadline = try number(get(m, "deadline")) });
    } else if (eq(primary, "Permit") and matches(types, "Permit", &.{ .{ "holder", "address" }, .{ "spender", "address" }, .{ "nonce", "uint256" }, .{ "expiry", "uint256" }, .{ "allowed", "bool" } }, false)) {
        const allowed = get(m, "allowed");
        if (allowed != .bool) return error.BadTypedData;
        const expiry = try number(get(m, "expiry"));
        result.typed = .dai;
        result.from = try sign.address(a, field(m, "holder"));
        result.nonce = try number(get(m, "nonce"));
        // DAI reads an expiry of zero as no deadline.
        try out.append(a, .{ .kind = .erc20, .signed = true, .token = checker, .spender = try sign.address(a, field(m, "spender")), .amount = if (allowed.bool) max else 0, .deadline = if (expiry == 0) max else expiry });
    } else if (!eq(checker, permit2)) {
        return blank;
    } else if ((eq(primary, "PermitSingle") and matches(types, "PermitSingle", &.{ .{ "details", "PermitDetails" }, .{ "spender", "address" }, .{ "sigDeadline", "uint256" } }, false) or
        eq(primary, "PermitBatch") and matches(types, "PermitBatch", &.{ .{ "details", "PermitDetails[]" }, .{ "spender", "address" }, .{ "sigDeadline", "uint256" } }, false)) and matches(types, "PermitDetails", &details, false))
    {
        const list = get(m, "details");
        const one = [_]V{list};
        for (if (list == .array) list.array.items else &one) |d| {
            const amount = try number(get(d, "amount"));
            const until = try number(get(d, "expiration"));
            if (amount >> 160 != 0 or until >> 48 != 0) return error.BadTypedData;
            try out.append(a, .{ .kind = .permit2, .signed = true, .token = try sign.address(a, field(d, "token")), .spender = try sign.address(a, field(m, "spender")), .amount = amount, .expires = @intCast(until), .deadline = try number(get(m, "sigDeadline")) });
        }
        // Only a single permit can be replayed step by step.
        if (list != .array) {
            result.typed = .permit2;
            result.nonce = try number(get(list, "nonce"));
        } else result.typed = .unread;
    } else if (std.mem.endsWith(u8, primary, "TransferFrom") and matches(types, "TokenPermissions", &permitted, false)) {
        const batch = [_]Field{ .{ "permitted", "TokenPermissions[]" }, .{ "spender", "address" }, .{ "nonce", "uint256" }, .{ "deadline", "uint256" } };
        var single = batch;
        single[0][1] = "TokenPermissions";
        const list = get(m, "permitted");
        if (!matches(types, primary, if (list == .array) &batch else &single, true)) return blank;
        const one = [_]V{list};
        for (if (list == .array) list.array.items else &one) |p| {
            try out.append(a, .{ .kind = .transfer_once, .signed = true, .token = try sign.address(a, field(p, "token")), .spender = try sign.address(a, field(m, "spender")), .amount = try number(get(p, "amount")), .deadline = try number(get(m, "deadline")) });
        }
        // A witness binds the transfer to an order that Field does not read.
        const plain = list != .array and eq(primary, "PermitTransferFrom") and rpc.list(get(types, primary)).len == 4;
        result.typed = if (plain) .transfer_once else .unread;
        result.unread = if (std.mem.indexOf(u8, primary, "Witness") != null) 1 else 0;
        result.nonce = try number(get(m, "nonce"));
    } else return blank;
    if (out.items.len == 0) return error.BadTypedData;
    result.grants = out.items;
    return result;
}

/// Names come from strangers. Keep plain ASCII so they cannot rearrange or imitate the screen.
pub fn clean(a: A, s: Str, most: usize) !Str {
    return cleaner(a, s, most, "");
}
pub fn cleaner(a: A, s: Str, most: usize, also: Str) !Str {
    var out: std.ArrayList(u8) = .empty;
    for (s) |x| {
        if (out.items.len == most) break;
        try out.append(a, if (std.ascii.isAlphanumeric(x) or std.mem.indexOfScalar(u8, " ._-+$", x) != null or std.mem.indexOfScalar(u8, also, x) != null) x else '?');
    }
    const t = std.mem.trim(u8, out.items, " ");
    return if (t.len == 0) "unnamed" else t;
}
/// Rewrite the amount in the only approval call. Everything else in the request stays byte for byte.
pub fn limit(a: A, r: Request, amount: u256) !Str {
    if (r.calls.len != 1 or r.grants.len != 1) return error.NothingToLimit;
    const d = r.calls[0].data;
    const at: usize = if (is(d, "approve(address,uint256)") or is(d, "increaseAllowance(address,uint256)")) 1 else if (is(d, "approve(address,address,uint160,uint48)")) 2 else return error.NothingToLimit;
    if (r.unread > 0) return error.UnreadPart;
    if (d.len < 10 + at * 64 + 64) return error.NothingToLimit;
    if (at == 2 and amount >> 160 != 0) return error.InvalidAmount;
    const from = 10 + at * 64;
    const data = try fmt(a, "{s}{x:0>64}{s}", .{ d[0..from], amount, d[from + 64 ..] });
    return rpc.json(a, .{ .to = r.calls[0].to, .value = try fmt(a, "0x{x}", .{r.calls[0].value}), .data = data });
}

fn hexWord(comptime address: Str) *const [64]u8 {
    return repeat("0", 24) ++ address[2..42];
}
test "published selectors" {
    try std.testing.expectEqualStrings("095ea7b3", &selector("approve(address,uint256)"));
    try std.testing.expectEqualStrings("a22cb465", &selector("setApprovalForAll(address,bool)"));
    try std.testing.expectEqualStrings("87517c45", &selector("approve(address,address,uint160,uint48)"));
    try std.testing.expectEqualStrings("39509351", &selector("increaseAllowance(address,uint256)"));
    try std.testing.expectEqualStrings("a9059cbb", &selector("transfer(address,uint256)"));
}
test "every request wrapper reads the same approval" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tx = "{\"to\":\"" ++ usdc ++ "\",\"data\":\"0x095ea7b3" ++ hexWord(router) ++ repeat("f", 64) ++ "\"}";
    for ([_]Str{ example, tx, "[" ++ tx ++ "]", "{\"method\":\"wallet_sendCalls\",\"params\":[{\"chainId\":\"0x1\",\"calls\":[" ++ tx ++ "]}]}" }) |source| {
        const r = try parse(a, source);
        try std.testing.expectEqual(1, r.grants.len);
        try std.testing.expectEqual(Kind.erc20, r.grants[0].kind);
        try std.testing.expectEqualStrings(router, r.grants[0].spender);
        try std.testing.expectEqual(max, r.grants[0].amount);
        try std.testing.expectEqual(0, r.unread);
    }
}
test "hostile and unreadable requests are refused or marked unread" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const start = "{\"to\":\"" ++ usdc ++ "\",";
    const approve = "0x095ea7b3" ++ hexWord(router) ++ repeat("0", 63) ++ "1";
    try std.testing.expectError(error.ConflictingData, parse(a, start ++ "\"data\":\"" ++ approve ++ "\",\"input\":\"0x\"}"));
    try std.testing.expectError(error.OtherChain, parse(a, start ++ "\"chainId\":\"0x2105\"}"));
    try std.testing.expectError(error.NotARequest, parse(a, start ++ "\"data\":\"0x\",\"data\":\"" ++ approve ++ "\"}"));
    try std.testing.expectError(error.NoDestination, parse(a, "{\"data\":\"0x6000\"}"));
    try std.testing.expectError(error.BlindSignature, parse(a, "{\"method\":\"eth_sign\",\"params\":[]}"));
    try std.testing.expectError(error.BadQuantity, parse(a, start ++ "\"value\":\"-1\"}"));
    try std.testing.expectError(error.BadQuantity, parse(a, start ++ "\"value\":1.5}"));
    try std.testing.expectEqual(1, (try parse(a, start ++ "\"date\":\"" ++ approve ++ "\"}")).unread);
    for ([_]Str{ "0x095ea7b3", "0x095ea7b3" ++ hexWord(router), "0x095ea7b3" ++ repeat("f", 128), "0xdeadbeef", "0x00" }) |data| {
        const r = try parse(a, try std.mem.concat(a, u8, &.{ start, "\"data\":\"", data, "\"}" }));
        try std.testing.expectEqual(1, r.unread);
        try std.testing.expectEqual(0, r.grants.len);
    }
}
test "nothing after the first request disappears" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = "{\"to\":\"" ++ usdc ++ "\"}";
    const approve = "{\"to\":\"" ++ usdc ++ "\",\"data\":\"0x095ea7b3" ++ hexWord(router) ++ repeat("f", 64) ++ "\"}";
    const delegate = "\"authorizationList\":[{\"chainId\":\"0x5\",\"address\":\"" ++ router ++ "\"}]";
    for ([_]Str{
        "[" ++ plain ++ "," ++ approve ++ "]",
        "{\"method\":\"eth_sendTransaction\",\"params\":[" ++ plain ++ "," ++ approve ++ "]}",
        "{\"calls\":[{\"to\":\"" ++ usdc ++ "\"," ++ delegate ++ "}]}",
        "{\"to\":\"" ++ usdc ++ "\"," ++ delegate ++ "}",
        "{\"to\":\"" ++ usdc ++ "\",\"data\":\"0x095ea7b3\",\"calls\":[" ++ plain ++ "]}",
    }) |source| try std.testing.expect((try parse(a, source)).unread > 0);
    const both = try parse(a, "{\"calls\":[" ++ plain ++ "],\"authorizationList\":[{\"chainId\":0,\"address\":\"" ++ router ++ "\"}]}");
    try std.testing.expectEqual(Kind.delegate, both.grants[0].kind);
}
test "the contract and data that a wallet shows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = "0x095ea7b3" ++ hexWord(router) ++ repeat("f", 64);
    for ([_]Str{ usdc ++ " " ++ data, data ++ "\n" ++ usdc, usdc ++ ", " ++ data }) |source| try std.testing.expectEqual(max, (try parse(a, source)).grants[0].amount);
    try std.testing.expectError(error.OnlyData, parse(a, data));
    try std.testing.expectError(error.OnlyAddress, parse(a, usdc));
    for ([_]Str{ usdc ++ " " ++ data ++ " 0.25 ETH", "0.25 " ++ usdc ++ " " ++ data }) |source| try std.testing.expectEqual(250_000_000_000_000_000, (try parse(a, source)).calls[0].value);
    for ([_]Str{ " 1 2", " ETH", " 1,5", " 1e3", " -1" }) |tail| try std.testing.expectError(error.NotARequest, parse(a, try std.mem.concat(a, u8, &.{ usdc, " ", data, tail })));
    try std.testing.expectError(error.NotARequest, parse(a, usdc ++ " " ++ router ++ " " ++ data));
    try std.testing.expectError(error.NotARequest, parse(a, "approve everything"));
}
test "the swap example leaves a permission that outlasts the swap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try parse(arena.allocator(), try swapAt(arena.allocator(), 1_800_000_000));
    try std.testing.expectEqual(0, r.unread);
    try std.testing.expectEqual(1, r.trades.len);
    try std.testing.expectEqual(100_000_000, r.trades[0].pays[0].most);
    try std.testing.expectEqual(99_000_000, r.trades[0].gains[0].least.?);
    try std.testing.expectEqual(Kind.permit2, r.grants[0].kind);
    try std.testing.expectEqual(1_800_000_000 + 30 * 86400, r.grants[0].expires);
}
test "typed data: permit, DAI, Permit2 and changed fields" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const owner = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf";
    const permit = "{\"primaryType\":\"Permit\",\"domain\":{\"chainId\":1,\"verifyingContract\":\"" ++ usdc ++ "\"},\"types\":{\"Permit\":[{\"name\":\"owner\",\"type\":\"address\"},{\"name\":\"spender\",\"type\":\"address\"},{\"name\":\"value\",\"type\":\"uint256\"},{\"name\":\"nonce\",\"type\":\"uint256\"},{\"name\":\"deadline\",\"type\":\"uint256\"}]},\"message\":{\"owner\":\"" ++ owner ++ "\",\"spender\":\"" ++ router ++ "\",\"value\":\"115792089237316195423570985008687907853269984665640564039457584007913129639935\",\"nonce\":0,\"deadline\":\"1800000000\"}}";
    const r = try parse(a, permit);
    try std.testing.expectEqual(Typed.permit, r.typed.?);
    try std.testing.expectEqual(max, r.grants[0].amount);
    try std.testing.expect(r.grants[0].signed and r.grants[0].expires == 0);
    // Wallet requests carry typed data as a string after the account.
    const wrapped = try rpc.json(a, .{ .method = "eth_signTypedData_v4", .params = .{ owner, permit } });
    try std.testing.expectEqual(Typed.permit, (try parse(a, wrapped)).typed.?);
    const changed = try std.mem.replaceOwned(u8, a, permit, "\"value\",\"type\":\"uint256\"", "\"value\",\"type\":\"uint128\"");
    const other = try parse(a, changed);
    try std.testing.expectEqual(Typed.unread, other.typed.?);
    try std.testing.expectEqual(1, other.unread);
    const single = "{\"primaryType\":\"PermitSingle\",\"domain\":{\"name\":\"Permit2\",\"chainId\":1,\"verifyingContract\":\"" ++ permit2 ++ "\"},\"types\":{\"PermitSingle\":[{\"name\":\"details\",\"type\":\"PermitDetails\"},{\"name\":\"spender\",\"type\":\"address\"},{\"name\":\"sigDeadline\",\"type\":\"uint256\"}],\"PermitDetails\":[{\"name\":\"token\",\"type\":\"address\"},{\"name\":\"amount\",\"type\":\"uint160\"},{\"name\":\"expiration\",\"type\":\"uint48\"},{\"name\":\"nonce\",\"type\":\"uint48\"}]},\"message\":{\"details\":{\"token\":\"" ++ usdc ++ "\",\"amount\":\"5\",\"expiration\":\"1900000000\",\"nonce\":\"3\"},\"spender\":\"" ++ router ++ "\",\"sigDeadline\":\"1800000000\"}}";
    const p = try parse(a, single);
    try std.testing.expectEqual(Typed.permit2, p.typed.?);
    try std.testing.expectEqual(1900000000, p.grants[0].expires);
    try std.testing.expectEqual(3, p.nonce);
    // The same message checked by a contract that only looks like Permit2.
    const fake = try std.mem.replaceOwned(u8, a, single, permit2, router);
    try std.testing.expectEqual(Typed.unread, (try parse(a, fake)).typed.?);
}
test "a limit changes only the amount" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parse(a, example);
    const next = try parse(a, try limit(a, r, 100_000_000));
    try std.testing.expectEqual(100_000_000, next.grants[0].amount);
    try std.testing.expectEqualStrings(r.grants[0].spender, next.grants[0].spender);
    try std.testing.expectEqualStrings(r.calls[0].data[0..74], next.calls[0].data[0..74]);
    try std.testing.expectError(error.NothingToLimit, limit(a, try parse(a, "{\"to\":\"" ++ usdc ++ "\"}"), 1));
    // One readable delegation beside a truncated approval once sliced past the end of the calldata.
    const short = "{\"authorizationList\":[{\"chainId\":\"0x0\",\"address\":\"" ++ router ++ "\"}],\"to\":\"" ++ usdc ++ "\",\"data\":\"0x095ea7b3\"}";
    try std.testing.expectError(error.UnreadPart, limit(a, try parse(a, short), 1));
}
test "arbitrary bytes never crash the reader" {
    var prng = std.Random.DefaultPrng.init(0xF1E1D);
    const r = prng.random();
    for (0..3000) |_| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const source = try a.dupe(u8, example);
        for (0..r.intRangeAtMost(usize, 1, 6)) |_| source[r.uintLessThan(usize, source.len)] = r.int(u8);
        const got = parse(a, source) catch continue;
        // A damaged request may not lose its permission silently.
        try std.testing.expect(got.grants.len + got.unread > 0);
    }
}
