// Functional probe for components/BoundedProcess.qml.
//
// tests/wrapper-probe.test.mjs copies this file, components/BoundedProcess.qml
// and js/Bounds.js into a temporary config root (Quickshell refuses imports
// that escape the config directory), then launches it with `quickshell -p`
// under QT_QPA_PLATFORM=offscreen. It prints one `PROBE_RESULT {json}` line
// per scenario and a final `PROBE_END` line; the test kills the process then.
//
// The probe reproduces the stale-collector regression: StdioCollector keeps
// its last `text` when a run produces no bytes, so a silent run after a run
// with output must still report an empty string. It also checks that a run
// started from the deadline/finalize callback is not settled by the previous
// run's late callback.

import QtQuick
import Quickshell
import "components" as Plugin
import "js/Bounds.js" as Bounds

ShellRoot {
  id: probe

  property string statePath: String(Quickshell.env("SWITCHER_PROBE_FILE") || "")
  property int step: 0
  property int failures: 0

  function result(name, ok, detail) {
    if (!ok) probe.failures++
    console.log("PROBE_RESULT " + JSON.stringify({ name: name, ok: ok, detail: detail }))
  }

  function finish() {
    console.log("PROBE_END failures=" + probe.failures)
  }

  Plugin.BoundedProcess {
    id: mainProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 4096
    maxErrBytes: 4096
    onFinished: function(result) { probe.handleMain(result) }
  }

  Plugin.BoundedProcess {
    id: deadlineProc
    producerTimeoutSeconds: 1
    timeoutMs: 200
    maxOutBytes: 4096
    maxErrBytes: 4096
    property bool firstSettled: false
    property bool secondSettled: false
    onFinished: function(result) {
      if (!deadlineProc.firstSettled) {
        deadlineProc.firstSettled = true
        probe.result("deadline-settles", !result.ok && result.timedOut,
          "timedOut=" + String(result.timedOut) + " code=" + String(result.code))
        // Start the replacement run from the settle callback, the exact path
        // where a late callback from the previous run used to leak through,
        // then replay a late finalize for the run that was just settled: the
        // generation guard must ignore it.
        deadlineProc.start(["printf", "AFTERDEADLINE"])
        deadlineProc._finalize(-1, deadlineProc._generation - 1)
      } else if (!deadlineProc.secondSettled) {
        deadlineProc.secondSettled = true
        probe.result("run-after-deadline",
          result.ok && result.out === "AFTERDEADLINE",
          "ok=" + String(result.ok) + " out=" + JSON.stringify(result.out))
        probe.finish()
      }
    }
  }

  function handleMain(result) {
    if (probe.step === 1) {
      probe.result("first-run", result.ok && result.out === "FIRSTOUTPUT",
        "ok=" + String(result.ok) + " out=" + JSON.stringify(result.out))
      probe.step = 2
      mainProc.start(["cat", probe.statePath])
    } else if (probe.step === 2) {
      probe.result("file-before-truncate", result.ok && result.out === "STATEDATA\n",
        "ok=" + String(result.ok) + " out=" + JSON.stringify(result.out))
      probe.step = 3
      mainProc.start(["truncate", "-s", "0", probe.statePath])
    } else if (probe.step === 3) {
      // No bytes on stdout: the result must be empty, not the previous run's
      // file content.
      probe.result("silent-run-is-empty", result.ok && result.out === "",
        "ok=" + String(result.ok) + " out=" + JSON.stringify(result.out))
      probe.step = 4
      mainProc.start(Bounds.fileReadCommand(probe.statePath, 64))
    } else if (probe.step === 4) {
      probe.result("empty-file-is-empty",
        result.ok && result.out === "" && !result.overflow,
        "ok=" + String(result.ok) + " out=" + JSON.stringify(result.out) +
          " overflow=" + String(result.overflow))
      probe.step = 5
      deadlineProc.start(["sleep", "5"])
    }
  }

  Component.onCompleted: {
    if (!probe.statePath) {
      probe.result("state-path", false, "SWITCHER_PROBE_FILE is not set")
      probe.finish()
      return
    }
    probe.step = 1
    mainProc.start(["printf", "FIRSTOUTPUT"])
  }
}
