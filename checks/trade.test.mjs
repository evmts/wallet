// Runs trades against a loopback chain whose routers and tokens can misbehave.
// The model follows the public router interfaces, independently of the Zig code.
import { test, before } from "node:test"
import assert from "node:assert/strict"
import { createServer } from "node:http"
import { execFile } from "node:child_process"
import { mkdirSync, mkdtempSync } from "node:fs"
import { join, resolve } from "node:path"

const A = "0x1111111111111111111111111111111111111111"
const B = "0x4444444444444444444444444444444444444444"
const V2 = "0x7a250d5630b4cf539739df2c5dacb4c659f2488d"
const METAMASK = "0x881d40237659c251811cec9c364ef91dc08d300c"
const KYBER = "0x6131b5fae19ea4f9d964eac0408e4408b66337b5"
const UNIVERSAL = "0x66a9893cc07d91d95644aedd05d03f95e1dba8af"
const INCH = "0x111111125421ca6dc452d289314280a0f8842a65"
const PERMIT2 = "0x000000000022d473030f116ddee9f6b43ac78ba3"
const READER = "0xca11bde05977b3631167028862be2a173976ca11"
const ETHER = "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
const me = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf"
const thief = "0x3333333333333333333333333333333333333333"
const POOL = "0x5555555555555555555555555555555555555555"
const MAX = 2n ** 256n - 1n
const APPROVAL = "0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925"
const TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
const word = (n) => BigInt(n).toString(16).padStart(64, "0")
const topic = (address) => "0x" + address.slice(2).padStart(64, "0")
const address = (n) => "0x" + BigInt(n).toString(16).padStart(40, "0")
const string = (s) => "0x" + word(32) + word(s.length) + Buffer.from(s).toString("hex").padEnd(64, "0")

const approve = (spender, amount) => ({ to: A, data: "0x095ea7b3" + word(spender) + word(amount) })
// swapExactTokensForTokens. The model returns two B for every A.
const swap = ({ amount = 1000n, least = 1900n, to = me } = {}) => ({ to: V2, data: "0x38ed1739" + [amount, least, 160, to, 4_000_000_000, 2, A, B].map(word).join("") })
// MetaMask names the minimum only inside data for one of many adapters.
const hidden = ({ amount = 1000n, least = 1900n } = {}) => ({ to: METAMASK, data: "0x5f575529" + [128, A, amount, 192, 1, 0x61n << 248n, 128, A, B, amount, least].map(word).join("") })
// swapExactTokensForETH. The model returns two wei for every A.
const sell = ({ amount = 1000n, least = 1900n, to = me } = {}) => ({ to: V2, data: "0x18cbafe5" + [amount, least, 160, to, 4_000_000_000, 2, A, B].map(word).join("") })
// unoswapTo names a pool and a recipient, but not the token that the pool pays.
const pool = ({ amount = 1000n, least = 1900n, to = me } = {}) => ({ to: INCH, data: "0xe2c95c82" + [to, A, amount, least, POOL].map(word).join("") })
// execute(bytes,bytes[],uint256) on the Universal Router: one byte and one list of words for each command.
const universal = (...steps) => {
  const inputs = steps.map(([, ...words]) => [words.length * 32, ...words])
  let at = inputs.length * 32
  const offsets = inputs.map((x) => (at += x.length * 32) - x.length * 32)
  const commands = BigInt("0x" + steps.map(([c]) => c.toString(16).padStart(2, "0")).join("").padEnd(64, "0"))
  return { to: UNIVERSAL, data: "0x3593564c" + [96, 160, 4_000_000_000, steps.length, commands, inputs.length, ...offsets, ...inputs.flat()].map(word).join("") }
}
const send = (token, to, amount) => ({ to: token, data: "0xa9059cbb" + word(to) + word(amount) })
const request = (call, from = me) => JSON.stringify({ ...(from ? { from } : {}), ...call })
const batch = (...calls) => JSON.stringify({ method: "wallet_sendCalls", params: [{ from: me, chainId: "0x1", calls }] })

