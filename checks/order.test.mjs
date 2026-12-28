// Marketplace orders: what a signature gives away, what a purchase costs and what a cancellation ends.
// The messages follow the published Seaport types, independently of the Zig code.
import { test, before } from "node:test"
import assert from "node:assert/strict"
import { execFile } from "node:child_process"
import { mkdirSync, mkdtempSync } from "node:fs"
import { join, resolve } from "node:path"

const SEAPORT = "0x0000000000000068f116a894984e2db1123eb395"
const CONDUIT = "0x0000007b02230091a7ed01230072f7006a004d60a8d4e71d599b8104250f0000"
const WETH = "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2"
const APES = "0x1111111111111111111111111111111111111111"
const ZERO = "0x0000000000000000000000000000000000000000"
const me = "0x7e5f4552091a69125d5dfcb7b8c2659029395bdf"
const thief = "0x3333333333333333333333333333333333333333"
const market = "0x4444444444444444444444444444444444444444"
const ETHER = 10n ** 18n
const fields = (s) => s.split(",").map((x) => { const [type, name] = x.split(" "); return { name, type } })
const item = "uint8 itemType,address token,uint256 identifierOrCriteria,uint256 startAmount,uint256 endAmount"
const types = {
  EIP712Domain: fields("string name,string version,uint256 chainId,address verifyingContract"),
  OfferItem: fields(item), ConsiderationItem: fields(item + ",address recipient"),
  OrderComponents: fields("address offerer,address zone,OfferItem[] offer,ConsiderationItem[] consideration,uint8 orderType,uint256 startTime,uint256 endTime,bytes32 zoneHash,uint256 salt,bytes32 conduitKey,uint256 counter"),
}
const it = (itemType, token, id, start, end = start) => ({ itemType, token, identifierOrCriteria: String(id), startAmount: String(start), endAmount: String(end) })
const ape = (id = 7n) => it(2, APES, id, 1n)
const eth = (recipient, start, end) => ({ ...it(0, ZERO, 0n, start, end), recipient })
const weth = (recipient, amount) => ({ ...it(1, WETH, 0n, amount), recipient })
const order = (offer, consideration, more = {}) => ({ offerer: me, zone: ZERO, offer, consideration, orderType: 0, startTime: "1800000000", endTime: "1802592000", zoneHash: "0x" + "0".repeat(64), salt: "1", conduitKey: CONDUIT, counter: "0", ...more })
const sign = (message, more = {}) => JSON.stringify({ domain: { name: "Seaport", version: "1.6", chainId: 1, verifyingContract: SEAPORT, ...more.domain }, types: { ...types, ...more.types }, primaryType: more.primaryType ?? "OrderComponents", message })
const bulk = (...orders) => sign({ tree: [orders.slice(0, 2), orders.slice(2)] }, { primaryType: "BulkOrder", types: { BulkOrder: [{ name: "tree", type: "OrderComponents[2][2]" }] } })
const word = (n) => BigInt(n).toString(16).padStart(64, "0")
// The ABI form of the same order. A call names how many payments the signer agreed to instead of a counter.
const parameters = (o) => {
  const list = (xs) => word(xs.length) + xs.map((x) => [x.itemType, x.token, x.identifierOrCriteria, x.startAmount, x.endAmount, ...("recipient" in x ? [x.recipient] : [])].map(word).join("")).join("")
  const offer = list(o.offer), consideration = list(o.consideration)
  return [o.offerer, o.zone, 352, 352 + offer.length / 2, o.orderType, o.startTime, o.endTime, o.zoneHash, o.salt, o.conduitKey, o.consideration.length].map(word).join("") + offer + consideration
}
const buy = (o, { value = 0n, to = ZERO, resolvers = [], from = thief } = {}) => {
  const p = parameters(o), body = [160, 1, 1, 160 + p.length / 2, 192 + p.length / 2].map(word).join("") + p + word(0) + word(0)
  const list = word(resolvers.length) + resolvers.map((_, i) => word(resolvers.length * 32 + i * 192)).join("") + resolvers.map((r) => [...r, 160, 0].map(word).join("")).join("")
  return JSON.stringify({ from, to: SEAPORT, value: "0x" + value.toString(16), data: "0xe7acab24" + [128, 128 + body.length / 2, CONDUIT, to].map(word).join("") + body + list })
}
const shop = (orders, { value = 0n, to = ZERO, resolvers = [] } = {}) => {
  const table = (xs) => { let at = xs.length * 32; return word(xs.length) + xs.map((x) => { const here = at; at += x.length / 2; return word(here) }).join("") + xs.join("") }
  const lists = [table(orders.map((o) => { const p = parameters(o); return [160, 1, 1, 160 + p.length / 2, 192 + p.length / 2].map(word).join("") + p + word(0) + word(0) })), table(resolvers.map((r) => [...r, 160, 0].map(word).join(""))), word(0), word(0)]
  let at = 7 * 32
  const heads = lists.map((x) => { const here = at; at += x.length / 2; return word(here) })
  return JSON.stringify({ from: thief, to: SEAPORT, value: "0x" + value.toString(16), data: "0x87201b41" + heads.join("") + word(CONDUIT) + word(to) + word(orders.length) + lists.join("") })
}
const cancel = (...orders) => { const all = orders.map(parameters); let at = all.length * 32; return JSON.stringify({ from: me, to: SEAPORT, data: "0xfd9f1e10" + word(32) + word(all.length) + all.map((x) => { const here = at; at += x.length / 2; return word(here) }).join("") + all.join("") }) }

