"""The three storyboards. Results on screen are read from evidence/*.json, never typed in by hand."""
import datetime as dt, json, pathlib
from kit import *

HERE = pathlib.Path(__file__).resolve().parent
SHA = "8972cea8bbd7992c254f60e83bccfef1707609e2"
CITE = SHA[:7]
facts = json.loads((HERE / "evidence/facts.json").read_text())
prod = json.loads((HERE / "evidence/product.json").read_text())
eng = json.loads((HERE / "evidence/engineering.json").read_text())

# Exact source lines shown on screen; checks.py compares them with a checkout.
EXCERPTS = {
    "spawn": ("src/work.zig", 35, ["j.done.store(false, .release);", "j.thread = try std.Thread.spawn(.{}, run, .{j});"]),
    "chain": ("src/work.zig", 48, ["const c = client(a, in.mode, j.url);", "try c.chain(1);", "if (c.light and !try node.ready(c)) return error.LightSyncing;"]),
    "window": ("src/ethereum.zig", 111, ["const from = if (last) |n| n -| 15 else head -| 99;", "return .{ .from = from, .end = @min(head, from +| 99) };"]),
}


def cite(key):
    path, line, lines = EXCERPTS[key]
    span = f"L{line}" if len(lines) == 1 else f"L{line}–{line + len(lines) - 1}"
    return f"{path} {span} @ {CITE}"


# ---------------------------------------------------------------- State
def s_open(c):
    c.text(LEFT, 118, "Field", 92, "bold")
    c.text(LEFT, 240, "An experimental Ethereum wallet for Mac", 32, color=LEAF)
    c.text(LEFT, 286, "Repository: evmts/wallet", 22, "mono", MUTED)
    for i, (n, s) in enumerate([("16 Dec 2026", "first commit"), ("0.0.1", "latest tag"), ("8", "commits on main")]):
        x = LEFT + i * 384
        c.line(x, 392, x + 330, 392, LINE, 2, 0.5 + i * 0.3)
        c.text(x, 410, n, 44, "bold", at=0.6 + i * 0.3)
        c.text(x, 470, s, 23, color=MUTED, at=0.6 + i * 0.3)
    c.source(f"Git history of evmts/wallet at {CITE}, read 25 Dec 2026")


def s_timeline(c):
    c.title("Eight commits in two days")
    t0, t1 = dt.datetime(2026, 12, 16, 20), dt.datetime(2026, 12, 18, 16)
    px = lambda t: LEFT + 20 + (t - t0) / (t1 - t0) * (RIGHT - LEFT - 40)
    y = 200
    c.line(LEFT, y, RIGHT, y, INK, 3, 0.2, 1.2)
    for day in (17, 18):
        x = px(dt.datetime(2026, 12, day))
        c.line(x, y - 34, x, y + 12, LINE, 2, 0.4)
        c.text(x + 8, y - 42, f"{day} Dec", 19, color=MUTED, at=0.4)
    for i, (when, tag) in enumerate(sorted(facts["field"]["commits"], key=lambda r: bool(r[1]))):  # tags on top
        c.dot(px(dt.datetime.fromisoformat(when).replace(tzinfo=None)), y, 8, AMBER if tag else LEAF, 0.8 + i * 0.12)
    c.dot(LEFT + 814, 118, 8, AMBER, 1.5)
    c.text(LEFT + 832, 106, "tagged release", 19, color=MUTED, at=1.5)
    c.dot(LEFT + 1000, 118, 8, LEAF, 1.5)
    c.text(LEFT + 1018, 106, "commit", 19, color=MUTED, at=1.5)
    rows = [("16 Dec 22:42", "First build: a wallet for Base"), ("16 Dec 23:17", "0.0.0: demo and a reproducible build recipe"),
            ("16 Dec 23:58", "0.0.1: moved to Ethereum mainnet"), ("17 Dec", "Cache labels, CI pricing and text contrast"),
            ("18 Dec 11:52", "Dependency update, the newest commit")]
    for i, (when, what) in enumerate(rows):
        yy = 268 + i * 60
        hot = what[0] == "0"
        c.text(LEFT, yy, when, 23, "mono", AMBER if hot else MUTED, at=1.6 + i * 0.7)
        c.text(LEFT + 220, yy - 2, what, 26, "bold" if hot else "sans", at=1.6 + i * 0.7)
    c.source(f"Commit and tag dates from git, UTC−8, at {CITE}")