let bin
before(async () => {
  mkdirSync(".vibe", { recursive: true })
  bin = join(resolve(mkdtempSync(".vibe/trade-")), "field-explain")
  const arch = process.arch === "arm64" ? "aarch64" : "x86_64"
  const libs = process.platform === "darwin" ? ["-lcurl"] : [`/lib/${arch}-linux-gnu/libcurl.so.4`]
  await new Promise((ok, fail) => execFile("zig", ["build-exe", "src/cli.zig", "-lc", ...libs, "-femit-bin=" + bin],
    { env: { ...process.env, ZIG_GLOBAL_CACHE_DIR: resolve(".vibe/zig-cache") } }, (e, _, err) => e ? fail(Error(err)) : ok()))
})

function simulate(fault, blocks, slots) {
  let state = { balance: {}, allowance: {}, permit: {}, ether: {} }
  const get = (map, k) => state[map][k] ?? 0n
  const set = (map, k, v) => { state[map][k] = v }
  let now = 1_800_000_000
  for (const [k, v] of Object.entries(fault.before ?? {})) set("allowance", k, v)
  if (fault.holds) set("balance", A + me, fault.holds)
  return blocks.map((block, height) => {
    now = block.blockOverrides?.time ? Number(block.blockOverrides.time) : now + 12
    const writes = {}
    for (const [who, x] of Object.entries(block.stateOverrides ?? {})) {
      if (x.balance) set("ether", who, BigInt(x.balance))
      const list = Object.entries(x.stateDiff ?? {})
      if (list.length > 1) slots[who] = list[9][0]
      if (x.stateDiff?.[slots[who]]) writes[who] = BigInt(x.stateDiff[slots[who]])
    }
    // A storage slot belongs to whoever the next balance read or transfer names.
    const land = (token, holder) => { if (token in writes) { set("balance", token + holder, writes[token]); delete writes[token] } }
    const run = (from, to, value, data) => {
      const logs = [], fail = (message = "") => { throw { message } }
      const arg = (n) => BigInt("0x" + (data.slice(10 + n * 64, 74 + n * 64) || "0"))
      const who = (n) => address(arg(n))
      const log = (at, topics, amount) => logs.push({ address: at, topics, data: "0x" + word(amount) })
      const move = (token, a, b, amount) => {
        land(token, a)
        if (get("balance", token + a) < amount) fail("balance")
        const cut = token === B && fault.tax && a !== me ? amount / fault.tax : 0n
        set("balance", token + a, get("balance", token + a) - amount)
        set("balance", token + b, get("balance", token + b) + amount - cut)
        log(token, [TRANSFER, topic(a), topic(b)], amount - cut)
      }
      const pull = (token, owner, spender, to_, amount) => {
        land(token, owner)
        const k = token + owner + spender, left = get("allowance", k)
        if (left < amount) fail("allowance")
        if (left !== MAX) set("allowance", k, left - amount)
        // JOE, PENDLE and many other tokens log the approval again whenever it is used.
        if (fault.relogs) log(token, [APPROVAL, topic(owner), topic(spender)], get("allowance", k))
        move(token, owner, to_, amount)
      }
      const pay = (token, to_, amount) => { set("balance", token + POOL, amount); move(token, POOL, to_, amount) }
      let out = "0x"
      if (value > 0n) {
        if (get("ether", from) < value) fail("ether")
        set("ether", from, get("ether", from) - value); set("ether", to, get("ether", to) + value)
        log(ETHER, [TRANSFER, topic(from), topic(to)], value)
      }
      const selector = data.slice(0, 10)
      if (to === READER) out = "0x" + word(get("ether", who(0)))
      else if (to === A || to === B) switch (selector) {
        case "0x95d89b41": out = string(to === A ? "AAA" : fault.name ?? "BBB"); break
        case "0x313ce567": out = "0x" + word(0); break
        case "0x18160ddd": out = "0x" + word(10n ** 15n); break
        case "0x70a08231": land(to, who(0)); out = "0x" + word(get("balance", to + who(0))); break
        case "0xdd62ed3e": out = "0x" + word(fault.hidesAllowance ? 0n : get("allowance", to + who(0) + who(1))); break
        case "0x095ea7b3": set("allowance", to + from + who(0), arg(1)); log(to, [APPROVAL, topic(from), topic(who(0))], arg(1)); out = "0x" + word(1); break
        case "0xa9059cbb": move(to, from, who(0), arg(1)); out = "0x" + word(1); break
        case "0x23b872dd": pull(to, who(0), from, who(1), arg(2)); out = "0x" + word(1); break
        default: fail()
      } else if (to === PERMIT2) switch (selector) {
        case "0x3644e515": out = "0x" + word(7); break
        case "0x87517c45": set("permit", who(0) + from + who(1), [arg(2), arg(3)]); break
        case "0x927da105": { const [n, t] = state.permit[who(1) + who(0) + who(2)] ?? [0n, 0n]; out = "0x" + word(n) + word(t) + word(0); break }
        case "0x36c78516": { const k = who(3) + who(0) + from, [n, t] = state.permit[k] ?? [0n, 0n]; if (n < arg(2) || t < BigInt(now)) fail("AllowanceExpired"); state.permit[k] = [n - arg(2), t]; pull(who(3), who(0), PERMIT2, who(1), arg(2)); break }
        default: fail()
      } else if (to === V2 && selector === "0x18cbafe5") {
        if (arg(0) * 2n < arg(1) && !fault.ignoresMinimum) fail()
        pull(A, from, V2, POOL, arg(0))
        if (!fault.keepsEther) { set("ether", who(3), get("ether", who(3)) + arg(0) * 2n); log(ETHER, [TRANSFER, topic(V2), topic(who(3))], arg(0) * 2n) }
      } else if (to === INCH) {
        if (arg(2) * 2n < arg(3) && !fault.ignoresMinimum) fail()
        pull(A, from, INCH, POOL, arg(2)); pay(B, who(0), arg(2) * 2n)
      } else if (to === V2) {
        const amount = arg(0), got = amount * 2n
        if (arg(4) < BigInt(now)) fail("EXPIRED")
        if (got < arg(1) && !fault.ignoresMinimum) fail()
        pull(A, from, V2, POOL, amount); pay(B, who(3), got)
      } else if (to === METAMASK) {
        const amount = arg(2), least = arg(10), got = amount * 2n
        if (got < least && !fault.ignoresMinimum) fail()
        pull(A, from, METAMASK, POOL, amount)
        if (!fault.bridges) pay(B, from, got)
      } else if (to === KYBER) {
        // The route names the sender twice, the second time in a form that Field cannot recognize.
        const words = data.slice(10).match(/.{64}/g).map((x) => BigInt("0x" + x))
        if (words.at(-1) !== (words.at(-2) ^ 1n)) fail("Call failed")
        // The minimum is the ninth value of the swap description, after four leading words.
        if (words[12] > 2000n) fail("Return amount is not enough")
        pull(A, from, KYBER, POOL, 1000n); pay(B, from, 2000n)
      } else if (to === UNIVERSAL) {
        const words = data.slice(10).match(/.{64}/g).map((x) => BigInt("0x" + x))
        // One PERMIT2_PERMIT, then one V2 swap. The offsets below follow the fixture.
        const [token, amount, until, nonce, spender] = words.slice(9, 14)
        if (nonce !== 0n || words[17] >> 248n === 0n) fail("InvalidNonce")
        state.permit[A + from + address(spender)] = [amount, until]
        logs.push({ address: PERMIT2, topics: ["0xc6a377bfc4eb120024a8ac08eef205be16b817020812c73223e81d1bdb9708ec", topic(from), topic(address(token)), topic(address(spender))], data: "0x" + word(amount) + word(until) + word(0) })
        const [n, t] = state.permit[A + from + UNIVERSAL]
        if (n < 1000n) fail()
        state.permit[A + from + UNIVERSAL] = [n - 1000n, t]
        pull(A, from, PERMIT2, POOL, 1000n); pay(B, from, 2000n)
      } else if (value === 0n) fail()
      return { out, logs }
    }
    const calls = block.calls.map(({ from, to, value, data }) => {
      const saved = structuredClone(state)
      try { const { out, logs } = run(from, to, BigInt(value), data); return { status: "0x1", returnData: out, logs } } catch (e) {
        if (e instanceof Error) throw e
        state = saved
        return { status: "0x0", returnData: "0x", logs: [], error: { code: 3, message: "reverted " + e.message } }
      }
    })
    return { number: "0x" + (1000 + height).toString(16), timestamp: "0x" + now.toString(16), calls }
  })
}

