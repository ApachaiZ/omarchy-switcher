import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"

// Window titles, app names and Dropdown state are untrusted input. Keep the
// same regression guard used by Dropdown/Quay: every Text is plain text, and
// no screen capture or shell command may be introduced into the service.
const files = ["Service.qml", "OverlayWindow.qml", "InputSurface.qml", "HyprBinds.qml", "SettingsPanel.qml", "Model.js"]

function blockEnd(source, openBrace) {
  let depth = 0
  for (let i = openBrace; i < source.length; i++) {
    const ch = source[i]
    if (ch === "/" && source[i + 1] === "/") {
      const newline = source.indexOf("\n", i)
      i = newline === -1 ? source.length : newline
      continue
    }
    if (ch === "/" && source[i + 1] === "*") {
      const close = source.indexOf("*/", i + 2)
      i = close === -1 ? source.length : close + 1
      continue
    }
    if (ch === '"' || ch === "'") {
      const quote = ch
      for (i++; i < source.length; i++) {
        if (source[i] === "\\") {
          i++
          continue
        }
        if (source[i] === quote) break
      }
      continue
    }
    if (ch === "{") depth++
    else if (ch === "}") {
      depth--
      if (depth === 0) return i
    }
  }
  return -1
}

function findBlocks(source, opener) {
  const blocks = []
  let from = 0
  for (;;) {
    const start = source.indexOf(opener, from)
    if (start < 0) return blocks
    const open = source.indexOf("{", start)
    const close = blockEnd(source, open)
    if (close === -1) return blocks
    blocks.push(source.slice(start, close + 1))
    from = close + 1
  }
}

