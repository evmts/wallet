import { Effect, Layer } from "effect"
import { FlowEngine } from "@smthrs/engine"
import { Interpreter } from "@smthrs/flow"
import { randomUUID } from "node:crypto"
import { readFileSync, writeFileSync, readdirSync } from "node:fs"
import { join } from "node:path"
import assert from "node:assert/strict"
import { verification, FACTORY_VERSION } from "../dist/Factory.js"
import { freshFlowMemoryLayer } from "./engine.mjs"
import { sha256 } from "./cache.mjs"
import { gates } from "../project.mjs"

export async function verify(product, report, launch = false) {
  assert(!report.testsOnly, "Incomplete build")
  const start = performance.now(),
    { workDir: cwd, files } = report
  const checks = {},
    timings = {}
  const audit = () => {
    for (const [path, hash] of Object.entries(files))
      assert.equal(sha256(readFileSync(join(cwd, path))), hash, "Changed input " + path)
  }
  audit()
  const jobs = gates(cwd, product, launch)
  assert(Object.keys(jobs)[0] === "compile" && Object.keys(jobs).length > 1)
  const plan = verification(Object.keys(jobs).slice(1), Object.keys(files))
  const layers = Object.entries(plan.actions).map(([id, action]) =>
    action.toLayer(
      () =>
        Effect.tryPromise({
          try: async () => {
            const t = performance.now()
            checks[id] = await jobs[id]()
            assert(checks[id] === true || checks[id] > 0, "Missing gate result")
            timings[id] = performance.now() - t
            return id
          },
          catch: (e) => id + " " + String(e.message || e),
        }),
      { implementationVersion: FACTORY_VERSION },
    ),
  )
  const boundary = Layer.succeed(FlowEngine.SnapshotBoundary, {
    snapshot: () => Effect.sync(() => readdirSync(cwd, { recursive: true })),
    restore: () => Effect.die("CI must be rerun in a clean workspace"),
    diff: (before) =>
      Effect.sync(() => readdirSync(cwd, { recursive: true }).filter((f) => !before.includes(f))),
  })
  const runtime = Layer.mergeAll(
    Interpreter.layer(plan.flow, { callbackIdentity: "stable" }),
    boundary,
    ...layers,
  ).pipe(Layer.provideMerge(freshFlowMemoryLayer()))
  const executionId = randomUUID()
  const result = {
    executionId,
    build: report.executionId,
    checks,
    timings,
    passed: false,
  }
  try {
    await Effect.runPromise(plan.flow.execute({}, { executionId }).pipe(Effect.provide(runtime)))
    assert.deepEqual(Object.keys(checks).sort(), Object.keys(jobs).sort())
    audit()
    result.totalMs = performance.now()
    result.passed = true
    return result
  } finally {
    result.elapsedMs = performance.now() - start
    writeFileSync(join(cwd, "..", "ci-report.json"), JSON.stringify(result, null, 2) + "\n")
  }
}
