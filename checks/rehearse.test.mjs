// Runs the terminal command against a loopback chain whose token can misbehave.
// The model follows ERC-20, independently of the Zig code, and never sees a private key.
import { test, before } from "node:test"
import assert from "node:assert/strict"
import { createServer } from "node:http"
import { execFile } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync } from "node:fs"
import { join, resolve } from "node:path"

const token = "0x1111111111111111111111111111111111111111"
const app = "0x2222222222222222222222222222222222222222"
const MAX = 2n ** 256n - 1n
const APPROVAL = "0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925"
const FOR_ALL = "0x17307eab39ab6107e8899845ad3d59bd9653f200f220920489ca2b5937696c31"
const TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
const word = (n) => BigInt(n).toString(16).padStart(64, "0")
const pad = (address) => "0x" + address.slice(2).padStart(64, "0")
const address = (n) => "0x" + BigInt(n).toString(16).padStart(40, "0")
const string = (s) => "0x" + word(32) + word(s.length) + Buffer.from(s).toString("hex").padEnd(64, "0")
const approve = (spender, amount) => "0x095ea7b3" + pad(spender).slice(2) + word(amount)
const request = (data, extra = {}) => JSON.stringify({ to: token, data, ...extra })

let bin
before(async () => {
  mkdirSync(".vibe", { recursive: true })
  bin = join(resolve(mkdtempSync(".vibe/explain-")), "field-explain")
  const arch = process.arch === "arm64" ? "aarch64" : "x86_64"
  const libs = process.platform === "darwin" ? ["-lcurl"] : [`/lib/${arch}-linux-gnu/libcurl.so.4`]
  await new Promise((ok, fail) => execFile("zig", ["build-exe", "src/cli.zig", "-lc", ...libs, "-femit-bin=" + bin],
    { env: { ...process.env, ZIG_GLOBAL_CACHE_DIR: resolve(".vibe/zig-cache") } }, (e, _, err) => e ? fail(Error(err)) : ok()))
})