let bin
before(async () => {
  mkdirSync(".vibe", { recursive: true })
  bin = join(resolve(mkdtempSync(".vibe/order-")), "field-explain")
  const arch = process.arch === "arm64" ? "aarch64" : "x86_64"
  const libs = process.platform === "linux" ? [`/lib/${arch}-linux-gnu/libcurl.so.4`] : ["-lcurl"]
  await new Promise((ok, fail) => execFile("zig", ["build-exe", "src/cli.zig", "-lc", ...libs, "-femit-bin=" + bin],
    { env: { ...process.env, ZIG_GLOBAL_CACHE_DIR: resolve(".vibe/zig-cache") } }, (e, _, err) => e ? fail(Error(err)) : ok()))
})
const read = async (request) => {
  const run = await new Promise((ok) => execFile(bin, ["--json", "--offline", request], { timeout: 30_000 }, (e, stdout, stderr) => ok({ code: e ? e.code ?? e.signal : 0, stdout, stderr })))
  return { code: run.code, report: JSON.parse(run.stdout).report, error: JSON.parse(run.stdout).error }
}
const says = (list, pattern) => assert(list.some((x) => pattern.test(x)), `${pattern} is not in ${JSON.stringify(list)}`)

test("an ordinary sale states the price that reaches the seller, the fee and the end", async () => {
  const { report, code } = await read(sign(order([ape()], [eth(me, 95n * ETHER / 100n), eth(market, 5n * ETHER / 100n)])))
  assert.equal(code, 0, report?.headline)
  assert.equal(report.headline, "Sells 0x111111…1111 #7 for 0.95 ETH until 2027-02-14")
  assert.match(report.stays[0], /^Anyone can accept this until 2027-02-14/)
  assert.equal(report.now.length, 1)
  says(report.stays, /^0x444444…4444 receives 0\.05 ETH, 5\.0% of the price$/)
  says(report.ends, /works again if the item comes back/)
  assert.deepEqual(report.orders[0].gives[0], { kind: "item", token: APES, id: "7", least: "1", most: "1", to: "" })
})

test("an order that brings the signer nothing is called a gift", async () => {
  for (const consideration of [[], [eth(me, 0n)], [eth(thief, ETHER)], [eth(me, ETHER, 0n)], [{ ...ape(), recipient: thief }]]) {
    const { report, code } = await read(sign(order([ape(), ape(8n)], consideration)))
    assert.equal(code, 5, JSON.stringify(report))
    assert.equal(report.headline, "Gives away 0x111111…1111 #7 and 0x111111…1111 #8 for nothing")
    says(report.warnings, /You receive nothing/)
  }
})

test("a sale whose price mostly goes elsewhere is called out", async () => {
  const { report, code } = await read(sign(order([ape()], [eth(me, 1n), eth(thief, ETHER)])))
  assert.equal(code, 5)
  says(report.warnings, new RegExp(`of the price goes to ${thief}, not to you`))
})

test("a falling price shows its lowest point", async () => {
  const { report } = await read(sign(order([ape()], [eth(me, ETHER, ETHER / 100n)])))
  assert.match(report.headline, /for at least 0\.01 ETH/)
  says(report.warnings, /changes over time/)
})

test("a sale of any item lets the buyer choose, while an offer for any item does not", async () => {
  const sale = await read(sign(order([it(4, APES, 0n, 1n)], [eth(me, ETHER)])))
  assert.equal(sale.code, 5)
  says(sale.report.warnings, /buyer picks the item/)
  const offer = await read(sign(order([it(1, WETH, 0n, ETHER)], [{ ...it(4, APES, 0n, 1n), recipient: me }, weth(market, ETHER / 100n)])))
  assert.equal(offer.code, 0, JSON.stringify(offer.report.warnings))
  assert.equal(offer.report.headline, "Offers 1 WETH for any 1 0x111111…1111 until 2027-02-14")
})

