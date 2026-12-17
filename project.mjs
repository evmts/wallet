import { execFile, spawn } from "node:child_process"
import { promisify } from "node:util"
import { readFileSync, copyFileSync, writeFileSync } from "node:fs"
import { join, resolve } from "node:path"
import assert from "node:assert/strict"

const native = process.platform === "darwin"
export function gates(cwd, product) {
  const zig = async (...args) => {
    const opts = {
      cwd, timeout: 540000, maxBuffer: 2097152,
      env: { PATH: process.env.PATH, HOME: cwd, ZIG_GLOBAL_CACHE_DIR: resolve(".vibe/zig-cache") },
    }
    const {stdout, stderr} = await promisify(execFile)("zig", args, opts)
    return stdout + stderr
  }
  const arch = process.arch === "arm64" ? "aarch64" : "x86_64"
  const libs = ["libcurl.so.4","libsqlite3.so.0"].map(lib => "/lib/" + arch + "-linux-gnu/" + lib)
  const modules = Object.keys(product.files).filter(id => native || !["view","integration"].includes(id))
  const gates = {
    async compile() {
      assert.equal((await zig("version")).trim(), "0.17.1")
      for (const name of ["build.zig", "build.zig.zon", "Info.plist"])
        copyFileSync(name, join(cwd, name))
      const root = ["test {", ...modules.map(id => '    _ = @import("' + id + '_test.zig");'), "}", ""].join("\n")
      writeFileSync(join(cwd, "src/factory_tests.zig"), root, {flag:"wx"})
      if (native) {
        await zig("build", "install", "-Dfactory-tests=true")
      } else {
        await zig("test", "src/factory_tests.zig", "-lc", ...libs, "-fno-emit-bin")
      }
      return true
    },
    async unit() {
      const report = native
        ? await zig("build", "test", "-Dfactory-tests=true", "--summary", "all")
        : await zig("test", "src/factory_tests.zig", "-lc", ...libs)
      const count = Number(report.match(/(?:All |\d+\/)(\d+) tests passed/)?.[1] ?? 0)
      assert(count >= modules.length, report)
      return count
    },
    async format() {
      await zig("fmt", "--check", "src", "build.zig", "build.zig.zon")
      return true
    },
  }
  if (native) gates.metal = async () => {
    const { stdout, stderr } = await promisify(execFile)(join(cwd, "zig-out/bin/field"), ["preview"], {
      cwd, timeout: 30000, env: { PATH: process.env.PATH, HOME: cwd },
    })
    assert.equal(readFileSync(join(cwd, "field.png")).subarray(1,4).toString(), "PNG", stdout + stderr)
    return true
  }
  return gates
}
export async function start(cwd) {
  assert(native, "Field requires macOS")
  const app = spawn(join(cwd, "zig-out/bin/field"), [], { cwd, stdio: "inherit" })
  await new Promise((ok,fail) => app.on("error", fail).on("exit", code => code === 0 ? ok() : fail(Error("Field exited " + code))))
}