async function field(t, args, fault = {}) {
  const slots = {}, seen = []
  const server = createServer(async (req, res) => {
    let body = ""
    for await (const part of req) body += part
    const { id, method, params } = JSON.parse(body)
    let reply
    if (method === "eth_chainId") reply = { result: "0x1" }
    else if (method === "eth_getCode") reply = { result: "0x6000" }
    else if (method === "eth_simulateV1") { seen.push(params[0].blockStateCalls); reply = { result: simulate(fault, params[0].blockStateCalls, slots) } }
    else reply = { error: { code: -32601, message: "Unexpected " + method } }
    res.setHeader("Content-Type", "application/json")
    res.end(JSON.stringify({ jsonrpc: "2.0", id, ...reply }))
  })
  await new Promise((ok) => server.listen(0, "127.0.0.1", ok))
  t.after(() => server.close())
  const run = await new Promise((ok) => execFile(bin, ["--json", ...args], { timeout: 30_000, env: { PATH: process.env.PATH, FIELD_EXECUTION: "http://127.0.0.1:" + server.address().port, NO_PROXY: "127.0.0.1", no_proxy: "127.0.0.1" } },
    (e, stdout, stderr) => ok({ code: e ? e.code ?? e.signal : 0, stdout, stderr })))
  const json = run.stdout ? JSON.parse(run.stdout) : null
  return { ...run, json, report: json?.report, seen }
}
const says = (list, pattern) => assert(list.some((x) => pattern.test(x)), `${pattern} is not in ${JSON.stringify(list)}`)

