import { execFileSync } from "node:child_process"
import { mkdtempSync, readFileSync, writeFileSync, renameSync, lstatSync, mkdirSync } from "node:fs"
import { join } from "node:path"
import assert from "node:assert/strict"
import spec from "../products/default.json" with {type:"json"}

mkdirSync(".vibe", {recursive:true})
const base = mkdtempSync(".vibe/generate-")
const paths = [...Object.values(spec.files), "src/product.zig"]
assert(lstatSync("src").isDirectory())
for (const path of paths) assert(/^src\/[a-z_]+\.zig$/.test(path))
execFileSync(process.execPath, ["factory.mjs","build","--out",base+"/run"], {stdio:"inherit"})
const changes = []
for (const file of paths) {
  const next = readFileSync(join(base,"run/workspace",file))
  let current
  try {
    assert(lstatSync(file).isFile())
    current = readFileSync(file)
  } catch (err) { if (err.code !== "ENOENT") throw err }
  if (current?.equals(next)) continue
  if (current) {
    const original = execFileSync("git",["show","HEAD:"+file])
    assert(current.equals(original), "Local changes in " + file)
  }
  changes.push({file, next})
}
for (const {file,next} of changes) {
  const temp = join(base,"next")
  writeFileSync(temp,next,{flag:"wx"})
  renameSync(temp,file)
  console.log("Updated",file)
}