def s_work(c):
    c.title("Reading works today; spending is risky")
    rows = [("Watch a public address", "ETH and USDC, readable offline", 1), ("Look up blocks and transactions", "Past blocks: full or trusted mode", 1),
            ("Compare Uniswap v2 and v3 quotes", "Read-only, and can be stale", 1), ("Let a local AI agent read the wallet", "Off until you enable it", 1),
            ("Send ETH from a local key", "Experimental and unaudited", 0), ("Back up or recover a key", "Not available", -1)]
    for i, (a, b, ok) in enumerate(rows):
        y, at = 128 + i * 74, 0.4 + i * 0.9
        col = (AMBER, LEAF, AMBER)[ok]
        c.text(LEFT, y + 4, {1: "Works", 0: "Risky", -1: "Missing"}[ok], 23, "bold", col, at=at)
        c.text(LEFT + 150, y, a, 27, "bold", at=at)
        c.text(LEFT + 730, y + 3, b, 23, color=MUTED, at=at)
        c.line(LEFT, y + 52, RIGHT, y + 52, LINE, 1, at)
    c.source(f"README.md @ {CITE}, 18 Dec 2026. Project's own description; the Mac app was not run here.")


def s_adoption(c):
    c.title("No usage figures could be found")
    rows = [("Users", "Unavailable", "The repository publishes no count"), ("Downloads", "Unavailable", "GitHub release data could not be read here"),
            ("Stars and issues", "Unavailable", "GitHub's API refused this session"), ("Growth", "Unavailable", "No published series, and nine days of history")]
    for i, (a, b, why) in enumerate(rows):
        y, at = 150 + i * 100, 0.4 + i * 0.8
        c.text(LEFT, y, a, 30, "bold", at=at)
        c.text(LEFT + 330, y, b, 30, color=AMBER, at=at)
        c.text(LEFT + 590, y + 5, why, 22, color=MUTED, at=at)
        c.line(LEFT, y + 62, RIGHT, y + 62, LINE, 1, at)
    c.source("Checked 25 Dec 2026. Unavailable means not found or not readable, not zero.")


def s_rivals(c):
    c.title("Other desktop wallets have years of history")
    x0, x1 = LEFT + 250, RIGHT - 30
    year = lambda s: (lambda d: d.year + (d.timetuple().tm_yday - 1) / 365.25)(dt.datetime.fromisoformat(s))
    px = lambda v: x0 + (v - 2018) / 9 * (x1 - x0)
    for y in range(2018, 2028):
        c.line(px(y), 150, px(y), 470, LINE, 1, 0.1)
        if y < 2027:
            c.text((px(y) + px(y + 1)) / 2, 482, str(y), 20, color=MUTED, at=0.1, anchor="ma")
    for i, r in enumerate(facts["wallets"]):
        y, at = 172 + i * 104, 0.7 + i * 1.3
        a, b = px(year(r["first"])), px(year(r["last"]))
        c.text(LEFT, y + 2, r["name"], 28, "bold", at=at)
        c.bar(a, y, max(b, a + 6), y + 34, AMBER if r["name"] == "Field" else LEAF, at)
        note = f"{r['commits']:,} commits, {r['tags']} tags"
        right = r["name"] == "Field"
        c.text(b if right else a, y + 42, note, 21, color=MUTED, at=at + 0.4, anchor="ra" if right else "la")
    c.text(LEFT, 540, "Bars run from the first to the newest commit on the default branch.", 21, at=1)
    c.source("Git history of floating/frame, RabbyHub/RabbyDesktop and evmts/wallet, read 25 Dec 2026")


