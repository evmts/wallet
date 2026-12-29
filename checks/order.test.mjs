// Marketplace orders: what a signature gives away, what a purchase costs and what a cancellation ends.
// The messages follow the published Seaport types, independently of the Zig code.
import { test, before } from "node:test"
import assert from "node:assert/strict"
import { execFile } from "node:child_process"
import { createServer } from "node:http"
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

test("an item sold for almost nothing is called out", async () => {
  // A phishing site asks for a listing at one wei. It is not zero, so it is not called a gift.
  const { report, code } = await read(sign(order([ape()], [eth(me, 1n)])))
  assert.equal(code, 5)
  assert.match(report.headline, /^Sells 0x111111…1111 #7 for almost nothing/)
  says(report.warnings, /0\.000000000000000001 ETH is almost nothing/)
  assert.equal((await read(sign(order([ape()], [weth(me, 10n ** 12n)])))).code, 5)
  // Cheap items are ordinary. Real listings start near 0.0001 ETH.
  assert.equal((await read(sign(order([ape()], [eth(me, 10n ** 14n)])))).code, 0)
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
  // A warning about one order must not read as if it covers them all.
  says(report.warnings, /^Order 2: You receive nothing for 0x111111…1111 #9/)
  assert.equal(report.orders.length, 3)
})

test("sites write contract addresses with a checksum", async () => {
  // Chain data is lowercase, but a site sends the mixed-case form.
  const sale = sign(order([ape()], [eth(me, ETHER)]), { domain: { verifyingContract: "0x0000000000000068F116a894984e2DB1123eB395" } })
  assert.equal((await read(sale)).code, 0)
  assert.equal((await read(swap({}, { domain: { verifyingContract: "0x9008D19f58AAbD9eD0D60971565AA8510560ab41" } }))).code, 0)
  const flow = { ...sellEth(), to: "0xbA3cB449bD2B4ADddBc894D8697F5170800EAdeC" }
  assert.equal((await read(JSON.stringify(flow))).code, 0)
  // The contracts include the chain in what they check. A message without it is not their order.
  for (const domain of [{ chainId: undefined }]) for (const request of [sign(order([ape()], [eth(me, ETHER)]), { domain }), swap({}, { domain })]) assert.equal((await read(request)).code, 4)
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
  assert.notEqual((await read(buy(bid, { resolvers: [[0, 1, 0, 42], [0, 1, 9, 42]] }))).code, 0)
})

test("a cancellation counts its orders and never hides a second signer", async () => {
  const mine = order([ape()], [eth(me, ETHER)])
  const { report, code } = await read(cancel(mine, mine))
  assert.equal(code, 0)
  assert.equal(report.headline, "Cancels 2 marketplace orders. Nothing stays behind")
  says(report.now, /^Nobody can accept these orders any more/)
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

// A signed swap. The published CoW Protocol types name no signer, so the site sends the address next to the message.
const COW = "0x9008d19f58aabd9ed0d60971565aa8510560ab41"
const USDC = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
const swapTypes = { EIP712Domain: types.EIP712Domain, Order: fields("address sellToken,address buyToken,address receiver,uint256 sellAmount,uint256 buyAmount,uint32 validTo,bytes32 appData,uint256 feeAmount,string kind,bool partiallyFillable,string sellTokenBalance,string buyTokenBalance") }
const swap = (more = {}, { from = me, order = swapTypes.Order, domain = {} } = {}) => {
  const typed = JSON.stringify({ domain: { name: "Gnosis Protocol", version: "v2", chainId: 1, verifyingContract: COW, ...domain }, types: { ...swapTypes, Order: order }, primaryType: "Order", message: { sellToken: WETH, buyToken: USDC, receiver: ZERO, sellAmount: String(ETHER), buyAmount: "2900000000", validTo: 1802592000, appData: "0x" + "0".repeat(64), feeAmount: "0", kind: "sell", partiallyFillable: false, sellTokenBalance: "erc20", buyTokenBalance: "erc20", ...more } })
  return from ? JSON.stringify({ method: "eth_signTypedData_v4", params: [from, typed] }) : typed
}

test("a signed swap states its minimum, its end and who can take the tokens", async () => {
  const { report, code } = await read(swap())
  assert.equal(code, 0, report.headline)
  assert.equal(report.headline, "Swaps 1 WETH for at least 2,900 USDC until 2027-02-14")
  says(report.stays, /^CoW Swap can fill this until 2027-02-14\. You are not asked again/)
  says(report.stays, /^You then receive at least 2,900 USDC/)
  says(report.ends, /^Cancelling on the site is free but can come too late\. Cancelling on Ethereum is certain and costs a network fee/)
  assert(report.parties.some((p) => p.role === "Moves" && p.address === "0xc92e8bdf79f0507f65a392b0ab4667716bfe0110"))
  // An older order also pays a fixed fee from the same token.
  assert.match((await read(swap({ feeAmount: String(ETHER / 10n) }))).report.headline, /^Swaps 1\.1 WETH/)
  assert.match((await read(swap({ buyToken: "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", sellToken: USDC, sellAmount: "3000000000", buyAmount: String(ETHER) }))).report.headline, /^Swaps 3,000 USDC for at least 1 ETH/)
  says((await read(swap({ partiallyFillable: true }))).report.stays, /can be filled in parts/)
  // A buy order fixes what arrives and limits what leaves.
  const exact = await read(swap({ kind: "buy" }))
  assert.equal(exact.report.headline, "Buys 2,900 USDC for at most 1 WETH until 2027-02-14")
  says(exact.report.stays, /^You then receive 2,900 USDC/)
})

test("a signed swap that pays somebody else is called out", async () => {
  const own = await read(swap({ receiver: me }))
  assert.equal(own.code, 0)
  assert(!own.report.parties.some((p) => p.address === me), "the reader's own address is not a stranger")
  const theirs = await read(swap({ receiver: thief }))
  assert.equal(theirs.code, 5)
  assert.equal(theirs.report.headline, "Swaps 1 WETH, but somebody else gets the result")
  assert.equal(theirs.report.warnings.length, 1, JSON.stringify(theirs.report.warnings))
  says(theirs.report.warnings, /^At least 2,900 USDC goes to 0x3333333333333333333333333333333333333333, not to you/)
  // Without an address next to the message, nobody can tell whose address it names.
  const alone = await read(swap({ receiver: thief }, { from: "" }))
  assert.equal(alone.code, 5)
  assert.match(alone.report.headline, /Check that 0x333333…3333 is your address/)
  assert.equal((await read(swap({}, { from: "" }))).code, 0)
})

test("a message that only looks like a signed swap is not read as one", async () => {
  const moved = [...swapTypes.Order]; [moved[3], moved[4]] = [moved[4], moved[3]]
  for (const [more, options] of [[{}, { domain: { version: "v3" } }], [{}, { domain: { verifyingContract: thief } }], [{}, { order: moved }], [{ buyTokenBalance: "internal" }], [{ sellTokenBalance: "external" }]]) assert.equal((await read(swap(more, options))).code, 4, JSON.stringify([more, options?.domain]))
  for (const more of [{ kind: "give" }, { sellAmount: "-1" }, { validTo: "x" }, { validTo: 2 ** 32 }]) assert.equal((await read(swap(more))).code, 2, JSON.stringify(more))
})

// A local endpoint with one Uniswap pool. `rate` is what it pays for one WETH, in USDC.
const priced = async (t, request, rate, depth = 0n, refuses = false, more = []) => {
  const text = (s) => "0x" + word(32) + word(s.length) + Buffer.from(s).toString("hex").padEnd(64, "0")
  const reply = ({ to, data }) => {
    if (to === FLOW) return refuses ? undefined : "0x" + word(1)
    if (data.startsWith("0x70a08231")) return "0x" + word(0)
    if (data.startsWith("0x313ce567")) return "0x" + word(to === USDC ? 6 : 18)
    if (data.startsWith("0x95d89b41") || data.startsWith("0x06fdde03")) return text(to === USDC ? "USDC" : "WETH")
    if (data.startsWith("0x18160ddd")) return "0x" + word(10n ** 30n)
    // The fee tier of 0.05% has the only pool. The others refuse, as empty ones do.
    if (data.startsWith("0xc6a5026a") && rate && BigInt("0x" + data.slice(10 + 192, 10 + 256)) === 500n) {
      const sold = BigInt("0x" + data.slice(10 + 128, 10 + 192))
      return "0x" + word((depth ? sold * depth / (depth + sold) : sold) * BigInt(rate) / 10n ** 12n) + word(0).repeat(3)
    }
  }
  const server = createServer(async (req, res) => {
    let body = ""; for await (const part of req) body += part
    const { id, method, params } = JSON.parse(body)
    const result = method === "eth_chainId" ? "0x1" : method === "eth_getCode" ? "0x6000" : params[0].blockStateCalls.map((b, i) => ({ number: "0x" + (100 + i).toString(16), timestamp: "0x6b500000", calls: b.calls.map((x) => { const data = reply(x); return { status: data ? "0x1" : "0x0", returnData: data ?? "0x", gasUsed: "0x1", logs: [] } }) }))
    res.setHeader("Content-Type", "application/json"); res.end(JSON.stringify({ jsonrpc: "2.0", id, result }))
  })
  await new Promise((ok) => server.listen(0, "127.0.0.1", ok)); t.after(() => server.close())
  const run = await new Promise((ok) => execFile(bin, ["--json", ...more, request], { timeout: 30_000, env: { PATH: process.env.PATH, FIELD_EXECUTION: "http://127.0.0.1:" + server.address().port, NO_PROXY: "127.0.0.1", no_proxy: "127.0.0.1" } }, (e, stdout) => ok({ code: e ? e.code ?? e.signal : 0, stdout })))
  return { code: run.code, report: JSON.parse(run.stdout).report }
}

test("the minimum of a signed swap is compared with the price now", async (t) => {
  const fair = await priced(t, swap(), 3000)
  assert.equal(fair.code, 0, JSON.stringify(fair.report))
  says(fair.report.now, /^Uniswap pays about 3,000 USDC for the same tokens right now\. This order accepts 3\.3% less/)
  const above = await priced(t, swap(), 2800)
  assert.equal(above.code, 0)
  says(above.report.now, /^Uniswap pays about 2,800 USDC for the same tokens right now\. This order asks for more/)
  const poor = await priced(t, swap({ buyAmount: "1" }), 3000)
  assert.equal(poor.code, 5)
  assert.match(poor.report.headline, /, far below the price now$/)
  // A pool that is too small for the order says little about it. Its rate for a small amount says more.
  const thin = await priced(t, swap({ buyAmount: "1500000000" }), 3000, ETHER / 2n)
  assert.equal(thin.code, 5)
  says(thin.report.now, /^Uniswap holds too little for this order\. At its rate for a small amount, the same tokens give about 2,99\d\.?\d* USDC\. This order accepts 49\.\d% less/)
  // The same check covers tokens offered on a marketplace.
  assert.equal((await priced(t, sign(order([it(1, WETH, 0n, ETHER)], [{ ...it(1, USDC, 0n, 1n), recipient: me }])), 3000)).code, 5)
  // No pool means no comparison. Field says so instead of calling the price fine.
  const none = await priced(t, swap(), 0)
  says(none.report.limits, /has no price to compare this order with/)
})

// Selling ETH takes a transaction. The nine words are the published `createOrder` arguments of CoW Swap's ETH contract.
const FLOW = "0xba3cb449bd2b4adddbc894d8697f5170800eadec"
const sellEth = ({ value = ETHER, sell = ETHER, to = me, min = 2900000000n, fee = 0n, extra = "", token = USDC } = {}) => ({ from: me, to: FLOW, value: "0x" + value.toString(16), data: "0x322bba21" + [token, to, sell, min, 0, fee, 1802592000, 0, 0].map(word).join("") + extra })

test("an order that sells ETH states its minimum and how the ETH comes back", async (t) => {
  const { report, code } = await read(JSON.stringify(sellEth()))
  assert.equal(code, 0, report.headline)
  assert.equal(report.headline, "Swaps 1 ETH for at least 2,900 USDC until 2027-02-14")
  says(report.now, /^You send 1 ETH to CoW Swap/)
  says(report.ends, /returns unfilled ETH/)
  assert(!report.now.some((x) => /signature/.test(x)), "a transaction is not a signature")
  assert.equal((await read(JSON.stringify(sellEth({ to: thief })))).code, 5)
  assert.match((await read(JSON.stringify(sellEth({ token: "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", min: ETHER / 2n })))).report.headline, /^Swaps 1 ETH for at least 0\.5 ETH/)
  // The contract refuses any other amount of ETH, and a batch can hold more than the order.
  assert.equal((await read(JSON.stringify(sellEth({ value: 2n * ETHER })))).code, 4)
  assert.equal((await read(JSON.stringify(sellEth({ extra: word(1) })))).code, 4)
  assert.equal((await read(JSON.stringify({ from: me, calls: [sellEth(), sellEth()] }))).code, 4)
  // The run shows whether the contract takes the order now.
  assert.equal((await priced(t, JSON.stringify(sellEth()), 3000)).code, 0)
  assert.equal((await priced(t, JSON.stringify(sellEth({ min: 1n })), 3000)).code, 5)
  const refused = await priced(t, JSON.stringify(sellEth()), 3000, 0n, true)
  assert.equal(refused.code, 4)
  assert.match(refused.report.headline, /failed/)
})

// A UniswapX order is a Permit2 signature with the order attached. The types are the published ones.
const PERMIT2 = "0x000000000022D473030F116dDEE9F6B43aC78BA3"
const REACTOR = "0x00000011F84B9aa48e5f8aA8B9897600006289Be"
const dutchTypes = {
  EIP712Domain: fields("string name,uint256 chainId,address verifyingContract"),
  PermitWitnessTransferFrom: fields("TokenPermissions permitted,address spender,uint256 nonce,uint256 deadline,V2DutchOrder witness"),
  TokenPermissions: fields("address token,uint256 amount"),
  V2DutchOrder: fields("OrderInfo info,address cosigner,address baseInputToken,uint256 baseInputStartAmount,uint256 baseInputEndAmount,DutchOutput[] baseOutputs"),
  OrderInfo: fields("address reactor,address swapper,uint256 nonce,uint256 deadline,address additionalValidationContract,bytes additionalValidationData"),
  DutchOutput: fields("address token,uint256 startAmount,uint256 endAmount,address recipient"),
}
const dutch = ({ outputs = [[USDC, 3000000000n, 2900000000n, me]], permitted = {}, message = {}, info = {}, witness = {}, more = {} } = {}) => JSON.stringify({ domain: { name: "Permit2", chainId: 1, verifyingContract: PERMIT2 }, types: { ...dutchTypes, ...more }, primaryType: "PermitWitnessTransferFrom", message: {
  permitted: { token: WETH, amount: String(ETHER), ...permitted }, spender: REACTOR, nonce: "7", deadline: "1802592000", ...message,
  witness: { info: { reactor: REACTOR, swapper: me, nonce: "7", deadline: "1802592000", additionalValidationContract: ZERO, additionalValidationData: "0x", ...info }, cosigner: market, baseInputToken: WETH, baseInputStartAmount: String(ETHER), baseInputEndAmount: String(ETHER), baseOutputs: outputs.map(([token, start, end, recipient]) => ({ token, startAmount: String(start), endAmount: String(end), recipient })), ...witness } } })

test("a UniswapX order states its lowest result and is used once", async (t) => {
  const { report, code } = await read(dutch())
  assert.equal(code, 0, report.headline)
  assert.equal(report.headline, "Swaps 1 WETH for at least 2,900 USDC until 2027-02-14")
  says(report.stays, /^UniswapX can fill this until 2027-02-14/)
  assert(report.parties.some((p) => p.role === "Moves" && p.address === PERMIT2.toLowerCase()))
  // Part of the output can be the site's fee. The signer's own part is the promise.
  const fee = await read(dutch({ outputs: [[USDC, 3000000000n, 2900000000n, me], [USDC, 7500000n, 7500000n, market]] }))
  assert.equal(fee.code, 0)
  assert.match(fee.report.headline, /for at least 2,900 USDC/)
  says(fee.report.stays, /^0x444444…4444 receives 7\.5 USDC on top of that, 0\.2% of the result/)
  // A large part for somebody else is not a fee.
  assert.equal((await read(dutch({ outputs: [[USDC, 1000000000n, 1000000000n, me], [USDC, 2000000000n, 2000000000n, thief]] }))).code, 5)
  const theirs = await read(dutch({ outputs: [[USDC, 3000000000n, 2900000000n, thief]] }))
  assert.equal(theirs.code, 5)
  assert.match(theirs.report.headline, /somebody else gets the result/)
  assert.equal((await priced(t, dutch({ outputs: [[USDC, 3000000000n, 1n, me]] }), 3000)).code, 5)
})

test("a Permit2 signature that does not match its order is not read as one", async () => {
  // The reactor builds the permit from the order. If the two differ, the signature is for something else.
  for (const x of [{ permitted: { amount: String(2n * ETHER) } }, { permitted: { token: USDC } }, { message: { spender: thief } }, { message: { deadline: "1802592001" } }, { message: { nonce: "8" } }, { info: { reactor: thief } }, { message: { spender: thief }, info: { reactor: thief } }, { outputs: [] }, { more: { DutchOutput: fields("address token,uint256 endAmount,uint256 startAmount,address recipient") } }, { more: { V2DutchOrder: dutchTypes.V2DutchOrder.slice(1) } }, { more: { TokenPermissions: fields("address token,uint256 value") } }]) assert.notEqual((await read(dutch(x))).code, 0, JSON.stringify(x, (_, v) => typeof v === "bigint" ? String(v) : v))
})

test("an order that ended or belongs to another account is not called fine", async (t) => {
  // The endpoint's clock is past this end date.
  const ended = await priced(t, swap({ validTo: 1700000000 }), 3000)
  assert.equal(ended.code, 4)
  assert.match(ended.report.headline, /^This order ended on 2023-11-14/)
  assert(!ended.report.stays.some((x) => /You then receive/.test(x)))
  const theirs = await priced(t, dutch({ info: { swapper: thief }, outputs: [[USDC, 3000000000n, 2900000000n, thief]] }), 3000, 0n, false, ["--as", me])
  assert.equal(theirs.code, 4)
  says(theirs.report.warnings, /0x3333333333333333333333333333333333333333 must sign this, not the address that you gave/)
  assert.equal((await priced(t, dutch(), 3000, 0n, false, ["--as", me])).code, 0)
  // Permit2 cannot move ETH, so an order that pays with the zero address is not one.
  assert.notEqual((await read(dutch({ permitted: { token: ZERO }, witness: { baseInputToken: ZERO } }))).code, 0)
})

test("an item sent to somebody else in the same batch as a trade is called out", async () => {
  const sale = JSON.parse(buy(order([ape()], [eth(me, ETHER)]), { value: ETHER }))
  const send = { to: APES, data: "0x42842e0e" + [thief, market, 9].map(word).join("") }
  const { report, code } = await read(JSON.stringify({ from: thief, calls: [{ to: sale.to, value: sale.value, data: sale.data }, send] }))
  assert.equal(code, 5, report.headline)
  says(report.warnings, /0x111111…1111 #9 goes to 0x4444444444444444444444444444444444444444, not to you/)
})

test("a mint says what it asks for and that nobody checks the delivery", async () => {
  const DROP = "0x00005ea00ac477b1030ce78506496e8c2de24bf5"
  const mint = (minter = ZERO, value = ETHER, count = 3) => JSON.stringify({ from: me, to: DROP, value: "0x" + value.toString(16), data: "0x161ac21f" + [APES, market, minter, count].map(word).join("") })
  const { report, code } = await read(mint())
  assert.equal(code, 0, report.headline)
  assert.equal(report.headline, "Gives 1 ETH for 3 0x111111…1111 items. Nothing stays behind")
  says(report.now, /does not check that they arrive/)
  assert.equal((await read(mint(ZERO, 0n))).report.headline, "Asks for 3 0x111111…1111 items. Nothing stays behind")
  assert.equal((await read(mint(me))).code, 0)
  assert.equal((await read(mint(thief))).code, 5)
  assert.equal((await read(mint(ZERO, ETHER, 0))).code, 4)
})

test("damaged order data is never read as fine", async () => {
  const data = JSON.parse(buy(order([ape()], [eth(me, ETHER)]), { value: ETHER }))
  for (const cut of [10, 74, 500, data.data.length - 64 * 9]) {
    const { code } = await read(JSON.stringify({ ...data, data: data.data.slice(0, cut) }))
    assert([4, 5].includes(code), `${code} at ${cut}`)
  }
})
