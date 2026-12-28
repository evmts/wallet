//! Local stdio JSON-RPC. The GUI renews a short lease while access is enabled.
const std = @import("std");
const rpc = @import("rpc.zig");
const explain = @import("explain.zig");
const rehearse = @import("rehearse.zig");
const DB = @import("store.zig").DB;
const A = std.mem.Allocator;
const Str = []const u8;
const V = std.json.Value;
const eq = rpc.eq;
const get = rpc.get;
const field = rpc.field;
const json = rpc.json;
extern fn read(c_int, [*]u8, usize) isize;
extern fn write(c_int, [*]const u8, usize) isize;

pub const Page = enum { portfolio, rehearse, accounts, activity, explorer, apps, studio, agents, network };
pub const Metric = enum { eth, usdc, block, activity, quote, compound };
const string = .{ .type = "string" };
fn tool(comptime name: Str, comptime description: Str, props: anytype, required: []const Str) @TypeOf(.{ .name = name, .description = description, .inputSchema = .{ .type = "object", .properties = props, .required = required, .additionalProperties = false } }) {
    return .{ .name = name, .description = description, .inputSchema = .{ .type = "object", .properties = props, .required = required, .additionalProperties = false } };
}
fn tools(a: A) !V {
    return rpc.parse(a, try json(a, .{
        tool("wallet_snapshot", "Read local accounts, balances, recent events and cached protocol views.", try rpc.parse(a, "{}"), &.{}),
        tool("navigate", "Show a native wallet screen.", .{ .page = .{ .type = "string", .@"enum" = [_]Str{ "portfolio", "rehearse", "accounts", "activity", "explorer", "apps", "studio", "agents", "network" } } }, &.{"page"}),
        tool("create_panel", "Pin a live native metric to the portfolio.", .{ .title = string, .metric = .{ .type = "string", .@"enum" = [_]Str{ "eth", "usdc", "block", "activity", "quote", "compound" } } }, &.{ "title", "metric" }),
        tool("create_webapp", "Save HTML/CSS/JS in Studio for manual inspection and launch. No automatic execution.", .{ .name = string, .html = string }, &.{ "name", "html" }),
        tool("lookup", "Get a locally cached Ethereum explorer query by address, hash or block number.", .{ .query = string }, &.{"query"}),
        tool("show_query", "Show a saved Ethereum explorer result in the app.", .{ .query = string }, &.{"query"}),
        tool("explain_request", "Explain a transaction or signature request and the permission it leaves behind. Reads the request offline, then shows it on the Rehearse screen so a person can run it with a practice wallet. Call this before asking somebody to confirm. It cannot sign or send.", .{ .request = .{ .type = "string", .description = "The request JSON: a transaction object, eth_sendTransaction, wallet_sendCalls, eth_signTypedData_v4 or EIP-712 typed data" } }, &.{"request"}),
    }));
}
pub fn snapshot(db: DB, a: A) !Str {
    return json(a, .{
        .chainId = 1,
        .source = "local Ethereum cache",
        .selectedMode = try db.get(a, "mode", "light"),
        .accounts = try db.rows(a, "SELECT address,label,kind,balance,usdc,block FROM wallets ORDER BY rowid", &.{}),
        .accountFields = [_]Str{ "address", "label", "kind", "eth", "usdc", "block" },
        .events = try db.rows(a, "SELECT owner,tx,block,kind,detail,op FROM activity ORDER BY block DESC LIMIT 50", &.{}),
        .eventFields = [_]Str{ "owner", "tx", "block", "kind", "detail", "userOpHash" },
        .quote = try db.get(a, "quote", ""),
        .uniswapV2 = try db.get(a, "v2", ""),
        .compound = try db.rows(a, "SELECT substr(k,10),v FROM settings WHERE k LIKE 'compound:%'", &.{}),
    });
}
pub fn lease(db: DB, enabled: bool) !void {
    if (enabled) try db.exec("INSERT OR REPLACE INTO settings VALUES('lease',unixepoch()+4)", &.{}) else try db.put("lease", "0");
}
fn valid(s: Str, max: usize) bool {
    if (s.len == 0 or s.len > max) return false;
    for (s) |x| if (x < 32) return false;
    return true;
}
fn invoke(db: DB, a: A, name: Str, args: V) !Str {
    if ((try db.rows(a, "SELECT 1 FROM settings WHERE k='lease' AND CAST(v AS INTEGER)>unixepoch()", &.{})).len == 0) return error.EnableAgentsInField;
    if (eq(name, "wallet_snapshot")) return snapshot(db, a);
    if (eq(name, "navigate")) {
        const page = field(args, "page");
        _ = std.meta.stringToEnum(Page, page) orelse return error.UnknownView;
        try db.put("navigate", page);
    } else if (eq(name, "create_panel")) {
        const title = field(args, "title");
        const metric = field(args, "metric");
        if (!valid(title, 48) or std.meta.stringToEnum(Metric, metric) == null) return error.InvalidMetric;
        try db.exec("INSERT OR REPLACE INTO cards VALUES(?,?)", &.{ title, metric });
        try db.put("navigate", "portfolio");
    } else if (eq(name, "create_webapp")) {
        const label = field(args, "name");
        const html = field(args, "html");
        if (!valid(label, 60) or html.len == 0 or html.len > 262144 or std.mem.indexOfScalar(u8, html, 0) != null) return error.InvalidApp;
        try db.exec("INSERT INTO apps VALUES(?,?,'Agent')", &.{ label, html });
        try db.put("navigate", "studio");
    } else if (eq(name, "lookup") or eq(name, "show_query")) {
        const q = field(args, "query");
        const rows = try db.rows(a, "SELECT body FROM history WHERE q=?", &.{q});
        if (rows.len == 0) return error.NoLocalRecord;
        if (eq(name, "show_query")) {
            try db.put("query", q);
            try db.put("navigate", "explorer");
        }
        return rows[0][0];
    } else if (eq(name, "explain_request")) {
        const request = field(args, "request");
        if (request.len > 65536) return error.RequestTooLong;
        const report = try rehearse.read(a, explain.parse(a, request) catch |e| return explain.problem(e));
        try db.put("request", request);
        try db.put("navigate", "rehearse");
        return json(a, .{ .report = report, .rehearsed = false });
    } else return error.UnknownTool;
    return "Saved";
}
fn respond(a: A, id: V, res: anytype) !Str {
    return json(a, .{ .jsonrpc = "2.0", .id = id, .result = res });
}
fn failure(a: A, id: V, code: i32, msg: Str) !Str {
    return json(a, .{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = msg } });
}
pub fn process(db: DB, a: A, line: Str) !?Str {
    const input = rpc.parse(a, line) catch return try failure(a, .null, -32700, "Parse error");
    const id = get(input, "id");
    const method = field(input, "method");
    if (!eq(field(input, "jsonrpc"), "2.0") or method.len == 0) return try failure(a, .null, -32600, "Invalid request");
    if (id == .null) return null;
    const params = get(input, "params");
    if (eq(method, "initialize")) {
        const version = field(params, "protocolVersion");
        const legacy = eq(version, "2024-11-05") or eq(version, "2025-03-26") or eq(version, "2025-06-18");
        return try respond(a, id, .{ .protocolVersion = if (legacy) version else "2025-11-25", .capabilities = .{ .tools = .{ .listChanged = false } }, .serverInfo = .{ .name = "field", .version = "0.0.1" } });
    }
    if (eq(method, "ping")) return try respond(a, id, try rpc.parse(a, "{}"));
    if (eq(method, "tools/list")) return try respond(a, id, .{ .tools = try tools(a) });
    if (eq(method, "tools/call")) {
        var failed = false;
        const result = invoke(db, a, field(params, "name"), get(params, "arguments")) catch |e| blk: {
            failed = true;
            break :blk @errorName(e);
        };
        return try respond(a, id, .{ .content = .{.{ .type = "text", .text = result }}, .isError = failed });
    }
    return try failure(a, id, -32601, "Method not found");
}
fn send(s: Str) !void {
    var i: usize = 0;
    while (i < s.len) {
        const n = write(1, s[i..].ptr, s.len - i);
        if (n <= 0) return error.Disconnected;
        i += @intCast(n);
    }
}
pub fn serve(db: DB) !void {
    var buf: [8192]u8 = undefined;
    var line: std.ArrayList(u8) = .empty;
    const alloc = std.heap.c_allocator;
    defer line.deinit(alloc);
    while (true) {
        const n = read(0, &buf, buf.len);
        if (n <= 0) return;
        for (buf[0..@intCast(n)]) |x| {
            if (x != '\n') {
                if (line.items.len >= 1024 * 1024) return error.FrameTooLarge;
                try line.append(alloc, x);
                continue;
            }
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            if (try process(db, arena.allocator(), line.items)) |result| {
                try send(result);
                try send("\n");
            }
            line.clearRetainingCapacity();
        }
    }
}
test "lease, custom UI and authority boundary" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.EnableAgentsInField, invoke(db, a, "wallet_snapshot", .null));
    try lease(db, true);
    _ = try invoke(db, a, "create_panel", try rpc.parse(a, "{\"title\":\"My ETH\",\"metric\":\"eth\"}"));
    try std.testing.expectEqualStrings("portfolio", try db.get(a, "navigate", ""));
    try std.testing.expectError(error.UnknownTool, invoke(db, a, "sign", .null));
    const entries = rpc.list(try tools(a));
    try std.testing.expectEqual(7, entries.len);
    for (entries) |e| try std.testing.expect(get(get(e, "inputSchema"), "properties") == .object);
    try lease(db, false);
    try std.testing.expectError(error.EnableAgentsInField, invoke(db, a, "navigate", .null));
}

