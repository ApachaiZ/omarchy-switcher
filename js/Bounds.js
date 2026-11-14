// Bounded process and file-read helpers for the Switcher service.
//
// The QML side (components/BoundedProcess.qml) applies these values; keeping
// the numeric contract here makes it testable under Node.

var LIMITS = {
  settingsBytes: 65536,
  dropdownStateBytes: 524288,
  shellConfigBytes: 1048576,
  themeBytes: 4096,
  luaBytes: 1048576,
  hyprOutputBytes: 4194304,
  helperOutBytes: 65536,
  helperErrBytes: 8192
}

// UTF-8 byte length without TextEncoder: QML's JS engine has none, and a raw
// `.length` would undercount every non-ASCII character.
function utf8ByteLength(text) {
  var value = String(text === undefined || text === null ? "" : text)
  var bytes = 0
  for (var i = 0; i < value.length; i++) {
    var code = value.charCodeAt(i)
    if (code < 0x80) {
      bytes += 1
    } else if (code < 0x800) {
      bytes += 2
    } else if (code >= 0xd800 && code <= 0xdbff) {
      var next = i + 1 < value.length ? value.charCodeAt(i + 1) : 0
      if (next >= 0xdc00 && next <= 0xdfff) {
        bytes += 4
        i++
      } else {
        bytes += 3
      }
    } else {
      bytes += 3
    }
  }
  return bytes
}

// Wrap an argv vector so the producer itself is bounded on both streams:
// `timeout` enforces an absolute deadline, `head -c` stops stdout one byte
// past the consumer cap, and a second bounded reader caps stderr at its own
// producer cap. The stderr reader is a synchronous pipeline member, not a
// process substitution: bash waits for every member of a pipeline before it
// exits, so the complete (bounded) diagnostic is in the pipe when `exited`
// fires. The reader drains past its cap into /dev/null so a chatty producer is
// never killed by SIGPIPE on stderr. It reports success so the producer's exit
// status (124 on timeout, 127 when the tool is missing) is what reaches the
// caller. The shell script is a constant; the command and its arguments travel
// as positional parameters, so no caller value can become shell syntax.
function producerCommand(argv, maxBytes, timeoutSeconds, maxErrBytes) {
  var list = []
  for (var i = 0; i < (argv || []).length; i++) list.push(String(argv[i]))
  if (list.length === 0) return []
  var outCap = Math.max(1, Math.floor(Number(maxBytes) || 0)) + 1
  var errLimit = maxErrBytes === undefined ? maxBytes : maxErrBytes
  var errCap = Math.max(1, Math.floor(Number(errLimit) || 0)) + 1
  var seconds = Math.max(1, Math.ceil(Number(timeoutSeconds) || 2))
  var readerSeconds = seconds + 1
  var script = "set -o pipefail; { timeout -k 1 " + seconds +
    ' "$@" 2>&1 1>&3 | { timeout -k 1 ' + readerSeconds +
    ' bash -c "head -c ' + errCap + ' >&2; cat > /dev/null"; true; }; } 3>&1 | head -c ' + outCap
  return ["bash", "-c", script, "bash"].concat(list)
}

// Detached calls are fire-and-forget but must still be finite: every one is
// wrapped in a global `timeout -k 1 N`, and the command travels as an argv
// vector, never through a shell.
function detachedCommand(argv, seconds, defaultSeconds) {
  var list = []
  for (var i = 0; i < (argv || []).length; i++) list.push(String(argv[i]))
  if (list.length === 0) return []
  var fallback = Number(defaultSeconds) || 5
  var requested = Number(seconds)
  var value = isFinite(requested) && requested > 0 ? Math.ceil(requested) : fallback
  value = Math.max(1, Math.ceil(value))
  return ["timeout", "-k", "1", String(value)].concat(list)
}

// Bounded file read without a shell: `head` opens the path directly (argv
// element, never interpolated) and `timeout` bounds the helper. The consumer
// cap is one byte below the produced cap.
function fileReadCommand(path, maxBytes) {
  var cap = Math.max(1, Math.floor(Number(maxBytes) || 0)) + 1
  return ["timeout", "-k", "1", "2", "head", "-c", String(cap), String(path || "")]
}

// Classify a file before deciding what a failed read may do. The script is
// constant and the path is a positional parameter: exit 0 readable, 1 absent,
// 2 present but unreadable. `timeout` keeps the probe bounded.
function fileStateCommand(path) {
  return ["timeout", "-k", "1", "2", "bash", "-c",
    'if [ -e "$1" ]; then if [ -r "$1" ]; then exit 0; else exit 2; fi; else exit 1; fi',
    "bash", String(path || "")]
}

// -1 = unknown (probe failed), 0 = readable, 1 = absent, 2 = unreadable.
// The probe exits non-zero for "absent" and "unreadable", so this reads the
// code even when `ok` is false; only overflow/timeout/failed start/cancel are
// treated as an unknown probe.
function fileStateFromExit(result) {
  if (!result) return -1
  if (result.overflow || result.timedOut || result.startFailed || result.canceled) return -1
  var code = Number(result.code)
  if (code === 0) return 0
  if (code === 1) return 1
  if (code === 2) return 2
  return -1
}

// Per-chunk cap decision used by BoundedProcess._watchStream. `length` is the
// UTF-16 length of the text accumulated so far; bytes >= UTF-16 units, so
// crossing this limit is certain to cross the byte cap too. Computing it per
// chunk (rather than only at stream end) is what keeps memory bounded.
function chunkOverflow(length, cap) {
  return (Number(length) || 0) > Math.max(0, Math.floor(Number(cap) || 0))
}

if (typeof module !== "undefined") {
  module.exports = {
    LIMITS: LIMITS,
    utf8ByteLength: utf8ByteLength,
    producerCommand: producerCommand,
    detachedCommand: detachedCommand,
    fileReadCommand: fileReadCommand,
    fileStateCommand: fileStateCommand,
    fileStateFromExit: fileStateFromExit,
    chunkOverflow: chunkOverflow
  }
}
