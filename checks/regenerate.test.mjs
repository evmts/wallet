import test from "node:test"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { appendFileSync, cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, symlinkSync, writeFileSync } from "node:fs"
import { delimiter, join, resolve } from "node:path"

const product = "src/product.zig"
const settings = "products/default.json"
const skip = new Set([".git", ".vibe", ".zig-cache", "node_modules", "zig-out", "zig-pkg"])

// Copy the checkout and answer "git show HEAD:<file>" from its starting state, so no repository or commit is needed.
function checkout() {
  mkdirSync(".vibe", {recursive:true})
  const base = resolve(mkdtempSync(".vibe/regenerate-"))
  const cwd = join(base,"work")
  mkdirSync(cwd)
  for (const name of readdirSync(".").filter((name) => !skip.has(name)))
    cpSync(name, join(cwd,name), {recursive:true})
  symlinkSync(resolve("node_modules"), join(cwd,"node_modules"))
  cpSync("src", join(base,"head/src"), {recursive:true})
  mkdirSync(join(base,"bin"))
  writeFileSync(join(base,"bin/git"), '#!/bin/sh\nexec cat "$FIELD_HEAD/${2#HEAD:}"\n', {mode:0o755})
  const env = {...process.env, FIELD_HEAD: join(base,"head"), PATH: join(base,"bin") + delimiter + process.env.PATH}
  const spec = readFileSync(settings,"utf8")
  return {
    path: (file) => join(cwd,file),
    read: (file) => readFileSync(join(cwd,file),"utf8"),
    title(title) {
      const next = JSON.parse(spec)
      if (title) next.settings.title = title
      writeFileSync(join(cwd,settings), title ? JSON.stringify(next) : spec)
    },
    regenerate: () => spawnSync(process.execPath, ["checks/regenerate.mjs"], {cwd,env,encoding:"utf8"}),
  }
}

test("settings can change again before the first result is committed", () => {
  const tree = checkout()
  const original = tree.read(product)
  for (const title of ["First Team", "Second Team"]) {
    tree.title(title)
    const run = tree.regenerate()
    assert.equal(run.status, 0, run.stderr)
    assert.match(tree.read(product), new RegExp('title = "' + title + '"'))
  }
  tree.title()
  const run = tree.regenerate()
  assert.equal(run.status, 0, run.stderr)
  assert.equal(tree.read(product), original)
})
test("hand edits still stop regeneration, even on top of generated output", () => {
  const tree = checkout()
  tree.title("First Team")
  assert.equal(tree.regenerate().status, 0)
  appendFileSync(tree.path(product), "// mine\n")
  const edited = tree.read(product)
  tree.title("Second Team")
  const run = tree.regenerate()
  assert.notEqual(run.status, 0)
  assert.match(run.stderr, /Local changes in src\/product\.zig\. Commit or restore them/)
  assert.equal(tree.read(product), edited)
})

test("restoring older generated content by hand protects it from regeneration", () => {
  const tree = checkout()
  tree.title("First Team")
  assert.equal(tree.regenerate().status, 0)
  const first = tree.read(product)
  tree.title("Second Team")
  assert.equal(tree.regenerate().status, 0)
  assert.notEqual(tree.read(product), first)

  writeFileSync(tree.path(product), first)
  tree.title("Third Team")
  const run = tree.regenerate()
  assert.notEqual(run.status, 0)
  assert.match(run.stderr, /Local changes in src\/product\.zig/)
  assert.equal(tree.read(product), first)
})

test("a rejected run does not grant permission to replace matching hand edits", () => {
  const tree = checkout()
  const original = tree.read(product)
  appendFileSync(tree.path(product), "// mine\n")
  tree.title("First Team")
  const rejected = tree.regenerate()
  assert.notEqual(rejected.status, 0)
  assert.match(rejected.stderr, /Local changes in src\/product\.zig/)

  const edited = original.replace('title = "Field"', 'title = "First Team"')
  assert.notEqual(edited, original)
  writeFileSync(tree.path(product), edited)
  tree.title("Second Team")
  const run = tree.regenerate()
  assert.notEqual(run.status, 0)
  assert.match(run.stderr, /Local changes in src\/product\.zig/)
  assert.equal(tree.read(product), edited)
})
