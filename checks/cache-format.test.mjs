import assert from "node:assert/strict"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { readSeedManifest, SEED_FORMAT } from "../factory/cache.mjs"
import { FACTORY_VERSION } from "../factory/cache-format.mjs"

test("seed compatibility requires both the local version and seed format", (t) => {
  const dir = mkdtempSync(join(tmpdir(), "factory-seed-"))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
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
