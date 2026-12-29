// Real Smithers Flow execution engine for the Product Factory.
// Drives Factory.vibe directly through @smthrs/flow Interpreter + @smthrs/engine FlowEngine.
// No second workflow engine, no prewritten implementations, no external side effects in replay mode.
import { ArtifactStore } from "@smthrs/artifacts"
import { FlowEngine } from "@smthrs/engine"
import { Action, Flow, Graph, Interpreter } from "@smthrs/flow"
import { JournalEvent } from "@smthrs/journal"
import { CacheStore } from "@smthrs/step-cache"
import { Effect, Layer, ManagedRuntime } from "effect"
import * as Digest from "effect/crypto/Digest"
import * as SecureRandom from "effect/crypto/SecureRandom"
import assert from "node:assert/strict"
import { randomUUID } from "node:crypto"
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { buildFactory, FACTORY_VERSION } from "../dist/Factory.js"
import * as Evidence from "@smthrs/agent/GenerationEvidence"
import {
  buildCacheMeta,
  computeStepKey,
  exportSeedEntry,
  hydrateSeed,
  lookupCache,
  openStoreLayer,
  readSeedManifest,
  sha256,
  verifyCacheHit,
  verifySeedEntry,
} from "./cache.mjs"
import { buildStepPrompt, makeSteps, identityOf, produce } from "./prompts.mjs"
import { assertDisjoint } from "@smthrs/agent/AgentFiles"

export function planFor(product, author = false, testsOnly = false) {
  const all = makeSteps(product)

  const steps =
    testsOnly === "interfaces"
      ? all.filter((s) => ["contracts-doc", "contracts-test", "contracts", "rules"].includes(s.id))
      : testsOnly
        ? all.filter(
            (s) =>
              s.id === "contracts" || s.id === "rules" || s.id.endsWith("-doc") || s.id.endsWith("-test"),
          )
        : all
  const plan = buildFactory(steps, author)
  assertDisjoint(steps.map((s) => ({ ...s, action: plan.actions[s.id] })))
  const graph = Graph.build(plan.flow, { callbackIdentity: "stable" })
  assert.deepEqual(graph.diagnostics, [], "Invalid Smithers graph")
  return plan
}

export function freshFlowMemoryLayer() {
  return Layer.mergeAll(
    FlowEngine.layerMemory,
    Action.layerImplementations,
    Flow.layerExecutionIds(Flow.derived),
    Digest.layerWebCrypto,
    SecureRandom.layerWebCrypto,
  )
}

function writeCleanFile(workDir, relPath, bytes) {
  assert.ok(!relPath.startsWith("/") && !relPath.includes(".."), "Unsafe output path: " + relPath)
  const fullPath = join(workDir, relPath)
  mkdirSync(dirname(fullPath), { recursive: true, mode: 0o700 })
  writeFileSync(fullPath, bytes, { flag: "wx", mode: 0o600 })
}

async function resolveKey(product, step, author, upstreamFiles, request) {
  const identity = identityOf(step, author)
  const keyFor = (providerIdentity) =>
    Effect.runPromise(
      computeStepKey({ step, product, upstreamFiles, providerIdentity, ...request }).pipe(
        Effect.provide(Digest.layerWebCrypto),
      ),
    )
  return { identity, stepKey: await keyFor(identity) }
}

// Render requests only once every input is available. A future step never gets a speculative hit.
export async function previewSteps({ product, seedDir, expectedSeedDigest, author, verifyAll = false }) {
  const { steps } = planFor(product)
  const loaded = readSeedManifest(seedDir)
  if (expectedSeedDigest !== null) assert.ok(loaded, "Missing seed manifest at " + join(seedDir, "manifest.json"))
  assert.equal(loaded?.digest ?? null, expectedSeedDigest, "Seed manifest digest mismatch")
  const rows = await previewWithInputs(product, author, steps, (key) => {
    const entry = loaded?.manifest.entries[key]
    if (entry) return { entry, blobs: verifySeedEntry(entry, seedDir).blobs }
  })
  // Hits were verified as their inputs became available. Check every other
  // record before returning a CLI plan, without retaining unused blob bytes.
  if (verifyAll && loaded) {
    const reused = new Set(rows.filter((row) => row.status === "reuse").map((row) => row.stepKey))
    for (const [key, entry] of Object.entries(loaded.manifest.entries)) {
      assert.equal(key, entry.stepKey, "Manifest key does not match entry.stepKey")
      if (!reused.has(key)) verifySeedEntry(entry, seedDir)
    }
  }
  return rows
}

