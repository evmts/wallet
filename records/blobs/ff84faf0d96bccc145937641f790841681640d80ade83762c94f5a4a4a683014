//! Read what a marketplace order gives away and what it must bring. Bytes only: no network, keys or storage.
//!
//! Seaport enforces every signed term exactly. The person who signs waits. Anyone who accepts the order moves the
//! assets, at any moment until the end date.
const std = @import("std");
const rpc = @import("rpc.zig");
const sign = @import("sign.zig");
const trade = @import("trade.zig");
const A = std.mem.Allocator;
const V = std.json.Value;
const Str = []const u8;
const eq = rpc.eq;
const Abi = trade.Abi;
const none = "0x0000000000000000000000000000000000000000";

pub const Kind = enum(u8) { eth, token, item, items, any_item, any_items };
/// `least` and `most` differ when the amount changes over time.
pub const Item = struct {
    kind: Kind,
    token: Str,
    id: u256 = 0,
    least: u256,
    most: u256,
    to: Str = "",
    pub fn unique(i: Item) bool {
        return @backingInt(i.kind) >= @backingInt(Kind.item);
    }
};
pub const Order = struct {
    signer: Str,
    gives: []const Item,
    gets: []const Item,
    start: u256,
    end: u256,
    /// The contract that may move the signer's assets.
    mover: Str,
    /// The contract that must approve whoever accepts. Empty when anyone can.
    zone: Str = "",
};
pub const Market = struct { address: Str, name: Str, version: Str };
/// Checked against `information()` of each contract, and the conduit against its controller, on 28 December 2026.
pub const markets = [_]Market{
    .{ .address = "0x0000000000000068f116a894984e2db1123eb395", .name = "Seaport 1.6", .version = "1.6" },
    .{ .address = "0x00000000000000adc04c56bf30ac9d3c0aaf14dc", .name = "Seaport 1.5", .version = "1.5" },
};
pub const conduit = "0x1e0049783f008a0085193e00003d00cd54003c71";
/// The zone of nearly every OpenSea order. It calls itself `OpenSeaSignedZone` in `getSeaportMetadata()`.
pub const zone = "0x000056f7000000ece9003ca63978907a00ffd100";
pub fn market(address: Str) ?Market {
    for (markets) |m| if (eq(m.address, address)) return m;
    return null;
}

/// What a call to the market does.
pub const Read = struct {
    trades: []const trade.Terms = &.{},
    /// Orders that this call ends, and who signed them.
    cancels: u32 = 0,
    all: bool = false,
    signer: Str = "",
};
const E = error{ BadCalldata, OutOfMemory };

