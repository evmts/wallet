// Runs real wallet jobs against a loopback chain, then reads the SQLite file independently.
import { test, before } from "node:test"
import assert from "node:assert/strict"
import { createServer } from "node:http"
import { execFile } from "node:child_process"
import { mkdirSync, mkdtempSync } from "node:fs"
import { join, resolve } from "node:path"
import { promisify } from "node:util"
import { DatabaseSync } from "node:sqlite"

const exec = promisify(execFile)
const owner = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf" // public test key 1
const other = "0x2b5ad5c4795c026514f8317c7a215e218dccd6cf" // public test key 2
const usdc = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
const weth = "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2"
const entryPoint = "0x0000000071727de22e5e9d8baf0edac6f37da032"
// Published event signatures, not computed by the code under test.
const TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
const USER_OP = "0x49628fd1471006c1482da88028e9ce4dbb080b815c9b0344d39e5a8e6ec1419f"

const quantity = (n) => "0x" + n.toString(16)
const word = (n) => BigInt(n).toString(16).padStart(64, "0")
const padded = (address) => "0x" + address.slice(2).padStart(64, "0")
const hash = (n) => "0x" + word(n)

let base, bin
before(async () => {
  mkdirSync(".vibe", { recursive: true })
  base = resolve(mkdtempSync(".vibe/wallet-"))
  bin = join(base, "wallet-job")
  const arch = process.arch === "arm64" ? "aarch64" : "x86_64"
  const libs = process.platform === "darwin"
    ? ["-lcurl", "-lsqlite3", "-framework", "Security"]
    : ["libcurl.so.4", "libsqlite3.so.0"].map((lib) => `/lib/${arch}-linux-gnu/${lib}`)
  await exec("zig", ["build-exe", "--dep", "work", "-Mroot=checks/wallet_job.zig", "-Mwork=src/work.zig",
    "-lc", ...libs, "-femit-bin=" + bin], { env: { ...process.env, ZIG_GLOBAL_CACHE_DIR: resolve(".vibe/zig-cache") } })
})

const transfer = (block, tx, from, to, amount, contract = usdc) => ({
  address: contract, topics: [TRANSFER, padded(from), padded(to)], data: hash(amount),
  blockNumber: quantity(block), transactionHash: hash(tx), logIndex: "0x0",
})
const userOp = (block, tx, sender, success, contract = entryPoint) => ({
  address: contract, topics: [USER_OP, hash(0xabc), padded(sender), hash(0)],
  data: "0x" + word(5) + word(success) + word(2_000_000_000_000_000n) + word(1),
  blockNumber: quantity(block), transactionHash: hash(tx), logIndex: "0x1",
})