test("a swap shows the result, the tested minimum and that nothing stays", async (t) => {
  const { report, code } = await field(t, [request(swap())])
  assert.equal(code, 0, JSON.stringify(report))
  assert.equal(report.headline, "Swaps 1,000 AAA for about 2,000 BBB. Nothing stays behind")
  says(report.now, /^You get at least 1,900 BBB, or it fails\. That is 5\.0% less/)
  assert.deepEqual(report.trades[0].least.map((x) => [x.token, x.amount]), [[B, "1900"]])
  assert.deepEqual(report.changes, [{ token: A, amount: "1000", lost: true }, { token: B, amount: "2000", lost: false }])
})

test("a swap without a useful minimum is never called fine", async (t) => {
  for (const least of [0n, 1n, 1500n]) {
    const { report, code } = await field(t, [request(swap({ least }))])
    assert.equal(code, 5, String(least))
    assert.equal(report.risk, "bad_trade")
    says(report.warnings, /far below the current one/)
  }
  assert.equal((await field(t, [request(swap({ least: 1600n }))])).code, 0)
  assert.equal((await field(t, ["--offline", request(swap({ least: 0n }))])).code, 5)
})

test("a swap that pays somebody else is called out", async (t) => {
  for (const args of [[], ["--as", me], ["--offline"]]) {
    const { report, code } = await field(t, [...args, request(swap({ to: thief }))], { holds: 5000n, before: { [A + me + V2]: MAX } })
    assert.equal(code, 5, args.join())
    says(report.warnings, new RegExp(thief))
  }
})

test("an address that may not be the reader's is never assumed in silence", async (t) => {
  const { report, code } = await field(t, [request(swap({ to: thief }), null)])
  assert.equal(code, 5)
  assert.match(report.headline, /Check that 0x333333…3333 is your address/)
  assert(report.parties.some((x) => x.role === "Pays" && x.address === thief))
})

test("a token that logs an old approval again does not create a new permission", async (t) => {
  const practice = await field(t, [request(swap())], { relogs: true })
  assert.equal(practice.code, 0, practice.report.headline)
  const own = await field(t, ["--as", me, request(swap())], { relogs: true, holds: 5000n, before: { [A + me + V2]: MAX } })
  assert.equal(own.code, 0, own.report.headline)
  says(own.report.stays, /^From before: Uniswap V2 Router can still take all your AAA/)
})

