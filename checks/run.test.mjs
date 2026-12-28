import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"
import { fileURLToPath } from "node:url"

function replay(t, failure) {
  const cwd = mkdtempSync(join(tmpdir(), "field-ci-"))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  // Exercise the real receipt writer without downloading Zig or installing packages.
  for (const tool of ["bun", "sh"]) {
    writeFileSync(join(cwd, tool), '#!/bin/sh\necho "$*" >> calls\nif [ "$*" = "$FAIL" ]; then exit 17; fi\n', { mode: 0o755 })
  }
  const result = spawnSync(process.execPath, [fileURLToPath(new URL("run.mjs", import.meta.url))], {
    cwd, env: { PATH: cwd, FIELD_REVISION: "test-revision", FAIL: failure },
  })
  const receipt = JSON.parse(readFileSync(join(cwd, ".vibe/usage.jsonl"), "utf8"))
  assert.equal(receipt.sha, "test-revision")
  assert.equal(receipt.passed, result.status === 0)
  assert.equal(receipt.billedMicroUsd, 0)
  return { receipt, calls: readFileSync(join(cwd, "calls"), "utf8").trim().split("\n") }
}

test("a failed factory check records its command and status before stopping", (t) => {
  const { receipt, calls } = replay(t, "run test:factory")
  assert.equal(receipt.passed, false)
  assert.equal(receipt.failedCommand, "bun run test:factory")
  assert.equal(receipt.exitCode, 17)
  assert.equal(calls.at(-1), "run test:factory")
})

test("successful CI records no failure", (t) => {
  const { receipt, calls } = replay(t, "")
  assert.equal(receipt.passed, true)
  assert.equal(receipt.failedCommand, null)
  assert.equal(receipt.exitCode, 0)
  assert.equal(calls.at(-1), "run ci")
})
