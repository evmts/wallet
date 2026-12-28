import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { loadRuntime } from "../factory/bundle.mjs"

const { authorSettings, previewSteps, verifySeedDir } = await loadRuntime()
const productFile = "products/default.json"
const product = JSON.parse(readFileSync(productFile, "utf8"))
const seedDir = "records"
const expectedSeedDigest = readFileSync("records.sha256", "utf8").trim()
const args = { product, seedDir, expectedSeedDigest, author: authorSettings({}) }

// Keep the former CLI sequence as a paired control in the same process.
function separate() {
  verifySeedDir(seedDir, expectedSeedDigest)
  return previewSteps(args)
}
const combined = () => previewSteps({ ...args, verifyAll: true })
const expected = await separate()
assert.equal(expected.length, 40)
assert(expected.every((row) => row.status === "reuse"), "Expected the recorded product")
assert.deepEqual(await combined(), expected)

const samples = { separate: [], combined: [] }
const warmups = 2
for (let round = -warmups; round < 9; round++) {
  for (const plan of round % 2 ? [separate, combined] : [combined, separate]) {
    const cpu = process.cpuUsage()
    const start = performance.now()
    const rows = await plan()
    const ms = performance.now() - start
    const { user, system } = process.cpuUsage(cpu)
    assert.deepEqual(rows, expected)
    if (round >= 0) samples[plan.name].push({ wallMs: ms, cpuMs: (user + system) / 1000 })
  }
}

function stats(samplesMs) {
  const sorted = samplesMs.toSorted((a, b) => a - b)
  return { medianMs: sorted[Math.floor(sorted.length / 2)], minMs: sorted[0], maxMs: sorted.at(-1) }
}
function summarize(samples) {
  return { wall: stats(samples.map((s) => s.wallMs)), cpu: stats(samples.map((s) => s.cpuMs)), samples }
}
console.log(JSON.stringify({
  workload: "verified-plan", productFile, actions: expected.length, manifestSha256: expectedSeedDigest,
  node: process.version, platform: process.platform, arch: process.arch, warmups,
  separate: summarize(samples.separate), combined: summarize(samples.combined),
}))
