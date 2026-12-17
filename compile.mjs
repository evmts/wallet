import { fingerprint } from "./factory/bundle.mjs"
import { execFileSync } from "node:child_process"
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { fileURLToPath } from "node:url"

// Resolve compiler plugins and the Smithers host from the same package.

process.chdir(fileURLToPath(new URL(".", import.meta.url)))
mkdirSync(".vibe/source", { recursive: true })
mkdirSync(".vibe/library", { recursive: true })
// Source provenance in NOTICE.md.
for (const module of ["AgentFiles", "GenerationEvidence"]) {
  const file = module + ".vibe"
  const source = readFileSync("library/" + file, "utf8")
  writeFileSync(
    ".vibe/library/" + file,
    source.replace('from "./AgentAction.ts"', 'from "@smthrs/agent/AgentAction"'),
  )
}
execFileSync("node_modules/.bin/vibelang", ["-p", "agent.json"], { stdio: "inherit" })
copyFileSync("Factory.vibe", ".vibe/source/Factory.vibe")
execFileSync("node_modules/.bin/vibelang", ["-p", "tsconfig.json"], { stdio: "inherit" })

// Bundle only the host. Smithers uses SQLite here, so leave its optional
// PostgreSQL driver unresolved. All generated clients still compile from source.
execFileSync(
  "bun",
  [
    "build",
    "--target=node",
    "--external",
    "@effect/sql-pg",
    "factory/runtime.mjs",
    "--outfile",
    "dist/runtime.mjs",
  ],
  { stdio: "inherit" },
)
writeFileSync("dist/runtime.json", JSON.stringify(fingerprint()) + "\n")