test "agent stores inert source, reads a snapshot and selects cached history" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try lease(db, true);
    try db.exec("INSERT INTO history VALUES('latest','saved block')", &.{});
    const q = try rpc.parse(a, "{\"query\":\"latest\"}");
    try std.testing.expectEqualStrings("saved block", try invoke(db, a, "show_query", q));
    try std.testing.expectEqualStrings("explorer", try db.get(a, "navigate", ""));
    const req = try rpc.parse(a, "{\"name\":\"Viewer\",\"html\":\"<h1>Test</h1>\"}");
    _ = try invoke(db, a, "create_webapp", req);
    try std.testing.expectEqualStrings("studio", try db.get(a, "navigate", ""));
    try std.testing.expectEqualStrings("Agent", (try db.rows(a, "SELECT source FROM apps", &.{}))[0][0]);
    const snap = try rpc.parse(a, try invoke(db, a, "wallet_snapshot", .null));
    try std.testing.expectEqual(1, get(snap, "chainId").integer);
    try std.testing.expectEqualStrings("local Ethereum cache", field(snap, "source"));
    try std.testing.expectEqualStrings("light", field(snap, "selectedMode"));
    try db.put("mode", "full");
    const full = try rpc.parse(a, try snapshot(db, a));
    try std.testing.expectEqualStrings("full", field(full, "selectedMode"));
    try std.testing.expectEqualStrings(field(snap, "source"), field(full, "source"));
    try std.testing.expect(get(snap, "accounts") == .array and get(snap, "approvals") == .null);
}

test "an agent can explain a request and queue it for a person, never run it" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try rpc.parse(a, try json(a, .{ .request = explain.example }));
    try std.testing.expectError(error.EnableAgentsInField, invoke(db, a, "explain_request", args));
    try lease(db, true);
    const got = try rpc.parse(a, try invoke(db, a, "explain_request", args));
    try std.testing.expectEqualStrings("open", field(get(got, "report"), "risk"));
    try std.testing.expectEqual(false, get(got, "rehearsed").bool);
    try std.testing.expectEqualStrings(explain.example, try db.get(a, "request", ""));
    try std.testing.expectEqualStrings("rehearse", try db.get(a, "navigate", ""));
    try db.put("request", "");
    const bad = try invoke(db, a, "explain_request", try rpc.parse(a, "{\"request\":\"please sign\"}"));
    try std.testing.expectEqualStrings(explain.problem(error.NotARequest), bad);
    try std.testing.expectEqualStrings("", try db.get(a, "request", ""));
}