test("an exact approval that the swap uses up leaves nothing", async (t) => {
  const { report, code } = await field(t, [batch(approve(V2, 1000n), swap())])
  assert.equal(code, 0, report.headline)
  says(report.stays, /uses up the AAA approval/)
  assert.equal(report.steps.at(-1).outcome, "refused")
})

test("an approval that outlives the swap decides the result", async (t) => {
  const { report, code } = await field(t, [batch(approve(V2, MAX), swap())])
  assert.equal(code, 3)
  assert.match(report.headline, /^Swaps 1,000 AAA, and lets Uniswap V2 Router take all your AAA, now and later$/)
  assert.deepEqual(report.steps.map((x) => x.outcome), ["done", "taken", "taken", "refused"])
  // A token cannot hide the approval by reporting that nothing is left.
  const lies = await field(t, [batch(approve(V2, MAX), swap())], { hidesAllowance: true })
  assert.equal(lies.code, 3, lies.report.headline)
})

test("a hidden minimum counts only when raising it makes the trade fail", async (t) => {
  const { report, code } = await field(t, [request(hidden())])
  assert.equal(code, 0, report.headline)
  says(report.now, /^You get at least 1,900 BBB/)
  says(report.limits, /raising it until the trade failed/)
  const ignored = await field(t, [request(hidden())], { ignoresMinimum: true })
  assert.equal(ignored.code, 4)
  assert.match(ignored.report.headline, /could not read the minimum/)
  const none = await field(t, [request(hidden({ least: 0n }))])
  assert.equal(none.code, 4)
})

test("a minimum that ignores the token's own cut is not promised", async (t) => {
  const { report } = await field(t, [request(swap({ least: 1990n }))], { tax: 20n })
  says(report.warnings, /BBB keeps part of what you buy/)
  assert(!report.now.some((x) => /You get at least/.test(x)), report.now.join())
})

test("a trade that brings nothing back on Ethereum says so", async (t) => {
  const { report, code } = await field(t, [request(hidden())], { bridges: true })
  assert.equal(code, 4)
  assert.equal(report.headline, "Sends 1,000 AAA. Nothing comes back on Ethereum")
})

test("a route that names its sender runs unchanged as that sender", async (t) => {
  // swapSimpleMode(address,(tokenIn,tokenOut,...,receiver,amount,minimum,flags,permit),bytes,bytes)
  const desc = [A, B, 352, 384, 416, 448, me, 1000, 1900, 0, 480, 0, 0, 0, 0, 0]
  const data = "0x8af033fb" + [me, 128, 640, 704, ...desc, 0, 0, me, BigInt(me) ^ 1n].map(word).join("")
  const { report, code, seen } = await field(t, [request({ to: KYBER, data })])
  assert.equal(code, 0, JSON.stringify(report.steps))
  assert.match(report.source, new RegExp(`as ${me}, with practice money`))
  assert(seen.some((blocks) => blocks[0].calls.some((x) => x.to === KYBER && x.from === me && x.data === data)), "the request was changed")
})

test("a signature inside a swap leaves a permission that outlasts it", async (t) => {
  const until = 1_800_000_000 + 30 * 86400
  const permit = [A, 2n ** 160n - 1n, until, 5, UNIVERSAL, 4_000_000_000, 224, 65, 1, 2, 27n << 248n]
  const swapped = [me, 1000, 1900, 192, 1, 0, 2, A, B]
  const inputs = [2, 64, 64 + 32 + permit.length * 32, permit.length * 32, ...permit, swapped.length * 32, ...swapped]
  const data = "0x3593564c" + [96, 160, 4_000_000_000, 2, 0x0a08n << 240n, ...inputs].map(word).join("")
  const { report, code } = await field(t, [request({ to: UNIVERSAL, data })])
  assert.equal(code, 3, JSON.stringify(report))
  assert.match(report.headline, /^Swaps 1,000 AAA, and lets Uniswap Universal Router take all your AAA until 2027-02-14$/)
  assert(report.steps.some((x) => x.outcome === "taken"))
  says(report.limits, /practice wallet signed the same permission/)
  const offline = await field(t, ["--offline", request({ to: UNIVERSAL, data })])
  assert.equal(offline.code, 3)
  assert.match(offline.report.headline, /lets Uniswap Universal Router take all your 0x111111…1111 until 2027-02-14/)
})