test("a sale reserved for one buyer names that buyer", async () => {
  const { report, code } = await read(sign(order([ape()], [eth(me, ETHER), { ...ape(), recipient: thief }])))
  assert.equal(code, 0)
  says(report.stays, /^0x333333…3333 can accept this/)
})

test("one bad order in a bulk signature decides the result", async () => {
  const fine = order([ape()], [eth(me, ETHER)]), blank = order([], [])
  const { report, code } = await read(bulk(fine, order([ape(9n)], [eth(me, 0n)]), fine, blank))
  assert.equal(code, 5)
  assert.equal(report.headline, "Gives away 0x111111…1111 #9 for nothing, and signs 2 more orders")
  assert.equal(report.orders.length, 3)
})

test("a message that only looks like an order is not read as one", async () => {
  const good = order([ape()], [eth(me, ETHER)])
  const swapped = [...types.OrderComponents]; [swapped[0], swapped[1]] = [swapped[1], swapped[0]]
  for (const more of [{ domain: { name: "Seaport2" } }, { domain: { version: "1.5" } }, { domain: { verifyingContract: thief } }, { types: { OrderComponents: swapped } }, { types: { OfferItem: fields(item + ",uint256 extra") } }]) {
    const { report, code } = await read(sign(good, more))
    assert.equal(code, 4, JSON.stringify(more))
    assert.match(report.headline, /cannot read this signature/)
  }
  for (const more of [{ orderType: 4 }, { endTime: "-1" }, { offerer: "0x12" }]) assert.equal((await read(sign({ ...good, ...more }))).code, 2, JSON.stringify(more))
})

test("a purchase states the item, the full price and who receives it", async () => {
  const sale = order([ape()], [eth(me, 95n * ETHER / 100n), eth(market, 5n * ETHER / 100n)])
  const own = await read(buy(sale, { value: ETHER }))
  assert.equal(own.code, 0, own.report?.headline)
  assert.equal(own.report.headline, "Gives 1 ETH for 0x111111…1111 #7. Nothing stays behind")
  assert.equal((await read(buy(sale, { value: ETHER, to: market }))).code, 5)
  // Accepting an offer for any item names the item, and the fee comes out of the payment.
  const bid = order([it(1, WETH, 0n, ETHER)], [{ ...it(4, APES, 0n, 1n), recipient: me }, weth(market, ETHER / 100n)])
  const sold = await read(buy(bid, { resolvers: [[0, 1, 0, 42]] }))
  assert.equal(sold.report.headline, "Gives 0x111111…1111 #42 for 0.99 WETH. Nothing stays behind")
  // Without a resolver nobody knows which item leaves. An invented item number would look checked.
  assert.equal((await read(buy(bid))).code, 4)
  // A resolver that points outside the order is damaged data.
  assert.notEqual((await read(buy(bid, { resolvers: [[0, 1, 9, 42]] }))).code, 0)
})

test("a cancellation counts its orders and never hides a second signer", async () => {
  const mine = order([ape()], [eth(me, ETHER)])
  const { report, code } = await read(cancel(mine, mine))
  assert.equal(code, 0)
  assert.equal(report.headline, "Cancels 2 marketplace orders. Nothing stays behind")
  assert.equal((await read(cancel(mine, { ...mine, offerer: thief }))).code, 4)
  const theirs = await read(cancel({ ...mine, offerer: thief }))
  assert.equal(theirs.code, 4)
  assert.match(theirs.report.headline, /^Cancels nothing\. Only 0x333333…3333 can cancel this order/)
  const all = await read(JSON.stringify({ from: me, to: SEAPORT, data: "0x5b34b966" }))
  assert.match(all.report.headline, /^Cancels every marketplace order you signed so far/)
})

