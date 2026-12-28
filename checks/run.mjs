import { execFileSync } from "node:child_process"
import { appendFileSync, mkdirSync } from "node:fs"
import { resolve } from "node:path"
import { estimate } from "./meter.mjs"

const start = performance.now()
let failedCommand = null
let exitCode = 0
function run(cmd, ...args) {
  try {
    execFileSync(cmd, args, {stdio:"inherit", timeout:900000})
  } catch (error) {
    failedCommand = [cmd, ...args].join(" ")
    exitCode = error.status ?? null
    throw error
  }
}
mkdirSync(".vibe", {recursive:true})
let passed = false
try {
  if (process.platform === "linux") {
    run("sh", "checks/linux.sh")
    process.env.PATH = resolve(".vibe/sdk/ziglang") + ":" + process.env.PATH
  }
  run("bun","install","--frozen-lockfile","--ignore-scripts")
  run("bun","run","compile")
  run("bun","run","test:factory")
  run("bun","run","ci")
  passed = true
} finally {
  const receipt = { at: new Date().toISOString(), sha: process.env.FIELD_REVISION ?? null,
    passed, failedCommand, exitCode, ...estimate(process.platform, Math.ceil(performance.now()-start)) }
  appendFileSync(".vibe/usage.jsonl", JSON.stringify(receipt)+"\n")
  console.log("CI estimate",JSON.stringify(receipt))
}
