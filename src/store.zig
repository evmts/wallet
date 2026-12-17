const std = @import("std");
const Str = []const u8;
const Handle = opaque {};
const Statement = opaque {};
extern fn sqlite3_open_v2([*:0]const u8, *?*Handle, c_int, ?[*:0]const u8) c_int;
extern fn sqlite3_busy_timeout(*Handle, c_int) c_int;
extern fn sqlite3_close(*Handle) c_int;
extern fn sqlite3_prepare_v2(*Handle, [*]const u8, c_int, *?*Statement, ?*anyopaque) c_int;
extern fn sqlite3_bind_text(*Statement, c_int, [*]const u8, c_int, ?*anyopaque) c_int;
extern fn sqlite3_finalize(*Statement) c_int;
extern fn sqlite3_step(*Statement) c_int;
extern fn sqlite3_column_text(*Statement, c_int) ?[*]const u8;
extern fn sqlite3_column_bytes(*Statement, c_int) c_int;
extern fn sqlite3_column_count(*Statement) c_int;
extern fn mkdir([*:0]const u8, u16) c_int;
extern fn chmod([*:0]const u8, u16) c_int;
extern fn umask(u16) u16;

pub fn location(a: std.mem.Allocator, home: Str) ![:0]const u8 {
    _ = umask(0o077);
    const dir = try std.fmt.allocPrintSentinel(a, "{s}/.field-wallet", .{home}, 0);
    _ = mkdir(dir, 0o700);
    if (chmod(dir, 0o700) != 0) return error.PrivateDirectory;
    return std.fmt.allocPrintSentinel(a, "{s}/ethereum.sqlite", .{dir}, 0);
}

pub const Row = []const Str;
pub const DB = struct {
    h: *Handle,
    pub fn open(path: [:0]const u8) !DB {
        var handle: ?*Handle = null;
        const rc = sqlite3_open_v2(path, &handle, 2 | 4 | 0x10000 | 0x01000000, null);
        const db = DB{ .h = handle orelse return error.OpenDatabase };
        errdefer db.close();
        if (rc != 0) return error.OpenDatabase;
        _ = sqlite3_busy_timeout(db.h, 2000);
        for ([_]Str{
            "PRAGMA journal_mode=WAL",
            "CREATE TABLE IF NOT EXISTS settings(k TEXT PRIMARY KEY,v TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS snapshots(owner TEXT,block INTEGER,balance TEXT,usdc TEXT,PRIMARY KEY(owner,block))",
            "CREATE TABLE IF NOT EXISTS wallets(address TEXT PRIMARY KEY, label TEXT, kind TEXT, balance TEXT, usdc TEXT, block INTEGER)",
            "CREATE TABLE IF NOT EXISTS activity(owner TEXT, tx TEXT, idx TEXT, block INTEGER, kind TEXT, detail TEXT, op TEXT, PRIMARY KEY(owner,tx,idx))",
            "CREATE INDEX IF NOT EXISTS recent ON activity(owner,block DESC)",
            "CREATE INDEX IF NOT EXISTS operations ON activity(op)",
            "CREATE TABLE IF NOT EXISTS apps(name TEXT PRIMARY KEY,html TEXT,source TEXT)",
            "CREATE TABLE IF NOT EXISTS cards(title TEXT PRIMARY KEY,metric TEXT)",
            "CREATE TABLE IF NOT EXISTS history(q TEXT PRIMARY KEY, body TEXT)",
            "CREATE TABLE IF NOT EXISTS approvals(hash TEXT PRIMARY KEY,address TEXT,pubkey TEXT,signature TEXT,digest TEXT,created INTEGER DEFAULT(unixepoch()))",
        }) |sql| try db.exec(sql, &.{});
        return db;
    }
    pub fn close(db: DB) void {
        _ = sqlite3_close(db.h);
    }
    fn prepare(db: DB, sql: Str, params: []const Str) !*Statement {
        var st: ?*Statement = null;
        if (sqlite3_prepare_v2(db.h, sql.ptr, @intCast(sql.len), &st, null) != 0) return error.PrepareSql;
        const stmt = st orelse return error.EmptySql;
        errdefer _ = sqlite3_finalize(stmt);
        for (params, 1..) |p, i| if (sqlite3_bind_text(stmt, @intCast(i), p.ptr, @intCast(p.len), null) != 0) return error.BindSql;
        return stmt;
    }
    pub fn exec(db: DB, sql: Str, params: []const Str) !void {
        const st = try db.prepare(sql, params);
        defer _ = sqlite3_finalize(st);
        while (true) switch (sqlite3_step(st)) {
            100 => continue,
            101 => return,
            else => return error.WriteSql,
        };
    }
    // All returned slices are owned by the caller's frame or request arena.
    pub fn rows(db: DB, a: std.mem.Allocator, sql: Str, params: []const Str) ![]const Row {
        var result: std.ArrayList(Row) = .empty;
        const st = try db.prepare(sql, params);
        defer _ = sqlite3_finalize(st);
        while (true) switch (sqlite3_step(st)) {
            100 => {
                const row = try a.alloc(Str, @intCast(sqlite3_column_count(st)));
                for (row, 0..) |*cell, i| {
                    const col: c_int = @intCast(i);
                    const ptr = sqlite3_column_text(st, col) orelse {
                        cell.* = "";
                        continue;
                    };
                    cell.* = try a.dupe(u8, ptr[0..@intCast(sqlite3_column_bytes(st, col))]);
                }
                try result.append(a, row);
            },
            101 => return result.items,
            else => return error.ReadSql,
        };
    }
    pub fn get(db: DB, a: std.mem.Allocator, k: Str, default: Str) !Str {
        const r = try db.rows(a, "SELECT v FROM settings WHERE k=?", &.{k});
        return if (r.len == 0) default else r[0][0];
    }
    pub fn put(db: DB, k: Str, v: Str) !void {
        try db.exec("INSERT OR REPLACE INTO settings VALUES(?,?)", &.{ k, v });
    }
};
test "profile and HTML stored as data" {
    const db = try DB.open(":memory:");
    defer db.close();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("light", try db.get(a, "mode", "light"));
    try db.put("app", "x'); DROP TABLE wallets; --");
    try std.testing.expectEqualStrings("x'); DROP TABLE wallets; --", try db.get(a, "app", ""));
    try std.testing.expectEqual(0, (try db.rows(a, "select * from wallets", &.{})).len);
}