test("every order in a bulk signature is written out", async () => {
  const dump = order([it(1, "0x9999999999999999999999999999999999999999", 0n, 5000n)], [eth(me, 1n)])
  const { report } = await read(bulk(order([ape()], [eth(me, ETHER)]), dump, order([ape(3n)], [eth(me, ETHER)]), order([ape(4n)], [eth(me, ETHER)], { conduitKey: "0x" + "ab".repeat(32) })))
  says(report.stays, /^Order 1: Sells 0x111111…1111 #7 for 1 ETH/)
  says(report.stays, /^Order 2: Offers 5000 units of 0x999999…9999 for 0\.000000000000000001 ETH/)
  says(report.stays, /^Order 4: Sells 0x111111…1111 #4/)
  // Each order can use its own contract to move the assets.
  assert.equal(new Set(report.orders.map((o) => o.mover)).size, 2)
  for (const o of report.orders) assert(report.parties.some((p) => p.address === o.mover), o.mover)
})

test("a conduit that Field does not know is never called Seaport", async () => {
  // The conduit controller derives the address from the key. The known key must give the known address.
  const known = await read(sign(order([ape()], [eth(me, ETHER)])))
  assert.equal(known.report.orders[0].mover, "0x1e0049783f008a0085193e00003d00cd54003c71")
  const other = await read(sign(order([ape()], [eth(me, ETHER)], { conduitKey: "0x" + "ab".repeat(32) })))
  assert.notEqual(other.report.orders[0].mover, SEAPORT)
  const direct = await read(sign(order([ape()], [eth(me, ETHER)], { conduitKey: "0x" + "0".repeat(64) })))
  assert.equal(direct.report.orders[0].mover, SEAPORT)
})

test("a restricted order names the contract that decides who can accept it", async () => {
  for (const orderType of [2, 3]) says((await read(sign(order([ape()], [eth(me, ETHER)], { orderType, zone: thief })))).report.stays, /^Anyone that 0x333333…3333 approves can accept this/)
  says((await read(sign(order([ape()], [eth(me, ETHER)], { orderType: 2, zone: "0x000056f7000000ece9003ca63978907a00ffd100" })))).report.stays, /^Anyone that OpenSea approves can accept this/)
  // Seaport ignores the zone of an open order.
  says((await read(sign(order([ape()], [eth(me, ETHER)], { zone: thief })))).report.stays, /^Anyone can accept this/)
})

test("a sale from a list that Field cannot read is not called checked", async () => {
  const { report, code } = await read(sign(order([it(4, APES, 0x1234n, 1n)], [eth(me, ETHER)])))
  assert.equal(code, 4)
  says(report.warnings, /buyer picks the item from a list that Field cannot read/)
})

test("an order that has not started says so without a clock", async () => {
  says((await read(sign(order([ape()], [eth(me, ETHER)])))).report.stays, /^It starts on 2027-01-15/)
})

test("one signature with orders from two accounts is refused for that reason", async () => {
  const mine = order([ape()], [eth(me, ETHER)])
  const { code, error } = await read(bulk(mine, { ...mine, offerer: thief }, mine, mine))
  assert.equal(code, 2)
  assert.match(JSON.stringify(error), /more than one account/)
})

test("a cart states its total and that a missing item is skipped", async () => {
  const sale = (id, price) => order([ape(id)], [eth(me, price)])
  const cart = await read(shop([sale(1n, ETHER), sale(2n, 2n * ETHER)], { value: 3n * ETHER }))
  assert.equal(cart.code, 0, cart.report?.headline)
  assert.match(cart.report.headline, /^Buys up to 2 items for at most 3 ETH/)
  for (const id of [1, 2]) says(cart.report.now, new RegExp(`^You get 0x111111…1111 #${id}, or you do not pay for it`))
  assert(!cart.report.now.some((x) => /all or nothing/.test(x)), "a cart is not all or nothing")
  assert.equal((await read(shop([sale(1n, ETHER), sale(2n, ETHER)], { value: 2n * ETHER, to: market }))).code, 5)
  // Each offer for any item gets the item that its own resolver names.
  const bid = (price) => order([it(1, WETH, 0n, price)], [{ ...it(4, APES, 0n, 1n), recipient: me }])
  const sold = await read(shop([bid(ETHER), bid(2n * ETHER)], { resolvers: [[1, 1, 0, 43], [0, 1, 0, 42]] }))
  assert.match(sold.report.headline, /^Sells up to 2 items for at most 3 WETH/)
  says(sold.report.now, /You get 1 WETH for 0x111111…1111 #42, or keep it/)
  says(sold.report.now, /You get 2 WETH for 0x111111…1111 #43, or keep it/)
  assert.notEqual((await read(shop([bid(ETHER)], { resolvers: [[1, 1, 0, 43]] }))).code, 0)
})

test("damaged order data is never read as fine", async () => {
  const data = JSON.parse(buy(order([ape()], [eth(me, ETHER)]), { value: ETHER }))
  for (const cut of [10, 74, 500, data.data.length - 64 * 9]) {
    const { code } = await read(JSON.stringify({ ...data, data: data.data.slice(0, cut) }))
    assert([4, 5].includes(code), `${code} at ${cut}`)
  }
})
