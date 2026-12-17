import { render } from "./product.mjs"
import assert from "node:assert/strict"
import { readFileSync, lstatSync, existsSync, mkdtempSync } from "node:fs"
import { resolve, join } from "node:path"
import { execFile } from "node:child_process"
import { sha256 } from "./cache.mjs"

const read = (path) => {
  assert(lstatSync(path).isFile(), "Expected regular prompt " + path)
  return readFileSync(path, "utf8").trim()
}

export function makeSteps(p) {
  const steps = [],
    paths = new Map()
  assert(/^[a-z][a-z0-9-]+$/.test(p.id))
  function add(id, path, after, instruction, fixed) {
    assert(!paths.has(id) && after.every((id) => paths.has(id)), "Conflicting or unknown action " + id)
    assert(
      /^[a-zA-Z0-9_/.-]+$/.test(path) &&
        !path.startsWith("/") &&
        !path.includes("..") &&
        !path.startsWith("."),
      "Unsafe path",
    )
    assert(![...paths.values()].includes(path), "Two writers for " + path)
    steps.push({
      id,
      path,
      actionName: p.id + "/" + id,
      dependsOn: after,
      reads: after.map((id) => paths.get(id)),
      writes: [path],
      instruction,
      languageDependent: fixed === undefined,
      ...(fixed === undefined ? {} : { fixed }),
    })
    paths.set(id, path)
  }
  const lanes = Object.keys(p.files)
  assert(
    lanes[0] === "contracts" && lanes.at(-1) === "integration",
    "Declare contracts first and integration last",
  )
  for (const id of lanes) {
    assert(/^[a-z][a-z0-9_]*$/.test(id))
    const path = p.files[id]
    const brief = read("prompts/" + id + ".md")
    const [doc, rest] = brief.split("## Tests first")
    const [test, code] = rest?.split("## Implementation") ?? []
    assert(doc.trim() && test?.trim() && code?.trim(), "Incomplete brief " + id)
    const choice = p.choices?.[id]
    if (choice) assert(/^[a-z][a-z0-9-]*$/.test(choice))
    const shared = id === "contracts" ? [] : ["contracts"]
    const decision = choice ? read("prompts/choices/" + id + "-" + choice + ".md") : ""
    add(
      id + "-doc",
      "docs/" + id + ".md",
      id === "contracts" ? [] : ["contracts-doc"],
      "Render the interface requirements.",
      [doc.trim(), decision].filter(Boolean).join("\n\n") + "\n",
    )
    add(
      id + "-test",
      "src/" + id + "_test.zig",
      [...shared, id + "-doc"],
      "Write independent executable Zig 0.17.1 tests alongside the module in src/. Test the public interface. Do not read any candidate source.\n" +
        test.trim(),
    )
    add(
      id,
      path,
      [
        ...shared,
        id + "-doc",
        id + "-test",
        ...(id === "integration" && p.linkSources ? lanes.slice(1, -1) : []),
      ],
      code.trim(),
    )
    if (id === "contracts")
      add(
        "rules",
        "src/product.zig",
        [],
        "Render user configuration.",
        render(p.settings),
      )
  }
  for (const id of Object.keys(p.choices ?? {})) assert(lanes.includes(id), "Invalid feature " + id)
  return steps
}

export function buildStepPrompt(p, step, upstreamFiles) {
  const system =
    "Smithers software factory. Produce exactly the requested file as UTF-8. Do not fetch code, modify tests, hardcode vectors or delegate to a reference solution."
  const task = "Write " + step.path
  const prompt = [
    task,
    step.instruction,
    step.fixed,
    ...upstreamFiles.map((f) => "## Input " + f.path + "\n\n" + f.content),
  ]
    .filter(Boolean)
    .join("\n\n")
  return { system, task, prompt, specSlice: { scope: p.scope, instruction: step.instruction } }
}
export const identityOf = (step, author) =>
  step.fixed !== undefined ? { provider: "local", model: "markdown-v1", tools: [] } : author.identity

export function authorSettings({ model = "codex-session", agent, answers, limit = 0, jobs = 4 }) {
  assert(typeof model === "string" && model.trim().length > 0)
  assert(Number.isSafeInteger(jobs) && jobs >= 1 && jobs <= 36)
  const executable = agent ? resolve(agent) : null
  if (executable)
    assert(
      model !== "codex-session" && Number.isSafeInteger(limit) && limit > 0 && limit <= 200,
      "Specify --model and --limit 1..200",
    )
  return {
    identity: {
      provider: agent ? "agent-cli" : "interactive",
      model,
      tools: agent ? [sha256(readFileSync(executable))] : [],
    },
    executable,
    answers,
    remaining: limit,
    jobs,
    active: 0,
    queue: [],
  }
}
export async function produce(request, author) {
  const { step, stepKey, system, task, prompt } = request
  if (step.fixed !== undefined) return { content: step.fixed, tokens: 0, costUSD: 0 }
  let content
  if (author.executable) {
    assert(author.remaining-- > 0, "Agent call limit reached")
    if (author.active >= author.jobs) await new Promise((resolve) => author.queue.push(resolve))
    author.active++
    try {
      const cwd = mkdtempSync(resolve(".vibe", "author-"))
      content = await new Promise((ok, fail) => {
        const proc = execFile(
          author.executable,
          [],
          { cwd, env: { PATH: process.env.PATH, HOME: cwd }, timeout: 180000, maxBuffer: 1024 * 1024 },
          (error, stdout) => {
            if (error) fail(Error("Agent failed for " + step.id))
            else ok(stdout)
          },
        )
        proc.stdin.on("error", fail)
        proc.stdin.end(JSON.stringify({ stepKey, id: step.id, path: step.path, system, task, prompt }) + "\n")
      })
    } finally {
      author.active--
      author.queue.shift()?.()
    }
  } else {
    assert(author.answers, "A cache miss requires an author")
    const path = join(author.answers, stepKey + ".txt")
    assert(existsSync(path) && lstatSync(path).isFile(), "Answer required for " + step.id + " at " + path)
    content = readFileSync(path, "utf8")
  }
  assert(
    content.trim() &&
      !content.trim().startsWith("```") &&
      !content.includes("\0") &&
      Buffer.byteLength(content) <= 1048576,
    "Expected raw source for " + step.path,
  )
  return { content }
}