pub fn read(a: A, to: Str, data: Str) E!?Read {
    const m = market(to) orelse return null;
    if (data.len < 10 or data.len % 2 != 0) return null;
    const bytes = try a.alloc(u8, data.len / 2 - 1);
    _ = std.fmt.hexToBytes(bytes, data[2..]) catch return error.BadCalldata;
    const args = Abi{ .b = bytes[4..] };
    const params = "(address,address,(uint8,address,uint256,uint256,uint256)[],(uint8,address,uint256,uint256,uint256,address)[],uint8,uint256,uint256,bytes32,uint256,bytes32,uint256)";
    if (is(bytes, "incrementCounter()")) return .{ .all = true };
    if (is(bytes, "cancel(" ++ params ++ "[])")) {
        const list, const n = try args.array(0);
        if (n == 0) return error.BadCalldata;
        const first = try order(a, m, try list.at(0));
        for (1..n) |i| if (!eq((try order(a, m, try list.at(i))).signer, first.signer)) return error.BadCalldata;
        return .{ .cancels = @intCast(n), .signer = first.signer };
    }
    if (is(bytes, "fulfillOrder((" ++ params ++ ",bytes),bytes32)")) {
        const x = try args.at(0);
        return .{ .trades = try a.dupe(trade.Terms, &.{try take(a, m, try order(a, m, try x.at(0)), try args.word(1), "", 1, 1)}) };
    }
    if (is(bytes, "fulfillAdvancedOrder((" ++ params ++ ",uint120,uint120,bytes,bytes),(uint256,uint8,uint256,uint256,bytes32[])[],bytes32,address)")) {
        const x = try args.at(0);
        const to_ = try args.who(a, 3);
        var o = try order(a, m, try x.at(0));
        try pick(a, &o, args, 0);
        return .{ .trades = try a.dupe(trade.Terms, &.{try take(a, m, o, try args.word(2), if (eq(to_, none)) "" else to_, try x.word(1), try x.word(2))}) };
    }
    if (is(bytes, "fulfillAvailableAdvancedOrders((" ++ params ++ ",uint120,uint120,bytes,bytes)[],(uint256,uint8,uint256,uint256,bytes32[])[],(uint256,uint256)[][],(uint256,uint256)[][],bytes32,address,uint256)")) {
        const list, const n = try args.array(0);
        if (n == 0) return error.BadCalldata;
        const to_ = try args.who(a, 5);
        const out = try a.alloc(trade.Terms, n);
        for (out, 0..) |*t, i| {
            const x = try list.at(i);
            var o = try order(a, m, try x.at(0));
            try pick(a, &o, args, i);
            t.* = try take(a, m, o, try args.word(4), if (eq(to_, none)) "" else to_, try x.word(1), try x.word(2));
            t.maybe = true;
        }
        return .{ .trades = out };
    }
    return null;
}
fn is(bytes: []const u8, comptime signature: Str) bool {
    const want = comptime blk: {
        @setEvalBranchQuota(200_000);
        var h: [32]u8 = undefined;
        std.crypto.hash.sha3.Keccak256.hash(signature, &h, .{});
        break :blk h[0..4].*;
    };
    return std.mem.eql(u8, bytes[0..4], &want);
}
fn order(a: A, m: Market, x: Abi) E!Order {
    return .{
        .signer = try x.who(a, 0),
        .gives = try items(a, x, 2, false),
        .gets = try items(a, x, 3, true),
        .start = try x.word(5),
        .end = try x.word(6),
        .mover = try mover(a, m, try x.word(9)),
    };
}
fn items(a: A, x: Abi, n: usize, named: bool) E![]const Item {
    const list, const len = try x.array(n);
    const size: usize = if (named) 6 else 5;
    const out = try a.alloc(Item, len);
    for (out, 0..) |*i, k| {
        const at = k * size;
        const kind = try list.word(at);
        if (kind > 5) return error.BadCalldata;
        const first = try list.word(at + 3);
        const last = try list.word(at + 4);
        i.* = .{ .kind = @fromBackingInt(@intCast(kind)), .token = if (kind == 0) "" else try list.who(a, at + 1), .id = try list.word(at + 2), .least = @min(first, last), .most = @max(first, last), .to = if (named) try list.who(a, at + 5) else "" };
    }
    return out;
}
/// An offer for any item of a collection says here which one it gets.
fn pick(a: A, o: *Order, args: Abi, index: usize) E!void {
    const list, const len = try args.array(1);
    for (0..len) |n| {
        const x = try list.at(n);
        const wanted = try x.word(1);
        const at = try x.small(2);
        if (wanted > 1) return error.BadCalldata;
        if (try x.word(0) != index) continue;
        const side = if (wanted == 0) &o.gives else &o.gets;
        if (at >= side.len) return error.BadCalldata;
        const copy = try a.dupe(Item, side.*);
        copy[at].kind = switch (copy[at].kind) {
            .any_item => .item,
            .any_items => .items,
            else => return error.BadCalldata,
        };
        copy[at].id = try x.word(3);
        side.* = copy;
    }
}
/// The conduit controller creates every conduit with CREATE2, so the key alone decides the address. Anybody can
/// register a key. A zero key means that the market moves the assets itself.
fn mover(a: A, m: Market, key: u256) E!Str {
    if (key == 0) return m.address;
    var b: [85]u8 = undefined;
    b[0] = 0xff;
    std.mem.writeInt(u160, b[1..21], 0x00000000f9490004c11cef243f5400493c00ad63, .big);
    std.mem.writeInt(u256, b[21..53], key, .big);
    std.mem.writeInt(u256, b[53..85], 0x023d904f2503c37127200ca07b976c3a53cc562623f67023115bf311f5805059, .big);
    var h: [32]u8 = undefined;
    std.crypto.hash.sha3.Keccak256.hash(&b, &h, .{});
    return std.fmt.allocPrint(a, "0x{x}", .{h[12..]});
}
/// Taking an order is a trade: pay everything it asks for and receive everything it gives.
fn take(a: A, m: Market, o: Order, key: u256, to: Str, part: u256, whole: u256) E!trade.Terms {
    if (part == 0 or part > whole) return error.BadCalldata;
    // Seaport refuses a call that never says which item it means. An item number of zero would be a guess.
    for ([_][]const Item{ o.gives, o.gets }) |side| for (side) |i| if (i.kind == .any_item or i.kind == .any_items) return error.BadCalldata;
    var pays: std.ArrayList(trade.Pay) = .empty;
    var goods = false;
    for (o.gets) |i| {
        goods = goods or i.unique();
        const most = try share(i.most, part, whole, true);
        for (pays.items) |*p| {
            if (!i.unique() and p.id == null and eq(p.token, i.token)) {
                p.most +|= most;
                break;
            }
        } else try pays.append(a, .{ .token = i.token, .most = most, .id = if (i.unique()) i.id else null });
    }
    const gains = try a.alloc(trade.Gain, o.gives.len);
    for (o.gives, gains) |i, *g| {
        goods = goods or i.unique();
        g.* = .{ .token = i.token, .least = try share(i.least, part, whole, false), .to = to, .id = if (i.unique()) i.id else null };
    }
    // Fees on an accepted offer come out of the same money that it pays.
    for (o.gives, gains) |i, *g| if (!i.unique()) for (pays.items) |*p| if (p.id == null and eq(p.token, i.token)) {
        const both = @min(p.most, g.least.?);
        p.most -= both;
        g.least.? -= both;
    };
    var left: usize = 0;
    for (pays.items) |p| if (p.most > 0) {
        pays.items[left] = p;
        left += 1;
    };
    pays.items.len = left;
    return .{ .router = try mover(a, m, key), .pays = pays.items, .gains = gains, .deadline = o.end, .goods = goods };
}
fn share(n: u256, part: u256, whole: u256, up: bool) E!u256 {
    const x = std.math.mulWide(u256, n, part);
    return std.math.cast(u256, (x + if (up) whole - 1 else 0) / whole) orelse error.BadCalldata;
}