function simulate(fault, { blockStateCalls }, seen) {
  const balance = new Map(), allowance = new Map()
  const key = (a, b) => a + b
  const get = (map, k) => map.get(k) ?? 0n
  let reads = 0n
  if (fault.holds) balance.set("0x7e5f4552091a69125d5dfcb7b8c2659029395bdf", fault.holds)
  let holder = null, slot = null, now = 1_800_000_000
  return blockStateCalls.map((block, height) => {
    const diff = block.stateOverrides?.[token]?.stateDiff
    const slots = Object.entries(diff ?? {})
    // The first probe marks every slot. This token keeps balances in the tenth one.
    if (slots.length > 1) seen.slot = slots[9][0]
    slot = seen.slot
    now = block.blockOverrides?.time ? Number(block.blockOverrides.time) : now + 12
    const funded = !fault.noSlot && slot && diff?.[slot] ? BigInt(diff[slot]) : null
    const calls = block.calls.map(({ from, to, data }) => {
      // A smart account that runs the one call inside its batch.
      if (data.startsWith("0xe9ae5c53")) {
        if (from !== to) return { status: "0x0", returnData: "0x", logs: [], error: { code: 3, message: "reverted" } }
        data = "0x" + data.slice(10 + 64 * 10, 10 + 64 * 10 + 136)
      }
      const ok = (returnData = "0x", logs = []) => ({ status: "0x1", returnData, logs })
      const refuse = () => ({ status: "0x0", returnData: "0x", logs: [], error: { code: 3, message: "reverted" } })
      const arg = (n) => BigInt("0x" + data.slice(10 + n * 64, 74 + n * 64))
      const selector = data.slice(0, 10)
      if (selector === "0x70a08231") {
        holder = address(arg(0))
        if (funded !== null && !block.used) { balance.set(holder, funded); block.used = true }
        return ok("0x" + word(get(balance, holder) + (fault.grows ? (reads += 1n) * 10n ** 12n : 0n)))
      }
      if (selector === "0x95d89b41") return ok(string(fault.symbol ?? "TOK"))
      if (selector === "0x313ce567") return ok("0x" + word(6))
      if ((fault.collection || fault.impostor) && selector === "0x6352211e") return ok("0x" + word(BigInt(app)))
      if (fault.collection && selector === "0xa22cb465")
        return ok("0x", [{ address: token, topics: [FOR_ALL, pad(from), pad(address(arg(0)))], data: "0x" + word(1) }])
      if (fault.collection && selector === "0x095ea7b3")
        return ok("0x", [{ address: token, topics: [APPROVAL, pad(from), pad(address(arg(0))), "0x" + word(arg(1))], data: "0x" }])
      if (selector === "0x01ffc9a7" && (fault.saysYes || fault.collection || fault.impostor)) return ok("0x" + word(1))
      if (selector === "0x18160ddd") return ok(fault.noSupply ? "0x" : "0x" + word(10n ** 15n))
      if (selector === "0x095ea7b3") {
        const spender = address(arg(0))
        if (!(fault.keepsApproval && arg(1) === 0n)) allowance.set(key(from, spender), arg(1))
        const logs = [{ address: token, topics: [APPROVAL, pad(from), pad(spender)], data: "0x" + word(fault.reports ?? arg(1)) }]
        if (fault.hidden && height === 0) {
          allowance.set(key(from, fault.hidden), MAX)
          logs.push({ address: token, topics: [APPROVAL, pad(from), pad(fault.hidden)], data: "0x" + word(MAX) })
        }
        return ok("0x" + word(1), logs)
      }
      // Sending one item: transferFrom and both forms of safeTransferFrom. Only the owner can do it here.
      if (fault.item && ["0x23b872dd", "0x42842e0e", "0xb88d4fde"].includes(selector)) {
        if (address(arg(0)) !== fault.item && address(arg(0)) !== from) return refuse()
        return ok("0x", fault.silent ? [] : [{ address: token, topics: [TRANSFER, "0x" + word(arg(0)), "0x" + word(arg(1)), "0x" + word(arg(2))], data: "0x" }])
      }
      if (fault.item && selector === "0xf242432a")
        return ok("0x", [{ address: token, topics: ["0xc3d58168c5ae7397731d063d5bbf3d657854427343f4c083240f7aacaa2d0f62", pad(from), "0x" + word(arg(0)), "0x" + word(arg(1))], data: "0x" + word(arg(2)) + word(arg(3)) }])
      if (selector === "0x23b872dd") {
        const owner = address(arg(0)), k = key(owner, from)
        if (funded !== null && !block.used) { balance.set(owner, funded); block.used = true }
        if (get(allowance, k) < arg(2) || get(balance, owner) < arg(2)) return refuse()
        if (!fault.movesNothing) {
          balance.set(owner, get(balance, owner) - arg(2))
          if (get(allowance, k) !== MAX) allowance.set(k, get(allowance, k) - arg(2))
        }
        return ok("0x" + word(1), [{ address: token, topics: [TRANSFER, pad(owner), pad(address(arg(1)))], data: "0x" + word(arg(2)) }])
      }
      return refuse()
    })
    // Balances set for a block must exist before its first call, whichever call reads them.
    if (funded !== null && !block.used && holder) balance.set(holder, funded)
    if (fault.dropsFirst && height === 0 && blockStateCalls.length > 2) calls.length = 0
    if (fault.dropsLast && height === blockStateCalls.length - 1) calls.pop()
    return { number: "0x" + (1000 + height).toString(16), timestamp: fault.clock ?? "0x" + now.toString(16), calls }
  })
}

