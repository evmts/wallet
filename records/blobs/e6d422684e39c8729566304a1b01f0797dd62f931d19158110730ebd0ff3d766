//! Ethereum mainnet, constrained type-2 envelopes. Signing is only called from the native review.
const std = @import("std");
const Ecdsa = std.crypto.sign.ecdsa.EcdsaSecp256k1Sha256;
const Curve = Ecdsa.Curve;
const PQ = std.crypto.sign.mldsa.MLDSA65;
const A = std.mem.Allocator;
const Str = []const u8;
/// Keys exist only in the macOS Keychain. Other systems get the read-only parts of Field.
const native = @import("builtin").os.tag == .macos;
const service = "app.tevm.field.ethereum.v1";
extern fn SecKeychainAddGenericPassword(?*anyopaque, u32, [*]const u8, u32, [*]const u8, u32, *const anyopaque, ?*anyopaque) i32;
extern fn SecKeychainFindGenericPassword(?*anyopaque, u32, [*]const u8, u32, [*]const u8, *u32, *?[*]u8, ?*anyopaque) i32;
extern fn SecKeychainItemFreeContent(?*anyopaque, ?[*]u8) i32;
extern fn arc4random_buf(*anyopaque, usize) void;
pub const weth = "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2";
pub fn hash(bytes: Str) [32]u8 {
    var out: [32]u8 = undefined;
    std.crypto.hash.sha3.Keccak256.hash(bytes, &out, .{});
    return out;
}
pub fn hex(a: A, b: Str) !Str {
    return std.fmt.allocPrint(a, "0x{x}", .{b});
}
pub fn validHex(s: Str, n: usize) bool {
    if (s.len != 2 + 2 * n or !std.mem.startsWith(u8, s, "0x")) return false;
    for (s[2..]) |x| if (!std.ascii.isHex(x)) return false;
    return true;
}
pub fn address(a: A, s: Str) !Str {
    if (!validHex(s, 20)) return error.InvalidAddress;
    const lower = try std.ascii.allocLowerString(a, s);
    if (std.mem.eql(u8, lower, s)) return lower;
    const digest = std.fmt.bytesToHex(hash(lower[2..]), .lower);
    var mixed = false;
    for (s[2..]) |x| if (std.ascii.isLower(x)) {
        mixed = true;
        break;
    };
    if (mixed) for (s[2..], digest[0..40]) |x, h| {
        if (std.ascii.isAlphabetic(x) and (std.ascii.isUpper(x) != (h >= '8'))) return error.BadChecksum;
    };
    return lower;
}
pub fn amount(s: Str) !u128 {
    if (s.len == 0 or s.len > 40 or s[0] == '.' or s[s.len - 1] == '.') return error.InvalidAmount;
    var v: u128 = 0;
    var dot = false;
    var decimals: usize = 0;
    for (s) |x| {
        if (x == '.' and !dot) {
            dot = true;
            continue;
        }
        if (!std.ascii.isDigit(x)) return error.InvalidAmount;
        if (dot) decimals += 1;
        v = try std.math.add(u128, try std.math.mul(u128, v, 10), x - '0');
    }
    if (v == 0 or decimals > 18) return error.InvalidAmount;
    for (decimals..18) |_| v = try std.math.mul(u128, v, 10);
    return v;
}
pub fn units(a: A, v: u256, comptime digits: usize) !Str {
    const scale = comptime std.math.pow(u256, 10, digits);
    const s = try std.fmt.allocPrint(a, "{d}.{d:0>" ++ std.fmt.comptimePrint("{d}", .{digits}) ++ "}", .{ v / scale, v % scale });
    return std.mem.trimEnd(u8, std.mem.trimEnd(u8, s, "0"), ".");
}
fn publicAddress(a: A, key: Ecdsa.PublicKey) !Str {
    const b = key.p.toUncompressedSec1();
    return hex(a, hash(b[1..])[12..]);
}
pub fn create(a: A) !Str {
    if (!native) return error.KeychainNeedsMacOS;
    var seeds: [64]u8 = undefined;
    defer std.crypto.secureZero(u8, &seeds);
    arc4random_buf(&seeds, seeds.len);
    var pair = try Ecdsa.KeyPair.fromSecretKey(try .fromBytes(seeds[0..32].*));
    defer std.crypto.secureZero(u8, std.mem.asBytes(&pair));
    const addr = try publicAddress(a, pair.public_key);
    if (SecKeychainAddGenericPassword(null, service.len, service.ptr, 42, addr.ptr, 64, &seeds, null) != 0) return error.KeychainCreate;
    return addr;
}
pub const Tx = struct {
    from: Str,
    to: Str,
    value: u128,
    nonce: u64,
    gas: u64,
    fee: u64,
    tip: u64,
    wrap: bool = false,
    pub fn data(t: Tx) Str {
        return if (t.wrap) "0xd0e30db0" else "0x";
    }
    fn encode(t: Tx, a: A, signature: ?Parts) !Str {
        if (!validHex(t.to, 20) or (t.wrap and !std.mem.eql(u8, t.to, weth)) or t.fee < t.tip or t.gas > 200000 or t.fee > 100_000_000_000 or t.gas < 21000 or t.value == 0) return error.UnsafeEnvelope;
        var dst: [20]u8 = undefined;
        _ = try std.fmt.hexToBytes(&dst, t.to[2..]);
        if (std.mem.allEqual(u8, &dst, 0)) return error.BurnAddress;
        var b: std.ArrayList(u8) = .empty;
        for ([_]u256{ 1, t.nonce, t.tip, t.fee, t.gas }) |v| try number(a, &b, v);
        try b.append(a, 0x94);
        try b.appendSlice(a, &dst);
        try number(a, &b, t.value);
        try b.appendSlice(a, if (t.wrap) "\x84\xd0\xe3\x0d\xb0" else "\x80");
        try b.append(a, 0xc0);
        if (signature) |p| for ([_]u256{ p.y, p.r, p.s }) |v| try number(a, &b, v);
        if (b.items.len >= 256) return error.BadEncoding;
        const n: u8 = @intCast(b.items.len);
        const prefix: [3]u8 = if (n < 56) .{ 2, 0xc0 + n, 0 } else .{ 2, 0xf8, n };
        return std.mem.concat(a, u8, &.{ prefix[0..if (n < 56) @as(usize, 2) else 3], b.items });
    }
    pub fn digest(t: Tx, a: A) ![32]u8 {
        return hash(try t.encode(a, null));
    }
    pub fn authorize(t: Tx, a: A) !Signed {
        if (!native) return error.KeychainNeedsMacOS;
        if (!validHex(t.from, 20)) return error.InvalidAddress;
        var len: u32 = 0;
        var ptr: ?[*]u8 = null;
        if (SecKeychainFindGenericPassword(null, service.len, service.ptr, 42, t.from.ptr, &len, &ptr, null) != 0) return error.KeychainLocked;
        const secret = ptr orelse return error.NoKey;
        defer {
            std.crypto.secureZero(u8, secret[0..len]);
            _ = SecKeychainItemFreeContent(null, secret);
        }
        if (len != 64) return error.InvalidKey;
        return sign(t, a, secret[0..64]);
    }
};
fn number(a: A, b: *std.ArrayList(u8), n: u256) !void {
    if (n > 0 and n < 128) return b.append(a, @intCast(n));
    const size: u8 = @intCast((256 - @as(u16, @clz(n)) + 7) / 8);
    var bytes: [32]u8 = undefined;
    std.mem.writeInt(u256, &bytes, n, .big);
    try b.append(a, 0x80 + size);
    try b.appendSlice(a, bytes[32 - size ..]);
}
const Parts = struct { r: u256, s: u256, y: u1 };
/// Sign a digest with a low s value and work out the recovery bit.
fn recoverable(pair: Ecdsa.KeyPair, msg: [32]u8) !Parts {
    var sig = try pair.signPrehashed(msg, null);
    const order = Curve.scalar.field_order;
    const s = std.mem.readInt(u256, &sig.s, .big);
    const low = @min(s, order - s);
    std.mem.writeInt(u256, &sig.s, low, .big);
    try sig.verifyPrehashed(msg, pair.public_key);
    // Recover the parity of R from the public verification equation, after EIP-2 normalization.
    const Scalar = Curve.scalar.Scalar;
    const inv = (try Scalar.fromBytes(sig.s, .big)).invert();
    const z = Scalar.fromBytes64(@as([32]u8, @splat(0)) ++ msg, .big);
    const r = try Scalar.fromBytes(sig.r, .big);
    const point = try Curve.mulDoubleBasePublic(Curve.basePoint, z.mul(inv).toBytes(.big), pair.public_key.p, r.mul(inv).toBytes(.big), .big);
    const compressed = point.toCompressedSec1();
    if (!std.mem.eql(u8, compressed[1..], &sig.r)) return error.UnsupportedRecoveryId;
    return .{ .r = std.mem.readInt(u256, &sig.r, .big), .s = low, .y = @truncate(compressed[0]) };
}
/// A disposable account for one rehearsal. Its key stays in memory and is never shown, stored or funded.
pub const Practice = struct {
    pair: Ecdsa.KeyPair,
    address: Str,
    pub fn init(a: A) !Practice {
        var seed: [32]u8 = undefined;
        defer std.crypto.secureZero(u8, &seed);
        arc4random_buf(&seed, seed.len);
        const pair = try Ecdsa.KeyPair.fromSecretKey(try .fromBytes(seed));
        return .{ .pair = pair, .address = try publicAddress(a, pair.public_key) };
    }
    pub fn deinit(p: *Practice) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&p.pair));
    }
    pub fn sign65(p: Practice, digest: [32]u8) ![65]u8 {
        const sig = try recoverable(p.pair, digest);
        var out: [65]u8 = undefined;
        std.mem.writeInt(u256, out[0..32], sig.r, .big);
        std.mem.writeInt(u256, out[32..64], sig.s, .big);
        out[64] = 27 + @as(u8, sig.y);
        return out;
    }
};
pub const Signed = struct { raw: Str, txid: Str, digest: Str, pubkey: Str, signature: Str };
fn sign(t: Tx, a: A, seeds: *const [64]u8) !Signed {
    var pair = try Ecdsa.KeyPair.fromSecretKey(try .fromBytes(seeds[0..32].*));
    defer std.crypto.secureZero(u8, std.mem.asBytes(&pair));
    if (!std.mem.eql(u8, t.from, try publicAddress(a, pair.public_key))) return error.WrongKey;
    const msg = try t.digest(a);
    var pq = try PQ.KeyPair.generateDeterministic(seeds[32..64].*);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&pq));
    var noise: [32]u8 = undefined;
    arc4random_buf(&noise, 32);
    const approval = try pq.signWithContext(&msg, noise, service);
    try approval.verifyWithContext(&msg, pq.public_key, service);
    const sig = try recoverable(pair, msg);
    const raw = try t.encode(a, sig);
    return .{ .raw = try hex(a, raw), .txid = try hex(a, &hash(raw)), .digest = try hex(a, &msg), .pubkey = try hex(a, &pq.public_key.toBytes()), .signature = try hex(a, &approval.toBytes()) };
}
pub fn verifyApproval(pubkey: Str, signature: Str, digest: Str) !void {
    var pk: [PQ.PublicKey.encoded_length]u8 = undefined;
    var sig: [PQ.Signature.encoded_length]u8 = undefined;
    var msg: [32]u8 = undefined;
    if (!validHex(pubkey, pk.len) or !validHex(signature, sig.len) or !validHex(digest, 32)) return error.InvalidApproval;
    _ = try std.fmt.hexToBytes(&pk, pubkey[2..]);
    _ = try std.fmt.hexToBytes(&sig, signature[2..]);
    _ = try std.fmt.hexToBytes(&msg, digest[2..]);
    const decoded = try PQ.Signature.fromBytes(sig);
    try decoded.verifyWithContext(&msg, try PQ.PublicKey.fromBytes(pk), service);
}
test "a practice signature recovers through the same path as a transaction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var one = try Practice.init(arena.allocator());
    defer one.deinit();
    const two = try Practice.init(arena.allocator());
    try std.testing.expect(!std.mem.eql(u8, one.address, two.address));
    const sig = try one.sign65(hash("practice"));
    try std.testing.expect(sig[64] == 27 or sig[64] == 28);
    try Ecdsa.Signature.fromBytes(sig[0..64].*).verifyPrehashed(hash("practice"), one.pair.public_key);
}
test "amount, EIP55 and transfer guardrails" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("1.000000000000000001", try units(a, try amount("1.000000000000000001"), 18));
    try std.testing.expectError(error.InvalidAmount, amount("1e9"));
    try std.testing.expectError(error.InvalidAmount, amount("1.0000000000000000001"));
    try std.testing.expectError(error.BadChecksum, address(a, "0xA0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"));
}
test "Ethereum authorization and EIP-1559 with a public test key" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var seeds: [64]u8 = @splat(0);
    seeds[31] = 1;
    var t = Tx{ .from = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf", .to = weth, .value = 1, .fee = 2000000, .tip = 100000, .gas = 45000, .nonce = 7, .wrap = true };
    const signed = try sign(t, a, &seeds);
    // ethers v6 recovered the expected signer from this Zig envelope.
    try std.testing.expectEqualStrings("0xc152f226e0c8cc6d964465321d46a4970e0e63b8ed593267b64aa4fefa568ce5", signed.digest);
    try std.testing.expectEqualStrings("0x2bc0e928fd376c329b92ee80338a8ada82c87e416f7b6ac3f2ae9a0a1a82049f", signed.txid);
    try std.testing.expectEqual(6620, signed.signature.len);
    try verifyApproval(signed.pubkey, signed.signature, signed.digest);
    const altered = try hex(a, &hash("tamper"));
    try std.testing.expectError(error.SignatureVerificationFailed, verifyApproval(signed.pubkey, signed.signature, altered));
    t.to = t.from;
    try std.testing.expectError(error.UnsafeEnvelope, t.digest(a));
}
