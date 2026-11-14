import test from "node:test"
import assert from "node:assert/strict"
import { createRequire } from "node:module"
import { spawnSync } from "node:child_process"

const require = createRequire(import.meta.url)
const Bounds = require("../js/Bounds.js")

function run(command) {
  return spawnSync(command[0], command.slice(1), { encoding: "utf8" })
}

test("producerCommand caps stdout and stderr at the producer", () => {
  const command = Bounds.producerCommand(
    ["bash", "-c", "printf 0123456789; printf err >&2"], 4, 2, 2)
  assert.equal(command[0], "bash")
  assert.equal(command[1], "-c")
  // The caller's argv travels as positional parameters, not as shell syntax.
  assert.equal(command[2].includes("0123456789"), false)
  const result = run(command)
  assert.equal(result.stdout, "01234")
  assert.equal(result.stderr, "err")
})

test("producerCommand bounds the lifetime and reports the producer status", () => {
  const timedOut = run(Bounds.producerCommand(["bash", "-c", "sleep 5"], 64, 1))
  assert.equal(timedOut.status, 124)
  const missing = run(Bounds.producerCommand(["omarchy-switcher-missing-tool-xyz"], 64, 2))
  assert.equal(missing.status, 127)
})

test("detached calls carry a global deadline", () => {
  assert.deepEqual(Bounds.detachedCommand(["hyprctl", "reload"], 5),
    ["timeout", "-k", "1", "5", "hyprctl", "reload"])
  assert.deepEqual(Bounds.detachedCommand(["hyprctl", "reload"]),
    ["timeout", "-k", "1", "5", "hyprctl", "reload"])
  assert.deepEqual(Bounds.detachedCommand([], 5), [])
})

test("file reads are capped one byte above the consumer limit", () => {
  assert.deepEqual(Bounds.fileReadCommand("/tmp/example", 8),
    ["timeout", "-k", "1", "2", "head", "-c", "9", "/tmp/example"])
  assert.equal(run(Bounds.fileStateCommand("/nonexistent-omarchy-switcher-file")).status, 1)
  assert.equal(Bounds.fileStateFromExit({ ok: true, code: 0 }), 0)
  assert.equal(Bounds.fileStateFromExit({ ok: false, code: 1 }), 1)
  assert.equal(Bounds.fileStateFromExit({ ok: false, code: 2 }), 2)
  assert.equal(Bounds.fileStateFromExit({ ok: false, code: 124, timedOut: true }), -1)
  assert.equal(Bounds.fileStateFromExit({ ok: false, code: 1, overflow: true }), -1)
  assert.equal(Bounds.fileStateFromExit({ ok: false, code: 1, startFailed: true }), -1)
})

test("the byte and chunk guards count UTF-8 correctly", () => {
  assert.equal(Bounds.utf8ByteLength("é"), 2)
  assert.equal(Bounds.utf8ByteLength("😀"), 4)
  assert.equal(Bounds.chunkOverflow(4, 4), false)
  assert.equal(Bounds.chunkOverflow(5, 4), true)
})
