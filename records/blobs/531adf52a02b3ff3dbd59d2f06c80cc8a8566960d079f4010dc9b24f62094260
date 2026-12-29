const std = @import("std");
const nano = @import("nanoui");
const ui = nano.ui;
const C = ui.Context;
const Str = []const u8;
const A = std.mem.Allocator;
const fmt = std.fmt.allocPrint;
const rpc = @import("rpc.zig");
const eq = rpc.eq;
const store = @import("store.zig");
const node = @import("node.zig");
const sign = @import("sign.zig");
const work = @import("work.zig");
const mcp = @import("mcp.zig");
const explain = @import("explain.zig");
const rehearse = @import("rehearse.zig");
const Page = mcp.Page;
const ink = ui.Color.hex(0x142d27);
const muted = ui.Color.hex(0x495f55);
const pine = ui.Color.hex(0x103b32);
const lime = ui.Color.hex(product.accent);
const paper = ui.Color.hex(0xf6f7f2);
const white = ui.Color.hex(0xffffff);
const line = ui.Color.hex(0xdfe6dc);
const ochre = ui.Color.hex(0x8f521d);
const brick = ui.Color.hex(0x9c2f1f);
pub const theme = blk: {
    var t = ui.Theme.light;
    t.accent = pine;
    t.accent_hover = .hex(0x1d5749);
    t.accent_text = white;
    t.background = paper;
    t.text = ink;
    t.muted = muted;
    t.surface = white;
    t.border = line;
    break :blk t;
};
const screens = [_]Str{ "Portfolio", "Rehearse", "Accounts", "Activity", "Explorer", "Apps", "Studio", "Agents", "Network" };
const icons = [_]Str{ "square.grid.2x2", "play.circle", "wallet.pass", "clock", "magnifyingglass", "square.stack.3d.up", "chevron.left.forwardslash.chevron.right", "sparkles", "network" };
fn label(c: *C, s: Str, size: f32, col: ui.Color) void {
    ui.text(c, s, .{ .size = size, .color = col, .weight = .medium });
}
fn title(c: *C, s: Str) void {
    ui.text(c, s, .{ .size = 18, .weight = .semibold, .color = ink });
}
fn note(c: *C, s: Str) void {
    label(c, s, 13, muted);
}
fn button(c: *C, s: Str, primary: bool) bool {
    return ui.button(c, s, .{ .size = 14, .variant = if (primary) .primary else .secondary, .focusable = true }).clicked;
}
fn row(c: *C) ui.Div {
    return ui.div(c).row().wFull().itemsCenter().gap(12);
}
fn box(c: *C) ui.Div {
    return ui.div(c).column().wFull().p(21).gap(13).rounded(17).bg(white).border(line);
}
fn input(c: *C, t: *ui.TextBuffer, s: Str) void {
    _ = ui.textField(c, t, .{ .placeholder = s, .width = .fill, .size = 15 });
}
fn para(c: *C, s: Str, size: f32, col: ui.Color) void {
    ui.text(c, s, .{ .size = size, .color = col, .weight = .medium, .wrap = true });
}
fn list(c: *C, name: Str, items: []const Str) void {
    const col = ui.div(c).column().grow().gap(7);
    defer col.end();
    label(c, name, 13, muted);
    for (items) |x| para(c, x, 15, ink);
}
fn abbreviate(c: *C, s: Str) Str {
    return if (s.len > 96) c.print("{s}…{s}", .{ s[0..64], s[s.len - 24 ..] }) else s;
}
/// Show the host only. A custom endpoint may carry a key anywhere else.
fn endpoint(c: *C, url: Str) Str {
    const uri = std.Uri.parse(url) catch return "your endpoint";
    const host = uri.host orelse return "your endpoint";
    return switch (host) {
        inline else => |x| c.print("{s}", .{x}),
    };
}
fn icon(c: *C, s: Str, col: ui.Color) void {
    ui.icon(c, s, .{ .size = 16, .frame = 20, .color = col });
}
fn badge(c: *C, s: Str) void {
    const b = ui.div(c).px(10).py(5).roundedFull().bg(.hex(0xe5f1e6));
    defer b.end();
    label(c, s, 12, pine);
}
fn abbrev(c: *C, s: Str) Str {
    return if (sign.validHex(s, 20) or sign.validHex(s, 32)) c.print("{s}…{s}", .{ s[0..8], s[s.len - 6 ..] }) else s;
}
fn copy(c: *C, s: Str) void {
    if (ui.button(c, "Copy", .{ .variant = .ghost, .size = 12, .icon = "doc.on.doc" }).clicked) c.clipboard.write(c.clipboard.ctx, s);
}
const Buffers = struct { address: ui.TextBuffer = .{}, name: ui.TextBuffer = .{}, query: ui.TextBuffer = .{}, to: ui.TextBuffer = .{}, amount: ui.TextBuffer = .{}, wrap_amount: ui.TextBuffer = .{}, quote: ui.TextBuffer = .{}, html: ui.TextBuffer = .{}, appname: ui.TextBuffer = .{}, filter: ui.TextBuffer = .{}, request: ui.TextBuffer = .{}, cap: ui.TextBuffer = .{} };
const Account = struct {
    addr: Str = "",
    name: Str = "",
    kind: Str = "",
    eth: Str = "",
    usdc: Str = "",
    block: Str = "",
    fn from(r: store.Row) Account {
        return .{ .addr = r[0], .name = r[1], .kind = r[2], .eth = r[3], .usdc = r[4], .block = r[5] };
    }
};
const product = @import("product.zig");
const External = product.External;
const web = product.web;
pub const State = struct {
    db: store.DB,
    job: work.Job,
    alloc: A,
    app: ?*nano.App = null,
    window: ?*nano.Window = null,
    client: ?*node.Node = null,
    page: Page = .portfolio,
    b: Buffers = .{},
    agents: bool = false,
    mode: node.Mode = .light,
    status: Str = "Starting…",
    msg: Str = "",
    review: ?sign.Tx = null,
    creating: bool = false,
    full: bool = false,
    external: ?External = null,
    ticks: u32 = 0,
    /// The last rehearsal, kept apart from the job so a status check cannot erase it.
    outcome: ?rehearse.Result = null,
    kept: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.c_allocator),
    rehearsing: bool = false,
    /// The request that the shown result answers. Editing the text hides the result.
    asked: Str = "",
    /// The balances and the limit that the last rehearsal used.
    lender: Str = "",
    most: Str = "",
    /// A request from an agent that waits for the person, because the box is in use.
    offered: Str = "",
    own: bool = false,
    pub fn deinit(s: *State) void {
        s.job.join();
        s.kept.deinit();
        s.job.arena.deinit();
        inline for (@typeInfo(Buffers).@"struct".field_names) |name| @field(s.b, name).deinit();
    }
    pub fn begin(s: *State) !void {
        try mcp.lease(s.db, false);
        try s.db.put("navigate", "");
        try s.db.put("query", "");
        try s.db.put("request", "");
        s.mode = std.meta.stringToEnum(node.Mode, try s.db.get(s.alloc, "mode", "light")) orelse .light;
        try s.launch(s.mode);
    }
    fn launch(s: *State, mode: node.Mode) !void {
        if (s.job.thread != null) return error.Busy;
        const client = s.client orelse return;
        s.status = "Node offline";
        // Keep the choice even when no node starts. Trusted mode needs no node,
        // and a local mode refuses work until its own node runs.
        s.mode = mode;
        try s.db.put("mode", @tagName(mode));
        try client.start(mode);
        s.status = "Connecting…";
        s.ticks = 0;
    }
    pub fn tick(ptr: ?*anyopaque) callconv(.c) void {
        const s: *State = @ptrCast(@alignCast(ptr.?));
        if (s.window == null) return;
        s.update() catch |e| {
            s.msg = @errorName(e);
        };
        nano.App.after(350, s, tick);
    }
    fn update(s: *State) !void {
        s.ticks +%= 1;
        const j = &s.job;
        if (j.thread != null and j.done.load(.acquire)) {
            j.join();
            if (j.action == .status) s.status = try s.alloc.dupe(u8, j.result) else if (j.action == .rehearse) {
                s.rehearsing = false;
                if (j.outcome.len > 0) try s.keep(j.outcome) else s.msg = try s.alloc.dupe(u8, j.result);
            } else {
                s.msg = try s.alloc.dupe(u8, j.result);
                s.review = j.tx;
            }
            s.window.?.redraw();
        }
        if (s.client) |client| if (!client.alive() and !eq(s.status, "Node offline")) {
            s.status = "Node offline";
            s.window.?.redraw();
        };
        if (s.review != null) return;
        if (s.agents) {
            var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
            defer arena.deinit();
            if (s.ticks % 4 == 0) try mcp.lease(s.db, true);
            const page = try s.db.get(arena.allocator(), "navigate", "");
            if (page.len > 0) {
                try s.db.put("navigate", "");
                const q = try s.db.get(arena.allocator(), "query", "");
                if (q.len > 0) {
                    s.b.query.set(q);
                    try s.db.put("query", "");
                }
                const request = try s.db.get(arena.allocator(), "request", "");
                if (request.len > 0) {
                    try s.db.put("request", "");
                    try s.offer(request);
                }
                s.go(std.meta.stringToEnum(Page, page) orelse return);
                if (request.len > 0 and s.offered.len == 0) s.msg = "An agent placed this request here. Nothing has run yet.";
                s.window.?.redraw();
            }
        }
        if (s.client != null and s.client.?.child != null and j.thread == null and (s.ticks == 8 or s.ticks % 90 == 0 or (s.ticks % 12 == 0 and eq(s.status, "Light · syncing")))) try j.start(.status, .{ .mode = s.mode }, null);
    }
    /// An agent may fill an empty box. It never replaces what a person wrote or is reading.
    pub fn offer(s: *State, request: Str) !void {
        if (s.b.request.text().len > 0 or s.rehearsing) {
            s.offered = try s.alloc.dupe(u8, request);
        } else s.b.request.set(request);
    }
    /// Show a finished rehearsal. The JSON is the same one that the terminal prints.
    pub fn keep(s: *State, json: Str) !void {
        s.outcome = null;
        _ = s.kept.reset(.retain_capacity);
        s.outcome = try std.json.parseFromSliceLeaky(rehearse.Result, s.kept.allocator(), json, .{ .allocate = .alloc_always });
        s.msg = "";
    }
    fn go(s: *State, page: Page) void {
        s.msg = "";
        s.page = page;
        s.creating = false;
        s.full = false;
        s.external = null;
    }
    /// Local modes must use our own node, never whatever answers on its port.
    fn online(s: *State, local: bool) !void {
        const client = s.client orelse return;
        if (local and !client.alive()) {
            s.status = "Node offline";
            return error.NodeOffline;
        }
    }
    fn run(s: *State, action: work.Action, in: work.Input) !void {
        try s.online(s.mode != .trusted);
        var request = in;
        request.mode = s.mode;
        try s.job.start(action, request, null);
        s.msg = "Reading Ethereum…";
    }
    pub fn view(s: *State, c: *C) void {
        s.draw(c) catch |err| {
            s.msg = @errorName(err);
            c.changed = true;
        };
    }
    fn draw(s: *State, c: *C) !void {
        const root = ui.div(c).row().sizeFull().bg(paper);
        defer root.end();
        if (s.review) |tx| {
            try s.confirm(c, tx);
            return;
        }
        const a = c.alloc();
        const accounts = try s.db.rows(a, "SELECT address,label,kind,balance,usdc,block FROM wallets ORDER BY address=? DESC,rowid", &.{try s.db.get(a, "selected", "")});
        const ac = if (accounts.len != 0) Account.from(accounts[0]) else Account{};
        {
            const side = ui.div(c).column().w(211).hFull().p(17).pt(30).gap(5).bg(.hex(0x112e28));
            defer side.end();
            {
                const brand = row(c).px(9).pb(29);
                defer brand.end();
                const mark = ui.div(c).row().gap(3).itemsEnd().h(26);
                for ([_]f32{ 15, 25, 20 }) |h| ui.div(c).w(6).h(h).rounded(3).bg(lime).end();
                mark.end();
                ui.text(c, product.title, .{ .size = 25, .weight = .bold, .color = white });
            }
            for (screens, icons, 0..) |name, symbol, i| {
                const p: Page = @fromBackingInt(@intCast(i));
                const selected = s.page == p;
                if (i == 5 or i == 7) ui.div(c).h(13).end();
                const nav = row(c).h(41).px(12).rounded(10).bg(if (selected) lime else white.alpha(0)).hover(if (selected) lime else white.alpha(0.10)).control();
                defer nav.end();
                const fg = if (selected) ink else ui.Color.hex(0xd4e8df);
                icon(c, symbol, fg);
                label(c, name, 15, fg);
                if (p == .agents and s.agents) label(c, "ON", 12, fg);
                if (nav.clicked()) s.go(p);
            }
            ui.spacer(c);
            label(c, "ETHEREUM  /  ZEVM", 12, .hex(0xb8d4c7));
            label(c, s.status, 13, white);
        }
        const body = ui.div(c).column().grow().hFull().px(34).pt(27).pb(20).gap(18);
        defer body.end();
        {
            const head = row(c);
            defer head.end();
            ui.text(c, screens[@backingInt(s.page)], .{ .size = 28, .weight = .bold });
            ui.spacer(c);
            badge(c, "Ethereum   ·   1");
            label(c, switch (s.mode) {
                .light => "ZEVM light",
                .full => "ZEVM full",
                .trusted => "Trusted RPC",
            }, 13, if (s.mode == .trusted) ochre else pine);
            if (ac.addr.len > 0 and button(c, "Sync", true)) try s.run(.sync, .{ .owner = ac.addr });
        }
        const frame = ui.div(c).column().grow().wFull().gap(16).scrollY();
        defer frame.end();
        if (s.msg.len != 0) label(c, s.msg, 13, pine);
        switch (s.page) {
            .portfolio => try s.home(c, ac),
            .rehearse => try s.rehearsal(c, ac),
            .accounts => try s.wallets(c, accounts),
            .activity => try s.activity(c, ac, false),
            .explorer => try s.explorer(c),
            .apps => try s.apps(c, ac),
            .studio => try s.studio(c),
            .agents => try s.agentView(c),
            .network => try s.network(c),
        }
    }
    fn home(s: *State, c: *C, ac: Account) !void {
        const empty = ac.addr.len == 0;
        {
            const hero = row(c).p(28).h(202).rounded(22).bg(pine).gradient(.hex(0x23564a)).clip();
            defer hero.end();
            const left = ui.div(c).column().gap(12);
            label(c, if (empty) "LOCAL WALLET   /   ETHEREUM" else ac.name, 13, .hex(0xc0dbcd));
            ui.text(c, if (empty) "Your first account" else if (ac.eth.len == 0) "Awaiting sync" else c.print("{s} ETH", .{ac.eth}), .{ .size = if (ac.eth.len > 13) 29 else 37, .weight = .semibold, .color = white });
            label(c, if (empty) "Create a key on this Mac or follow a public address." else c.print("{s}   ·   {s}", .{ abbrev(c, ac.addr), ac.kind }), 14, .hex(0xd4e9de));
            const action = ui.div(c).row().px(15).py(9).bg(lime).rounded(20).hover(.hex(0xe0fcaf)).control();
            label(c, if (empty) "Add account   →" else "Manage accounts   →", 14, ink);
            if (action.clicked()) s.go(.accounts);
            action.end();
            left.end();
            ui.spacer(c);
            // A decorative field of stems, drawn as one group of Metal instances.
            const art = ui.div(c).row().h(142).gap(4).itemsCenter();
            defer art.end();
            for (0..24) |i| {
                const x: f32 = @floatFromInt(i);
                const h = 33 + 87 * (0.5 + 0.5 * @sin(x * 0.37 - 1.6));
                const stem = ui.div(c).column().gap(4);
                ui.div(c).w(5).h(h).rounded(3).bg(lime.alpha(0.28 + x * 0.027)).end();
                ui.div(c).size(5, 5).rounded(3).bg(lime).end();
                stem.end();
            }
        }
        if (empty) {
            title(c, "Start here");
            for ([_]struct { Page, Str, Str, Str }{ .{ .rehearse, "play.circle", "Rehearse a request", "See what a site could take later, before you confirm. No account needed" }, .{ .explorer, "magnifyingglass", "Explore Ethereum", "Look up a block, transaction or smart account" }, .{ .apps, "square.stack.3d.up", "Open an app", "Check a Uniswap quote or a Compound position" }, .{ .studio, "hammer", "Build in Studio", "Save and run your own WebView app" } }) |item| {
                const card = row(c).p(18).bg(white).rounded(15).border(line).hover(.hex(0xedf4e8)).control();
                defer card.end();
                icon(c, item[1], pine);
                const stack = ui.div(c).column().gap(4);
                title(c, item[2]);
                note(c, item[3]);
                stack.end();
                ui.spacer(c);
                icon(c, "chevron.right", muted);
                if (card.clicked()) s.go(item[0]);
            }
            return;
        }
        {
            const assets = box(c);
            defer assets.end();
            const header = row(c);
            title(c, "Assets");
            ui.spacer(c);
            note(c, if (ac.block.len == 0) "Use Sync to read balances" else c.print("Balances at block {s}", .{ac.block}));
            header.end();
            for ([_]Str{ "ETH", "USDC" }, [_]Str{ ac.eth, ac.usdc }) |asset, balance| {
                const r = row(c);
                defer r.end();
                label(c, asset, 15, ink);
                ui.spacer(c);
                label(c, if (balance.len == 0) "—" else balance, 16, pine);
            }
            const r = row(c);
            defer r.end();
            note(c, ac.addr);
            copy(c, ac.addr);
        }
        if (eq(ac.kind, "Keychain")) {
            const pane = box(c);
            defer pane.end();
            title(c, "Send ETH on Ethereum");
            input(c, &s.b.to, "Recipient address");
            const r = row(c);
            defer r.end();
            input(c, &s.b.amount, "ETH amount");
            if (button(c, "Review transfer", true)) try s.run(.review, .{ .owner = ac.addr, .dest = s.b.to.text(), .value = s.b.amount.text() });
        }
        for (try s.db.rows(c.alloc(), "SELECT title,metric FROM cards ORDER BY rowid", &.{})) |card| {
            const r = box(c);
            defer r.end();
            title(c, card[0]);
            const metric = std.meta.stringToEnum(mcp.Metric, card[1]) orelse continue;
            const value = switch (metric) {
                .eth => ac.eth,
                .usdc => ac.usdc,
                .block => ac.block,
                .activity => (try s.db.rows(c.alloc(), "SELECT count(*) FROM activity WHERE owner=?", &.{ac.addr}))[0][0],
                .quote => try s.db.get(c.alloc(), "quote", ""),
                .compound => try s.db.get(c.alloc(), c.print("compound:{s}", .{ac.addr}), ""),
            };
            label(c, if (value.len == 0) "No data yet" else value, 16, pine);
        }
        try s.activity(c, ac, true);
    }
    fn selectAccount(s: *State, accounts: []const store.Row, addr: Str) !void {
        try s.db.put("selected", addr);
        if (accounts.len == 0 or !eq(Account.from(accounts[0]).addr, addr)) {
            s.b.to.clear();
            s.b.amount.clear();
            s.b.wrap_amount.clear();
        }
        s.go(.portfolio);
    }
    fn practice(s: *State, source: Str, ac: Account, most: Str) !void {
        const text = try s.alloc.dupe(u8, source);
        try s.job.start(.rehearse, .{ .value = source, .owner = if (s.own) ac.addr else "", .dest = most, .mode = s.mode }, null);
        s.asked = text;
        s.lender = if (s.own) try s.alloc.dupe(u8, ac.addr) else "";
        s.most = try s.alloc.dupe(u8, most);
        s.outcome = null;
        s.rehearsing = true;
        s.msg = "";
    }
    fn rehearsal(s: *State, c: *C, ac: Account) !void {
        if (s.offered.len > 0) {
            const pane = box(c);
            defer pane.end();
            title(c, "An agent sent a request");
            para(c, "It did not replace yours. Nothing has run.", 14, muted);
            const r = row(c);
            const show = button(c, "Show it here", false);
            const drop = button(c, "Dismiss", false);
            r.end();
            if (show and !s.rehearsing) {
                s.b.request.set(s.offered);
                s.b.cap.clear();
                s.outcome = null;
            }
            if (drop or (show and !s.rehearsing)) s.offered = "";
        }
        {
            const pane = box(c);
            defer pane.end();
            title(c, "See what a request does before you confirm it");
            para(c, "Paste what a site asked your wallet to approve. Field runs it on current Ethereum contracts with a practice wallet that has no real money, then comes back as the spender and tries to take what the permission allows.", 14, muted);
            _ = ui.textField(c, &s.b.request, .{ .multiline = true, .mono = true, .max_lines = 5, .width = .fill, .size = 13, .label = "Wallet request", .placeholder = "Request JSON, or the contract address and hex data that your wallet shows" });
            const r = row(c);
            const go_ = button(c, if (s.rehearsing) "Rehearsing…" else "Rehearse", true);
            const example = button(c, "Try an approval", false);
            const swapped = button(c, "Try a swap", false);
            ui.spacer(c);
            if (ac.addr.len > 0) {
                if (button(c, "Practice wallet", !s.own)) s.own = false;
                if (button(c, c.print("Balances of {s}", .{ac.name}), s.own)) s.own = true;
            }
            r.end();
            if ((example or swapped) and !s.rehearsing) {
                s.b.request.set(if (swapped) try explain.exampleSwap(c.alloc()) else explain.example);
                s.own = false;
            }
            if ((go_ or example or swapped) and !s.rehearsing) {
                s.b.cap.clear();
                try s.practice(s.b.request.text(), ac, "");
            }
            para(c, c.print("Sends the request to {s}. Your keys are never used. Nothing is broadcast.", .{endpoint(c, s.job.url)}), 13, muted);
        }
        const result = s.outcome orelse {
            if (s.rehearsing) note(c, "Running each step against current contracts…");
            return;
        };
        if (!eq(s.asked, s.b.request.text())) {
            note(c, "The request changed. Rehearse it again to see its result.");
            return;
        }
        if (!eq(s.lender, if (s.own) ac.addr else "")) {
            note(c, "You chose other balances. Rehearse the request again to use them.");
            return;
        }
        const report = result.report;
        const tone = switch (report.risk) {
            .clear => pine,
            .limited => pine,
            .open => brick,
            .unclear, .bad_trade => ochre,
        };
        {
            const pane = ui.div(c).column().wFull().p(21).gap(14).rounded(17).bg(white).border(tone);
            defer pane.end();
            const top = row(c);
            const tag = ui.div(c).px(10).py(5).roundedFull().bg(tone);
            label(c, if (!result.rehearsed) "Not rehearsed" else switch (report.risk) {
                .clear => "Nothing stays",
                .limited => "Limited permission",
                .open => "Can take it all",
                .unclear => "Not fully checked",
                .bad_trade => "Check this trade",
            }, 12, white);
            tag.end();
            ui.spacer(c);
            // The same words that the terminal prints, so a result can be shared or checked elsewhere.
            if (button(c, "Copy result", false)) {
                var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
                defer arena.deinit();
                c.clipboard.write(c.clipboard.ctx, try @import("cli.zig").words(arena.allocator(), report, result.limited));
                s.msg = "Copied the result as text.";
            }
            top.end();
            ui.text(c, report.headline, .{ .size = 25, .weight = .bold, .color = ink, .wrap = true });
            for (report.warnings) |x| {
                const w = ui.div(c).column().wFull().p(12).rounded(10).bg(.hex(0xfbeee9));
                para(c, x, 14, brick);
                w.end();
            }
            const cols = ui.div(c).row().wFull().gap(24).itemsStart();
            list(c, "If you confirm", report.now);
            list(c, "What stays", report.stays);
            cols.end();
            if (report.ends.len > 0) {
                const end = ui.div(c).row().wFull();
                list(c, "How it ends", report.ends);
                end.end();
            }
        }
        if (report.steps.len > 0) {
            const pane = box(c);
            defer pane.end();
            title(c, "What happened in rehearsal");
            for (report.steps) |x| {
                const line_ = ui.div(c).row().wFull().gap(16).itemsStart();
                defer line_.end();
                const when = ui.div(c).column().w(150);
                note(c, x.when);
                when.end();
                const what = ui.div(c).column().grow().gap(3);
                para(c, x.what, 15, ink);
                para(c, x.result, 14, switch (x.outcome) {
                    .taken => brick,
                    .failed, .skipped => ochre,
                    .refused => pine,
                    .done => muted,
                });
                what.end();
                const chip = ui.div(c).w(76).row();
                label(c, switch (x.outcome) {
                    .taken => "TAKEN",
                    .refused => "REFUSED",
                    .failed => "FAILED",
                    .skipped => "UNKNOWN",
                    .done => "",
                }, 12, switch (x.outcome) {
                    .taken => brick,
                    .refused => pine,
                    else => ochre,
                });
                chip.end();
            }
        }
        if (report.decimals != null) {
            const pane = box(c);
            defer pane.end();
            title(c, "Give it a limit instead");
            para(c, "Enter only what this action needs. Field changes the amount in the request and rehearses it again.", 14, muted);
            const r = row(c);
            input(c, &s.b.cap, c.print("Amount in {s}, such as 100", .{report.symbol}));
            const limit = button(c, "Rehearse with this limit", true);
            r.end();
            const empty = std.mem.trim(u8, s.b.cap.text(), " ").len == 0;
            if (limit and empty) s.msg = "Enter an amount first, such as 100.";
            if (limit and !empty and !s.rehearsing) try s.practice(s.b.request.text(), ac, s.b.cap.text());
            if (result.limited.len > 0) {
                para(c, c.print("This result uses a limit of {s} {s}. Enter the same amount in your wallet's spending cap field, or send this request instead.", .{ s.most, report.symbol }), 14, ink);
                const h = row(c);
                defer h.end();
                ui.text(c, abbreviate(c, result.limited), .{ .mono = true, .size = 12, .color = muted });
                copy(c, result.limited);
            }
        }
        if (report.decimals == null and report.risk == .open) note(c, "Field can change the amount of one plain token approval, not of this request. Look for a lower amount or an end date on the site, or reject it.");
        const pane = box(c);
        defer pane.end();
        title(c, "Compare these addresses");
        for (report.parties) |x| {
            const r = row(c);
            defer r.end();
            const role = ui.div(c).column().w(150);
            note(c, x.role);
            role.end();
            const who = ui.div(c).column().gap(2);
            label(c, x.name, 14, if (eq(x.name, "Not known to Field")) ochre else ink);
            ui.text(c, x.address, .{ .mono = true, .size = 12, .color = muted });
            who.end();
            ui.spacer(c);
            copy(c, x.address);
        }
        ui.divider(c);
        para(c, report.source, 13, muted);
        for (report.limits) |x| para(c, c.print("{s}.", .{x}), 13, muted);
    }
    fn wallets(s: *State, c: *C, accounts: []const store.Row) !void {
        const a = c.alloc();
        {
            const pane = box(c);
            defer pane.end();
            title(c, "Add an account");
            input(c, &s.b.name, "Local name (optional)");
            input(c, &s.b.address, "0x…  EOA or smart wallet address");
            const r = row(c);
            const watch = button(c, "Watch address", true);
            if (button(c, "Create in Keychain", false)) s.creating = true;
            r.end();
            var create = false;
            if (s.creating) {
                label(c, "Experimental key. No recovery backup. Use only for testing.", 14, ochre);
                note(c, "This creates a new address and ignores the watch address above.");
                const buttons = row(c);
                defer buttons.end();
                if (button(c, "Cancel", false)) s.creating = false;
                create = button(c, "Generate device key", true);
            }
            if (create or watch) {
                if (s.b.name.text().len > 48) return error.LabelTooLong;
                const addr = if (watch) try sign.address(a, s.b.address.text()) else try sign.create(a);
                const name = if (s.b.name.text().len == 0) abbrev(c, addr) else s.b.name.text();
                try s.db.exec("INSERT INTO wallets(address,label,kind) VALUES(?,?,?) ON CONFLICT(address) DO UPDATE SET label=excluded.label", &.{ addr, name, if (watch) "Watch only" else "Keychain" });
                try s.selectAccount(accounts, addr);
                s.b.name.clear();
                s.b.address.clear();
            }
        }
        for (accounts, 0..) |r, i| {
            const ac = Account.from(r);
            const b = box(c);
            defer b.end();
            const head = row(c);
            title(c, ac.name);
            badge(c, ac.kind);
            ui.spacer(c);
            const select = button(c, if (i == 0) "View" else "Select", false);
            head.end();
            if (select) try s.selectAccount(accounts, ac.addr);
            const address = row(c);
            note(c, ac.addr);
            copy(c, ac.addr);
            address.end();
        }
    }
    fn activity(s: *State, c: *C, ac: Account, small: bool) !void {
        const pane = box(c);
        defer pane.end();
        title(c, if (small) "Recent activity" else "Transfers and smart wallet operations");
        if (ac.addr.len == 0) {
            note(c, "Select an account to see local records.");
            return;
        }
        const indexed = try s.db.get(c.alloc(), c.print("last:{s}", .{ac.addr}), "");
        if (indexed.len > 0) {
            note(c, c.print("Activity indexed through block {s}", .{indexed}));
        } else if (s.mode != .light) {
            note(c, "Activity has not been indexed yet.");
        }
        if (!small) {
            const controls = row(c);
            defer controls.end();
            input(c, &s.b.filter, "Search local history by hash, event or address");
            if (s.mode != .light and indexed.len > 0 and button(c, "Load 100 earlier blocks", false)) try s.run(.older, .{ .owner = ac.addr });
        }
        if (!small and s.mode == .light) {
            note(c, "Light snapshots   ·   Use full or trusted mode for transfer and UserOp logs.");
            const snapshots = try s.db.rows(c.alloc(), "SELECT block,balance,usdc FROM snapshots WHERE owner=? ORDER BY block DESC LIMIT 10", &.{ac.addr});
            for (snapshots) |item| note(c, c.print("#{s}    {s} ETH    {s} USDC", .{ item[0], item[1], item[2] }));
        }
        const q = if (small) "" else s.b.filter.text();
        const rows = try s.db.rows(c.alloc(), "SELECT block,kind,detail,tx,op FROM activity WHERE owner=? AND instr(lower(kind||detail||tx||op),lower(?))>0 ORDER BY block DESC LIMIT 100", &.{ ac.addr, q });
        if (rows.len == 0 and indexed.len > 0) note(c, "No matching events in the indexed blocks.");
        for (rows[0..@min(rows.len, if (small) @as(usize, 4) else 100)]) |r| {
            const line1 = row(c);
            label(c, r[1], 14, ink);
            note(c, c.print("Block {s}", .{r[0]}));
            ui.spacer(c);
            if (button(c, abbrev(c, r[3]), false)) {
                s.b.query.set(r[3]);
                s.go(.explorer);
            }
            line1.end();
            var lines = std.mem.splitScalar(u8, r[2], '\n');
            while (lines.next()) |l| note(c, l);
            if (r[4].len > 0) note(c, r[4]);
        }
        for (try s.db.rows(c.alloc(), "SELECT hash,pubkey,signature,digest FROM approvals WHERE address=? ORDER BY created DESC LIMIT 10", &.{ac.addr})) |tx| {
            const r = row(c);
            defer r.end();
            label(c, "Signed locally · check receipt", 13, ochre);
            if (button(c, "Verify local signature", false)) {
                try sign.verifyApproval(tx[1], tx[2], tx[3]);
                s.msg = "ML-DSA-65 signature matches the stored digest and public key";
            }
            if (button(c, abbrev(c, tx[0]), false)) {
                s.b.query.set(tx[0]);
                s.go(.explorer);
            }
        }
    }
    fn explorer(s: *State, c: *C) !void {
        const a = c.alloc();
        const pane = box(c);
        defer pane.end();
        title(c, "Ethereum explorer");
        const r = row(c);
        input(c, &s.b.query, "Address, block number, transaction or UserOp hash");
        if (button(c, "Latest", false)) s.b.query.set("latest");
        const query = try a.dupe(u8, std.mem.trim(u8, s.b.query.text(), " \n\t"));
        const lookup = button(c, "Look up", true);
        r.end();
        if (lookup) try s.run(.explore, .{ .value = query });
        note(c, if (s.mode == .light) "Light supports addresses and latest. For receipts and history, select full or trusted mode." else "UserOps are matched against indexed records and the last 100 blocks.");
        for (try s.db.rows(a, "SELECT body FROM history WHERE q=?", &.{query})) |item| {
            badge(c, "Local copy");
            copy(c, item[0]);
            var lines = std.mem.splitScalar(u8, item[0], '\n');
            while (lines.next()) |l| {
                if (sign.validHex(l, 32)) {
                    if (button(c, l, false)) s.b.query.set(l);
                } else if (l.len > 0) ui.text(c, l, .{ .mono = true, .size = 12 });
            }
        }
        ui.divider(c);
        title(c, "Saved searches");
        for (try s.db.rows(a, "SELECT q FROM history ORDER BY rowid DESC LIMIT 10", &.{})) |item| {
            if (button(c, item[0], false)) s.b.query.set(item[0]);
        }
    }
    fn apps(s: *State, c: *C, ac: Account) !void {
        const a = c.alloc();
        {
            const b = box(c);
            defer b.end();
            const head = row(c);
            title(c, "Uniswap v3  /  Uniswap v2");
            badge(c, "Metal   /   Quote");
            head.end();
            note(c, "WETH → USDC   ·   Ethereum   ·   Compare read-only quotes from each protocol");
            const r = row(c);
            input(c, &s.b.quote, "Amount in WETH");
            const uni = button(c, "Uniswap", true);
            const v2 = button(c, "Uniswap v2", false);
            r.end();
            if (uni or v2) try s.run(if (uni) .quote else .v2, .{ .value = s.b.quote.text() });
            note(c, c.print("Uniswap     {s}", .{try s.db.get(a, "quote", "No cached quote")}));
            note(c, c.print("Uniswap v2     {s}", .{try s.db.get(a, "v2", "No cached quote")}));
        }
        {
            const b = box(c);
            defer b.end();
            const head = row(c);
            title(c, "Compound III");
            badge(c, "Metal   /   USDC");
            head.end();
            if (ac.addr.len > 0) {
                note(c, abbrev(c, ac.addr));
                if (button(c, "Read position", true)) try s.run(.compound, .{ .owner = ac.addr });
                note(c, try s.db.get(a, c.print("compound:{s}", .{ac.addr}), "No cached position"));
            } else note(c, "Add an account to read its lending position.");
        }
        {
            const b = box(c);
            defer b.end();
            const head = row(c);
            title(c, "Wrap ETH");
            badge(c, "Metal   /   WETH");
            head.end();
            if (eq(ac.kind, "Keychain")) {
                const r = row(c);
                defer r.end();
                input(c, &s.b.wrap_amount, "Amount in ETH");
                if (button(c, "Review deposit", true)) try s.run(.wrap, .{ .owner = ac.addr, .value = s.b.wrap_amount.text() });
            } else note(c, "Select a Keychain account to wrap ETH on Ethereum.");
        }
        const b = box(c);
        defer b.end();
        title(c, "Hosted apps");
        label(c, "External WebViews load third-party sites. They can see your IP address.", 13, ochre);
        const r = row(c);
        for (web) |e| if (button(c, e.name, false)) {
            s.external = e;
        };
        r.end();
        if (s.external) |e| {
            note(c, e.url);
            if (button(c, "Open external WebView", true)) try s.open(e.name, e.url, null, false);
        }
    }
    pub fn open(s: *State, name: Str, url: Str, html: ?Str, share: bool) !void {
        const app = s.app orelse return error.NoWindow;
        const a = s.alloc;
        const assets = try a.alloc(nano.Asset, if (share) 2 else 1);
        if (html) |data| {
            assets[0] = .{ .path = "/index.html", .data = try a.dupe(u8, data) };
            if (share) assets[1] = .{ .path = "/wallet.json", .data = try mcp.snapshot(s.db, a) };
        }
        const prefix = if (html == null) "External WebView" else if (share) "Shared snapshot" else "Local WebView";
        _ = try app.newWindow(.{ .title = try fmt(a, "{s}   /   {s}", .{ prefix, name }), .width = 980, .height = 740, .content = .{ .page = .{ .url = url, .private = true, .inspectable = false, .ipc_policy = .{ .origins = &.{"invalid"}, .main_frame_only = true }, .assets = if (html == null) &.{} else assets } } });
    }
    fn studio(s: *State, c: *C) !void {
        const pane = box(c);
        defer pane.end();
        title(c, "WebView studio");
        note(c, "Paste a self-contained HTML app with CSS and JavaScript. Shift-Return adds a line.");
        input(c, &s.b.appname, "App name");
        _ = ui.textField(c, &s.b.html, .{ .multiline = true, .mono = true, .max_lines = 12, .width = .fill, .placeholder = "<!doctype html>…" });
        const r = row(c);
        const save = button(c, "Save locally", true);
        const preview = button(c, "Preview", false);
        r.end();
        if (save) {
            const name = s.b.appname.text();
            const data = s.b.html.text();
            if (name.len == 0 or name.len > 60 or data.len == 0 or data.len > 262144) return error.InvalidApp;
            try s.db.exec("INSERT OR REPLACE INTO apps VALUES(?,?,'Local')", &.{ name, data });
            s.msg = "Saved on this Mac";
        }
        if (preview) try s.open(s.b.appname.text(), "/", s.b.html.text(), false);
        label(c, "Web code can contact the internet. Only share data with code you trust.", 13, ochre);
        note(c, "Sharing exposes cached balances, addresses and activity at /wallet.json for this window.");
        if (button(c, "Share snapshot and run", false)) try s.open(s.b.appname.text(), "/", s.b.html.text(), true);
        ui.divider(c);
        title(c, "Saved on this Mac");
        for (try s.db.rows(c.alloc(), "SELECT name,source FROM apps ORDER BY rowid DESC", &.{})) |item| {
            const entry = row(c);
            defer entry.end();
            label(c, item[0], 14, ink);
            badge(c, item[1]);
            ui.spacer(c);
            if (button(c, "Inspect", false)) {
                s.b.appname.set(item[0]);
                s.b.html.set((try s.db.rows(c.alloc(), "SELECT html FROM apps WHERE name=?", &.{item[0]}))[0][0]);
            }
            if (button(c, "Remove", false)) try s.db.exec("DELETE FROM apps WHERE name=?", &.{item[0]});
        }
    }
    fn agentView(s: *State, c: *C) !void {
        const pane = box(c);
        defer pane.end();
        title(c, "Local MCP access");
        note(c, "Launch " ++ product.title ++ " with the argument mcp from a stdio client.");
        note(c, "While enabled, connected clients can read all indexed accounts and recent activity,");
        note(c, "navigate, pin native metrics and save WebView code for inspection.");
        note(c, "Agents can explain a request and place it on the Rehearse screen. They cannot run, sign or send it,");
        note(c, "open apps, or change your node.");
        if (button(c, if (s.agents) "Disable agents" else "Enable for this session", true)) {
            s.agents = !s.agents;
            try mcp.lease(s.db, s.agents);
        }
        ui.divider(c);
        title(c, "Pinned metrics");
        for (try s.db.rows(c.alloc(), "SELECT title,metric FROM cards", &.{})) |item| {
            const r = row(c);
            defer r.end();
            label(c, item[0], 15, ink);
            badge(c, item[1]);
            ui.spacer(c);
            if (button(c, "Unpin", false)) try s.db.exec("DELETE FROM cards WHERE title=?", &.{item[0]});
        }
    }
    fn network(s: *State, c: *C) !void {
        const pane = box(c);
        defer pane.end();
        title(c, "Ethereum mainnet   /   ZEVM");
        note(c, "Light checks proofs. Full runs a local execution node. Trusted uses the upstream RPC directly.");
        const r = row(c);
        var requested: ?node.Mode = null;
        for ([_]node.Mode{ .light, .trusted, .full }) |mode| {
            if (button(c, @tagName(mode), s.mode == mode)) {
                s.full = mode == .full;
                if (!s.full) requested = mode;
            }
        }
        r.end();
        if (requested) |mode| try s.launch(mode);
        if (s.full) {
            label(c, "Requires a consensus client, inbound P2P and hundreds of GB on disk.", 14, ochre);
            if (button(c, "Start full node", true)) {
                try s.launch(.full);
                s.full = false;
            }
        }
        note(c, s.status);
        if (button(c, "Check node", false)) {
            try s.online(true);
            try s.job.start(.status, .{ .mode = s.mode }, null);
        }
        ui.divider(c);
        title(c, "Ethereum mainnet   /   Chain ID 1");
        note(c, "Light and full use local ZEVM. There is no automatic switch to trusted RPC.");
        note(c, "Light and trusted queries may disclose addresses to the execution provider.");
        label(c, if (eq(s.job.url, "https://eth.drpc.org")) "https://eth.drpc.org" else "Custom endpoint", 14, pine);
        note(c, "Personal data is stored in ~/.field-wallet/ethereum.sqlite on this Mac.");
        ui.divider(c);
        title(c, "Signing policy");
        note(c, "ML-DSA-65 signs a local authorization record. Ethereum enforces secp256k1 only.");
        label(c, "Experimental software. No backup or post-quantum protection on chain.", 13, ochre);
    }
    fn confirm(s: *State, c: *C, t: sign.Tx) !void {
        const a = c.alloc();
        const area = ui.div(c).column().sizeFull().p(48).gap(18);
        defer area.end();
        const pane = box(c);
        defer pane.end();
        title(c, if (t.wrap) "Review WETH deposit" else "Review ETH transfer");
        badge(c, "Ethereum mainnet   ·   1");
        label(c, c.print("{s} ETH", .{try sign.units(a, t.value, 18)}), 29, ink);
        label(c, c.print("From    {s}", .{t.from}), 16, ink);
        label(c, c.print("To         {s}", .{t.to}), 16, ink);
        note(c, c.print("Nonce {d}   ·   Gas limit {d}   ·   Data {s}", .{ t.nonce, t.gas, t.data() }));
        note(c, c.print("Max execution fee {s} ETH", .{try sign.units(a, @as(u256, t.fee) * t.gas, 18)}));
        note(c, "What stays    Nothing. This gives nobody permission to spend your assets later.");
        label(c, "This sends real funds. Check the recipient in full. Ethereum only verifies ECDSA.", 14, ochre);
        const r = row(c);
        defer r.end();
        if (button(c, "Cancel", false)) {
            s.review = null;
            s.msg = "Cancelled";
            return;
        }
        ui.spacer(c);
        if (button(c, "Sign and broadcast", true)) {
            s.review = null;
            try s.online(s.mode != .trusted);
            const signed = try t.authorize(a);
            try s.db.exec("INSERT OR REPLACE INTO approvals(hash,address,pubkey,signature,digest) VALUES(?,?,?,?,?)", &.{ signed.txid, t.from, signed.pubkey, signed.signature, signed.digest });
            try s.job.start(.broadcast, .{ .mode = s.mode }, signed);
            s.msg = "Broadcasting…";
        }
    }
};
