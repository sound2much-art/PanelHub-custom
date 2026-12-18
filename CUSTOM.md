# Custom build of Panel Hub

A personal build of [Panel Hub](https://github.com/Oz-Color/PanelHub) (Oz Color) with three mouse
features. For private use only: the upstream repository has no license file, so this build is not
for distribution. Based on upstream 0.5.0 (commit a850237). Version shows as `0.5.0-custom.N`.

## What it adds

Three new things a panel button can do (Mapping window, "Does" menu):

| Does | What it does |
|---|---|
| Mouse click | Left, right or middle click at the pointer. Held = mouse button held, so the ball can drag. |
| Hold modifier keys | Holds ⌃ ⌥ ⇧ ⌘ (any mix) while the button is held, or on/off with each press. Applies to panel clicks and shortcuts and to the Mac's own mouse, trackpad and keyboard (Cmd-click with the real mouse). LED on while held, on buttons that have one. |
| Mouse pointer | A wheel's ball (default: right, Gain) moves the Mac's pointer and its ring scrolls, while on. On/off with each press by default. Its ball and ring send nothing to the app while on, so the grade can't change. Pointer speed, acceleration, ring scroll speed, scroll direction. Fine and Wheel speed apply. LED on while on. |

Safety: every mouse button and modifier key is released when the panel disconnects, on pause, Mac
sleep, quit, and when the panel switches to another app's preset. If Panel Hub crashes while holding a
modifier, press and release that key on the keyboard once.

Updates: the in-app update check is off. An official update would replace this build and its features.

## Files changed

- `Sources/Core.swift`: Assignment kinds `click`, `modifier`, `pointer` and fields `mouse`, `mods`,
  `scroll`; `MouseAction`, `ModifierBits`; Mapper mouse state (`mouseActions`, `heldModifiers`,
  `pointer`, `mouseDown`), `runMouse`, `movePointer`, `releaseMouse`, LEDs, `handles`.
- `Sources/Mouse.swift` (new): `MouseSender`, posts the mouse and modifier events, event tap for the
  real mouse and keyboard while a modifier is held.
- `Sources/Keys.swift`: shortcuts carry held modifiers.
- `Sources/App.swift`: sends mouse actions and modifiers with the keys; releases on disconnect, pause,
  sleep, quit; no overlay label for a pointer wheel.
- `Sources/MapperWindow.swift`: the three kinds in the Does menu, their editors and labels.
- `Sources/Updater.swift`: `Updater.enabled = false`.
- `Info.plist`: version.
- `tests/main.swift`: tests for the new kinds.
- `.github/workflows/build.yml`: tests and compile check on a GitHub-hosted Mac (no signing, no release).

## Build and install on the Mac

Needs Xcode Command Line Tools and, once, the self-signed certificate "Panel Hub Local Signing"
(upstream README, "Signing for development"), so macOS keeps the Accessibility permission across builds.

```
cd "/Volumes/BMP/PANEL AI/PanelHub-custom-main"
zsh ./build.sh install
```

Then allow Panel Hub again in System Settings > Privacy & Security > Accessibility (the signature changed).

## Taking a new upstream release

```
git remote add upstream https://github.com/Oz-Color/PanelHub   # once
git fetch upstream
git merge upstream/main
```

Conflicts, if any, are in the files above; keep both sides. Then bump the `-custom.N` version.

## Going back to the official Panel Hub

1. Quit Panel Hub (menu bar icon > Quit).
2. Install the official DMG: https://github.com/Oz-Color/PanelHub/releases/latest/download/PanelHub.dmg
3. Presets that use the new kinds may not load in the official version. Restore the Presets folder
   backed up before installing this build to `~/Library/Application Support/Panel Hub/Presets`, or
   set those buttons to something else here first.
