// Runs Field's current history sync, an improved version of it and the proven ledger against one fixture.
//   node bench/run.mjs --field <evmts/wallet checkout> --zig <zig 0.17.1> --ledger <proven-ledger binary>
//                      [--rpc http://127.0.0.1:18645] [--libs <dir with libcurl.so>] [--out results.json] [--quick]
import { execFile, execFileSync } from "node:child_process"
import { cpSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import assert from "node:assert/strict"

const here = dirname(fileURLToPath(import.meta.url))
const opt = Object.fromEntries(process.argv.slice(2).join("\n").split(/^--/m).filter(Boolean).map(s => { const [k, ...v] = s.trim().split("\n"); return [k, v[0] ?? "true"] }))
const url = opt.rpc ?? "http://127.0.0.1:18645"
const dir = mkdtempSync(join(opt.tmp ?? tmpdir(), "field-ledger-"))
const truth = await (await fetch(url + "/truth")).json()
const { head, headHash, accounts } = truth
const control = q => fetch(url + "/control?" + new URLSearchParams(q))
const stats = async () => (await fetch(url + "/stats")).json()

// Original: sources untouched. Wider: one constant changed, 100-block pages to 10,000, the best small fix.
const compile = (name, edit) => {
  const at = join(dir, name)
  mkdirSync(at)
  cpSync(join(resolve(opt.field), "src"), at, { recursive: true })
  cpSync(join(here, "../baseline/slice.zig"), join(at, "slice.zig"))
  if (edit) {
    const file = join(at, "ethereum.zig"), old = readFileSync(file, "utf8")
    assert.equal(old.split("@min(head, from +| 99)").length, 2, "window constant moved")
    writeFileSync(file, old.replace("@min(head, from +| 99)", "@min(head, from +| 9999)"))
  }
  const bin = join(dir, name + "-slice")
  execFileSync(resolve(opt.zig), ["build-exe", join(at, "slice.zig"), "-OReleaseFast", "-lc", ...(opt.libs ? ["-L" + resolve(opt.libs)] : []), "-lcurl", "-lsqlite3", "-femit-bin=" + bin, "--cache-dir", join(dir, "zc"), "--global-cache-dir", join(dir, "zg")], { stdio: "inherit" })
  return bin
}
const run = (bin, args, input) => new Promise(ok => {
  const start = performance.now()
  const child = execFile(bin, args, { maxBuffer: 1 << 28 }, (e, out, err) => ok({ code: e ? e.code : 0, out: out.trim(), err: err.trim(), ms: Math.round(performance.now() - start) }))
  child.stdin.end(input ?? "")
})
const ledger = async (who, extra = {}, from = 50) => {
  const args = { rpc: url, account: who, "head-hash": headHash, head, from, ...extra }
  const r = await run(resolve(opt.ledger), Object.entries(args).flatMap(([k, v]) => ["--" + k, String(v)]))
  return { ...r, json: r.code === 0 ? JSON.parse(r.out) : null }
}
let dbs = 0
const clicks = async (bin, who, max, from = 50) => {
  const db = join(dir, `${dbs++}.sqlite`)
  const r = await run(bin, ["clicks", db, url, who, String(from), String(max)])
  assert.equal(r.code, 0, r.err)
  const snapshot = JSON.parse((await run(bin, ["show", db])).out)
  return { ...r, ...JSON.parse(r.out), db, snapshot }
}
const median = xs => xs.toSorted((a, b) => a - b)[xs.length >> 1]
const results = { blocks: head, checks: [], timing: [], faults: [] }
const check = (name, ok, detail) => { results.checks.push({ name, ok: !!ok, detail }); console.log(ok ? "ok  " : "FAIL", name, detail ?? "") }

const original = compile("original"), wider = compile("wider", true)
await control({ delay: 0 })

// Oracle: read nonce and balance at every single block, independent of both the generator and the ledger.
const states = async who => {
  const out = []
  for (let b = 50; b <= head; b += 1000) {
    const n = Math.min(1000, head - b + 1)
    const body = Array.from({ length: n * 2 }, (_, i) => ({ jsonrpc: "2.0", id: i, method: i % 2 ? "eth_getTransactionCount" : "eth_getBalance", params: [who, "0x" + (b + (i >> 1)).toString(16)] }))
    const r = await (await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) })).json()
    for (let i = 0; i < n; i++) out.push([b + i, r[2 * i].result + "/" + r[2 * i + 1].result])
  }
  return out.filter((x, i) => i && x[1] !== out[i - 1][1]).map(x => x[0])
}
const wanted = name => truth.events.filter(e => e.account === name && e.kind !== "usdc_in")
// Direct transfers must appear by hash. Internal ones must add up exactly per block: a block with several shows one net row.
const accounted = (rows, events) => events.filter(e => e.kind !== "internal_in").every(e => rows.some(r => r.tx === e.tx)) &&
  events.filter(e => e.kind === "internal_in").every(e => {
    const sum = xs => xs.reduce((n, x) => n + BigInt(x), 0n)
    return sum(events.filter(x => x.block === e.block && x.kind === e.kind).map(x => x.value)) === sum(rows.filter(r => r.block === e.block && r.tx === null).map(r => r.netWei ?? "0"))
  })