async function previewWithInputs(product, author, steps, lookup) {
  const inputs = new Map(),
    rows = []
  for (const step of steps) {
    const waiting = step.reads.filter((f) => !inputs.has(f))
    const row = { id: step.id, path: step.path, reads: step.reads }
    if (waiting.length) {
      rows.push({ ...row, status: "pending", waiting })
      continue
    }
    const upstreamFiles = step.reads.map((f) => inputs.get(f))
    const request = buildStepPrompt(product, step, upstreamFiles)
    const { stepKey } = await resolveKey(product, step, author, upstreamFiles, request)
    const hit = lookup(stepKey)
    const entry = hit?.entry
    let content
    if (entry) {
      const { blobs } = hit
      assert.equal(entry.stepKey, stepKey)
      assert.equal(entry.action, step.actionName)
      assert.equal(entry.outputs[0].path, step.path)
      content = blobs.get(entry.outputs[0].sha256).toString("utf8")
    } else if (step.fixed !== undefined) content = step.fixed
    else if (author.answers && existsSync(join(author.answers, stepKey + ".txt")))
      content = (await produce({ step, stepKey, ...request }, author)).content
    const status = entry
      ? "reuse"
      : step.fixed !== undefined
        ? "render"
        : content !== undefined
          ? "answered"
          : "author"
    rows.push({
      ...row,
      status,
      stepKey,
      ...(status === "author"
        ? { request: { ...request, id: step.id, path: step.path, stepKey, upstreamFiles } }
        : {}),
    })
    if (content !== undefined) inputs.set(step.path, { path: step.path, content, sha256: sha256(content) })
  }
  return rows
}

