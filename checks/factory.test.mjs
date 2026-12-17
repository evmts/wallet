import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync, mkdtempSync, writeFileSync } from "node:fs"
import { execFileSync } from "node:child_process"
import { render } from "../factory/product.mjs"
import { estimate } from "./meter.mjs"
import spec from "../products/default.json" with {type:"json"}

test("offline replay reproduces every checked-in Zig module", () => {
  const base = mkdtempSync(".vibe/check-")
  execFileSync(process.execPath, ["factory.mjs","build","--out",base+"/run"])
  for (const path of [...Object.values(spec.files),"src/product.zig"])
    assert.equal(readFileSync(path,"utf8"),readFileSync(base+"/run/workspace/"+path,"utf8"),path)
})
test("changing the spec regenerates only the product module", () => {
  const base = mkdtempSync(".vibe/check-")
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
test("track the macOS premium separately from actual charges", () => {
  const mac = estimate("darwin",3600000)
  const linux = estimate("linux",3600000)
  assert.equal(mac.hourlyMicroUsd,8_000_000)
  assert.equal(mac.listMicroUsd,8_000_000)
  assert.equal(linux.listMicroUsd,300_000)
  const quarterHour = estimate("darwin",900_000)
  assert.equal(quarterHour.listMicroUsd,2_000_000)
  assert.equal(quarterHour.billedMicroUsd,0)
  assert.equal(mac.billedMicroUsd+linux.billedMicroUsd,0)
  assert.equal(estimate("linux",1).listMicroUsd,1)
  assert.equal(estimate("darwin",0).listMicroUsd,0)
  assert.throws(()=>estimate("linux",-1))
})