// Balances depend on the requested height, so reading at another tag gives another number.
async function wallet(t, name) {
  const chain = { id: 1, head: 1000, logs: [], calls: [], override: {} }
  const answer = {
    eth_chainId: () => quantity(chain.id),
    eth_blockNumber: () => quantity(chain.head),
    eth_getBlockByNumber: ([tag]) => ({ transactions: [hash(BigInt(tag))] }),
    eth_getTransactionReceipt: ([transactionHash]) => ({ transactionHash, status: "0x1" }),
    eth_getBalance: ([who, tag]) => {
      assert.equal(who, owner)
      return quantity(BigInt(tag) * 10n ** 18n)
    },
    eth_call: ([{ to, data }, tag]) => {
      assert.equal(to, usdc)
      assert.equal(data, "0x70a08231" + padded(owner).slice(2))
      return hash(BigInt(tag) * 1_000_000n + 500_000n)
    },
    eth_getLogs: ([{ fromBlock, toBlock, topics }]) => chain.logs.filter((log) =>
      Number(log.blockNumber) >= Number(fromBlock) && Number(log.blockNumber) <= Number(toBlock) &&
      topics.every((topic, i) => topic === null || topic === log.topics[i])),
  }
  const server = createServer(async (req, res) => {
    let body = ""
    for await (const part of req) body += part
    const { id, method, params } = JSON.parse(body)
    chain.calls.push({ method, params })
    let reply
    try {
      reply = { result: (chain.override[method] ?? answer[method])(params) }
    } catch (e) {
      reply = { error: { code: -32000, message: String(e.message) } }
    }
    res.setHeader("Content-Type", "application/json")
    res.end(JSON.stringify({ jsonrpc: "2.0", id, ...reply }))
  })
  await new Promise((ok) => server.listen(0, "127.0.0.1", ok))
  t.after(() => server.close())
  const path = join(base, name + ".sqlite")
  const run = async (action, { who = owner, value = "", dest = "", raw = "", txid = "" } = {}) => {
    chain.calls = []
    const url = "http://127.0.0.1:" + server.address().port
    const { stdout } = await exec(bin, [action, path, url, who, value, dest, raw, txid],
      { timeout: 30_000, env: { PATH: process.env.PATH, NO_PROXY: "127.0.0.1", no_proxy: "127.0.0.1" } })
    return JSON.parse(stdout)
  }
  const sql = (query, ...args) => {
    const db = new DatabaseSync(path)
    try {
      return db.prepare(query).all(...args).map((row) => ({ ...row }))
    } finally {
      db.close()
    }
  }
  const state = () => ({
    wallets: sql("SELECT * FROM wallets ORDER BY address"),
    settings: sql("SELECT * FROM settings ORDER BY k"),
    activity: sql("SELECT * FROM activity ORDER BY owner,block,tx,idx"),
  })
  const hashes = (who = owner) => sql("SELECT block,tx FROM activity WHERE owner=? ORDER BY block,tx", who)
    .map(({ block, tx }) => [block, Number(tx)])
  const account = () => sql("SELECT balance,usdc,block FROM wallets WHERE address=?", owner)[0]
  // The first job creates the schema and must refuse to index an account nobody added.
  assert.equal((await run("sync")).result, "UnknownAccount")
  for (const address of [owner, other]) sql("INSERT INTO wallets(address) VALUES(?)", address)
  return { chain, run, sql, state, hashes, account }
}

test("first sync records both directions and inner UserOp failure at one pinned height", async (t) => {
  const w = await wallet(t, "first")
  w.chain.logs = [
    transfer(900, 1, other, owner, 1), // one block below the 100-block window
    transfer(901, 2, other, owner, 1_500_000),
    transfer(950, 3, owner, other, 250_000),
    transfer(960, 4, owner, owner, 1), // matches both filters, must appear once
    transfer(970, 5, other, other, 1),
    userOp(980, 6, owner, 0),
    userOp(981, 7, owner, 1),
    userOp(982, 8, owner, 1, other), // look-alike contract
  ]
  assert.match((await w.run("sync")).result, /901–1000 .* 0 left/)
  assert.deepEqual(w.hashes(), [[901, 2], [950, 3], [960, 4], [980, 6], [981, 7]])
  assert.deepEqual(w.account(), { balance: "1000", usdc: "1000.5", block: 1000 })
  const [incoming, outgoing, , failed, succeeded] = w.state().activity
  assert.equal(incoming.kind, "USDC transfer")
  assert.match(incoming.detail, new RegExp(`^1\\.5\\s+From\\s+${other}\\s+To\\s+${owner}$`))
  assert.match(outgoing.detail, new RegExp(`^0\\.25\\s+From\\s+${owner}\\s+To\\s+${other}$`))
  assert.equal(failed.kind, "UserOp failed")
  assert.equal(failed.op, hash(0xabc))
  assert.match(failed.detail, /0\.002 ETH gas/)
  assert.equal(succeeded.kind, "UserOp succeeded")
})

test("resync replaces reorganized blocks only for the synced account", async (t) => {
  const w = await wallet(t, "reorg")
  w.chain.logs = [transfer(984, 1, other, owner, 1), transfer(985, 2, other, owner, 1), transfer(1000, 3, other, owner, 1)]
  await w.run("sync")
  w.sql("INSERT INTO activity VALUES(?,?,?,?,?,?,?)", other, hash(9), "0x0", 990, "Transfer", "", "")
  // Transactions 2 and 3 are orphaned. 3 is mined again later, 4 is new.
  w.chain.logs = [transfer(984, 1, other, owner, 1), transfer(1001, 3, other, owner, 1), transfer(1010, 4, other, owner, 1)]
  w.chain.head = 1010
  assert.match((await w.run("sync")).result, /985–1010 .* 0 left/)
  assert.deepEqual(w.hashes(), [[984, 1], [1001, 3], [1010, 4]])
  assert.deepEqual(w.hashes(other), [[990, 9]])
  assert.deepEqual(w.account(), { balance: "1010", usdc: "1010.5", block: 1010 })
})

