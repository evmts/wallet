const std = @import("std");
const Str = []const u8;
const A = std.mem.Allocator;
const Value = std.json.Value;
extern fn usleep(u32) c_int;
extern fn curl_easy_init() ?*anyopaque;
extern fn curl_easy_cleanup(*anyopaque) void;
extern fn curl_easy_setopt(*anyopaque, c_int, ...) c_int;
extern fn curl_easy_perform(*anyopaque) c_int;
extern fn curl_slist_append(?*anyopaque, [*:0]const u8) ?*anyopaque;
extern fn curl_slist_free_all(*anyopaque) void;

const Response = struct {
    a: A,
    bytes: std.ArrayList(u8) = .empty,
    fn write(p: [*]const u8, size: usize, n: usize, ctx: *Response) callconv(.c) usize {
        const len = std.math.mul(usize, size, n) catch return 0;
        if (len > 8 * 1024 * 1024 - ctx.bytes.items.len) return 0;
        ctx.bytes.appendSlice(ctx.a, p[0..len]) catch return 0;
        return len;
    }
};
pub fn eq(x: Str, y: Str) bool {
    return std.mem.eql(u8, x, y);
}
pub fn get(v: Value, k: Str) Value {
    return if (v == .object) v.object.get(k) orelse .null else .null;
}
pub fn text(v: Value) Str {
    return if (v == .string) v.string else "";
}
pub fn field(v: Value, k: Str) Str {
    return text(get(v, k));
}
pub fn list(v: Value) []const Value {
    return if (v == .array) v.array.items else &.{};
}
pub fn parse(a: A, s: Str) !Value {
    return std.json.parseFromSliceLeaky(Value, a, s, .{});
}
pub fn json(a: A, data: anytype) !Str {
    return std.json.Stringify.valueAlloc(a, data, .{});
}
pub fn quantity(comptime T: type, s: Str) !T {
    if (s.len < 3 or !std.mem.startsWith(u8, s, "0x")) return error.BadQuantity;
    for (s[2..]) |c| if (!std.ascii.isHex(c)) return error.BadQuantity;
    return std.fmt.parseInt(T, s[2..], 16);
}
pub const Client = struct {
    a: A,
    url: Str,
    pub fn call(c: Client, method: Str, params: anytype) !Value {
        if (!std.mem.startsWith(u8, c.url, "https://") and !std.mem.startsWith(u8, c.url, "http://127.0.0.1:")) return error.InsecureEndpoint;
        if (eq(c.url, "https://base.drpc.org")) _ = usleep(300_000);
        const payload = try json(c.a, .{ .jsonrpc = "2.0", .id = 1, .method = method, .params = params });
        const body = try c.a.dupeSentinel(u8, payload, 0);
        const url = try c.a.dupeSentinel(u8, c.url, 0);
        const h = curl_easy_init() orelse return error.Transport;
        defer curl_easy_cleanup(h);
        const headers = curl_slist_append(null, "Content-Type: application/json") orelse return error.Transport;
        defer curl_slist_free_all(headers);
        var response = Response{ .a = c.a };
        // CURLOPT_URL, HTTPHEADER, POSTFIELDS, WRITEFUNCTION, WRITEDATA,
        // TIMEOUT_MS, NOSIGNAL and FAILONERROR. No redirects or insecure TLS.
        if (curl_easy_setopt(h, 10002, url.ptr) != 0 or curl_easy_setopt(h, 10023, headers) != 0 or
            curl_easy_setopt(h, 10015, body.ptr) != 0 or curl_easy_setopt(h, 20011, &Response.write) != 0 or
            curl_easy_setopt(h, 10001, &response) != 0 or curl_easy_setopt(h, 155, @as(c_long, 9000)) != 0 or
            curl_easy_setopt(h, 99, @as(c_long, 1)) != 0 or curl_easy_setopt(h, 45, @as(c_long, 1)) != 0) return error.Transport;
        if (curl_easy_perform(h) != 0) return error.RpcUnavailable;
        const reply = try parse(c.a, response.bytes.items);
        const id = get(reply, "id");
        if (id != .integer or id.integer != 1 or !eq(field(reply, "jsonrpc"), "2.0")) return error.BadResponse;
        if (get(reply, "error") != .null) return error.RpcRejected;
        return get(reply, "result");
    }
    pub fn chain(c: Client, id: u64) !void {
        if (try quantity(u64, text(try c.call("eth_chainId", @as([0]Str, .{})))) != id) return error.WrongNetwork;
    }
    pub fn ethCall(c: Client, contract: Str, data: Str, block: Str) !Str {
        return text(try c.call("eth_call", .{ .{ .to = contract, .data = data }, block }));
    }
};