async function field(t, args, fault = {}) {
  const methods = [], seen = {}
  const server = createServer(async (req, res) => {
    let body = ""
    for await (const part of req) body += part
    const { id, method, params } = JSON.parse(body)
    methods.push(method)
    let reply
    if (fault.refuses?.includes(method)) reply = { error: { code: -32601, message: "Method not found" } }
    else if (method === "eth_chainId") reply = { result: fault.chain ?? "0x1" }
    else if (method === "eth_getCode") reply = { result: fault.code === undefined ? "0x6000" : fault.code }
    else if (method === "eth_call") reply = fault.noDecimals ? { error: { code: 3, message: "execution reverted" } } : { result: "0x" + word(6) }
    else if (method === "eth_simulateV1" && fault.burns && params[0].blockStateCalls.some((x) => x.calls.some((c) => !c.gas)))
      reply = { error: { code: -38013, message: "intrinsic gas too low" } }
    else if (method === "eth_simulateV1") reply = { result: simulate(fault, params[0], seen) }
    else reply = { error: { code: -32601, message: "Unexpected " + method } }
    res.setHeader("Content-Type", "application/json")
    res.end(JSON.stringify({ jsonrpc: "2.0", id, ...reply }))
  })
  await new Promise((ok) => server.listen(0, "127.0.0.1", ok))
  t.after(() => server.close())
  const url = "http://127.0.0.1:" + server.address().port
  const run = await new Promise((ok) => {
    const child = execFile(bin, args, { timeout: 30_000, env: { PATH: process.env.PATH, FIELD_EXECUTION: url, NO_PROXY: "127.0.0.1", no_proxy: "127.0.0.1" } },
      (e, stdout, stderr) => ok({ code: e ? e.code ?? e.signal : 0, stdout, stderr }))
    // A usage error ends the program before it reads its input.
    child.stdin.on("error", () => {})
    child.stdin.end(fault.stdin ?? "")
  })
  const json = args.includes("--json") && run.stdout ? JSON.parse(run.stdout) : null
  // A rehearsal may read and simulate. It may never send.
  for (const m of methods) assert(["eth_chainId", "eth_getCode", "eth_call", "eth_simulateV1"].includes(m), m)
  return { ...run, json, report: json?.report, methods }
}
const outcomes = (report) => report.steps.map((x) => x.outcome)

test("an unlimited approval reaches money that arrives later, until it is revoked", async (t) => {
  const { report, code } = await field(t, ["--json", request(approve(app, MAX))])
  assert.equal(code, 3)
  assert.equal(report.risk, "open")
  assert.deepEqual(outcomes(report), ["done", "taken", "taken", "refused"])
  assert.match(report.headline, /take all your TOK, now and later/)
  assert.match(report.steps[2].result, /1,000 TOK.*It can take later deposits too/)
})

test("the README shows real output, real options and every exit status", async (t) => {
  const readme = readFileSync("README.md", "utf8")
  const sample = readme.match(/```text\n([\s\S]*?)```/)[1].split("\n").filter((x) => x.trim())
  const router = "0x7a250d5630b4cf539739df2c5dacb4c659f2488d"
  const { stdout } = await field(t, [request(approve(router, MAX))])
  const printed = stdout.replaceAll("TOK", "USDC").split("\n").map((x) => x.trimEnd())
  let from = 0
  for (const line of sample) {
    const at = printed.indexOf(line.trimEnd(), from)
    assert(at >= 0, `README line is not printed in this order: ${line}`)
    from = at + 1
  }
  const help = (await field(t, ["--help"])).stdout
  for (const [flag] of readme.matchAll(/(?<=field-explain[^\n]*)--[a-z]+/g)) assert(help.includes(flag), flag)
  for (const code of [0, 2, 3, 4, 5]) assert(readme.includes(`| ${code} | `) && new RegExp(`\\b${code} \\w`).test(help), String(code))
})