const Field = struct { Str, Str };
const offer_type = [_]Field{ .{ "itemType", "uint8" }, .{ "token", "address" }, .{ "identifierOrCriteria", "uint256" }, .{ "startAmount", "uint256" }, .{ "endAmount", "uint256" } };
const order_type = [_]Field{
    .{ "offerer", "address" }, .{ "zone", "address" },       .{ "offer", "OfferItem[]" }, .{ "consideration", "ConsiderationItem[]" },
    .{ "orderType", "uint8" }, .{ "startTime", "uint256" },  .{ "endTime", "uint256" },   .{ "zoneHash", "bytes32" },
    .{ "salt", "uint256" },    .{ "conduitKey", "bytes32" }, .{ "counter", "uint256" },
};
/// The orders in a signature request. Null when the message is not exactly a Seaport order.
pub fn typed(a: A, v: V) !?[]const Order {
    const domain = rpc.get(v, "domain");
    const types = rpc.get(v, "types");
    const m = market(rpc.text(rpc.get(domain, "verifyingContract"))) orelse return null;
    const primary = rpc.text(rpc.get(v, "primaryType"));
    if (!eq(rpc.text(rpc.get(domain, "name")), "Seaport") or !eq(rpc.text(rpc.get(domain, "version")), m.version)) return null;
    if (!same(types, "OfferItem", &offer_type) or !same(types, "ConsiderationItem", &(offer_type ++ [_]Field{.{ "recipient", "address" }})) or !same(types, "OrderComponents", &order_type)) return null;
    var out: std.ArrayList(Order) = .empty;
    const message = rpc.get(v, "message");
    if (eq(primary, "OrderComponents")) try one(a, m, message, &out) else if (eq(primary, "BulkOrder")) {
        const tree = rpc.list(rpc.get(types, "BulkOrder"));
        const kind = if (tree.len == 1) rpc.text(rpc.get(tree[0], "type")) else "";
        if (tree.len != 1 or !eq(rpc.text(rpc.get(tree[0], "name")), "tree") or !std.mem.startsWith(u8, kind, "OrderComponents[2]")) return null;
        try branch(a, m, rpc.get(message, "tree"), &out, 0);
    } else return null;
    return if (out.items.len == 0) null else out.items;
}
fn same(types: V, name: Str, want: []const Field) bool {
    const have = rpc.list(rpc.get(types, name));
    if (have.len != want.len) return false;
    for (want, have) |w, h| if (!std.mem.eql(u8, rpc.text(rpc.get(h, "name")), w[0]) or !std.mem.eql(u8, rpc.text(rpc.get(h, "type")), w[1])) return false;
    return true;
}
/// A bulk signature is a tree. Its unused places hold empty orders.
fn branch(a: A, m: Market, v: V, out: *std.ArrayList(Order), depth: usize) !void {
    if (v != .array) return one(a, m, v, out);
    if (v.array.items.len != 2 or depth == 24) return error.BadTypedData;
    for (v.array.items) |x| try branch(a, m, x, out, depth + 1);
}
fn one(a: A, m: Market, v: V, out: *std.ArrayList(Order)) !void {
    const gives = try listed(a, rpc.get(v, "offer"), false);
    const gets = try listed(a, rpc.get(v, "consideration"), true);
    if (gives.len == 0 and gets.len == 0) return;
    if (out.items.len == 32) return error.TooManyCalls;
    const kind = try number(rpc.get(v, "orderType"));
    if (kind > 3) return error.BadTypedData;
    _ = try number(rpc.get(v, "counter"));
    const checks = try sign.address(a, rpc.text(rpc.get(v, "zone")));
    try out.append(a, .{ .signer = try sign.address(a, rpc.text(rpc.get(v, "offerer"))), .gives = gives, .gets = gets, .start = try number(rpc.get(v, "startTime")), .end = try number(rpc.get(v, "endTime")), .mover = try mover(a, m, try number(rpc.get(v, "conduitKey"))), .zone = if (kind >= 2) checks else "" });
}
fn listed(a: A, v: V, named: bool) ![]const Item {
    if (v != .array or v.array.items.len > 64) return error.BadTypedData;
    const out = try a.alloc(Item, v.array.items.len);
    for (v.array.items, out) |x, *i| {
        const kind = try number(rpc.get(x, "itemType"));
        if (kind > 5) return error.BadTypedData;
        const first = try number(rpc.get(x, "startAmount"));
        const last = try number(rpc.get(x, "endAmount"));
        i.* = .{ .kind = @fromBackingInt(@intCast(@as(u8, @intCast(kind)))), .token = if (kind == 0) "" else try sign.address(a, rpc.text(rpc.get(x, "token"))), .id = try number(rpc.get(x, "identifierOrCriteria")), .least = @min(first, last), .most = @max(first, last), .to = if (named) try sign.address(a, rpc.text(rpc.get(x, "recipient"))) else "" };
    }
    return out;
}
/// Sites send numbers as JSON numbers, decimal text or hex text.
fn number(v: V) !u256 {
    return switch (v) {
        .integer => |n| if (n < 0) error.BadTypedData else @intCast(n),
        .number_string => |s| std.fmt.parseInt(u256, s, 10) catch error.BadTypedData,
        .string => |s| if (std.mem.startsWith(u8, s, "0x")) std.fmt.parseInt(u256, s[2..], 16) catch error.BadTypedData else std.fmt.parseInt(u256, s, 10) catch error.BadTypedData,
        else => error.BadTypedData,
    };
}
