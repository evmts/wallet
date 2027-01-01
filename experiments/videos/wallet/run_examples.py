#!/usr/bin/env python3
"""Run the two on-screen examples against Field's real Zig source and record what happened.

usage: run_examples.py --repo <evmts/wallet checkout> --zig <zig 0.17.1> --work <scratch dir>

Everything is local. The Ethereum node is a synthetic loopback fixture: heights, balances and
logs are invented test data, and no public RPC endpoint is contacted.
"""
import argparse, http.server, json, os, pathlib, platform, shutil, sqlite3, subprocess, tempfile, threading, time

HERE = pathlib.Path(__file__).resolve().parent
OWNER = "0x" + "11" * 20
PEER = "0x" + "22" * 20
USDC = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
ENTRYPOINT = "0x0000000071727de22e5e9d8baf0edac6f37da032"
TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"


def pad(address):
    return "0x" + "0" * 24 + address[2:]


def usdc_log(block, src, dst, units, tag):
    return dict(address=USDC, topics=[TRANSFER, pad(src), pad(dst)], data=f"0x{units:064x}",
                blockNumber=hex(block), transactionHash="0x" + tag * 32, logIndex="0x0")


class Node:
    """Just enough JSON-RPC to answer the calls ethereum.index makes."""
    def __init__(self):
        self.head, self.logs, self.calls = 5000, [], []
        node = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                body = json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": node.answer(req)}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.http.server_port}"
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    def answer(self, req):
        method, params = req["method"], req["params"]
        self.calls.append({"method": method, "params": params})
        if method == "eth_chainId":
            return "0x1"
        if method == "eth_blockNumber":
            return hex(self.head)
        if method == "eth_getBalance":
            return hex(3 * 10**18 // 2)
        if method == "eth_call":
            return f"0x{250_000_000:064x}"
        if method == "eth_getLogs":
            f = params[0]
            lo, hi = int(f["fromBlock"], 16), int(f["toBlock"], 16)
            def hit(log):
                return lo <= int(log["blockNumber"], 16) <= hi and len(log["topics"]) >= len(f["topics"]) and all(
                    want is None or want == got for want, got in zip(f["topics"], log["topics"]))
            return [log for log in self.logs if hit(log)]
        raise ValueError(method)


def build(repo, zig, work):
    src = work / "src"
    shutil.copytree(repo / "src", src)
    shutil.copy(HERE / "harness/harness.zig", src / "harness.zig")
    lib = pathlib.Path("/lib") / f"{platform.machine()}-linux-gnu"
    out = work / "harness"
    subprocess.run([zig, "build-exe", "harness.zig", "-lc", str(lib / "libcurl.so.4"), str(lib / "libsqlite3.so.0"),
                    f"-femit-bin={out}"], cwd=src, check=True,
                   env={**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(work / "zc"), "ZIG_LOCAL_CACHE_DIR": str(work / "zl")})
    return out


class Mcp:
    def __init__(self, exe, db):
        self.p = subprocess.Popen([exe, "mcp", db], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.n = 0

    def ask(self, method, params=None):
        self.n += 1
        req = {"jsonrpc": "2.0", "id": self.n, "method": method}
        if params is not None:
            req["params"] = params
        self.p.stdin.write(json.dumps(req) + "\n")
        self.p.stdin.flush()
        return {"request": req, "response": json.loads(self.p.stdout.readline())}

    def tool(self, name, **args):
        return self.ask("tools/call", {"name": name, "arguments": args})

    def close(self):
        self.p.stdin.close()
        self.p.wait(10)


def product(exe, work):
    db = str(work / "product.sqlite")
    run = lambda *a: subprocess.run([exe, a[0], db, *a[1:]], check=True)
    run("watch", OWNER)
    client, log = Mcp(exe, db), {}
    log["initialize"] = client.ask("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "demo", "version": "0"}})
    log["locked"] = client.tool("create_panel", title="My ETH", metric="eth")
    run("grant")
    log["tools"] = client.ask("tools/list")
    log["panel"] = client.tool("create_panel", title="My ETH", metric="eth")
    log["sign"] = client.tool("sign")
    log["snapshot"] = client.tool("wallet_snapshot")
    con = sqlite3.connect(db)
    log["cards"] = con.execute("SELECT title,metric FROM cards").fetchall()
    log["navigate"] = con.execute("SELECT v FROM settings WHERE k='navigate'").fetchone()[0]
    run("revoke")
    log["revoked"] = client.tool("wallet_snapshot")
    # How long does one unrenewed grant last? Start each trial at a different phase of the second.
    trials = []
    for i in range(12):
        time.sleep((i / 12 - time.time()) % 1)
        run("grant")
        t0, ok = time.monotonic(), 0
        while not client.tool("wallet_snapshot")["response"]["result"]["isError"]:
            ok = time.monotonic() - t0
            time.sleep(0.02)
            assert ok < 10
        trials.append(round(time.monotonic() - t0, 2))
    log["lease_seconds"] = trials
    client.close()
    return log


def engineering(exe, work):
    db, node, clicks = str(work / "sync.sqlite"), Node(), []
    env = {k: v for k, v in os.environ.items() if "proxy" not in k.lower()}  # loopback only
    subprocess.run([exe, "watch", db, OWNER], check=True)
    keep = usdc_log(4950, PEER, OWNER, 250_000_000, "aa")
    orphan = usdc_log(4995, OWNER, PEER, 40_000_000, "bb")
    moved = usdc_log(4998, OWNER, PEER, 40_000_000, "bb")  # same tx, re-mined three blocks later
    plan = [(5000, [keep, orphan]), (5200, [keep, moved]), (5200, [keep, moved]), (5200, [keep, moved])]
    for head, logs in plan:
        node.head, node.logs, node.calls = head, logs, []
        out = subprocess.run([exe, "sync", db, OWNER, node.url], check=True, capture_output=True, text=True, env=env)
        con = sqlite3.connect(db)
        s = dict(con.execute("SELECT k,v FROM settings"))
        ranges = [c["params"][0] for c in node.calls if c["method"] == "eth_getLogs"]
        clicks.append({
            "head": head, "message": out.stderr.strip(), "from": int(ranges[0]["fromBlock"], 16), "to": int(ranges[0]["toBlock"], 16),
            "calls": node.calls, "first": s[f"first:{OWNER}"], "last": s[f"last:{OWNER}"],
            "activity": con.execute("SELECT tx,block,kind,detail FROM activity ORDER BY block").fetchall(),
            "wallet": con.execute("SELECT balance,usdc,block FROM wallets").fetchone()})
        con.close()
    node.http.shutdown()
    return {"owner": OWNER, "clicks": clicks}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--repo", type=pathlib.Path, required=True)
    p.add_argument("--zig", required=True)
    p.add_argument("--work", type=pathlib.Path, required=True)
    a = p.parse_args()
    a.work.mkdir(parents=True, exist_ok=True)
    work = pathlib.Path(tempfile.mkdtemp(prefix="run-", dir=a.work.resolve()))
    exe = str(build(a.repo.resolve(), a.zig, work))
    (HERE / "evidence").mkdir(exist_ok=True)
    for name, fn in (("product", product), ("engineering", engineering)):
        (HERE / f"evidence/{name}.json").write_text(json.dumps(fn(exe, work), indent=1) + "\n")
        print("recorded", name)


if __name__ == "__main__":
    main()