def s_close(c):
    c.title("Look, but don't deposit")
    c.box(LEFT, 140, RIGHT, 300, WHITE, 0.3, AMBER)
    c.text(LEFT + 32, 166, "“Evaluate only with watch-only addresses.", 31, "bold", bg=WHITE, at=0.4)
    c.text(LEFT + 32, 222, "Do not deposit funds or use real keys.”", 31, "bold", bg=WHITE, at=0.4)
    for i, (a, b) in enumerate([("Good for", "Studying a small native wallet, or watching a public address"),
                                ("Not ready for", "Holding money: no audit, no backup, no recovery"),
                                ("Watch for", "An audit, a recovery flow and published usage")]):
        c.text(LEFT, 356 + i * 68, a, 25, "bold", LEAF, at=1.5 + i)
        c.text(LEFT + 230, 356 + i * 68, b, 25, at=1.5 + i)
    c.source(f"Quote: README.md L3–4 @ {CITE}, 18 Dec 2026")


STATE = Video("state", [
    (9, s_open, ["Field is an experimental Ethereum wallet for Mac.", "Its public history begins on 16 December 2026, so it is nine days old."]),
    (12, s_timeline, ["All eight commits landed within two days.", "Version 0.0.1 moved the wallet from Base to Ethereum mainnet, 41 minutes after 0.0.0."]),
    (13, s_work, ["Per its README, you can watch addresses, look up blocks and compare quotes.", "Sending ETH is experimental, and there is no way to back up or recover a key."]),
    (11, s_adoption, ["How many people use it? No figure is available.", "We found no published count, and could not read GitHub's download or star data."]),
    (14, s_rivals, ["Frame's code goes back to 2018 and Rabby Desktop's to 2022.", "This shows age and activity, not users. Field is just the thin line at the right."]),
    (11, s_close, ["The project's own advice is to use watch-only addresses and no real keys.", "Today it is something to study, not somewhere to keep money."]),
])


# ---------------------------------------------------------------- Product
def reply(step):
    r = prod[step]["response"]["result"]
    return r["content"][0]["text"], r["isError"]


def exchange(c, y, ask, step, at, note=None):
    """One tool call and Field's recorded reply."""
    text, err = reply(step)
    c.text(LEFT, y, "Agent asks", 21, "bold", MUTED, at=at)
    c.box(LEFT, y + 32, RIGHT, y + 88, PINE, at)
    c.text(LEFT + 22, y + 46, ask, 23, "mono", WHITE, PINE, at + 0.1)
    c.text(LEFT, y + 112, "Field replies", 21, "bold", MUTED, at=at + 1.6)
    c.box(LEFT, y + 144, RIGHT, y + 200, WHITE, at + 1.6, AMBER if err else LEAF)
    c.text(LEFT + 22, y + 158, text, 23, "monobold", AMBER if err else LEAF, WHITE, at + 1.7)
    c.text(RIGHT - 22, y + 160, "isError: " + str(err).lower(), 20, "mono", MUTED, WHITE, at + 1.7, anchor="ra")


RAN = "Real src/mcp.zig @ " + CITE + ", run on Linux. A test harness stood in for the Enable button; the Mac app was not run."


def p_open(c):
    c.text(LEFT, 110, "Let an AI agent use your wallet", 46, "bold")
    c.text(LEFT, 172, "without giving it a key", 46, "bold", LEAF)
    for i, (a, b) in enumerate([("It can", "pin a balance panel to your portfolio"), ("It can't", "sign or send a transaction"), ("You can", "switch it off, and it stops within seconds")]):
        c.text(LEFT, 310 + i * 74, a, 30, "bold", (LEAF, AMBER, INK)[i], at=0.8 + i * 1.1)
        c.text(LEFT + 190, 310 + i * 74, b, 30, at=0.8 + i * 1.1)
    c.source(RAN)


