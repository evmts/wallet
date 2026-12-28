import { execFileSync } from "node:child_process"
import { existsSync, mkdtempSync, rmSync, readFileSync, writeFileSync, renameSync, lstatSync, mkdirSync } from "node:fs"
import { join } from "node:path"
import assert from "node:assert/strict"
import spec from "../products/default.json" with {type:"json"}

mkdirSync(".vibe/installed/src", {recursive:true})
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
  // A build can finish without installing anything. Trust only the last installed bytes.
  const last = join(".vibe/installed",file)
  if (current && !(existsSync(last) && current.equals(readFileSync(last)))) {
    const original = execFileSync("git",["show","HEAD:"+file])
    assert(current.equals(original), "Local changes in " + file + ". Commit or restore them, then regenerate.")
  }
  changes.push({file, next, last})
}
for (const {file,next,last} of changes) {
  const temp = join(base,"next")
  writeFileSync(temp,next,{flag:"wx"})
  const receipt = join(base,"receipt")
  writeFileSync(receipt,next,{flag:"wx"})
  // If interrupted between renames, fall back to checking HEAD.
  rmSync(last,{force:true})
  renameSync(temp,file)
  renameSync(receipt,last)
  console.log("Updated",file)
}
