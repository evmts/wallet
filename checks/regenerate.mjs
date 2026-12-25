import { execFileSync } from "node:child_process"
import { existsSync, mkdtempSync, readdirSync, readFileSync, writeFileSync, renameSync, lstatSync, mkdirSync } from "node:fs"
import { join } from "node:path"
import assert from "node:assert/strict"
import spec from "../products/default.json" with {type:"json"}

mkdirSync(".vibe", {recursive:true})
const base = mkdtempSync(".vibe/generate-")
const paths = [...Object.values(spec.files), "src/product.zig"]
assert(lstatSync("src").isDirectory())
for (const path of paths) assert(/^src\/[a-z_]+\.zig$/.test(path))
execFileSync(process.execPath, ["factory.mjs","build","--out",base+"/run"], {stdio:"inherit"})
// Every run keeps its output in .vibe. A file matching one of them is ours, not a local edit.
const generated = (file, current) => readdirSync(".vibe").some((dir) => {
  const output = join(".vibe",dir,"run/workspace",file)
  return dir.startsWith("generate-") && existsSync(output) && current.equals(readFileSync(output))
})
const changes = []
for (const file of paths) {
  const next = readFileSync(join(base,"run/workspace",file))
  let current
  try {
    assert(lstatSync(file).isFile())
    current = readFileSync(file)
  } catch (err) { if (err.code !== "ENOENT") throw err }
  if (current?.equals(next)) continue
  if (current && !generated(file,current)) {
    const original = execFileSync("git",["show","HEAD:"+file])
    assert(current.equals(original), "Local changes in " + file + ". Commit or restore them, then regenerate.")
  }
  changes.push({file, next})
}
for (const {file,next} of changes) {
  const temp = join(base,"next")
  writeFileSync(temp,next,{flag:"wx"})
  renameSync(temp,file)
  console.log("Updated",file)
}