for (const name of ["user", "busy", "quiet"]) {
  const r = await ledger(accounts[name], name === "quiet" ? { "own-key": true } : {})
  assert.equal(r.code, 0, r.err)
  const oracle = await states(accounts[name])
  check(`${name}: changed blocks equal a scan of every block`, JSON.stringify(oracle) === JSON.stringify(r.json.changedBlocks), `${oracle.length} blocks`)
  check(`${name}: complete, every ETH event accounted for exactly`, r.json.complete && accounted(r.json.rows, wanted(name)), `${wanted(name).length} events, ${r.json.rows.length} rows`)
  const fees = wanted(name).filter(e => /out/.test(e.kind))
  check(`${name}: amounts and fees match receipts`, fees.every(e => r.json.rows.find(x => x.tx === e.tx)?.feeWei === e.fee && (/usdc/.test(e.kind) || r.json.rows.find(x => x.tx === e.tx).wei === e.value)), `${fees.length} fees`)
}
{
  const fresh = await ledger(accounts.quiet)
  check("nonce-zero address without a known key is not called complete", fresh.json.complete === false && fresh.json.keyAccount === false)
  for (const name of ["vault", "delegated"]) {
    const r = await ledger(accounts[name]), oracle = await states(accounts[name])
    if (name === "delegated") check("delegated: the delegation itself is shown", r.json.rows.some(x => /^Delegation/.test(x.kind)))
    const missed = oracle.filter(b => !r.json.changedBlocks.includes(b))
    const covered = missed.every(b => r.json.unprovenIntervals.some(([lo, hi]) => lo <= b && b <= hi))
    check(`${name}: never called complete, every miss lies in a reported interval`, !r.json.complete && covered, `${missed.length} of ${oracle.length} changes missed`)
  }
  for (const arity of [4, 8]) {
    const r = await ledger(accounts.user, { arity, batch: 50 }), base = await ledger(accounts.user)
    check(`arity ${arity} and batching give the same ledger`, JSON.stringify(r.json.rows) === JSON.stringify(base.json.rows))
  }
}

// What each design shows the user, measured through Field's own MCP snapshot.
{
  const events = truth.events.filter(e => e.account === "user")
  const seen = (snap, e) => snap.events.some(x => x[1] === e.tx || (x[2] === String(e.block) && x[4].startsWith(ether(e.value) + " ETH")))
  const ether = w => { const s = w.padStart(19, "0"); return (s.slice(0, -18) + "." + s.slice(-18)).replace(/0+$/, "").replace(/\.$/, "") }
  const count = snap => Object.fromEntries([...new Set(events.map(e => e.kind))].sort().map(k => [k, `${events.filter(e => e.kind === k && seen(snap, e)).length}/${events.filter(e => e.kind === k).length}`]))
  const o = await clicks(original, accounts.user, 1e6), w = await clicks(wider, accounts.user, 1e6)
  results.coverage = { original: { clicks: o.clicks, ...count(o.snapshot) }, wider: { clicks: w.clicks, ...count(w.snapshot) } }
  const light = await run(original, ["light", join(dir, "light.sqlite"), url, accounts.user])
  results.lightMode = light.out.split("\n")
  const r = await ledger(accounts.user)
  await run(wider, ["import", w.db, accounts.user], r.out)
  const snap = JSON.parse((await run(wider, ["show", w.db])).out)
  results.coverage.ledgerPlusLogs = { clicks: 1, ...count(snap) }
  await run(wider, ["import", join(dir, "light.sqlite"), accounts.user], r.out)
  results.coverage.ledgerOnly = { clicks: 1, ...count(JSON.parse((await run(wider, ["show", join(dir, "light.sqlite")])).out)) }
  results.sample = snap.events.slice(0, 6)
  console.table(results.coverage)
  check("ledger rows reach Field's activity table and MCP snapshot", events.filter(e => e.kind !== "usdc_in").every(e => seen(snap, e)))
  check("original misses incoming ETH (the gap is real)", events.filter(e => /_in$/.test(e.kind) && !/usdc/.test(e.kind)).every(e => !seen(o.snapshot, e)))
}

