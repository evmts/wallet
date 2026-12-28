import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { execFileSync } from "node:child_process"
import { render } from "../factory/product.mjs"
import { estimate } from "./meter.mjs"
import spec from "../products/default.json" with {type:"json"}

function workspace(t) {
  const base = mkdtempSync(join(tmpdir(), "wallet-replay-"))
  t.after(() => rmSync(base, { recursive: true, force: true }))
  return base
}

test("offline replay reproduces every checked-in Zig module", (t) => {
  const base = workspace(t)
  execFileSync(process.execPath, ["factory.mjs","build","--out",base+"/run"])
  for (const path of [...Object.values(spec.files),"src/product.zig"])
    assert.equal(readFileSync(path,"utf8"),readFileSync(base+"/run/workspace/"+path,"utf8"),path)
})
test("changing the spec regenerates only the product module", (t) => {
  const base = workspace(t)
  const variant = structuredClone(spec)
  variant.settings.title = "Bloom"
  writeFileSync(base+"/spec.json", JSON.stringify(variant))
  const output = execFileSync(process.execPath, ["factory.mjs","build","--product",base+"/spec.json","--out",base+"/run"],{encoding:"utf8"})
  assert.match(output,/30 reused 1 new/)
  assert.match(readFileSync(base+"/run/workspace/src/product.zig","utf8"), /title = "Bloom"/)
})
test("reject malformed colors, code injection and insecure hosted apps", () => {
  for (const patch of [{accent:"fff"},{title:'a";'},{hosted:[{name:"x",url:"http://example.com/"}]}])
    assert.throws(()=>render({...spec.settings,...patch}))
})
test("self-hosted Mac receipts track elapsed time without assigning a price", () => {
  for (const elapsedMs of [0, 900_000, 3_600_000]) {
    assert.deepEqual(estimate("darwin",elapsedMs), {
      platform: "darwin", elapsedMs, billedMicroUsd: 0
    })
  }
  assert.throws(()=>estimate("darwin",-1))
})
test("only Linux receives a prorated CI estimate", () => {
  const linux = estimate("linux",3_600_000)
  assert.equal(linux.hourlyMicroUsd,300_000)
  assert.equal(linux.listMicroUsd,300_000)
  assert.equal(linux.billedMicroUsd,0)
  assert.equal(estimate("linux",1).listMicroUsd,1)
  assert.equal(estimate("linux",0).listMicroUsd,0)
  assert.throws(()=>estimate("linux",-1))
  assert.throws(()=>estimate("unknown",1))
})