def p_config(c):
    c.title("1. Point your agent at Field")
    c.code(LEFT, 124, 720, ['{', '  "mcpServers": {', '    "field": {', '      "command": "/path/to/Field.app/', '          Contents/MacOS/field",', '      "args": ["mcp"]', '    }', '  }', '}'],
           f"Client config, from README.md @ {CITE}; path wrapped to fit", 0.3, 22, 36, (3, 4, 5))
    c.text(836, 140, "MCP", 30, "bold", LEAF, at=1.5)
    for i, s in enumerate(["The protocol many AI", "tools use to call other", "programs."]):
        c.text(836, 186 + i * 34, s, 23, at=1.5)
    c.text(836, 318, "No network port", 26, "bold", LEAF, at=3)
    for i, s in enumerate(["Your agent starts Field", "itself and talks to it over", "standard input and output."]):
        c.text(836, 360 + i * 34, s, 23, at=3)
    c.source("To follow along you need Field built on a Mac")


def p_locked(c):
    c.title("2. Before you allow it, every tool call is refused")
    exchange(c, 140, 'create_panel(title="My ETH", metric="eth")', "locked", 0.4)
    c.text(LEFT, 390, "The fix is in the error name:", 27, "bold", at=3.6)
    c.text(LEFT, 436, "open Agents in Field, then click Enable for this session.", 27, at=3.6)
    c.source(RAN)


def p_panel(c):
    c.title("3. Enable agents, then ask again")
    exchange(c, 120, 'create_panel(title="My ETH", metric="eth")', "panel", 0.4)
    c.text(LEFT, 352, "What changed in Field's local database", 25, "bold", at=3.4)
    (title, metric), = prod["cards"]
    for i, (k, v, why) in enumerate([("cards", f"{title} | {metric}", "The panel is saved"), ("navigate", prod["navigate"], "The app is told to show the portfolio")]):
        y = 402 + i * 58
        c.text(LEFT, y, k, 24, "mono", MUTED, at=3.8 + i * 0.7)
        c.text(LEFT + 190, y, v, 24, "monobold", LEAF, at=3.8 + i * 0.7)
        c.text(LEFT + 470, y, why, 24, at=3.8 + i * 0.7)
        c.line(LEFT, y + 42, RIGHT, y + 42, LINE, 1, 3.8 + i * 0.7)
    c.source(RAN)


def p_sign(c):
    c.title("4. Ask it to sign: there is no such tool")
    exchange(c, 120, "sign()", "sign", 0.4)
    c.text(LEFT, 352, "The complete tool list", 25, "bold", at=3.6)
    for i, tool in enumerate(prod["tools"]["response"]["result"]["tools"]):
        x, y = LEFT + i % 3 * 384, 402 + i // 3 * 68
        c.box(x, y, x + 356, y + 52, WHITE, 3.8 + i * 0.25, LINE)
        c.text(x + 20, y + 12, tool["name"], 23, "mono", bg=WHITE, at=3.8 + i * 0.25)
    c.source(RAN)


def p_lease(c):
    trials = prod["lease_seconds"]
    c.title("5. Access lapses when Field stops renewing it")
    x0, x1 = LEFT + 20, RIGHT - 60
    px = lambda s: x0 + s / 5 * (x1 - x0)
    c.box(px(0), 150, px(5), 440, WHITE, 0.2, radius=0)
    for s in range(6):
        c.line(px(s), 150, px(s), 440, LINE, 1, 0.2)
        c.text(px(s), 452, f"{s} s", 20, color=MUTED, at=0.2, anchor="ma")
    for i, v in enumerate(trials):
        y = 164 + i * 22.5
        c.bar(px(0), y, px(v), y + 13, LEAF, 0.8 + i * 0.12)
    c.line(px(1.4), 142, px(1.4), 440, AMBER, 3, 3)
    c.text(px(1.4) + 10, 116, "Field renews about here while agents are on", 20, color=AMBER, at=3)
    c.text(LEFT, 500, f"12 grants, never renewed: access ended after {min(trials):.1f} to {max(trials):.1f} seconds", 26, "bold", at=4)
    c.text(LEFT, 542, "Expiry is stored in whole seconds, so a grant lasts between three and four.", 22, at=4)
    c.source(f"Measured on Linux, 25 Dec 2026. Renewal every 4 ticks of 350 ms: src/view.zig L134, L151 @ {CITE}")


