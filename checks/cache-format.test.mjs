import * as Evidence from "@smthrs/agent/GenerationEvidence"
import { ArtifactStore } from "@smthrs/artifacts"
import { JournalEvent } from "@smthrs/journal"
import { Effect } from "effect"
import assert from "node:assert/strict"
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import {
  buildCacheMeta,
  entryDigestOf,
  exportSeedEntry,
  readSeedManifest,
  SEED_FORMAT,
  sha256,
  verifyCacheHit,
  verifySeedEntry,
} from "../factory/cache.mjs"
import { FACTORY_VERSION } from "../factory/cache-format.mjs"

function seedDir(t) {
  const dir = mkdtempSync(join(tmpdir(), "factory-seed-"))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

test("seed compatibility requires both the local version and seed format", (t) => {
  const dir = seedDir(t)
  function read(format, factoryVersion) {
    writeFileSync(join(dir, "manifest.json"), JSON.stringify({ format, factoryVersion, entries: {} }))
    return readSeedManifest(dir)
  }
  assert.equal(read(SEED_FORMAT, FACTORY_VERSION).manifest.format, SEED_FORMAT)
  assert.throws(() => read(SEED_FORMAT, FACTORY_VERSION + "-other"), assert.AssertionError)
  const other = SEED_FORMAT === "guillotine-factory-seed/v1"
    ? "smithers-product-factory-seed/v1"
    : "guillotine-factory-seed/v1"
  assert.throws(() => read(other, FACTORY_VERSION), /Unsupported seed manifest format/)
})

const path = "src/example.js"
const request = {
  stepKey: "example-key",
  step: { id: "example", actionName: "write", writes: [path] },
  providerIdentity: { provider: "local", model: "fixture" },
  prompt: "Write a module",
  system: "Return source",
  task: "Export a number",
  upstreamFiles: [],
}

function record({ executionId = "first", prompt = request.prompt, content = "export default 1", repair } = {}) {
  const receipt = Effect.runSync(
    Evidence.createReceipt({
      executionId,
      action: request.step.actionName,
      model: request.providerIdentity.model,
      prompt,
      system: request.system,
      task: request.task,
      inputs: [],
      outputs: [{ path, sha256: sha256(content) }],
    }),
  )
  let evidence = Effect.runSync(Evidence.createEvidence(receipt))
  if (repair) {
    evidence = Effect.runSync(
      Evidence.addRepair(evidence, {
        reason: "Change the number",
        patch: repair,
        repairedOutputs: [{ path, sha256: sha256(repair) }],
      }),
    )
  }
  const meta = buildCacheMeta({ ...request, prompt, evidence })
  const { stepKey, stepId, action, language, provider, model, tools } = meta
  const entry = {
    stepKey, stepId, action, language, provider, model, tools,
    recordedRunId: JournalEvent.companionRunId("generation", executionId),
    recordedEventSeq: 1,
    createdAtMs: 1,
    outputs: evidence.effectiveOutputs,
    meta,
    evidence,
  }
  return { entry, files: new Map([[path, Buffer.from(repair ?? content)]]) }
}

function cacheHit({ stepKey, meta, outputs, evidence }, get) {
  const entry = { keyDigest: stepKey, meta, result: { outputs, evidence } }
  const hit = verifyCacheHit({ ...request, entry })
  return Effect.runSync(Effect.provideService(hit, ArtifactStore.ArtifactStore, { get }))
}

test("seed and cache accept original author outputs", (t) => {
  const dir = seedDir(t)
  const { entry, files } = record()
  const exported = exportSeedEntry(dir, entry, files)
  const { blobs } = verifySeedEntry(exported, dir)
  const hit = cacheHit(entry, (digest) => Effect.succeed(blobs.get(digest)))
  assert.deepEqual(hit.files, files)
})

test("seed rejects a valid repair that changes the original bytes before reading blobs", (t) => {
  const { entry } = record({ repair: "export default 2" })
  const dir = seedDir(t)
  assert.throws(() => verifySeedEntry({ ...entry, entryDigest: entryDigestOf(entry) }, dir), /original generation/)
})

test("cache rejects a valid repair before requesting the changed artifact", (t) => {
  const { entry, files } = record({ repair: "export default 2" })
  const get = t.mock.fn(() => Effect.succeed(files.get(path)))
  assert.throws(() => cacheHit(entry, get), /original generation/)
  assert.equal(get.mock.callCount(), 0)
})

for (const [name, change, error] of [
  ["an unknown format", { format: SEED_FORMAT + "-other" }, /Unsupported seed manifest format/],
  ["another factory version", { factoryVersion: FACTORY_VERSION + "-old" }, /Seed factory version mismatch/],
  ["invalid entries", { entries: [] }, /Invalid seed entries/],
]) {
  test("export leaves a manifest with " + name + " untouched and writes no blobs", (t) => {
    const dir = seedDir(t)
    const manifest = join(dir, "manifest.json")
    const raw = JSON.stringify({ format: SEED_FORMAT, factoryVersion: FACTORY_VERSION, entries: {}, ...change })
    writeFileSync(manifest, raw)
    const { entry, files } = record()
    assert.throws(() => exportSeedEntry(dir, entry, files), error)
    assert.equal(readFileSync(manifest, "utf8"), raw)
    assert.deepEqual(readdirSync(dir), ["manifest.json"])
  })
}

test("a repeated step key requires both the same recipe and the same outputs", (t) => {
  const dir = seedDir(t)
  const original = record()
  exportSeedEntry(dir, original.entry, original.files)
  const manifest = join(dir, "manifest.json")
  const raw = readFileSync(manifest)
  for (const change of [{ prompt: "Write another module" }, { content: "export default 2" }]) {
    const { entry, files } = record({ executionId: "second", ...change })
    assert.throws(() => exportSeedEntry(dir, entry, files), /Conflicting seed/)
    assert.deepEqual(readFileSync(manifest), raw)
    assert.deepEqual(readdirSync(join(dir, "blobs")), [original.entry.outputs[0].sha256])
  }
  const { entry, files } = record({ executionId: "second" })
  const updated = exportSeedEntry(dir, entry, files)
  assert.equal(updated.evidence.executionId, "second")
  assert.deepEqual(readSeedManifest(dir).manifest.entries[entry.stepKey], updated)
})