test("damaged swap data is never read as fine", async (t) => {
  const whole = swap().data
  for (const data of [whole.slice(0, -64), whole.slice(0, 10), whole.replace(word(me), "f".repeat(64)), whole.replace(word(160), word(2n ** 200n))]) {
    const { code } = await field(t, ["--offline", request({ to: V2, data })])
    assert([3, 4, 5].includes(code), `${code} ${data.slice(0, 80)}`)
  }
})

test("a pool that pays somebody else is not mistaken for a bridge", async (t) => {
  const own = await field(t, [request(pool())])
  assert.equal(own.code, 0, own.report.headline)
  const { report, code } = await field(t, [request(pool({ to: thief }))])
  assert.equal(code, 5, report.headline)
  assert.match(report.headline, /somebody else gets the result/)
  says(report.warnings, new RegExp(thief))
})

test("a promised asset that never arrives is not covered by another one", async (t) => {
  const both = await field(t, [batch(swap(), sell())])
  assert.equal(both.code, 0, both.report.headline)
  const { report, code } = await field(t, [batch(swap(), sell())], { keepsEther: true })
  assert.equal(code, 4, report.headline)
  says(report.warnings, /did not bring the ETH/)
})

test("an offline summary names every trade, every share and who gets the result", async (t) => {
  const two = await field(t, ["--offline", batch(swap(), sell({ amount: 700n }))])
  assert.match(two.report.headline, /^Swaps up to 1000 units of 0x111111…1111, then up to 700 units of 0x111111…1111/)
  const cut = (bips) => request(universal([8, 2, 1000, 1900, 160, 1, 2, A, B], [6, B, thief, bips], [4, B, 1, 1800]))
  const large = await field(t, ["--offline", cut(5000)])
  assert.equal(large.code, 5, large.report.headline)
  says(large.report.warnings, new RegExp(`50\\.0% of the result goes to ${thief}, not to you`))
  const small = await field(t, ["--offline", cut(100)])
  assert.equal(small.code, 0, small.report.headline)
  says(small.report.now, /^0x333333…3333 keeps 1\.0% of the result as a fee/)
  const other = await field(t, ["--offline", request(swap({ to: thief }))])
  says(other.report.now, /^0x333333…3333 gets at least 1900 units of 0x444444…4444, or it fails/)
  // Without a sender, the address that is paid may well be the reader's.
  const unknown = await field(t, ["--offline", request(swap({ to: thief }), null)])
  assert.equal(unknown.code, 5)
  assert.match(unknown.report.headline, /Check that 0x333333…3333 is your address/)
})

test("an offline summary uses the decimals of tokens that Field knows", async (t) => {
  const USDC = "a0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
  const { report } = await field(t, ["--offline", JSON.stringify({ to: "0x" + USDC, data: "0xa9059cbb" + word(thief) + word(1_250_000) })])
  assert.equal(report.headline, "Sends 1.25 USDC to 0x333333…3333. Nothing stays behind")
})

test("a swap that ran out says so, and not that it was unreadable", async (t) => {
  const late = swap(); late.data = late.data.replace(word(4_000_000_000), word(1_700_000_000))
  const { report, code } = await field(t, [request(late)], { before: {} })
  assert.equal(code, 4)
  assert.equal(report.headline, "This request ran out on 2023-11-14. Go back to the site and start again")
  assert(!JSON.stringify(report).includes("could not read"), JSON.stringify(report))
})

test("a purchase of a token that borrows a known name is not called fine", async (t) => {
  const { report, code } = await field(t, [request(swap())], { name: "WBTC" })
  assert.equal(code, 5, report.headline)
  assert.equal(report.headline, "Swaps 1,000 AAA for about 2,000 unofficial WBTC. This is not the real WBTC")
  says(report.warnings, /It is not the WBTC contract/)
})