test("catch-up and history pages leave no gap and keep the newest balance", async (t) => {
  const w = await wallet(t, "pages")
  await w.run("sync")
  w.chain.head = 1200
  w.chain.logs = [800, 801, 900, 901, 1001, 1084, 1085, 1168, 1169, 1200].map((n) => transfer(n, n, other, owner, 1))
  assert.match((await w.run("sync")).result, /985–1084 .* 116 left/)
  const indexed = () => w.sql("SELECT v FROM settings WHERE k=?", "last:" + owner)[0].v
  assert.deepEqual(w.account(), { balance: "1200", usdc: "1200.5", block: 1200 })
  assert.equal(indexed(), "1084")
  assert.match((await w.run("sync")).result, /1069–1168 .* 32 left/)
  assert.match((await w.run("older")).result, /801–900/)
  assert.deepEqual(w.account(), { balance: "1200", usdc: "1200.5", block: 1200 })
  assert.equal(indexed(), "1168")
  assert.match((await w.run("sync")).result, /1153–1200 .* 0 left/)
  assert.match((await w.run("older")).result, /701–800/)
  assert.equal(indexed(), "1200")
  // 901 arrived after its window was indexed and is outside every replay.
  assert.deepEqual(w.hashes().map(([block]) => block), [800, 801, 900, 1001, 1084, 1085, 1168, 1169, 1200])
})

test("a missing receipt after an empty block holds activity back while balances advance", async (t) => {
  const w = await wallet(t, "receipts")
  await w.run("sync")
  const saved = w.state()
  w.chain.head = 1200
  w.chain.override = {
    eth_getBlockByNumber: ([block]) => ({ transactions: Number(block) === 985 ? [] : [hash(Number(block))] }),
    eth_getTransactionReceipt: () => null,
  }
  assert.equal((await w.run("sync")).result, "HistoryNeedsTrustedMode")
  assert.deepEqual(w.account(), { balance: "1200", usdc: "1200.5", block: 1200 })
  assert.deepEqual(w.state().settings, saved.settings)
  assert.deepEqual(w.state().activity, saved.activity)
  assert.ok(!w.chain.calls.some(({ method }) => method === "eth_getLogs"))
  w.chain.override = { eth_getBlockByNumber: () => ({}) }
  assert.equal((await w.run("sync")).result, "HistoryNeedsTrustedMode")
  assert.deepEqual(w.state().settings, saved.settings)
  w.chain.override = {}
  assert.match((await w.run("sync")).result, /985–1084/)
})

test("a failed log sync rolls back activity and preserves a successful balance read", async (t) => {
  const w = await wallet(t, "rollback")
  w.chain.logs = [transfer(990, 1, other, owner, 1)]
  await w.run("sync")
  const saved = w.state()
  assert.equal(saved.activity.length, 1)
  w.chain.head = 1010
  w.chain.logs = [transfer(1005, 2, other, owner, 1)]
  const good = w.chain.logs
  const failures = {
    // The valid log is stored first, so these fail inside the transaction.
    InvalidLogs: { eth_getLogs: () => [...good, transfer(1011, 3, other, owner, 1)] },
    BadQuantity: { eth_getLogs: () => [...good, { ...good[0], blockNumber: null }] },
    // Transfers load, then the third query for user operations is refused.
    RpcRejected: { eth_getLogs: ([{ topics }]) => { if (topics[0] === USER_OP) throw Error("limit"); return good } },
    TokenResponse: { eth_call: () => "0x" },
    StaleNode: { eth_blockNumber: () => quantity(999) },
    WrongNetwork: { eth_chainId: () => "0x2105" },
  }
  for (const [name, override] of Object.entries(failures)) {
    w.chain.head = ["TokenResponse", "StaleNode", "WrongNetwork"].includes(name) ? 1020 : 1010
    w.chain.override = override
    assert.equal((await w.run("sync")).result, name)
    const { wallets, ...history } = w.state()
    assert.deepEqual(history, { settings: saved.settings, activity: saved.activity }, name)
    const expected = saved.wallets.map((row) => row.address === owner
      ? { ...row, balance: "1010", usdc: "1010.5", block: 1010 } : row)
    assert.deepEqual(wallets, expected, name)
  }
  assert.deepEqual(w.chain.calls.map((c) => c.method), ["eth_chainId"], "wrong chain must stop every later request")
  w.chain.override = {}
  w.chain.head = 1010
  assert.match((await w.run("sync")).result, /985–1010/)
  assert.deepEqual(w.hashes(), [[1005, 2]])
})