// Faulty and dishonest providers. A forged answer must never produce a ledger.
{
  const pivot = truth.events.find(e => e.account === "user" && e.kind === "eth_in").block
  for (const fault of ["tamper_balance", "tamper_node", "forged_hash", "forged_header", "stale", "omit_tx", "forged_receipt", "pruned"]) {
    await control({ fault, account: accounts.user.slice(2), pivot })
    const r = await ledger(accounts.user)
    results.faults.push({ fault, design: "ledger", outcome: r.code === 3 ? "refused" : "ACCEPTED", detail: r.err })
    check(`${fault}: ledger refuses`, r.code === 3, r.err)
  }
  await control({})
  const other = await ledger(accounts.user, { "head-hash": "0x" + "11".repeat(32) })
  check("wrong trusted hash: ledger refuses", other.code === 3, other.err)
  await control({ fault: "stale", account: accounts.user.slice(2), pivot })
  const blind = await ledger(accounts.user, { trust: "provider" })
  check("stale: the same search without proofs is fooled", blind.code === 0 && !blind.json.changedBlocks.includes(pivot), `block ${pivot} hidden`)
  await control({ fault: "omit_logs" })
  const o = await clicks(original, accounts.user, 1e6)
  const lost = truth.events.filter(e => e.account === "user" && /usdc/.test(e.kind) && !o.snapshot.events.some(x => x[1] === e.tx)).length
  results.faults.push({ fault: "omit_logs", design: "original", outcome: "accepted", detail: `${lost} token transfers silently missing` })
  check("omit_logs: original accepts silently", o.errors === 0 && lost > 0, `${lost} missing, no error`)
  await control({ fault: "flaky" })
  const f = await ledger(accounts.user), fo = await clicks(original, accounts.user, 1e6)
  results.faults.push({ fault: "flaky (1 in 7 requests fails)", design: "ledger", outcome: f.code === 0 && f.json.complete ? "complete" : "failed", detail: `${f.json?.cost.retries} retries` })
  results.faults.push({ fault: "flaky (1 in 7 requests fails)", design: "original", outcome: "complete after extra presses", detail: `${fo.clicks} presses, ${fo.errors} failed` })
  check("flaky: ledger retries and completes", f.code === 0 && f.json.complete)
}

// Time to a caught-up history. The proxy adds the delay once per HTTP request, so the original's fresh
// connection per call is not charged for TCP or TLS round trips. That favors the original.
const measure = async (design, delay, who, f, runs) => {
  const ms = []
  let last, s
  for (let i = 0; i < runs; i++) { await control({ delay }); last = await f(); s = await stats(); ms.push(last.ms) }
  const row = { design, account: who, delayMs: delay, runs, medianMs: median(ms), minMs: Math.min(...ms), maxMs: Math.max(...ms), presses: last.clicks ?? 1, requests: s.requests, calls: s.calls, kB: Math.round(s.bytes / 1000), rounds: last.json?.cost.rounds, note: last.err || undefined }
  results.timing.push(row)
  console.log(JSON.stringify(row))
}
const day = Math.max(50, head - 7200)
for (const [span, from] of [["1 day", day], ["all", 50]]) for (const delay of [0, 50]) {
  if (span === "all" && head < 8000) continue
  const n = opt.quick ? 1 : 3
  if (span === "1 day" || delay === 0) await measure(`original, ${span}`, delay, "user", () => clicks(original, accounts.user, 1e6, from), span === "all" ? 1 : n)
  await measure(`wider log pages, ${span}`, delay, "user", () => clicks(wider, accounts.user, 1e6, from), n)
  await measure(`ledger without proofs, ${span}`, delay, "user", () => ledger(accounts.user, { trust: "provider" }, from), n)
  await measure(`ledger, ${span}`, delay, "user", () => ledger(accounts.user, {}, from), n)
  await measure(`ledger 8-way, ${span}`, delay, "user", () => ledger(accounts.user, { arity: 8 }, from), n)
  await measure(`ledger 8-way batched, ${span}`, delay, "user", () => ledger(accounts.user, { arity: 8, batch: 50 }, from), n)
}
await measure("ledger, all", 50, "busy", () => ledger(accounts.busy), 1)
await measure("ledger, all", 50, "quiet", () => ledger(accounts.quiet, { "own-key": true }), 1)
await control({ delay: 0 })
if (opt.out) writeFileSync(opt.out, JSON.stringify(results, null, 1))
const bad = results.checks.filter(c => !c.ok)
console.log(`${results.checks.length - bad.length}/${results.checks.length} checks passed`)
process.exit(bad.length ? 1 : 0)