def p_check(c):
    c.title("How to tell it worked")
    text, _ = reply("revoked")
    rows = [("Saved", "The reply to create_panel, with isError: false"), ("My ETH", "The new panel, listed under Agents and shown in Portfolio"),
            ("UnknownTool", "The reply if the agent tries to sign"), (text, "The reply after you click Disable agents")]
    for i, (a, b) in enumerate(rows):
        y, at = 140 + i * 92, 0.4 + i * 1.3
        c.text(LEFT, y, a, 25, "monobold", (LEAF, LEAF, AMBER, AMBER)[i], at=at)
        c.text(LEFT + 340, y, b, 25, at=at)
        c.line(LEFT, y + 58, RIGHT, y + 58, LINE, 1, at)
    c.text(LEFT, 528, "While access is on, an agent can read every account you have added.", 25, "bold", at=6)
    c.source(f"Replies recorded on Linux; the panel's place in the window is from src/view.zig @ {CITE}")


PRODUCT = Video("product", [
    (9, p_open, ["Field lets an AI agent read your wallet and add to its screen.", "It never hands over a key. Here is the whole exchange."]),
    (11, p_config, ["First, add Field to your agent's MCP settings.", "The agent launches Field with the argument mcp. Nothing listens on the network."]),
    (10, p_locked, ["Ask for a balance panel straight away and Field says no.", "Agent access is off until you enable it in the app."]),
    (12, p_panel, ["Once access is on, the same request is saved.", "The new panel is stored locally, and the app is told to open the portfolio."]),
    (11, p_sign, ["Now ask it to sign something. Field has no tool by that name.", "Six tools exist: they read, navigate and save. None can sign or send."]),
    (13, p_lease, ["Permission is a short lease that the running app keeps renewing.", "If Field crashes, access still ends by itself within about four seconds."]),
    (12, p_check, ["To check your own setup, look for these four replies and results.", "Remember that an enabled agent can read all the accounts you added."]),
])


# ---------------------------------------------------------------- Engineering
FIX = "Fixture: synthetic local node with invented blocks and balances. No public network was used."


def e_open(c):
    c.text(LEFT, 60, "What happens when you click Sync?", 44, "bold")
    nodes = [("view.zig", "button"), ("work.zig", "background job"), ("ethereum.zig", "what to fetch"), ("store.zig", "SQLite cache")]
    for i, (a, b) in enumerate(nodes):
        x, at = LEFT + i * 292, 0.5 + i * 0.9
        c.box(x, 230, x + 236, 334, PINE, at)
        c.text(x + 118, 250, a, 25, "monobold", LIME, PINE, at, anchor="ma")
        c.text(x + 118, 290, b, 21, color=WHITE, bg=PINE, at=at, anchor="ma")
        if i < 3:
            c.line(x + 240, 282, x + 288, 282, INK, 3, at + 0.5, arrow=True)
    x = LEFT + 584
    c.line(x + 118, 338, x + 118, 408, INK, 3, 4.2, arrow=True)
    c.box(x, 412, x + 236, 516, WHITE, 4.6, LEAF)
    c.text(x + 118, 432, "rpc.zig", 25, "monobold", LEAF, WHITE, 4.6, anchor="ma")
    c.text(x + 118, 472, "Ethereum node", 21, bg=WHITE, at=4.6, anchor="ma")
    c.text(LEFT, 440, "Follow one click through five files", 25, "bold", at=5)
    c.source(f"src/ @ {CITE}")