test("review builds the exact transfer or WETH deposit that was estimated", async (t) => {
  const w = await wallet(t, "review")
  let gas = 21000
  w.chain.override = {
    eth_gasPrice: () => quantity(3_000_000_000),
    eth_maxPriorityFeePerGas: () => quantity(100_000_000),
    eth_getTransactionCount: ([who, tag]) => quantity(who === owner && tag === "pending" ? 8 : 7),
    eth_estimateGas: () => quantity(gas),
  }
  const estimated = () => w.chain.calls.find((c) => c.method === "eth_estimateGas").params[0]
  const value = "1.000000000000000001"
  const sent = await w.run("review", { value, dest: "0x2B5AD5c4795c026514f8317c7a215E218DcCD6cF" })
  // from, to, wei, nonce, gas limit (+20%), max fee (2 x price + tip), tip, calldata
  assert.equal(sent.tx, `${owner} ${other} 1000000000000000001 8 25200 6100000000 100000000 0x`)
  assert.deepEqual(estimated(), { from: owner, to: other, value: "0xde0b6b3a7640001", data: "0x" })
  gas = 45000
  const wrapped = await w.run("wrap", { value, dest: other })
  assert.equal(wrapped.tx, `${owner} ${weth} 1000000000000000001 8 54000 6100000000 100000000 0xd0e30db0`)
  assert.deepEqual(estimated(), { from: owner, to: weth, value: "0xde0b6b3a7640001", data: "0xd0e30db0" })
  // The 200,000 gas ceiling applies after the 20% margin.
  gas = 166_667
  assert.match((await w.run("review", { value, dest: other })).tx, / 8 200000 /)
  // No signable transaction may survive a refused review.
  gas = 166_668
  assert.deepEqual(await w.run("review", { value, dest: other }), { result: "UnsafeEnvelope", tx: null })
  gas = 21000
  w.chain.override.eth_gasPrice = () => quantity(50_000_000_000)
  assert.deepEqual(await w.run("review", { value, dest: other }), { result: "UnsafeEnvelope", tx: null })
  w.chain.override.eth_gasPrice = () => quantity(3_000_000_000)
  assert.deepEqual(await w.run("review", { value, dest: "0x" + "0".repeat(40) }), { result: "BurnAddress", tx: null })
  // One letter's case changed from the EIP-55 form used above.
  assert.deepEqual(await w.run("review", { value, dest: "0x2b5AD5c4795c026514f8317c7a215E218DcCD6cF" }), { result: "BadChecksum", tx: null })
})

test("broadcast sends the signed bytes once and distrusts a different transaction hash", async (t) => {
  const w = await wallet(t, "broadcast")
  const signed = { raw: "0x02c0ffee", txid: hash(0xfeed) }
  for (const [reply, result] of [
    [signed.txid, signed.txid],
    [hash(0xbeef), "CheckTransactionStatus"],
    [null, "CheckTransactionStatus"],
  ]) {
    w.chain.override.eth_sendRawTransaction = () => reply
    assert.equal((await w.run("broadcast", signed)).result, result)
    assert.deepEqual(w.chain.calls.filter((c) => c.method !== "eth_chainId"),
      [{ method: "eth_sendRawTransaction", params: [signed.raw] }])
  }
  w.chain.id = 8453
  assert.equal((await w.run("broadcast", signed)).result, "WrongNetwork")
  assert.deepEqual(w.chain.calls.map((c) => c.method), ["eth_chainId"])
})
