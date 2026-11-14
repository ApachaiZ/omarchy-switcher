import test from "node:test"
import assert from "node:assert/strict"
import { spawn, spawnSync } from "node:child_process"
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

// Functional regression test for components/BoundedProcess.qml. It loads the
// real component in Quickshell 0.3.x and checks that a run producing no bytes
// cannot report the previous run's output (StdioCollector keeps its buffer),
// and that a run started from a deadline callback is not settled by a late
// callback from the run it replaced.
//
// Quickshell is not installed on the CI runner, so the test skips there; it
// runs on any machine with quickshell and no display server (offscreen).

const repo = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const version = spawnSync("quickshell", ["--version"], { encoding: "utf8" })
const quickshellAvailable = !version.error && version.status === 0

function stop(child) {
  return new Promise((done) => {
    if (child.exitCode !== null || child.signalCode !== null) return done()
    const force = setTimeout(() => child.kill("SIGKILL"), 2000)
    child.once("exit", () => { clearTimeout(force); done() })
    child.kill("SIGTERM")
  })
}

test("the bounded wrapper never reuses a previous run's output", { skip: !quickshellAvailable }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "switcher-wrapper-probe-"))
  const statePath = join(dir, "state.txt")
  writeFileSync(statePath, "STATEDATA\n")
  mkdirSync(join(dir, "components"))
  mkdirSync(join(dir, "js"))
  copyFileSync(join(repo, "components", "BoundedProcess.qml"),
    join(dir, "components", "BoundedProcess.qml"))
  copyFileSync(join(repo, "js", "Bounds.js"), join(dir, "js", "Bounds.js"))
  copyFileSync(join(repo, "tests", "probe", "shell.qml"), join(dir, "shell.qml"))

  const child = spawn("quickshell", ["-p", join(dir, "shell.qml")], {
    env: {
      ...process.env,
      QT_QPA_PLATFORM: "offscreen",
      SWITCHER_PROBE_FILE: statePath
    },
    stdio: ["ignore", "pipe", "pipe"]
  })

  let output = ""
  let finished = false
  const completion = new Promise((resolvePromise, rejectPromise) => {
    const timeout = setTimeout(() => {
      if (finished) return
      finished = true
      rejectPromise(new Error("probe timed out\n" + output))
    }, 20000)
    const maybeDone = () => {
      if (finished || !output.includes("PROBE_END")) return
      finished = true
      clearTimeout(timeout)
      resolvePromise()
    }
    child.stdout.on("data", (chunk) => { output += chunk; maybeDone() })
    child.stderr.on("data", (chunk) => { output += chunk; maybeDone() })
    child.on("error", (error) => {
      if (finished) return
      finished = true
      clearTimeout(timeout)
      rejectPromise(error)
    })
    child.on("exit", () => {
      if (finished) return
      finished = true
      clearTimeout(timeout)
      rejectPromise(new Error("probe exited before PROBE_END\n" + output))
    })
  })

  try {
    await completion
  } finally {
    await stop(child)
    rmSync(dir, { recursive: true, force: true })
  }

  const clean = output.replace(/\x1b\[[0-9;]*m/g, "")
  const results = [...clean.matchAll(/PROBE_RESULT (\{[^\n]*\})/g)]
    .map((match) => JSON.parse(match[1]))
  const byName = Object.fromEntries(results.map((entry) => [entry.name, entry]))
  for (const name of ["first-run", "file-before-truncate", "silent-run-is-empty",
    "empty-file-is-empty", "deadline-settles", "run-after-deadline"]) {
    assert.equal(byName[name]?.ok, true, name + ": " + JSON.stringify(byName[name]) + "\n" + clean)
  }
  assert.match(clean, /PROBE_END failures=0/, clean)
})