def e_job(c):
    c.title("The click starts a thread, not a freeze")
    y = c.code(LEFT, 120, RIGHT - LEFT, EXCERPTS["spawn"][2], cite("spawn"), 0.4, 22, 36, (1,))
    c.text(LEFT, y + 14, "The window checks for a finished job every 350 ms and keeps drawing.", 25, at=1.5)
    y = c.code(LEFT, 322, RIGHT - LEFT, EXCERPTS["chain"][2], cite("chain"), 4, 22, 36, (1,))
    c.text(LEFT, y + 14, "Before reading anything, it confirms the node is on Ethereum mainnet: chain 1.", 25, at=5)
    c.source(f"350 ms tick: src/view.zig L134 @ {CITE}")


def e_calls(c):
    click = eng["clicks"][0]
    c.title(f"One first sync makes {len(click['calls'])} calls")
    names = {"eth_chainId": "Is this mainnet?", "eth_blockNumber": "What is the newest block?", "eth_getBalance": "How much ETH, at that block?", "eth_call": "How much USDC, at that block?"}
    logs = iter(["Transfers sent by this address", "Transfers received by this address", "Smart-account operations by this address"])
    for i, call in enumerate(click["calls"]):
        m, y, at = call["method"], 118 + i * 58, 0.4 + i * 0.75
        rng = f"{click['from']}–{click['to']}" if m == "eth_getLogs" else (str(int(call["params"][1], 16)) if len(call["params"]) > 1 else "")
        c.text(LEFT, y, str(i + 1), 23, "bold", MUTED, at=at)
        c.text(LEFT + 46, y, m, 23, "monobold", LEAF, at=at)
        c.text(LEFT + 330, y, names.get(m) or next(logs), 24, at=at)
        c.text(RIGHT, y, rng, 22, "mono", MUTED, at=at, anchor="ra")
        c.line(LEFT, y + 42, RIGHT, y + 42, LINE, 1, at)
    c.text(LEFT, 542, "Right: the block or range asked for. Light mode skips the last three.", 22, at=6)
    c.source(FIX)


def e_window(c):
    c.title("Each click fetches at most 100 blocks")
    c.code(LEFT, 110, RIGHT - LEFT, EXCERPTS["window"][2], cite("window"), 0.4, 22, 34)
    x0, x1 = LEFT + 130, RIGHT - 20
    px = lambda b: x0 + (b - 4900) / 310 * (x1 - x0)
    for b in range(4900, 5201, 50):
        c.line(px(b), 268, px(b), 510, LINE, 1, 1)
        c.text(px(b), 516, str(b), 19, "mono", MUTED, at=1, anchor="ma")
    clicks = eng["clicks"]
    for i, k in enumerate(clicks):
        y, at = 276 + i * 58, 1.6 + i * 1.5
        c.text(LEFT, y + 6, f"Click {i + 1}", 23, "bold", at=at)
        c.bar(px(k["from"]), y, px(k["to"] + 1), y + 40, LEAF, at)
        if i:
            c.bar(px(k["from"]), y, px(clicks[i - 1]["to"] + 1), y + 40, AMBER, at)
        wide = k["to"] - k["from"] > 60
        c.text(px(k["to"] + 1) - 10 if wide else px(k["from"]) - 10, y + 8, f"{k['from']}–{k['to']}", 20, "mono", WHITE if wide else INK, LEAF if wide else PAPER, at + 0.5, anchor="ra")
    c.bar(LEFT, 556, LEFT + 22, 574, AMBER, 3)
    c.text(LEFT + 32, 552, "16 blocks fetched again", 20, at=3)
    c.text(LEFT + 330, 552, "Newest block was 5000 at click 1, then 5200", 20, at=3)
    c.source(FIX)