function textBlocks(file) {
  const source = readFileSync(file, "utf8")
  const blocks = []
  const pattern = /^[ \t]*Text[ \t]*\{[ \t]*$/gm
  let match
  while ((match = pattern.exec(source)) !== null) {
    const open = source.indexOf("{", match.index)
    const close = blockEnd(source, open)
    if (close === -1) continue
    blocks.push({
      file,
      line: source.slice(0, match.index).split("\n").length,
      text: source.slice(match.index, close + 1)
    })
  }
  return blocks
}

const blocks = textBlocks("Service.qml")
  .concat(textBlocks("OverlayWindow.qml"))
  .concat(textBlocks("HyprBinds.qml"))
  .concat(textBlocks("SettingsPanel.qml"))

test("every QML Text element renders plain text", () => {
  const failures = blocks
    .filter((block) => !/^\s*textFormat\s*:\s*Text\.PlainText\s*$/m.test(block.text))
    .map((block) => `${block.file}:${block.line}`)
  assert.deepEqual(failures, [], "Text elements must set Text.PlainText")
})

test("rich text and screen capture are never requested", () => {
  for (const file of files) {
    const source = readFileSync(file, "utf8")
    assert.equal(/Text\.(AutoText|RichText|StyledText)/.test(source), false, file)
    assert.equal(/ScreencopyView|ScreenCopy/.test(source), false, file)
    assert.equal(/console\./.test(source), false, file)
    assert.equal(/"?(sh|bash)"?\s*,\s*"-c"/.test(source), false, file)
  }
})

test("the bindings engine owns its shortcuts with a static-file fallback", () => {
  const source = readFileSync("HyprBinds.qml", "utf8")
  assert.match(source, /"hyprctl", "eval"/)
  assert.match(source, /configreloaded/)
  assert.match(source, /legacy/)
  assert.match(source, /hyprUnbindEval/)
})

test("stdio collectors use the Quickshell text property, not a call", () => {
  const source = readFileSync("HyprBinds.qml", "utf8")
  assert.doesNotMatch(source, /\.text\(\)/)
})

test("IPC reports never expose window titles or app ids", () => {
  const source = readFileSync("Service.qml", "utf8")
  const ipc = source.slice(source.indexOf("IpcHandler"))
  assert.notEqual(ipc, "")
  assert.doesNotMatch(ipc, /\.title\b|appId|\.cls\b/)
})

test("no remote URL is embedded in the service", () => {
  for (const file of files) {
    assert.equal(/https?:\/\//.test(readFileSync(file, "utf8")), false, file)
  }
})

test("QML processes only run through the bounded wrapper", () => {
  for (const file of files.filter((name) => name.endsWith(".qml"))) {
    const source = readFileSync(file, "utf8")
    assert.equal(/(^|\n)\s*Process\s*\{/.test(source), false, file)
    assert.equal(/StdioCollector|SplitParser/.test(source), false, file)
    assert.equal(/\.running\s*=\s*true/.test(source), false, file)
  }
  const component = readFileSync("components/BoundedProcess.qml", "utf8")
  assert.match(component, /proc\.command = Bounds\.producerCommand\(list, maxOutBytes,/)
  assert.match(component, /Bounds\.chunkOverflow/)
  assert.match(component, /Bounds\.utf8ByteLength/)
  // A missing binary never emits `exited`; `runningChanged` settles the run.
  assert.match(component, /onRunningChanged/)
  assert.match(component, /_startFailed = true/)
  // StdioCollector keeps its buffer between runs: a silent run must report ""
  // and not the previous payload.
  assert.match(component, /_outChanged = false/)
  assert.match(component, /_errChanged = false/)
  assert.match(component, /var outText = _outChanged \? _collectorText\(outCollector\) : ""/)
  assert.match(component, /var errText = _errChanged \? _collectorText\(errCollector\) : ""/)
  // A forced settle captures its run generation; a late callback for that run
  // must not settle the run started by its finished handler.
  assert.match(component, /if \(generation !== _generation\) return/)
  assert.match(component, /var generation = root\._generation/)
  assert.match(component, /root\._finalize\(-1, generation\)/)

  const blocks = findBlocks(
    readFileSync("Service.qml", "utf8") + readFileSync("HyprBinds.qml", "utf8"),
    "BoundedProcess {")
  assert.ok(blocks.length >= 12, "every helper is a bounded process")
  for (const block of blocks) {
    assert.match(block, /timeoutMs:\s*\d+/, block.slice(0, 60))
    assert.match(block, /maxOutBytes:/, block.slice(0, 60))
    assert.match(block, /maxErrBytes:/, block.slice(0, 60))
  }
})

test("FileView only watches files and never loads them whole", () => {
  for (const file of ["Service.qml", "HyprBinds.qml"]) {
    const blocks = findBlocks(readFileSync(file, "utf8"), "FileView {")
    assert.ok(blocks.length >= 3, file)
    for (const block of blocks) {
      assert.match(block, /preload:\s*false/, block.slice(0, 80))
      assert.equal(/\bonLoaded\s*:/.test(block), false, block.slice(0, 80))
      assert.equal(/\.(text|data)\s*\(/.test(block), false, block.slice(0, 80))
    }
  }
  // File content comes from a bounded `head -c cap+1` read, and a failed read
  // may only create defaults after a bounded state probe proves absence.
  for (const file of ["Service.qml", "HyprBinds.qml"]) {
    assert.match(readFileSync(file, "utf8"), /Bounds\.fileReadCommand\(/)
  }
  assert.match(readFileSync("Service.qml", "utf8"), /Bounds\.fileStateCommand\(/)
  assert.match(readFileSync("Service.qml", "utf8"), /Bounds\.fileStateFromExit\(result\) === 1/)
})

test("a successful Service read cancels a slower absence probe", () => {
  const source = readFileSync("Service.qml", "utf8")
  assert.match(source, /settingsStatProc\.cancel\(\)/)
  assert.match(source, /dropdownStatProc\.cancel\(\)/)
  assert.match(source, /shellConfigStatProc\.cancel\(\)/)
})

test("every detached call has a global deadline", () => {
  const service = readFileSync("Service.qml", "utf8")
  assert.equal((service.match(/Quickshell\.execDetached\(/g) || []).length, 1)
  assert.match(service, /Quickshell\.execDetached\(Bounds\.detachedCommand\(argv, 5\)\)/)
  assert.equal(/Quickshell\.execDetached\(\[/.test(service), false)

  const binds = readFileSync("HyprBinds.qml", "utf8")
  assert.equal((binds.match(/Quickshell\.execDetached\(/g) || []).length, 1)
  assert.match(binds, /Quickshell\.execDetached\(Bounds\.detachedCommand\(/)
  assert.equal(/Quickshell\.execDetached\(\[/.test(binds), false)
})

test("a failed Hyprland Lua read only clears detection on proven absence", () => {
  const source = readFileSync("HyprBinds.qml", "utf8")
  for (const path of ["staticPath", "hyprlandPath", "bindingsPath"])
    assert.match(source, new RegExp("Bounds\\.fileStateCommand\\(root\\." + path + "\\)"))
  assert.match(source, /fileStateFromExit\(result\) === 1\) root\.staticFilePresent = false/)
  assert.match(source, /fileStateFromExit\(result\) === 1\) root\.hyprlandRequires = false/)
  assert.match(source, /fileStateFromExit\(result\) === 1\) root\.bindingsRequires = false/)
  // A fresh successful read cancels a slower absence probe.
  assert.match(source, /staticStatProc\.cancel\(\)/)
  assert.match(source, /hyprlandStatProc\.cancel\(\)/)
  assert.match(source, /bindingsStatProc\.cancel\(\)/)
})