export async function runFactory({
  product,
  mode = "replay",
  outDir,
  seedDir,
  expectedSeedDigest,
  writeSeedDir,
  author,
  onStep,
  persistArtifacts = false,
  testsOnly = false,
}) {
  const runRoot = resolve(outDir)
  mkdirSync(runRoot, { recursive: true, mode: 0o700 })
  const workDir = join(runRoot, "workspace")
  mkdirSync(workDir, { mode: 0o700 })
  const plan = planFor(product, Boolean(author?.executable), testsOnly)
  const provider = { identity: author.identity, generate: (request) => produce(request, author) }
  const executionId = `product-${product.language}-${randomUUID()}`
  // The immutable record set already persists verified replay bytes. Only the
  // second copy is ephemeral. New recordings always use the durable store.
  const memoryArtifacts = mode === "replay" && !persistArtifacts
  const storeRuntime = ManagedRuntime.make(openStoreLayer(join(runRoot, "store"), memoryArtifacts))
  // Record mode also reads immutable seed bytes from memory. Only those
  // operations get the override, so new agent outputs still go to disk.
  const seedMemory =
    mode === "record" && writeSeedDir && !persistArtifacts ? ArtifactStore.makeMemory() : null
  const readSeed = (op) =>
    storeRuntime.runPromise(
      seedMemory ? Effect.provideService(op, ArtifactStore.ArtifactStore, seedMemory) : op,
    )
  const startMs = performance.now()
  const stepReports = new Map()
  const misses = []

  try {
    // Hydrate portable seed records into @smthrs/step-cache CacheStore + @smthrs/artifacts ArtifactStore.
    // Offline replay knows exactly which verified records are reachable. Skip unrelated SQL writes.
    const select =
      mode === "replay"
        ? async (lookup) => {
            const rows = await previewWithInputs(product, author, plan.steps, lookup)
            return new Set(rows.filter((row) => row.status === "reuse").map((row) => row.stepKey))
          }
        : null
    const hydrated = await readSeed(hydrateSeed(seedDir, expectedSeedDigest, select))
    const restoreMs = performance.now() - startMs

    // Bind every declared Smithers Action in Factory.vibe to its sealed cache-aware implementation.
    const actionLayers = plan.steps.map((step) => {
      const action = plan.actions[step.id]
      return action.toLayer(
        () =>
          Effect.tryPromise({
            try: async () => {
              const stepStart = performance.now()
              // 1. Read ONLY declared upstream artifacts from clean workDir.
              const upstreamFiles = step.reads.map((relPath) => {
                const full = join(workDir, relPath)
                assert.ok(
                  existsSync(full),
                  `Missing declared upstream artifact ${relPath} for ${step.actionName}`,
                )
                const content = readFileSync(full, "utf8")
                return { path: relPath, content, sha256: sha256(content) }
              })

              // 2. Construct exact per-step prompt/system/task/specSlice.
              const { specSlice, system, prompt, task } = buildStepPrompt(product, step, upstreamFiles)

              // 3. Compute exact @smthrs/plan StepKey.content key.
              const { identity, stepKey } = await resolveKey(product, step, author, upstreamFiles, {
                prompt,
                system,
                task,
                specSlice,
              })

              // 4. Query @smthrs/step-cache CacheStore (preferring exact provenance when hydrated from seed).
              const expectedProvenance = hydrated.provenanceByKey.get(stepKey)
              const cached = await storeRuntime.runPromise(lookupCache(stepKey, expectedProvenance))
              const inputDigests = upstreamFiles
                .map(({ path, sha256: digest }) => ({ path, sha256: digest }))
                .sort((a, b) => (a.path < b.path ? -1 : 1))

              if (cached) {
                // HIT path: verify fail-closed against live identity + GenerationEvidence + ArtifactStore bytes.
                const { priorEvidence, files } = await readSeed(
                  verifyCacheHit({
                    stepKey,
                    entry: cached,
                    step,
                    prompt,
                    system,
                    task,
                    upstreamFiles,
                    providerIdentity: identity,
                  }),
                )

                const outputBytes = files.get(step.path)
                const outputHash = sha256(outputBytes)
                writeCleanFile(workDir, step.path, outputBytes)

                // Mint reused GenerationEvidence receipt preserving original origin & emit to SqlJournal.
                const reusedReceipt = Effect.runSync(
                  Evidence.reuseReceipt(priorEvidence.generation, {
                    executionId,
                    action: step.actionName,
                    model: identity.model,
                    prompt,
                    task,
                    system,
                    inputs: inputDigests,
                    outputs: [{ path: step.path, sha256: outputHash }],
                  }),
                )
                const reusedEvidence = Effect.runSync(Evidence.createEvidence(reusedReceipt))
                await storeRuntime.runPromise(Evidence.emit(reusedEvidence, 0))

                const elapsedMs = performance.now() - stepStart
                const report = {
                  stepId: step.id,
                  action: step.actionName,
                  stepKey,
                  path: step.path,
                  sha256: outputHash,
                  cache: "hit",
                  elapsedMs,
                  model: identity.model,
                  tokens: 0,
                  usd: 0,
                  originExecutionId: reusedReceipt.origin.executionId,
                  priorReceiptDigest: reusedReceipt.origin.priorReceiptDigest,
                  evidenceDigest: reusedEvidence.evidenceDigest,
                }
                stepReports.set(step.id, report)
                if (onStep) onStep(report)
                return outputHash
              }

              // MISS path: fail closed in offline/replay mode; generate via configured provider in explicit record mode.
              misses.push({ stepId: step.id, action: step.actionName, stepKey, path: step.path })
              if (mode === "replay" && step.fixed === undefined) {
                throw Error("No verified record for " + step.id + " · run plan or author")
              }

              assert.deepEqual(identity, identityOf(step, author), "Unexpected author")
              const generated = await provider.generate({
                step,
                stepKey,
                language: product.language,
                system,
                prompt,
                task,
                specSlice,
                upstreamFiles,
              })
              const outputBytes = Buffer.from(generated.content, "utf8")
              const outputHash = sha256(outputBytes)

              // Store bytes in @smthrs/artifacts ArtifactStore, emit GenerationEvidence to SqlJournal, persist in CacheStore.
              const recordedRunId = JournalEvent.companionRunId("generation", executionId)
              const createdAtMs = Math.trunc(Date.now())
              const receipt = Effect.runSync(
                Evidence.createReceipt({
                  executionId,
                  action: step.actionName,
                  model: identity.model,
                  prompt,
                  task,
                  system,
                  inputs: inputDigests,
                  outputs: [{ path: step.path, sha256: outputHash }],
                }),
              )
              const freshEvidence = Effect.runSync(Evidence.createEvidence(receipt))
              const meta = buildCacheMeta({
                stepKey,
                step,
                language: product.language,
                providerIdentity: identity,
                prompt,
                system,
                task,
                upstreamFiles,
                evidence: freshEvidence,
              })

              const recordedEventSeq = await storeRuntime.runPromise(
                Effect.gen(function* () {
                  const artifacts = yield* ArtifactStore.ArtifactStore
                  const cache = yield* CacheStore.CacheStore
                  const storedDigest = yield* artifacts.put(outputBytes)
                  assert.equal(storedDigest, outputHash)
                  const persisted = yield* Evidence.emit(freshEvidence, 0)
                  const putResult = yield* cache.put({
                    keyDigest: stepKey,
                    result: {
                      outputs: [{ path: step.path, sha256: outputHash }],
                      evidence: freshEvidence,
                    },
                    meta,
                    createdAtMs,
                    recordedRunId,
                    recordedEventSeq: persisted.seq,
                  })
                  if (putResult._tag === "Conflict") {
                    return yield* Effect.fail(Error("CacheStore conflict recording " + step.actionName))
                  }
                  return persisted.seq
                }),
              )

              writeCleanFile(workDir, step.path, outputBytes)

              // Export immutable portable verified seed record if recording to a seed directory.
              const targetSeedDir = writeSeedDir
              if (targetSeedDir) {
                const fileBytes = new Map([[step.path, outputBytes]])
                exportSeedEntry(
                  targetSeedDir,
                  {
                    stepKey,
                    stepId: step.id,
                    action: step.actionName,
                    language: step.languageDependent ? product.language : "language-independent",
                    provider: identity.provider,
                    model: identity.model,
                    tools: [...(identity.tools ?? [])].sort(),
                    recordedRunId,
                    recordedEventSeq,
                    createdAtMs,
                    outputs: [{ path: step.path, sha256: outputHash }],
                    meta,
                    evidence: freshEvidence,
                  },
                  fileBytes,
                )
              }

              const elapsedMs = performance.now() - stepStart
              const report = {
                stepId: step.id,
                action: step.actionName,
                stepKey,
                path: step.path,
                sha256: outputHash,
                cache: "miss",
                elapsedMs,
                model: identity.model,
                tokens: generated.tokens ?? null,
                usd: generated.costUSD ?? null,
                originExecutionId: executionId,
                priorReceiptDigest: null,
                evidenceDigest: freshEvidence.evidenceDigest,
              }
              stepReports.set(step.id, report)
              if (onStep) onStep(report)
              return outputHash
            },
            catch: (err) => (err instanceof Error ? err.message : String(err)),
          }),
        { implementationVersion: FACTORY_VERSION },
      )
    })

    const boundary = Layer.succeed(FlowEngine.SnapshotBoundary, {
      snapshot: () => Effect.sync(() => readdirSync(workDir, { recursive: true })),
      restore: () => Effect.die("Discard this attempt and rebuild in a fresh workspace"),
      diff: (before) =>
        Effect.sync(() => readdirSync(workDir, { recursive: true }).filter((f) => !before.includes(f))),
    })

    const runtimeLayer = Layer.mergeAll(
      Interpreter.layer(plan.flow, { callbackIdentity: "stable" }),
      boundary,
      ...actionLayers,
    ).pipe(Layer.provideMerge(freshFlowMemoryLayer()))

    await Effect.runPromise(plan.flow.execute({}, { executionId }).pipe(Effect.provide(runtimeLayer)))

    // Read back and verify ALL journaled GenerationEvidence records from SqlJournal fail-closed.
    const journaled = await storeRuntime.runPromise(Evidence.readFromJournal(executionId))
    assert.equal(journaled.length, plan.steps.length, "Journaled evidence count must match plan steps")

    const elapsedMs = performance.now() - startMs
    const orderedSteps = plan.steps.map((s) => stepReports.get(s.id))
    const measurementRows = plan.steps.map((s) => {
      const r = stepReports.get(s.id)
      return {
        id: s.actionName,
        after: s.dependsOn.map((dep) => plan.steps.find((x) => x.id === dep).actionName),
        elapsedMs: r.elapsedMs,
        model: r.model,
        tokens: r.cache === "hit" ? 0 : r.tokens,
        usd: r.usd,
        cache: r.cache,
        outcome: "unverified",
        repair: false,
      }
    })
    const summary = Effect.runSync(Evidence.summarize(measurementRows, elapsedMs))

    const hitCount = orderedSteps.filter((r) => r.cache === "hit").length
    const missCount = orderedSteps.filter((r) => r.cache === "miss").length

    const report = {
      schema: "smithers-product-factory/run-report/v1",
      factoryVersion: FACTORY_VERSION,
      executionId,
      mode,
      language: product.language,
      architecture: product.architecture,
      scope: product.scope,
      product: product.id,
      provider: provider.identity,
      workDir,
      seedDir: seedDir ? resolve(seedDir) : null,
      writeSeedDir: writeSeedDir ? resolve(writeSeedDir) : null,
      restoreMs,
      artifactStore: memoryArtifacts ? "memory" : "filesystem",
      seedStore: memoryArtifacts || seedMemory ? "memory" : "filesystem",
      testsOnly,
      hydratedSeedEntries: hydrated.loaded,
      hydratedManifestSha256: hydrated.manifestSha256,
      hits: hitCount,
      misses: missCount,
      elapsedMs,
      criticalPath: summary.criticalPath,
      criticalMs: summary.criticalMs,
      tokens: summary.tokens,
      usd: summary.usd,
      files: Object.fromEntries(orderedSteps.map((r) => [r.path, r.sha256])),
      steps: orderedSteps,
      journaledEvidenceCount: journaled.length,
    }
    writeFileSync(join(runRoot, "run-report.json"), JSON.stringify(report, null, 2) + "\n", { mode: 0o600 })
    writeFileSync(join(runRoot, "product.snapshot.json"), JSON.stringify(product, null, 2) + "\n", {
      mode: 0o600,
    })
    return report
  } catch (err) {
    // Persist diagnostic miss/failure trace for auditability even on fail-closed exit.
    const failureReport = {
      schema: "smithers-product-factory/run-report/v1",
      factoryVersion: FACTORY_VERSION,
      executionId,
      mode,
      language: product.language,
      provider: provider.identity,
      failed: true,
      error: err?.message ?? String(err),
      elapsedMs: performance.now() - startMs,
      hits: [...stepReports.values()].filter((r) => r.cache === "hit").length,
      misses: misses.length,
      missedSteps: misses,
      completedSteps: [...stepReports.values()],
    }
    writeFileSync(join(runRoot, "run-report.json"), JSON.stringify(failureReport, null, 2) + "\n", {
      mode: 0o600,
    })
    const wrapped = new Error(failureReport.error, { cause: err })
    wrapped.factoryReport = failureReport
    throw wrapped
  } finally {
    await storeRuntime.dispose()
  }
}
