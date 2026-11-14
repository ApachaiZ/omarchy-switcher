# Changelog

## 0.4.1

### Fixed

- Every helper process is now bounded. `hyprctl clients`, the modifier check,
  `hyprctl reload`, bind evaluation/verification and the watched-file reads run
  under a producer deadline with capped stdout and stderr. A timeout, an
  overflow or a failed start is never parsed, and it clears the pending state
  instead of leaving the overlay or bind registration blocked forever.
- A helper run that produces no output now reports an empty result. Quickshell
  keeps the previous `StdioCollector` buffer between runs, so a silent run used
  to return the previous payload with `ok: true`; every run is now settled by
  its own generation, including the deadline and forced-settle paths.
- Watched files (`switcher.json`, Dropdown state, `shell.json`, `theme.name`,
  `switcher.lua`, `hyprland.lua`, `bindings.lua`) are read through a bounded
  `head -c` helper. A failed read creates defaults only when the file is
  provably absent; otherwise the previous in-memory state is kept and the
  detection flags are still marked probed. Hyprland Lua detection probes the
  file state and only clears a flag when absence is proven: an existing but
  unreadable `hyprland.lua`/`bindings.lua` keeps its previous detection state.
- Client, Dropdown-state, group and bind parsing are capped at 512 clients,
  512 state entries, 256 groups and 4096 binds. Untrusted window titles,
  classes, workspace names and bind descriptions are truncated.
- Detached Hyprland calls (window activation and bind removal on unload) are
  wrapped in a global `timeout -k 1`.

## 0.4.0

### Added

- Native Omarchy translations: English and French catalogs for the overlay,
  app cards, settings panel and conflict messages, following Setup > Language
  live. Languages without a catalog fall back to English.

## 0.3.1

### Fixed

- A window whose class or app id is an `Object` property name (`constructor`,
  `__proto__`, `toString`, `hasOwnProperty`, …) no longer breaks the switcher.
  The group index and the icon cache are now null-prototype maps, so such a name
  is only ever matched against entries created during the same pass. With a
  plain `{}` the inherited member was taken for an existing group,
  `group.entries` was undefined, `groupEntries` threw, and the overlay never
  opened while that window stayed mapped; the icon cache was likewise handing
  QML a function instead of an icon path.

## 0.3.0

### Added

- GNOME-style application grouping: one card per app, a chevron and window
  count on multi-window apps, and a `↓` submenu listing their windows.
- Each card and window row shows the monitor and workspace of its window.
- Runtime Hyprland integration: the service registers its binds and layer rule
  with `hyprctl eval`, so `omarchy plugin add` is the whole install.
- Re-registration on Hyprland's `configreloaded` event, with a live bind check
  and one automatic retry when a bind did not land.
- Configurable all-windows shortcut (`Alt + Tab` or Alt + backtick).
- Conflict warnings when another tool already owns one of the shortcut
  chords.
- Settings panel footer showing the active binding mode (runtime or static
  file), registration errors and conflicts.
- `diagnose` IPC method for local support reports, without window titles or app
  ids.
- `PRIVACY.md` and a GDPR section in the README.

### Changed

- The global `Super + Alt + S` settings shortcut is removed. Settings are
  reachable with `Alt + S` / `Ctrl + S` inside the overlay, or the gear button.
  `Super + Alt + S` belongs to Omarchy's scratchpad again.
- Dropdown is detected from the bar layout or the enabled plugin list, so a
  service-only Dropdown also gets the Dropdown shortcut.
- Icon lookups are memoized (128 entries maximum) and bind registrations are
  deduplicated by settings fingerprint.
- Registration is serialized: one `hyprctl eval` at a time.

### Removed

- `install.sh` and `uninstall.sh` at the repository root. A plugin must not
  suggest an install step that `omarchy plugin add` cannot perform.
- The optional static bindings helper and the shipped `hypr/switcher.lua`
  template. A 0.1.x static file is still detected and kept in sync for
  compatibility, but the README now documents only the standard install path
  and how to remove the old file.
- The `safeScreenName` and internal `bindEntries` exports from `Model.js`.

### Fixed

- The "Active screen only" toggle is honoured: with it off, the overlay is
  rendered only on the selected screens, even when the focused monitor is not
  part of the selection. The focused monitor is a fallback only when none of
  the selected screens is connected.
- Keyboard input stays captured on the focused monitor when the overlay is
  mirrored only on another screen. A transparent input surface owns the keys,
  so arrows and Tab no longer reach the window underneath.
- Navigation keys no longer validate the current card on release. Only the
  modifier key, Enter/Space, a click or the quick-tap timer commits; Down and
  Tab now navigate without closing the switcher.
- Runtime registration no longer stays pending forever: `StdioCollector.text`
  is read as a property (it is not a method), so bind status, verification and
  the one-step retry actually run.
- Changing the Dropdown shortcut no longer leaves the previous chord bound
  until a reload.
- Disabling the plugin no longer leaves dead shortcut binds behind.
- A static `switcher.lua` without its `require` line is no longer mistaken for
  an active static install.

## 0.2.0

- Multi-screen display selection, English UI and the compact overlay.