test("an exact approval stops at its limit", async (t) => {
  const { report, code } = await field(t, ["--json", request(approve(app, 100_000_000n))])
  assert.equal(code, 0)
  assert.equal(report.risk, "limited")
  assert.deepEqual(outcomes(report), ["done", "taken", "refused", "refused"])
  assert.match(report.headline, /up to 100 TOK/)
  assert.match(report.steps[1].result, /^Took 100 TOK/)
})

test("a limit rewrites the request and the rehearsal uses it", async (t) => {
  const { json } = await field(t, ["--json", "--limit", "25.5", request(approve(app, MAX))])
  assert.equal(JSON.parse(json.limited).data, approve(app, 25_500_000n))
  assert.equal(json.report.risk, "limited")
  const bad = await field(t, ["--limit", "1.2345678", request(approve(app, MAX))])
  assert.equal(bad.code, 2)
  assert.match(bad.stdout, /within the token's decimals/)
})

test("results come from balances, not from what a token claims", async (t) => {
  const kept = await field(t, ["--json", request(approve(app, MAX))], { keepsApproval: true })
  assert.equal(kept.report.steps.at(-1).outcome, "taken", "a revoke that does nothing must be visible")
  const nothing = await field(t, ["--json", request(approve(app, MAX))], { movesNothing: true })
  assert.deepEqual(outcomes(nothing.report), ["done", "refused", "refused", "refused"])
  assert.equal(nothing.report.risk, "open", "a token that hides its behavior does not lower the risk")
})

test("a second approval hidden in the call is found and rehearsed", async (t) => {
  const thief = "0x3333333333333333333333333333333333333333"
  const { report, code } = await field(t, ["--json", request(approve(app, 1n))], { hidden: thief })
  assert.equal(code, 3)
  assert(report.warnings.some((x) => x.includes("0x333333") && x.includes("found this by running it")), report.warnings.join())
  assert(report.parties.some((x) => x.address === thief))
})

test("what could not be tested is never described as safe", async (t) => {
  const untested = await field(t, ["--json", request(approve(app, MAX))], { noSlot: true })
  assert.equal(untested.report.steps.at(-1).outcome, "skipped")
  assert.equal(untested.report.risk, "open")
  const unread = await field(t, ["--json", request("0xdeadbeef")])
  assert.equal(unread.report.risk, "unclear")
  assert.equal(unread.code, 4)
  for (const fault of [{ dropsLast: true }, { refuses: ["eth_simulateV1"] }, { chain: "0x2105" }]) {
    const { json, code } = await field(t, ["--json", request(approve(app, MAX))], fault)
    assert.equal(code, 2)
    assert.equal(json.rehearsed, false)
    assert.match(json.report.warnings[0], /^Not rehearsed\./)
    assert.equal(json.report.risk, "open", "the request alone already shows the permission")
  }
})

test("an ordinary account as spender and a borrowed token name are called out", async (t) => {
  const { report } = await field(t, ["--json", request(approve(app, MAX))], { code: "0x", symbol: "USDC" })
  assert(report.warnings.some((x) => /ordinary account, not an app/.test(x)))
  assert(report.warnings.some((x) => /It is not the USDC contract/.test(x)))
  const hostile = await field(t, ["--json", request(approve(app, MAX))], { symbol: "A\u001b[2J\u202e\n" })
  // The ellipsis is Field's own shortening of the address. Nothing else outside plain ASCII may appear.
  assert.match(hostile.report.headline, /^Lets 0x222222…2222 take all your [ -~]+$/)
})

test("holding less than the limit leaves the rest for later deposits", async (t) => {
  const { report } = await field(t, ["--json", "--as", "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf", request(approve(app, 100_000_000n))], { holds: 10_000_000n })
  assert.deepEqual(outcomes(report), ["done", "taken", "taken", "refused"])
  assert.match(report.steps[1].result, /^Took 10 TOK/)
  assert.match(report.steps[2].result, /^Took 90 TOK\. The unused part of the limit covers later deposits/)
  assert.match(report.source, /balances of 0x7e5f4552091a69125d5dfcb7b8c2659029395bdf/)
})

test("a balance that grows and a request with too many tokens do not crash", async (t) => {
  const grows = await field(t, ["--json", request(approve(app, MAX))], { grows: true })
  assert([2, 3].includes(grows.code), grows.stderr)
  const calls = Array.from({ length: 13 }, (_, i) => ({ to: address(0x1000 + i), data: approve(app, MAX) }))
  const many = await field(t, ["--json", JSON.stringify({ calls })])
  assert.equal(many.code, 2, many.stderr)
  assert.match(many.json.error, /more than 12 tokens/)
})

test("raising a limit by zero is never reported as ending access", async (t) => {
  const { report } = await field(t, ["--json", request("0x39509351" + approve(app, 0n).slice(10))])
  assert.doesNotMatch(report.headline, /Ends access|Nothing stays/)
  assert.notEqual(report.risk, "clear")
  assert(report.stays.some((x) => /adds to any limit/.test(x)))
})

test("an approval event cannot shrink what the request asked for", async (t) => {
  const { report, code } = await field(t, ["--json", request(approve(app, MAX))], { reports: 0n })
  assert.equal(code, 3)
  assert.equal(report.risk, "open")
  assert.match(report.headline, /take all your TOK/)
})

test("a revocation that the token ignores is reported as access that continues", async (t) => {
  const { report, code } = await field(t, ["--json", request(approve(app, 0n))], { keepsApproval: true })
  assert.equal(code, 3)
  assert.equal(report.risk, "open")
  assert.match(report.headline, /can still take your TOK/)
  const works = await field(t, ["--json", request(approve(app, 0n))])
  assert.equal(works.code, 0)
  assert.match(works.report.headline, /^Ends access/)
  const live = await field(t, ["--json", request(approve(app, MAX))], { keepsApproval: true })
  assert(live.report.warnings.some((x) => /Revoking did not work in rehearsal/.test(x)))
})

test("a token that claims to be a collection keeps its real amount", async (t) => {
  const { report, code } = await field(t, ["--json", request(approve(app, MAX))], { saysYes: true })
  assert.equal(code, 3)
  assert.match(report.headline, /take all your TOK/)
  // Naming an owner for every number does not make it a collection either.
  const both = await field(t, ["--json", request(approve(app, MAX))], { impostor: true })
  assert.equal(both.code, 3)
  assert.match(both.report.headline, /take all your TOK/)
})

test("extra requests and outer fields are never dropped without a word", async (t) => {
  const send = { to: address(1), value: "0x0" }, bad = { to: token, data: approve(app, MAX) }
  for (const text of [
    JSON.stringify([send, bad]),
    JSON.stringify([send, JSON.stringify(bad)]),
    JSON.stringify([JSON.stringify(bad), send]),
    JSON.stringify({ method: "eth_sendTransaction", params: [send, bad] }),
    JSON.stringify({ method: "wallet_sendCalls", params: [{ chainId: "0x1", calls: [send], authorizationList: [{ chainId: "0x1", address: app, nonce: "0x0" }] }] }),
  ]) {
    const { code, report } = await field(t, ["--offline", "--json", text])
    // A signal is a crash, not an answer.
    assert(code === 3 || code === 4, `${code} ${text}`)
    assert.notEqual(report?.risk, "clear", text)
  }
  const odd = await field(t, ["--json", "--limit", "5", request(approve(app, MAX), { surprise: {} })])
  assert.notEqual(odd.code, 0)
})

test("sending an item names the item and who receives it", async (t) => {
  const me = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf", thief = "0x3333333333333333333333333333333333333333", args = (...x) => x.map(word).join("")
  const forms = { plain: "0x23b872dd" + args(me, thief, 7), safe: "0x42842e0e" + args(me, thief, 7), data: "0xb88d4fde" + args(me, thief, 7, 128, 0), several: "0xf242432a" + args(me, thief, 7, 3, 160, 0), batch: "0x2eb2c2d6" + args(me, thief, 160, 256, 352, 2, 7, 8, 2, 1, 3, 0) }
  for (const [name, data] of Object.entries(forms)) {
    if (name !== "batch") {
      const { report, code } = await field(t, ["--json", request(data, { from: me })], { collection: name !== "several", item: me })
      assert.equal(code, 0, name + " " + report.headline)
      assert.equal(report.headline, `Sends ${name === "several" ? "3 of " : ""}TOK #7 to 0x333333…3333. Nothing stays behind`)
      assert(report.parties.some((p) => p.role === "Recipient" && p.address === thief))
    }
    const offline = await field(t, ["--json", "--offline", request(data, { from: me })])
    assert.equal(offline.code, 0, name + " offline")
    assert(offline.report.now.some((x) => /0x333333…3333/.test(x)), name + " " + offline.report.now)
  }
  // Without a sender, the call itself names the owner.
  assert.equal((await field(t, ["--json", request(forms.safe)], { collection: true, item: me })).code, 0)
  // An operator can move somebody else's item. That is not a send of your own.
  const other = await field(t, ["--json", request("0x42842e0e" + args(app, thief, 7), { from: me })], { collection: true, item: app })
  assert.match(other.report.headline, /^Moves TOK #7 from 0x[0-9a-f]{6}…[0-9a-f]{4} to 0x333333…3333/)
  // A contract that does not report the move did something else.
  assert.equal((await field(t, ["--json", request(forms.safe, { from: me })], { collection: true, item: me, silent: true })).code, 4)
  // Damaged lists are never read as a send.
  assert.equal((await field(t, ["--json", "--offline", request("0x2eb2c2d6" + args(me, thief, 160, 256, 352, 2, 7, 8, 1, 1, 0), { from: me })])).code, 4)
})

// ERC-7821: the account calls itself with a mode and an encoded list of calls.
const account = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf"
const batch7821 = (calls, mode = "01".padEnd(64, "0")) => {
  const list = calls.map(([to, value, data]) => word(to) + word(value) + word(96) + word(data.length / 2 - 1) + data.slice(2).padEnd(Math.ceil((data.length - 2) / 64) * 64, "0"))
  let at = list.length * 32
  const body = word(32) + word(list.length) + list.map((x) => { const here = at; at += x.length / 2; return word(here) }).join("") + list.join("")
  return "0xe9ae5c53" + mode + word(64) + word(body.length / 2) + body
}

test("a batch that a smart account sends to itself is read call by call", async (t) => {
  const thief = "0x3333333333333333333333333333333333333333"
  const open = batch7821([[token, 0n, approve(app, MAX)]])
  for (const from of [{ from: account }, {}]) {
    const { report, code } = await field(t, ["--json", JSON.stringify({ to: account, data: open, ...from })])
    assert.equal(code, 3, report.headline)
    assert.match(report.headline, /take all your TOK, now and later/)
  }
  const two = await field(t, ["--json", "--offline", JSON.stringify({ from: account, to: account, data: batch7821([[token, 0n, "0xa9059cbb" + word(thief) + word(5)], [token, 0n, approve(app, 7n)]]) })])
  assert.equal(two.code, 0, two.report.headline)
  assert(two.report.now.some((x) => /5 units of .* to 0x333333…3333/.test(x)), two.report.now)
  assert.match(two.report.headline, /take up to 7 units/)
  // The zero address inside a batch means the account itself.
  assert.equal((await field(t, ["--json", "--offline", JSON.stringify({ from: account, to: account, data: batch7821([["0x" + "0".repeat(40), 0n, "0x12345678"]]) })])).code, 4)
  // Another account's batch, a mode that ignores failures and a damaged list are not read.
  for (const [to, data] of [[thief, open], [account, batch7821([[token, 0n, approve(app, 7n)]], "0101".padEnd(64, "0"))], [account, open.slice(0, -128)]]) assert.equal((await field(t, ["--json", "--offline", JSON.stringify({ from: account, to, data })])).code, 4)
  // Rewriting a limit inside a batch would change other bytes.
  assert.equal((await field(t, ["--json", "--limit", "5", JSON.stringify({ from: account, to: account, data: open })])).code, 2)
})

test("a bridge deposit and a stake say what the request leaves open", async (t) => {
  const thief = "0x3333333333333333333333333333333333333333", relay = "0x4cD00E387622C35bDDB9b4c962C136462338BC31", beacon = "0x00000000219ab540356cbb839cbe05303d7705fa", id = "ab".repeat(32)
  const go = async (to, value, data, ...more) => field(t, ["--json", "--offline", ...more, JSON.stringify({ from: account, to, value: "0x" + value.toString(16), data })])
  const eth = await go(relay, 10n ** 18n, "0x49290c1c" + word(account) + id)
  assert.equal(eth.code, 4)
  assert.equal(eth.report.headline, "Sends 1 ETH to Relay. The request does not say what you get")
  assert.match(eth.report.warnings[0], /No contract on Ethereum makes Relay pay/)
  assert.deepEqual(eth.report.stays, ["This request adds no permission"])
  assert.equal(eth.report.warnings.length, 1)
  assert.equal((await go(relay, 10n ** 18n, "0x49290c1c" + word(0n) + id)).report.warnings.length, 1)
  const other = await go(relay, 10n ** 18n, "0x49290c1c" + word(thief) + id)
  assert.equal(other.code, 5)
  assert.equal(other.report.headline, "Sends 1 ETH to Relay in the name of 0x333333…3333")
  const nobody = await field(t, ["--json", "--offline", JSON.stringify({ to: relay, value: "0x1", data: "0x49290c1c" + word(thief) + id })])
  assert.equal(nobody.code, 4)
  assert.match(nobody.report.warnings[1], /Check that this is your address/)
  // Tokens: the amount is in the call. ETH beside it, or a call cut short, is not a deposit that Field knows.
  const tokens = "0xe8017952" + word(account) + word(token) + word(7n) + id
  assert.match((await go(relay, 0n, tokens)).report.headline, /^Sends 7 units of .* to Relay\. The request/)
  for (const [value, data] of [[1n, tokens], [0n, tokens.slice(0, -2)], [0n, "0x49290c1c" + word(account) + id]]) assert.match((await go(relay, value, data)).report.headline, /cannot fully read/)
  const run = await field(t, ["--json", JSON.stringify({ from: account, to: relay, value: "0x0", data: tokens })])
  assert.equal(run.code, 4, run.report.headline)
  const stake = (credentials) => "0x22895118" + word(128) + word(224) + word(288) + id + word(48) + "11".repeat(48).padEnd(128, "0") + word(32) + credentials + word(96) + "22".repeat(96)
  const kind = (n, who) => n + "00".repeat(11) + who.slice(2)
  const own = await go(beacon, 32n * 10n ** 18n, stake(kind("01", account)))
  assert.equal(own.code, 4)
  assert.equal(own.report.headline, "Stakes 32 ETH. It stays locked until the validator leaves")
  assert.match(own.report.warnings[0], /its first withdrawal address counts/)
  const lost = await go(beacon, 32n * 10n ** 18n, stake(kind("02", thief)))
  assert.equal(lost.code, 5)
  assert.equal(lost.report.headline, "Stakes 32 ETH, but 0x333333…3333 gets the withdrawals")
  const key = await go(beacon, 32n * 10n ** 18n, stake("00" + "77".repeat(31)))
  assert.equal(key.code, 4)
  assert.match(key.report.warnings[0], /belong to a key/)
})

test("an approval of one item cannot hide control of the whole collection", async (t) => {
  const batch = JSON.stringify({ calls: [{ to: token, data: "0xa22cb465" + pad(app).slice(2) + word(1) }, { to: token, data: approve(app, 7n) }] })
  const { report, code } = await field(t, ["--json", batch], { collection: true })
  assert.equal(code, 3)
  assert.match(report.headline, /move every TOK/)
})

test("two approved items are two permissions, although the calls look like one replaced amount", async (t) => {
  const batch = JSON.stringify({ calls: [{ to: token, data: approve(app, 5n) }, { to: token, data: approve(app, 7n) }] })
  const { report } = await field(t, ["--json", batch], { collection: true })
  assert.equal(report.stays.filter((x) => /can move/.test(x)).length, 2, report.stays.join())
})

test("a token without decimals explains why no limit can be set", async (t) => {
  const { stdout, code } = await field(t, ["--json", "--limit", "5", request(approve(app, MAX))], { noDecimals: true })
  assert.equal(code, 2)
  assert.match(stdout, /does not say how many decimals/)
})

test("a limit that Field cannot judge is not called limited", async (t) => {
  const adds = await field(t, ["--json", request("0x39509351" + approve(app, 5n).slice(10))])
  assert.equal(adds.code, 4)
  assert(adds.report.warnings.some((x) => /adds to a limit/.test(x)))
  const supply = await field(t, ["--json", request(approve(app, 5n))], { noSupply: true })
  assert.equal(supply.code, 4)
  const whole = await field(t, ["--json", request(approve(app, 10n ** 15n))])
  assert.equal(whole.code, 3)
  const revoke = await field(t, ["--json", request(approve(app, 0n))], { noSlot: true })
  assert.equal(revoke.code, 4)
  assert(revoke.report.warnings.some((x) => /could not test/.test(x)))
  const clock = await field(t, ["--json", request(approve(app, MAX))], { clock: "0xffffffffffffffff" })
  assert.equal(clock.code, 2)
  assert.equal(clock.json.rehearsed, false)
  const nonce = await field(t, ["--offline", "--json", JSON.stringify({ to: address(1), authorizationList: [{ chainId: "0x1", address: address(0), nonce: "0x9" }] })])
  assert.equal(nonce.code, 4)
})

test("a token that burns all gas on a refusal, as USDT does, can still be rehearsed", async (t) => {
  const { report, code } = await field(t, ["--json", request(approve(app, MAX))], { burns: true })
  assert.equal(code, 3)
  assert.deepEqual(report.steps.map((x) => x.outcome), ["done", "taken", "taken", "refused"])
})

test("a request that fails in the practice wallet says what to try next", async (t) => {
  const { report, code } = await field(t, ["--json", request("0x3593564c" + word(0))])
  assert.equal(code, 4)
  assert.match(report.steps[0].result, /Rehearse with your own address/)
})

test("a missing code reply or a short block is never silent", async (t) => {
  const code = await field(t, ["--json", request(approve(app, MAX))], { code: null })
  assert(code.report.warnings.some((x) => /could not check whether/.test(x)))
  const short = await field(t, ["--json", request(approve(app, MAX))], { dropsFirst: true })
  assert.equal(short.code, 2, short.stderr)
  assert.equal(short.json.rehearsed, false)
})

test("standard input, offline reading and usage errors", async (t) => {
  const piped = await field(t, ["--offline", "--json", "-"], { stdin: request(approve(app, MAX)) })
  assert.equal(piped.report.risk, "open")
  assert.deepEqual(piped.methods, [], "offline must not touch the network")
  for (const args of [["--limit"], ["--unknown", "{}"], ["{}", "{}"], ["--offline", "--as", app, "{}"]]) {
    const usage = await field(t, args)
    assert.equal(usage.code, 2)
    assert.match(usage.stderr, /field explain/)
  }
  const conflict = await field(t, [request("0x", { input: approve(app, MAX) })])
  assert.equal(conflict.code, 2)
  assert.match(conflict.stdout, /two different data fields/)
})
