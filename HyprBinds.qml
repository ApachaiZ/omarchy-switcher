import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import "Model.js" as Model
import "js/Bounds.js" as Bounds
import "components"

// Owns the Hyprland keyboard integration. Runtime mode registers binds and the
// layer rule with `hyprctl eval`, and re-applies them after every config
// reload (Hyprland keeps no runtime state across reloads). A static
// ~/.config/hypr/switcher.lua required from the user's config takes
// precedence, in which case this component stays out of the keys entirely.
Item {
  id: root

  property var settings: ({})
  property bool dropdownEnabled: false
  property bool settingsLoaded: false

  readonly property string home: Quickshell.env("HOME")
  readonly property string staticPath: home + "/.config/hypr/switcher.lua"
  readonly property string hyprlandPath: home + "/.config/hypr/hyprland.lua"
  readonly property string bindingsPath: home + "/.config/hypr/bindings.lua"

  property bool staticFilePresent: false
  property bool staticProbed: false
  property bool hyprlandRequires: false
  property bool hyprlandProbed: false
  property bool bindingsRequires: false
  property bool bindingsProbed: false
  readonly property bool probed: staticProbed && hyprlandProbed && bindingsProbed

  readonly property bool requirePresent: hyprlandRequires || bindingsRequires
  readonly property bool legacy: staticFilePresent && requirePresent
  readonly property string mode: legacy ? "static" : "runtime"

  property bool registered: false
  property string status: "idle"   // idle | pending | ok | error
  property string lastError: ""
  property var conflicts: []

  property var applied: ({})
  property string appliedFingerprint: ""
  property int attempts: 0
  property bool pendingVerify: false
  property bool pendingBinds: false
  property bool started: false

  // One eval at a time: every `hyprctl eval` is a process, and running them
  // concurrently would race the unbind/bind sequence.
  property string evalCode: ""
  property bool evalRunning: false
  property string queuedCode: ""
  property bool queuedVerify: false

  function fingerprint(value) {
    var s = value || settings || ({})
    return JSON.stringify({
      all: String(s.allShortcut || ""),
      dropdown: String(s.dropdownShortcut || ""),
      enabled: dropdownEnabled
    })
  }

  function apply(options) {
    var opts = options || {}
    if (!settingsLoaded || !probed || legacy) return
    var current = settings
    if (!current || typeof current !== "object") current = Model.defaultSettings()

    var print = fingerprint(current)
    if (print === appliedFingerprint && registered && opts.retry !== true) {
      if (opts.verify === true) verify()
      return
    }

    appliedFingerprint = print
    var code = Model.hyprEvalForSettings(current, dropdownEnabled, {
      layerRule: opts.reset === true || !registered,
      previous: applied
    })
    applied = {
      allShortcut: String(current.allShortcut || ""),
      dropdownShortcut: String(current.dropdownShortcut || "")
    }
    evaluate(code, opts.verify === true)
  }

  function evaluate(code, verifyAfter) {
    if (evalRunning) {
      // Coalesce: only the latest requested expression matters.
      queuedCode = code
      queuedVerify = queuedVerify || verifyAfter
      return
    }
    evalCode = code
    pendingVerify = verifyAfter
    evalRunning = true
    status = "pending"
    evalProc.start(["hyprctl", "eval", root.evalCode])
  }

  function drain() {
    if (!queuedCode) return
    var code = queuedCode
    var verifyAfter = queuedVerify
    queuedCode = ""
    queuedVerify = false
    evaluate(code, verifyAfter)
  }

  // Compare the live bind table with the chords we expect. This is also where
  // conflicts with other bindings are detected, and where a registration that
  // did not land is retried exactly once.
  function verify() {
    if (legacy || !registered) return
    if (bindsProc.running) {
      pendingBinds = true
      return
    }
    bindsProc.start(["hyprctl", "binds", "-j"])
  }

  function refreshConflicts() {
    if (legacy) {
      conflicts = []
      return
    }
    verify()
  }

  function diagnostics() {
    return {
      mode: mode,
      status: status,
      registered: registered,
      staticFile: staticFilePresent,
      requireLine: requirePresent,
      conflicts: conflicts.length,
      lastError: lastError
    }
  }

  function startIfReady() {
    if (started || !settingsLoaded || !probed) return
    started = true
    attempts = 0
    if (!legacy) apply({ reset: true, verify: true })
  }

  function settingsUpdated() {
    attempts = 0
    if (started) apply()
  }

  onSettingsLoadedChanged: startIfReady()
  onProbedChanged: startIfReady()
  onSettingsChanged: settingsUpdated()
  onDropdownEnabledChanged: settingsUpdated()

  onLegacyChanged: {
    if (!started) return
    if (legacy) {
      conflicts = []
      if (registered) {
        registered = false
        appliedFingerprint = ""
        applied = {}
        status = "idle"
        // Let the static file load and take over the chords.
        reloadProc.start(["hyprctl", "reload"])
      }
    } else {
      attempts = 0
      apply({ reset: true, verify: true })
    }
  }

  // Hyprland drops runtime binds and layer rules on every config reload, so
  // re-register as soon as the user's config has been applied again.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!event || String(event.name) !== "configreloaded") return
      if (root.legacy) return
      // Coalesce bursts: a theme apply or a script can reload the config more
      // than once in a row.
      reloadDebounce.restart()
    }
  }

  Timer {
    id: reloadDebounce
    interval: 150
    repeat: false
    onTriggered: {
      root.attempts = 0
      root.apply({ reset: true, verify: true, retry: true })
      root.refreshConflicts()
    }
  }

  Component.onDestruction: {
    if (legacy || !registered) return
    Quickshell.execDetached(Bounds.detachedCommand(
      ["hyprctl", "eval", Model.hyprUnbindEval(settings, applied)], 3))
  }

  Component.onCompleted: {
    root.readStaticFile()
    root.readHyprlandFile()
    root.readBindingsFile()
  }

  // FileViews are change notifications only: their content API is unbounded,
  // so every read goes through a bounded helper. A failed read is never taken
  // as "absent": a bounded state probe decides, and only a proven absence
  // clears the detection flag. An existing but unreadable file keeps the
  // previous state, and the probed flag is always set so registration is
  // never blocked forever.
  FileView {
    path: root.staticPath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readStaticFile()
  }

  BoundedProcess {
    id: staticReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.luaBytes
    maxErrBytes: 4096
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        // A fresh read wins over a slow absence probe.
        staticStatProc.cancel()
        root.staticFilePresent = true
        root.staticProbed = true
        return
      }
      if (!staticStatProc.start(Bounds.fileStateCommand(root.staticPath)))
        root.staticProbed = true
    }
  }

  BoundedProcess {
    id: staticStatProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 1024
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled) return
      if (Bounds.fileStateFromExit(result) === 1) root.staticFilePresent = false
      root.staticProbed = true
    }
  }

  FileView {
    path: root.hyprlandPath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readHyprlandFile()
  }

  BoundedProcess {
    id: hyprlandReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.luaBytes
    maxErrBytes: 4096
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        hyprlandStatProc.cancel()
        root.hyprlandRequires = root.requiresSwitcher(result.out)
        root.hyprlandProbed = true
        return
      }
      if (!hyprlandStatProc.start(Bounds.fileStateCommand(root.hyprlandPath)))
        root.hyprlandProbed = true
    }
  }

  BoundedProcess {
    id: hyprlandStatProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 1024
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled) return
      if (Bounds.fileStateFromExit(result) === 1) root.hyprlandRequires = false
      root.hyprlandProbed = true
    }
  }

  FileView {
    path: root.bindingsPath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readBindingsFile()
  }

  BoundedProcess {
    id: bindingsReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.luaBytes
    maxErrBytes: 4096
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        bindingsStatProc.cancel()
        root.bindingsRequires = root.requiresSwitcher(result.out)
        root.bindingsProbed = true
        return
      }
      if (!bindingsStatProc.start(Bounds.fileStateCommand(root.bindingsPath)))
        root.bindingsProbed = true
    }
  }

  BoundedProcess {
    id: bindingsStatProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 1024
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled) return
      if (Bounds.fileStateFromExit(result) === 1) root.bindingsRequires = false
      root.bindingsProbed = true
    }
  }

  function readStaticFile() {
    if (!staticReadProc.start(Bounds.fileReadCommand(root.staticPath,
        Bounds.LIMITS.luaBytes)))
      root.staticProbed = true
  }

  function readHyprlandFile() {
    if (!hyprlandReadProc.start(Bounds.fileReadCommand(root.hyprlandPath,
        Bounds.LIMITS.luaBytes)))
      root.hyprlandProbed = true
  }

  function readBindingsFile() {
    if (!bindingsReadProc.start(Bounds.fileReadCommand(root.bindingsPath,
        Bounds.LIMITS.luaBytes)))
      root.bindingsProbed = true
  }

  // One eval at a time: every `hyprctl eval` is a process, and running them
  // concurrently would race the unbind/bind sequence.
  BoundedProcess {
    id: evalProc
    producerTimeoutSeconds: 4
    timeoutMs: 5000
    maxOutBytes: 8192
    maxErrBytes: 8192
    onFinished: function(result) {
      root.evalRunning = false
      var out = String(result.out || "").trim()
      var err = String(result.err || "").trim()
      var failed = !result.ok || out.indexOf("error:") === 0
      if (failed) {
        root.status = "error"
        // Keep it short: Hyprland errors can echo the expression back.
        root.lastError = String(err || out || root.evalFailureText(result)).slice(0, 200)
        root.registered = false
        root.appliedFingerprint = ""
        root.pendingVerify = false
      } else {
        root.status = "ok"
        root.lastError = ""
        root.registered = true
        if (root.pendingVerify) {
          root.pendingVerify = false
          root.verify()
        }
      }
      root.drain()
    }
  }

  // A failed start, a timeout or an overflow is an error like any non-zero
  // exit: the pending flags are cleared and the queue drains, so no future
  // request can be locked out.
  function evalFailureText(result) {
    if (result.startFailed) return "hyprctl could not be started"
    if (result.timedOut) return "hyprctl eval timed out"
    if (result.overflow) return "hyprctl output exceeded the bound"
    return "hyprctl exited " + Number(result.code)
  }

  BoundedProcess {
    id: bindsProc
    producerTimeoutSeconds: 4
    timeoutMs: 5000
    maxOutBytes: Bounds.LIMITS.hyprOutputBytes
    maxErrBytes: Bounds.LIMITS.helperErrBytes
    onFinished: function(result) {
      if (!result.canceled && result.ok) {
        var parsed = Model.parseBinds(String(result.out || ""),
          Model.activeChords(root.settings, root.dropdownEnabled))
        root.conflicts = parsed.conflicts
        if (parsed.missing.length > 0 && root.attempts < 1) {
          root.attempts++
          root.apply({ reset: true, verify: true, retry: true })
        }
      }
      if (root.pendingBinds) {
        root.pendingBinds = false
        root.verify()
      }
    }
  }

  BoundedProcess {
    id: reloadProc
    producerTimeoutSeconds: 4
    timeoutMs: 5000
    maxOutBytes: 4096
    maxErrBytes: 4096
  }

  function requiresSwitcher(raw) {
    return /require\s*\(\s*["']hypr\.switcher["']\s*\)/.test(String(raw || ""))
  }
}