def e_reorg(c):
    c.title("Why fetch 16 blocks twice? The chain can change")
    c.code(LEFT, 112, RIGHT - LEFT, ['BEGIN IMMEDIATE', 'DELETE FROM activity WHERE owner=? AND block BETWEEN ? AND ?', 'INSERT OR REPLACE INTO activity VALUES(?,?,?,?,?,?,?)', 'COMMIT'],
           f"SQL run by src/ethereum.zig L157, L159, L165, L173 @ {CITE}", 0.4, 22, 33, (1,))
    for col, (name, k) in enumerate([("After click 1", eng["clicks"][0]), ("After click 2", eng["clicks"][1])]):
        x, at = LEFT + col * 590, 3 + col * 2.6
        c.text(x, 330, name, 26, "bold", at=at)
        for r, (tx, block, kind, _) in enumerate(k["activity"]):
            y = 382 + r * 62
            hot = tx.startswith("0xbb")
            c.box(x, y, x + 546, y + 50, WHITE, at + 0.3, AMBER if hot else LINE)
            c.text(x + 20, y + 12, f"{tx[:6]}…", 22, "mono", bg=WHITE, at=at + 0.3)
            c.text(x + 150, y + 11, kind, 22, bg=WHITE, at=at + 0.3)
            c.text(x + 526, y + 12, f"block {block}", 22, "monobold", AMBER if hot else INK, WHITE, at + 0.3, anchor="ra")
    c.text(LEFT, 526, "The payment moved three blocks later. The old row is gone, not duplicated.", 24, "bold", at=7)
    c.source(FIX)


def e_result(c):
    c.title("The answer lands in SQLite, then on screen")
    for i, k in enumerate(eng["clicks"]):
        y, at = 128 + i * 52, 0.4 + i * 0.6
        c.text(LEFT, y, f"Click {i + 1}", 23, "bold", at=at)
        c.text(LEFT + 130, y, k["message"], 22, "mono", LEAF, at=at)
    bal, usd, block = eng["clicks"][-1]["wallet"]
    c.text(LEFT, 366, "Saved wallet row", 25, "bold", at=3.4)
    for i, (a, b) in enumerate([(f"{bal} ETH", "balance"), (f"{usd} USDC", "usdc"), (str(block), "block")]):
        x = LEFT + i * 384
        c.text(x, 412, a, 38, "bold", LEAF, at=3.8 + i * 0.4)
        c.text(x, 466, b, 21, "mono", MUTED, at=3.8 + i * 0.4)
    c.text(LEFT, 526, "The window reads this row on its next draw, so it still works offline.", 24, at=5.4)
    c.source(FIX)


def e_close(c):
    c.title("Three choices worth remembering")
    for i, (a, b) in enumerate([("Check the chain first", "A node on the wrong network is refused before any balance is read."),
                                ("Overlap, then replace", "Re-reading 16 blocks repairs short chain rewrites. Longer ones can be missed."),
                                ("Write it all or nothing", "One SQLite transaction holds the rows, the cursor and the balance.")]):
        y, at = 138 + i * 142, 0.4 + i * 1.8
        c.text(LEFT, y, a, 32, "bold", LEAF, at=at)
        c.text(LEFT, y + 48, b, 25, at=at)
        c.line(LEFT, y + 104, RIGHT, y + 104, LINE, 1, at)
    c.source(f"src/work.zig L49; src/ethereum.zig L111, L157–173 @ {CITE}")


ENGINEERING = Video("engineering", [
    (10, e_open, ["One click on Sync updates your balances and recent activity.", "We ran Field's real sync code against a local test node to trace it."]),
    (12, e_job, ["The click hands the work to a background thread, so the window stays responsive.", "The first question to the node is always whether it is on Ethereum mainnet."]),
    (13, e_calls, ["In full or trusted mode, a first sync makes seven calls.", "Two read balances at a fixed block, and three search the last 100 blocks for activity."]),
    (14, e_window, ["Catching up takes several clicks. Each one reads up to 100 blocks.", "Later clicks start 16 blocks back, so each full click moves 84 blocks forward."]),
    (14, e_reorg, ["The newest blocks can still be rewritten, which may move a payment.", "Field deletes the range and saves it afresh, so the moved payment appears once."]),
    (11, e_result, ["By the fourth click there are no blocks left to fetch.", "The balance and block number are saved locally for the window to display."]),
    (11, e_close, ["Check the network, overlap the reads, and write everything together.", "Those three choices keep the local copy consistent."]),
])
VIDEOS = {v.name: v for v in (STATE, PRODUCT, ENGINEERING)}
