import { createHash } from "node:crypto"
import { existsSync, readFileSync, readdirSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

const root = fileURLToPath(new URL("../", import.meta.url))
function digest(base, paths) {
  const hash = createHash("sha256")
  for (const path of paths) {
    const bytes = readFileSync(join(base, path))
    hash.update(JSON.stringify([path, bytes.length])).update(bytes)
  }
  return hash.digest("hex")
}

export function fingerprint(base = root) {
  return {
    flow: digest(base, [
      "Factory.vibe",
      "library/AgentFiles.vibe",
      "library/GenerationEvidence.vibe",
      "agent.json",
      "tsconfig.json",
    ]),
    source: digest(base, [
      "compile.mjs",
      "project.mjs",
      "bun.lock",
      "package.json",
      "dist/Factory.js",
      "dist/agent/AgentFiles.js",
      "dist/agent/GenerationEvidence.js",
      ...readdirSync(join(base, "factory"))
        .filter((name) => name.endsWith(".mjs"))
        .sort()
        .map((name) => "factory/" + name),
    ]),
    bundle: digest(base, ["dist/runtime.mjs"]),
  }
}

export function currentBundle(base = root) {
  const file = join(base, "dist/runtime.json")
  if (!existsSync(file)) return false
  const expected = JSON.parse(readFileSync(file, "utf8"))
  const actual = fingerprint(base)
  if (expected.flow !== actual.flow) throw Error("VibeLang inputs changed. Run bun run compile.")
  return expected.source === actual.source && expected.bundle === actual.bundle
}

export function loadRuntime() {
  return currentBundle() ? import("../dist/runtime.mjs") : import("./runtime.mjs")
}