test("a result that the same request sends on is not the reader's", async (t) => {
  for (const args of [[], ["--offline"]]) for (const amount of [1000n, 1999n]) {
    const { report, code } = await field(t, [...args, batch(approve(V2, 1000n), swap(), send(B, thief, amount))])
    assert.equal(code, 5, `${args} ${report.headline}`)
    says(report.warnings, new RegExp(`${thief}, not to you`))
    assert(!JSON.stringify(report).includes("keeps part of what you buy"), "a transfer was mistaken for a token's cut")
  }
  // Sending the result to your own address moves nothing away.
  assert.equal((await field(t, ["--as", me, batch(approve(V2, 1000n), swap(), send(B, me, 1000n))], { holds: 5000n })).code, 0)
})

test("the last approval in a request is the one that counts", async (t) => {
  const ended = await field(t, [batch(approve(V2, 5000n), swap(), approve(V2, 0n))])
  assert.equal(ended.code, 0, ended.report.headline)
  assert.match(ended.report.headline, /Nothing stays behind$/)
  assert(!ended.report.stays.some((x) => /can take/.test(x)), ended.report.stays.join())
  const USDC = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
  // Offline, the same bytes can approve one item of a collection. Then both calls stay in view.
  const unsure = await field(t, ["--offline", batch(approve(thief, 5n), approve(thief, 7n))])
  assert.equal(unsure.report.stays.filter((x) => /can take up to/.test(x)).length, 2)
  says(unsure.report.warnings, /more than once/)
  for (const [args, token] of [[[], A], [["--offline"], USDC]]) {
    const on = (call) => ({ ...call, to: token })
    const ended = await field(t, [...args, batch(on(approve(V2, 5000n)), on(approve(V2, 0n)))])
    assert.equal(ended.code, 0, ended.report.headline)
    assert.match(ended.report.headline, /^Ends access for Uniswap V2 Router/)
    assert(!ended.report.stays.some((x) => /can take/.test(x)), ended.report.stays.join())
    const thiefs = await field(t, [...args, batch(on(approve(thief, MAX)), on(approve(thief, 0n)))])
    assert.match(thiefs.report.headline, /^Ends access for 0x333333…3333/)
    says(thiefs.report.warnings, /can act in between/)
    const opened = await field(t, [...args, batch(on(approve(V2, 0n)), on(approve(V2, MAX)))])
    assert.equal(opened.code, 3)
    assert(!opened.report.stays.some((x) => /no longer/.test(x)), opened.report.stays.join())
  }
})

test("an approval from before is never described as nothing", async (t) => {
  const { report, code } = await field(t, ["--as", me, request(swap())], { holds: 5000n, before: { [A + me + V2]: MAX } })
  assert.equal(code, 0)
  assert.match(report.headline, /Nothing new stays behind$/)
  assert(!report.stays.some((x) => /^Nothing\. /.test(x)), report.stays.join())
})

test("a router that pays less ETH than its minimum is not blamed on a token", async (t) => {
  const { report, code } = await field(t, [request(sell({ least: 1900n }))], { ignoresMinimum: true })
  assert.equal(code, 4, report.headline)
  says(report.warnings, /did not enforce its minimum/)
  const none = await field(t, ["--offline", request(swap({ least: 0n }))])
  says(none.report.now, /^No minimum\./)
})

test("two ordinary swaps for one token are judged by the sum of their minimums", async (t) => {
  const two = await field(t, [batch(approve(V2, 2000n), swap(), swap())])
  assert.equal(two.code, 0, two.report.headline)
  says(two.report.now, /^You get at least 3,800 BBB, or it fails\. That is 5\.0% less/)
  assert.equal((await field(t, [batch(swap({ least: 0n }), swap({ least: 0n }))])).code, 5)
})

test("what the rehearsal had to assume and what is left are both named", async (t) => {
  const plain = await field(t, [request(swap())])
  says(plain.report.limits, /already lets Uniswap V2 Router use AAA/)
  const { report } = await field(t, [batch(approve(V2, 5000n), swap())])
  says(report.stays, /^AAA reports that 4,000 AAA of this approval is left/)
  assert(!report.limits.some((x) => /already lets/.test(x)))
  const lax = await field(t, [request(swap())], { ignoresMinimum: true })
  assert.equal(lax.code, 4)
  assert(!JSON.stringify(lax.report).includes("keeps part"))
})
