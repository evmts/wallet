import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import fs, { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs"
import { syncBuiltinESMExports } from "node:module"
import { join } from "node:path"
import test from "node:test"
import { loadRuntime } from "../factory/bundle.mjs"

const { authorSettings, previewSteps } = await loadRuntime()
const product = JSON.parse(readFileSync("products/default.json", "utf8"))
const expectedSeedDigest = readFileSync("records.sha256", "utf8").trim()
const input = { product, seedDir: "records", expectedSeedDigest, verifyAll: true }

test("full verification preserves the recorded plan, keys and pending requests", async () => {
  for (const model of [undefined, "unrecorded-preview"]) {
    const args = { ...input, author: authorSettings({ model }) }
    const rows = await previewSteps(args)
    assert.deepEqual(rows, await previewSteps({ ...args, verifyAll: false }))
    assert.equal(rows.length, 43)
    if (model) {
      assert(rows.some((row) => row.status === "author"))
      assert(rows.some((row) => row.status === "pending"))
    } else assert(rows.every((row) => row.status === "reuse"))
  }
})

test("full verification reads each record once, including all twenty-three unused entries", async (t) => {
  const { seedDir } = input
  const { entries } = JSON.parse(readFileSync(join(seedDir, "manifest.json"), "utf8"))
  const expected = Object.values(entries).map((entry) => join(seedDir, "blobs", entry.outputs[0].sha256))
  const read = t.mock.method(fs, "readFileSync")
  syncBuiltinESMExports()
  try {
    const rows = await previewSteps({ ...input, author: authorSettings({}) })
    assert.equal(expected.length - rows.length, 23)
    const files = read.mock.calls.map((call) => call.arguments[0])
    assert.equal(files.filter((path) => path === join(seedDir, "manifest.json")).length, 1)
    assert.deepEqual(files.filter((path) => path.startsWith(join(seedDir, "blobs"))).sort(), expected.sort())
  } finally {
    read.mock.restore()
    syncBuiltinESMExports()
  }
})

test("plan refuses an unused damaged record before writing packets", (t) => {
  mkdirSync(".vibe", { recursive: true })
  const dir = mkdtempSync(".vibe/plan-")
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const records = join(dir, "records")
  const packets = join(dir, "packets")
  cpSync("records", records, { recursive: true })
  cpSync("records.sha256", records + ".sha256")
  const { entries } = JSON.parse(readFileSync(join(records, "manifest.json"), "utf8"))
  const unused = Object.values(entries).find((entry) => entry.stepId === "integration")
  rmSync(join(records, "blobs", unused.outputs[0].sha256))
  const result = spawnSync(process.execPath, [
    "factory.mjs", "plan", "--model", "unrecorded-preview", "--records", records, "--packets", packets,
  ], { encoding: "utf8", timeout: 30000 })
  assert.equal(result.status, 1, result.stderr)
  assert.match(result.stderr, /Missing seed blob/)
  assert.equal(existsSync(packets), false)
})
