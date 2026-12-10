import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons as Commons
import "Model.js" as Model
import "js/Bounds.js" as Bounds
import "components"

Item {
  id: root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // all | dropdown | settings
  property string mode: "all"
  property bool open: false
  property var entries: []
  // One card per application; selected indexes groups, not windows.
  readonly property var groups: Model.groupEntries(entries, strings.t("overlay.applicationFallback"))
  readonly property var selectedGroup: groups[selected] || null
  property int selected: -1
  property bool expanded: false
  property int subIndex: 0
  property var dropdownWindows: ({})
  property var settings: Model.defaultSettings()
  property string pendingMode: "all"
  property bool pendingReverse: false
  // Presses that arrive while the client list is loading are counted instead
  // of dropped, so a fast double tap still opens on the third window.
  property int pendingSteps: 0
  property var pendingEntry: null
  property bool dropdownEnabled: false

  readonly property string home: Quickshell.env("HOME")
  readonly property string settingsPath: home + "/.config/omarchy/switcher.json"
  readonly property string dropdownStatePath: home + "/.local/state/omarchy/dropdown-state.json"
  readonly property string shellConfigPath: home + "/.config/omarchy/shell.json"
  readonly property string themeNamePath: home + "/.config/omarchy/current/theme.name"

  property bool settingsLoaded: false
  readonly property color themeAccent: Commons.Color.accent
  readonly property color popupText: Commons.Color.popups.text
  readonly property color popupBackground: Commons.Color.popups.background
  // Keep the Dropdown mode clearly distinct without leaving the active theme:
  // rotate the theme accent's hue toward violet and reuse its saturation.
  readonly property color accent: mode === "dropdown"
    ? Qt.hsla((themeAccent.hslHue + 0.25) % 1.0,
        Math.max(0.5, themeAccent.hslSaturation),
        Math.min(0.72, themeAccent.hslLightness + 0.06), 1.0)
    : themeAccent
  readonly property string modeLabel: mode === "dropdown"
    ? strings.t("overlay.modeDropdown")
    : strings.t("overlay.modeAll")
  readonly property var allPresets: Model.allShortcutPresets()
  readonly property var allPreset: Model.allPresetForKey(settings.allShortcut)
  readonly property var presets: Model.shortcutPresets()
  readonly property var dropdownPreset: Model.presetForKey(settings.dropdownShortcut)
  readonly property bool dropdownUsesSuper: dropdownPreset.key.indexOf("SUPER") === 0
  readonly property int dropdownModifier: dropdownUsesSuper ? Qt.MetaModifier : Qt.ControlModifier
  readonly property string settingsHint: mode === "dropdown"
    ? (dropdownUsesSuper ? "Super+S" : "Ctrl+S") : "Alt+S"
  readonly property string modeHint: {
    var parts = []
    if (mode === "dropdown") parts.push(dropdownPreset.label)
    else {
      parts.push(allPreset.label)
      if (dropdownEnabled)
        parts.push(strings.t("overlay.hint.dropdown").arg(dropdownPreset.label))
    }
    parts.push("Tab/Shift+Tab")
    if (selectedGroup && selectedGroup.entries.length > 1)
      parts.push(expanded
        ? strings.t("overlay.hint.windowsExpanded")
        : strings.t("overlay.hint.windowsCollapsed"))
    parts.push("Enter")
    parts.push("Esc")
    parts.push(strings.t("overlay.hint.settings").arg(settingsHint))
    return parts.join(" · ")
  }

  readonly property var targetScreen: {
    var monitor = Hyprland.focusedMonitor
    if (monitor) {
      for (var i = 0; i < Quickshell.screens.length; i++)
        if (Quickshell.screens[i].name === monitor.name) return Quickshell.screens[i]
    }
    return Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  }

  readonly property var screenNames: {
    var out = []
    for (var i = 0; i < Quickshell.screens.length; i++) {
      var name = String(Quickshell.screens[i].name || "")
      if (name && out.indexOf(name) === -1) out.push(name)
    }
    return out
  }

  readonly property string activeScreenName: targetScreen ? String(targetScreen.name || "") : ""

  function screenForName(name) {
    var wanted = String(name || "")
    for (var i = 0; i < Quickshell.screens.length; i++)
      if (String(Quickshell.screens[i].name || "") === wanted) return Quickshell.screens[i]
    return Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  }

  // "Active screen only" renders on the focused monitor; otherwise only the
  // selected screens, with the focused one as a fallback when the selection is
  // not connected.
  readonly property var displayScreens: Model.displayScreensFor(settings, screenNames, activeScreenName)

  // When the overlay is mirrored only on other screens, the focused monitor
  // still needs a surface to own the keyboard; otherwise arrows and Tab reach
  // the window underneath. InputSurface provides that without drawing there.
  readonly property bool needsInputSurface: root.open && root.mode !== "settings"
    && root.activeScreenName !== "" && root.displayScreens.indexOf(root.activeScreenName) === -1

  readonly property var settingsItems: {
    var items = []
    for (var a = 0; a < allPresets.length; a++)
      items.push({ kind: "allPreset", preset: allPresets[a], label: allPresets[a].label, itemIndex: items.length })
    for (var p = 0; p < presets.length; p++)
      items.push({ kind: "preset", preset: presets[p], label: presets[p].label, itemIndex: items.length })
    items.push({ kind: "active", label: strings.t("settings.activeScreenOnly"),
      selected: settings.followActive, itemIndex: items.length })
    for (var i = 0; i < screenNames.length; i++)
      items.push({ kind: "screen", name: screenNames[i], label: screenNames[i],
        selected: settings.screens.indexOf(screenNames[i]) !== -1, itemIndex: items.length })
    return items
  }

  readonly property var allItems: settingsItems.filter(function(item) { return item.kind === "allPreset" })
  readonly property var dropdownItems: settingsItems.filter(function(item) { return item.kind === "preset" })
  readonly property var displayItems: settingsItems.filter(function(item) {
    return item.kind === "active" || item.kind === "screen"
  })

  // Read-only projection of HyprBinds for the settings panel, which is a
  // separate component and cannot reference this file's ids.
  readonly property string bindsMode: hyprBinds.mode
  readonly property string bindsStatus: hyprBinds.status
  readonly property string bindsError: hyprBinds.lastError
  readonly property var bindsConflicts: hyprBinds.conflicts

  Component.onCompleted: {
    root.readSettings()
    root.readDropdownState()
    root.readShellConfig()
  }

  HyprBinds {
    id: hyprBinds
    settings: root.settings
    dropdownEnabled: root.dropdownEnabled
    settingsLoaded: root.settingsLoaded
  }

  // FileViews are change notifications and write handles only: their content
  // API is unbounded, so every read goes through a bounded helper (`head -c
  // cap+1` under a deadline, executed directly without a shell). A failed read
  // creates defaults only when the file is provably absent; otherwise the
  // previous state is kept.
  FileView {
    id: settingsFile
    path: root.settingsPath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readSettings()
  }

  BoundedProcess {
    id: settingsReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.settingsBytes
    maxErrBytes: 4096
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        // A fresh read wins over a slow absence probe.
        settingsStatProc.cancel()
        root.settings = Model.parseSettings(result.out)
        root.settingsLoaded = true
        return
      }
      if (!settingsStatProc.start(Bounds.fileStateCommand(root.settingsPath)))
        root.settingsLoaded = true
    }
  }

  BoundedProcess {
    id: settingsStatProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 1024
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled) return
      if (Bounds.fileStateFromExit(result) === 1)
        root.settings = Model.defaultSettings()
      root.settingsLoaded = true
    }
  }

  function readSettings() {
    settingsReadProc.start(Bounds.fileReadCommand(root.settingsPath,
      Bounds.LIMITS.settingsBytes))
  }

  FileView {
    id: dropdownFile
    path: root.dropdownStatePath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readDropdownState()
  }

  BoundedProcess {
    id: dropdownReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.dropdownStateBytes
    maxErrBytes: 4096
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        dropdownStatProc.cancel()
        root.dropdownWindows = Model.parseDropdownState(result.out)
        return
      }
      dropdownStatProc.start(Bounds.fileStateCommand(root.dropdownStatePath))
    }
  }

  BoundedProcess {
    id: dropdownStatProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 1024
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled) return
      if (Bounds.fileStateFromExit(result) === 1)
        root.dropdownWindows = ({})
    }
  }

  function readDropdownState() {
    dropdownReadProc.start(Bounds.fileReadCommand(root.dropdownStatePath,
      Bounds.LIMITS.dropdownStateBytes))
  }

  FileView {
    id: shellConfigFile
    path: root.shellConfigPath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readShellConfig()
  }

  BoundedProcess {
    id: shellConfigReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.shellConfigBytes
    maxErrBytes: 4096
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        shellConfigStatProc.cancel()
        root.applyDropdownEnabled(Model.dropdownEnabledFromShellConfig(result.out))
        return
      }
      shellConfigStatProc.start(Bounds.fileStateCommand(root.shellConfigPath))
    }
  }

  BoundedProcess {
    id: shellConfigStatProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: 1024
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled) return
      if (Bounds.fileStateFromExit(result) === 1)
        root.applyDropdownEnabled(false)
    }
  }

  function readShellConfig() {
    shellConfigReadProc.start(Bounds.fileReadCommand(root.shellConfigPath,
      Bounds.LIMITS.shellConfigBytes))
  }

  function applyDropdownEnabled(enabled) {
    root.dropdownEnabled = enabled
    if (!enabled && root.open && root.mode === "dropdown") root.cancel()
  }

  // Writable only: HyprBinds owns detection and registration. This view keeps
  // the optional static file in sync with the chosen shortcuts.
  FileView {
    id: bindsFile
    path: hyprBinds.staticPath
    preload: false
    printErrors: false
  }

  // Theme switches can change the icon theme without restarting the shell.
  // Only the change notification matters; the name is read bounded and is
  // never displayed.
  FileView {
    path: root.themeNamePath
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: root.readThemeName()
  }

  BoundedProcess {
    id: themeReadProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.themeBytes
    maxErrBytes: 1024
    onFinished: function(result) {
      if (!result.canceled && result.ok) root.clearIconCache()
    }
  }

  function readThemeName() {
    themeReadProc.start(Bounds.fileReadCommand(root.themeNamePath,
      Bounds.LIMITS.themeBytes))
  }

  // The client list is untrusted: a timeout, an overflow or a failed start
  // never reaches the parser, and the pending request is cleared so the next
  // shortcut can try again.
  BoundedProcess {
    id: clientsProc
    producerTimeoutSeconds: 2
    timeoutMs: 3000
    maxOutBytes: Bounds.LIMITS.hyprOutputBytes
    maxErrBytes: Bounds.LIMITS.helperErrBytes
    onFinished: function(result) {
      if (result.canceled) return
      if (result.ok) {
        root.onClients(result.out)
        return
      }
      root.pendingMode = ""
      root.pendingReverse = false
      root.pendingSteps = 0
    }
  }

  // `hyprctl eval` swallows a Lua return value, so the old probe reported it
  // through `error()`: that exits 7 (so `ok` was false and the check never
  // ran) and writes to stderr (so even a zero exit read an empty string).
  // `hyprctl repl` prints the value on stdout and exits 0.
  BoundedProcess {
    id: modCheck
    producerTimeoutSeconds: 1
    timeoutMs: 2000
    maxOutBytes: 64
    maxErrBytes: 1024
    onFinished: function(result) {
      if (result.canceled || !root.open || root.mode === "settings") return
      // Anything but a clean true/false is an inconclusive probe; the next
      // tick retries instead of guessing.
      if (String(result.out || "").trim() === "false") root.commit()
    }
  }

  BoundedProcess {
    id: hyprReload
    producerTimeoutSeconds: 4
    timeoutMs: 5000
    maxOutBytes: 4096
    maxErrBytes: 4096
  }

  readonly property string modifierExpr: mode === "dropdown"
    ? (dropdownUsesSuper
      ? 'hl.is_key_down("Super_L") or hl.is_key_down("Super_R")'
      : 'hl.is_key_down("Control_L") or hl.is_key_down("Control_R")')
    : 'hl.is_key_down("Alt_L") or hl.is_key_down("Alt_R")'

  function probeModifier() {
    if (!root.open || root.mode === "settings") return
    if (modCheck.running) return
    modCheck.start(["hyprctl", "repl",
      "return tostring(" + root.modifierExpr + ")"])
  }

  // Repeats while the overlay is open: a quick tap can release Alt before the
  // layer surface has keyboard focus, so the release event never reaches the
  // plugin. Asking the compositor whether the modifier is still down closes
  // the overlay in every case instead of leaving it stuck on screen.
  Timer {
    id: modTimer
    interval: 200
    repeat: true
    running: root.open && root.mode !== "settings"
    onTriggered: root.probeModifier()
  }

  Timer {
    id: activationTimer
    interval: 80
    repeat: false
    onTriggered: {
      var entry = root.pendingEntry
      root.pendingEntry = null
      root.activate(entry)
    }
  }

  Timer {
    id: reloadTimer
    interval: 120
    repeat: false
    onTriggered: hyprReload.start(["hyprctl", "reload"])
  }

  function onClients(raw) {
    if (!root.pendingMode) return
    // "" keeps an untitled window's title empty; OverlayWindow applies the
    // localized placeholder at render time instead of baking it into the model.
    var list = Model.parseClients(raw, root.dropdownWindows, root.pendingMode, "")
    var grouped = Model.groupEntries(list)
    root.entries = list
    root.mode = root.pendingMode
    var count = grouped.length
    var base = Model.initialIndex(count, root.pendingReverse)
    root.selected = count > 0
      ? (((base + root.pendingSteps) % count) + count) % count : -1
    root.expanded = false
    root.subIndex = 0
    root.pendingReverse = false
    root.pendingSteps = 0
    root.open = true
    root.probeModifier()
  }

  function openMode(nextMode, reverse) {
    if (nextMode === "settings") {
      openSettings()
      return
    }
    if (nextMode === "dropdown" && !root.dropdownEnabled) return
    if (root.open && root.mode === nextMode) {
      cycle(reverse ? -1 : 1)
      return
    }
    if (root.open) {
      root.switchMode(nextMode, reverse)
      return
    }
    if (clientsProc.running) {
      // Do not lose a press that lands while the list is still loading.
      if (root.pendingMode === nextMode) root.pendingSteps += reverse ? -1 : 1
      return
    }
    root.pendingMode = nextMode
    root.pendingReverse = !!reverse
    root.pendingSteps = 0
    clientsProc.start(["hyprctl", "clients", "-j"])
  }

  function switchMode(nextMode, reverse) {
    if (nextMode === "dropdown" && !root.dropdownEnabled) return
    if (root.pendingMode === nextMode && clientsProc.running) {
      root.pendingSteps += reverse ? -1 : 1
      return
    }
    root.pendingMode = nextMode
    root.pendingReverse = !!reverse
    root.pendingSteps = 0
    clientsProc.start(["hyprctl", "clients", "-j"])
  }

  function cycle(delta) {
    if (!root.groups.length || root.selected < 0) return
    root.expanded = false
    root.subIndex = 0
    root.selected = (root.selected + delta + root.groups.length) % root.groups.length
  }

  // GNOME-style submenu for applications with several windows: Down opens it
  // on the selected card, Up/Down move inside it, Up at the first row closes
  // it, and committing uses the highlighted window.
  function expandSelected() {
    var group = root.selectedGroup
    if (!group || group.entries.length < 2) return
    root.expanded = true
    root.subIndex = 0
  }

  function cycleSub(delta) {
    var group = root.selectedGroup
    if (!group || group.entries.length === 0) return
    root.subIndex = (root.subIndex + delta + group.entries.length) % group.entries.length
  }

  function collapseSub() {
    if (root.subIndex > 0) root.subIndex--
    else root.expanded = false
  }

  function selectedWindow() {
    var group = root.selectedGroup
    if (!group || group.entries.length === 0) return null
    if (root.expanded) return group.entries[root.subIndex] || group.entries[0]
    return group.entries[0]
  }

  // Both closing paths drop the client list and the selection; only the entry
  // that ends up activated differs.
  function resetOverlay() {
    root.open = false
    root.entries = []
    root.selected = -1
    root.expanded = false
    root.subIndex = 0
  }

  function cancel() {
    if (!root.open) return
    root.pendingEntry = null
    root.resetOverlay()
  }

  function commit(target) {
    // A probe result and the Alt release can both land around the same tick;
    // the second one must not clear the entry the first one is about to open.
    if (!root.open) return
    var entry = target !== undefined ? target : root.selectedWindow()
    root.pendingEntry = entry
    root.resetOverlay()
    if (entry) activationTimer.restart()
  }

  // Detached helpers survive QML destruction, but a finite call must still be
  // finite: every detached invocation is wrapped in a global `timeout -k 1 N`.
  function runDetached(argv) {
    Quickshell.execDetached(Bounds.detachedCommand(argv, 5))
  }

  function activate(entry) {
    if (!entry) return
    // A parked Dropdown window must be brought back through Dropdown so its
    // workspace, geometry and tag lifecycle stay consistent. Only the app id
    // is passed, as an argv element, and only after validation.
    if (entry.hidden && Model.validAppId(entry.appId)) {
      root.runDetached(["omarchy-shell", "-q", "apach.dropdown", "showApp", entry.appId])
      return
    }
    var address = Model.validAddress(entry.addr)
    if (!address) return
    root.runDetached(["hyprctl", "dispatch",
      "hl.dsp.focus({ window = \"address:" + address + "\" })"])
    root.runDetached(["hyprctl", "dispatch",
      "hl.dsp.window.bring_to_top({ window = \"address:" + address + "\" })"])
  }

  function handlePressed(event) {
    if (event.key === Qt.Key_Escape) {
      if (root.expanded) {
        root.expanded = false
        root.subIndex = 0
      } else {
        root.cancel()
      }
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Down) {
      if (root.expanded) root.cycleSub(1)
      else root.expandSelected()
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Up) {
      if (root.expanded) root.collapseSub()
      event.accepted = true
      return
    }
    var reverse = event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier) !== 0
    if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      if (root.dropdownEnabled && (event.modifiers & root.dropdownModifier) && root.mode !== "dropdown") {
        root.switchMode("dropdown", reverse)
      } else if ((event.modifiers & Qt.AltModifier) && root.mode !== "all") {
        root.switchMode("all", reverse)
      } else {
        root.cycle(reverse ? -1 : 1)
      }
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Right) {
      root.cycle(1)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Left) {
      root.cycle(-1)
      event.accepted = true
      return
    }
    var settingsModifier = root.mode === "dropdown" ? root.dropdownModifier : Qt.AltModifier
    if (event.key === Qt.Key_S && !event.isAutoRepeat &&
        ((event.modifiers & settingsModifier) !== 0 ||
         (event.modifiers & (Qt.AltModifier | Qt.ControlModifier | Qt.MetaModifier)) === 0)) {
      root.openSettings()
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
      root.commit()
      event.accepted = true
    }
  }

  function handleReleased(event) {
    // Only releasing the mode modifier commits. Committing on any key release
    // made Down/Tab close the switcher as soon as Qt reported no modifier
    // (for example on a surface that just received keyboard focus), which
    // turned navigation into an immediate selection. Quick taps are still
    // handled by modCheck and Enter/Space/clicks commit explicitly.
    var isSuper = root.mode === "dropdown" && root.dropdownUsesSuper
    var target = root.mode === "dropdown"
      ? (isSuper ? [Qt.Key_Meta, Qt.Key_Super_L, Qt.Key_Super_R] : [Qt.Key_Control])
      : [Qt.Key_Alt]
    for (var i = 0; i < target.length; i++)
      if (event.key === target[i]) {
        root.commit()
        return
      }
  }

  // Icon lookup walks desktop entries and the icon theme; the overlay is
  // rebuilt on every open, so memoize by app id. Bounded to keep RAM flat in
  // long sessions, and cleared when the theme changes so a new icon theme is
  // picked up without a shell restart.
  // Keyed by app id or window class, both of which a window can influence, so
  // the map has no prototype: a class named "constructor" must not resolve
  // Object's inherited member instead of an icon path.
  property var iconCache: Object.create(null)
  property var iconCacheOrder: []

  function clearIconCache() {
    root.iconCache = Object.create(null)
    root.iconCacheOrder = []
  }

  function iconFor(entry) {
    if (!entry) return ""
    var cacheKey = String(entry.appId || entry.cls || "")
    if (cacheKey && root.iconCache[cacheKey] !== undefined)
      return root.iconCache[cacheKey]

    var found = resolveIcon(entry)
    if (cacheKey) {
      if (root.iconCacheOrder.length >= 128)
        delete root.iconCache[root.iconCacheOrder.shift()]
      root.iconCache[cacheKey] = found
      root.iconCacheOrder.push(cacheKey)
    }
    return found
  }

  function resolveIcon(entry) {
    var candidates = [entry.appId, entry.cls]
    for (var i = 0; i < candidates.length; i++) {
      var name = Model.safeIconName(candidates[i])
      if (!name) continue
      try {
        var desktop = DesktopEntries.byId(name)
        if (desktop && desktop.icon) {
          var iconName = Model.safeIconName(desktop.icon)
          var found = iconName ? Model.safeIconSource(Quickshell.iconPath(iconName, true)) : ""
          if (found) return found
        }
      } catch (e) {
      }
      var direct = Model.safeIconSource(Quickshell.iconPath(name, true))
      if (direct) return direct
    }
    return Model.safeIconSource(Quickshell.iconPath("application-x-executable", true))
  }

  function appLabel(entry) {
    if (!entry) return ""
    return entry.appId || entry.cls || strings.t("overlay.applicationFallback")
  }

  // Window titles are user data and are never translated. Only the placeholder
  // for a title the client did not report is plugin text, so resolve it in this
  // binding-called helper to follow a language switch.
  function windowTitle(entry) {
    if (!entry) return ""
    return entry.title || strings.t("overlay.windowFallback")
  }

  function monitorName(id) {
    var model = Hyprland.monitors
    var monitors = model && model.values ? model.values : []
    for (var i = 0; i < monitors.length; i++)
      if (Number(monitors[i].id) === Number(id)) return String(monitors[i].name || "")
    return ""
  }

  // Monitor and workspace badge for a window. Parked Dropdown windows live on
  // a special workspace, so label them as Dropdown instead of "special".
  function locationFor(entry) {
    if (!entry) return ""
    var monitor = root.monitorName(entry.monitor)
    var workspace = String(entry.workspace || "")
    if (entry.hidden) workspace = "Dropdown"
    else if (workspace.indexOf("special:") === 0) workspace = "special"
    if (monitor && workspace) return monitor + " · " + workspace
    return monitor || workspace
  }

  function openSettings() {
    root.mode = "settings"
    root.selected = 0
    root.entries = []
    root.expanded = false
    root.subIndex = 0
    root.open = true
    hyprBinds.refreshConflicts()
  }

  function applyShortcut(preset) {
    root.applyShortcuts(root.settings.allShortcut, preset.key)
  }

  function applyAllShortcut(preset) {
    root.applyShortcuts(preset.key, root.settings.dropdownShortcut)
  }

  // parseSettings normalizes the shortcut values, resolves a collision between
  // the all-windows and Dropdown shortcuts, and validates screen names.
  function normalizedSettings(allShortcut, dropdownShortcut, followActive, screens) {
    return Model.parseSettings(JSON.stringify({
      allShortcut: allShortcut,
      dropdownShortcut: dropdownShortcut,
      followActive: followActive,
      screens: screens
    }))
  }

  function applyShortcuts(allShortcut, dropdownShortcut) {
    root.settings = root.normalizedSettings(allShortcut, dropdownShortcut,
      root.settings.followActive, root.settings.screens)
    settingsFile.setText(Model.serializeSettings(root.settings))
    if (hyprBinds.legacy) {
      // Static installs keep the generated file in sync, then reload Hyprland.
      bindsFile.setText(Model.luaForSettings(root.settings))
      reloadTimer.restart()
    }
    // Runtime binds re-register when the settings object changes.
    root.cancel()
  }

  function saveDisplaySettings(followActive, screens) {
    root.settings = root.normalizedSettings(root.settings.allShortcut,
      root.settings.dropdownShortcut, followActive, screens)
    settingsFile.setText(Model.serializeSettings(root.settings))
  }

  function activateSettingsItem(index) {
    var item = root.settingsItems[index]
    if (!item) return
    if (item.kind === "allPreset") {
      root.applyAllShortcut(item.preset)
      return
    }
    if (item.kind === "preset") {
      root.applyShortcut(item.preset)
      return
    }
    if (item.kind === "active") {
      var next = !root.settings.followActive
      var screens = root.settings.screens.slice()
      if (!next && screens.length === 0 && root.activeScreenName)
        screens = [root.activeScreenName]
      root.saveDisplaySettings(next, screens)
      return
    }
    if (item.kind === "screen") {
      var list = root.settings.screens.slice()
      var at = list.indexOf(item.name)
      if (at === -1) list.push(item.name)
      else list.splice(at, 1)
      if (list.length === 0) list = [root.activeScreenName || item.name]
      root.saveDisplaySettings(false, list)
    }
  }

  IpcHandler {
    target: "apach.switcher"

    function next(): void { root.openMode("all", false) }
    function prev(): void { root.openMode("all", true) }
    function nextDropdown(): void { root.openMode("dropdown", false) }
    function prevDropdown(): void { root.openMode("dropdown", true) }
    function settings(): void { root.openSettings() }
    function close(): void { root.cancel() }

    // Deliberately excludes window titles and app ids: IPC is same-user, but
    // no title or notification content needs to cross that boundary.
    function status(): string {
      return JSON.stringify({
        open: root.open,
        mode: root.mode,
        count: root.groups.length,
        windows: root.entries.length,
        selected: root.selected,
        expanded: root.expanded,
        sub: root.subIndex,
        preset: root.settings.dropdownShortcut,
        allShortcut: root.settings.allShortcut,
        binds: hyprBinds.status
      })
    }

    // Local support payload: binding health, mode and counts only. No window
    // title, app id, screen serial or settings file content.
    function diagnose(): string {
      var report = hyprBinds.diagnostics()
      report.dropdown = root.dropdownEnabled
      report.preset = root.settings.dropdownShortcut
      report.allShortcut = root.settings.allShortcut
      return JSON.stringify(report)
    }
  }

  Variants {
    model: root.open && root.mode !== "settings" ? root.displayScreens : []
    delegate: Component {
      OverlayWindow {
        required property string modelData
        service: root
        screenName: modelData
        focused: modelData === root.activeScreenName
      }
    }
  }

  Variants {
    model: root.needsInputSurface ? [root.activeScreenName] : []
    delegate: Component {
      InputSurface {
        required property string modelData
        service: root
        screenName: modelData
      }
    }
  }

  LazyLoader {
    active: root.open && root.mode === "settings"

    SettingsPanel {
      service: root
      windowScreen: root.targetScreen
    }
  }
}
