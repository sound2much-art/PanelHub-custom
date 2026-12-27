# Panel Hub Custom

A personal build of [Panel Hub](https://github.com/Oz-Color/PanelHub) (Oz Color) with three mouse
features. For private use only: the upstream repository has no license file, so this build is not
for distribution. Based on upstream 0.5.0 (commit a850237). Version shows as `0.5.0-custom.N`.

It is a separate app, "Panel Hub Custom" (bundle ID `local.panelhub.custom`), installed next to the official
Panel Hub and never replacing it: own settings, own presets (`~/Library/Application Support/Panel Hub Custom`,
copied once from the official app's on first launch), green highlights in Mapping, green app icon, a plus on
the menu bar icon. Only one of the two can hold the panel: Panel Hub Custom offers to quit the official one at
launch, and its menu has "Switch to Panel Hub (official)".

## What it adds

Three new things a panel button can do (Mapping window, "Does" menu):

| Does | What it does |
|---|---|
| Mouse click | Left, right or middle click at the pointer. Held = mouse button held, so the ball can drag. |
| Hold modifier keys | Holds ⌃ ⌥ ⇧ ⌘ (any mix) while the button is held, or on/off with each press. Applies to panel clicks and shortcuts and to the Mac's own mouse, trackpad and keyboard (Cmd-click with the real mouse). LED on while held, on buttons that have one. |
| (ball) Mouse | In a ball's Colour wheel menu: the ball moves the Mac's pointer and sends nothing to the app. Pointer speed, acceleration, ring scroll (off by default: the ring keeps its own action), scroll direction. To switch between grading and the mouse, put Mouse on the Shift layer or a bank. Fine and Wheel speed apply. (The older on/off "Mouse pointer" button kind still works in presets but is no longer offered.) |

Safety: every mouse button and modifier key is released when the panel disconnects, on pause, Mac
sleep, quit, and when the panel switches to another app's preset. If Panel Hub crashes while holding a
modifier, press and release that key on the keyboard once.

Updates: the in-app update check is off.

Also: rings and knobs in Resolve have a one-click "Make it the transport wheel" (Mf encoder 2, sensitivity 2,
acceleration 2, upstream's tuned values).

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
- `Sources/CustomBuild.swift` (new): name, first-launch copy from the official app, quit-official prompt, switch.
- `Sources/Presets.swift`: own presets folder; no moving of the official app's folders.
- `Sources/About.swift`, menu titles: the name. `Theme.accent` green. Menu bar icon with a plus.
- `tools/make_icon.swift`, `Resources/AppIcon.icns`: green edge.
- `build.sh`: builds and installs `Panel Hub Custom.app` (executable PanelHubCustom), never touches Panel Hub.app.
- `update.sh` (new): download, unpack and install in one command (below).
- Two upstream expressions (ResolveNav.columns, ResolveAction.all) and one in tests/main.swift split into steps:
  Swift 6.2/6.3 could not type-check them in reasonable time.
- `Info.plist`: name, bundle ID, executable, version.
- `tests/main.swift`: tests for the new kinds.
- `.github/workflows/build.yml`: tests and compile check on a GitHub-hosted Mac (no signing, no release).

- Mouse ball glide (custom.4): the panel sends ball movement in bursts about every 40 ms (25 a second over USB,
  about 20 over Bluetooth; measured in Bipedal/BMD-MicroColorPanel-Tools PANEL_PROTOCOL.md §5), where a mouse
  reports 125 to 1000 times a second. `PointerTrack` (Core.swift) replays each axis `smooth` ms late (default 45,
  slider "Smoothing", 0 = off) as straight lines between bursts, and MouseSender sends one X+Y event 240 times a
  second while gliding. The pointer moves by fractions of a point (a Retina pixel is half a point).

- Drag / Click on screen (custom.5), like Tangent's Warp Engine: Resolve gives Tangent panels no HDR palette
  (or Color Slice), so a ball, ring or knob can drag a spot in the app's main window (ball X/Y, ring/knob
  left/right) and a button can click one. Spots are picked in Mapping ("Pick Spot", then click the control
  in the app; NSEvent global monitor) and stored as `spot` = [x, y] from the top-left of the app's largest
  window (CGWindowList). MouseSender presses on the spot, drags, lets go 0.3 s after the last move and puts
  the pointer back; only while the app is in front. A Mini-style HDR layout goes on a bank.

- Shift 2 (custom.6): a Bank button that goes to a given bank can work "While held, like Shift" (`hold`,
  banks restored on release) or "On / off with each press" (`toggle`, back to bank 1), and lights its LED
  while its bank is on. Bank menu > "Set Up Shift 2 on LOOP and ◢" makes bank 2 if needed and puts it on
  LOOP (works like USER) and ◢ (works like ◤). Bank 2 = the Shift 2 layer, edited from the Bank menu.

- custom.7 (nana): Shift 2 is its own layer (`Layout.shift2`, `Bank.shift2`; a Shift button with `layer` 2;
  Shift 2 wins when both are on). Mapping's toolbar: Normal / Shift held 1 / Shift held 2. custom.6's bank-2
  "Shift 2" buttons are migrated on load (`Profile.migrateShift2`). "HDR wheel exposure" (knob or ring:
  Black ... Specular, Global) drags that zone's Exp; "HDR zones page" (button) shows the left or right three zones
  by clicking the bank arrow 6 times; spots in `Profile.hdrSpots`, picked once in Mapping. "Mouse scroll" is
  its own option for rings and knobs (the Mouse ball's Ring scroll is gone from the UI). Slider values in
  Mapping can be clicked and typed (NumberField).

- custom.8 (nana): Shift and Shift 2 are never on together (the last pressed wins). "Light" per LED button
  (`Profile.lights`: automatic, off, on, while pressed, toggle, with Shift 1 / Shift 2). HDR: "HDR bank left /
  right" buttons click the arrow once; exposure knobs track which zone is on which wheel (`Mapper.hdrOffset`,
  `Profile.hdrStep` = zones per click) and bank to their zone when needed; each control shows only the spots
  it needs. Spot actions bring the app to the front first.

- custom.9 (nana): each HDR exposure knob is picked for its own wheel (`hdrSpots["zone<n>"]`, picked with
  Resolve banked to that wheel's end). A knob turn runs Resolve into that end first unless it's known to be
  there (a pause over 0.7 s starts a new turn), so manual banking can't make it drag the wrong wheel. No more
  "zones per click" setting. "Mapping bank": choosing it makes bank 2 if there's only one.

- custom.10 (nana): picking a wheel's Exp no longer saves at once. The pick used to catch Panel Hub's own
  bank-arrow clicks; now its mouse events carry a tag (eventSourceUserData) the pick ignores, and the pick
  starts listening after those clicks. Pick text says which number to click. A drag lets go 0.15 s after the
  control stops (was 0.3 s) and the pointer goes back; drag moves go out at most 60 a second (Resolve fell
  behind and the value kept moving). An HDR turn ends after 3 s without a move (was 0.7 s), so it banks less.
  Global via the Offset button isn't possible: that is Resolve's own Blackmagic panel link, not Tangent.

- custom.11 (nana: "the mouse trackball has fragmented movement"): the pointer replay ran out before a late
  burst (Bluetooth ~50 ms apart, USB jitter, default delay 45 ms), stopped, then jumped. ReportCadence measures
  the gap between bursts (mean + 2.5 x deviation) and the replay waits at least that long; Smoothing is now the
  least delay. A burst that comes after the replay caught up glides on from where the pointer is (no jump).

- custom.12 (nana: "add acceleration for the mouse wheel, default like a Logitech mouse"): Mouse scroll
  accelerates by turning speed (turns a second, ring 300 counts, knob 4096), not report size: below 0.4 turn/s
  steady, above x (speed / 0.4) ^ a, at most 20x. Default a = 1 (nil); 0 = off. A guess at how the Mac
  accelerates a mouse wheel, to tune by feel.

- custom.13 (nana: ball "still choppy"): two more causes. 1. Each 240 Hz step started from the pointer's
  position read back from the Mac, which can still be the previous step (posted moves land a moment later),
  so the pointer stepped back and forth. Now it continues from its own position while moving (within 40 points
  and 0.1 s). 2. Acceleration was per axis and per report: diagonals and report-to-report speed jumped. Now
  it's from X and Y together and averaged over reports (Mapper.pointerGain).

- custom.14 (nana): Shift like Caps Lock (Mapper.shiftLatch / shiftHolds): a toggle Shift latches its layer,
  a held Shift gives its layer while held or, on the latched layer, takes it away while held; the last held
  wins. Toggle LEDs show the latch. A panel button holding the Shift modifier no longer toggles Mapping's Shift
  layer (its flagsChanged events are tagged and ignored), which threw the panel out of Shift 1/2.
  HDR: new spot "palette" (the HDR palette button); after 10 s without an HDR action, the next one presses
  Workspace > Switch to Page > Color, clicks the palette button, then banks. Clicks pause 10 to 15 ms around
  mouse down/up (an instant click may be ignored).
  Choppy balls: the ring guard froze a ball 0.25 s after any ring count, and a hand on the ring while rolling
  nudges it. Now only a ring turn (3+ counts, more than the ball moved, fading over 0.1 s) guards, for 0.15 s.
  Colour balls to Resolve (Element encoders from the Micro's balls) are paced by App's EncoderPacer: replayed
  ReportCadence.delay late, a count at a time at up to 240 Hz.

- custom.15 (nana): App Nap is off (NSAppSleepDisabled + a latency-critical activity): as a menu bar app with
  no window in front, macOS napped Panel Hub after a few minutes, slowing its timers and panel input; nana saw
  the Mouse ball go choppy "after a few minutes by itself". Shift lights follow the Shift layer in use (dark
  while ◤ / ◢ turn a latched Shift off). HDR: the Color page and palette step runs on every new turn or press
  (3 s), activation is checked with the window server and forced through Accessibility (macOS 14+ may refuse
  a background app's activate), and the pointer goes back to where it was before the whole run of clicks (it
  was read again after our own moves and could land on the arrow), 0.1 s after the knob stops. A wheel's knob
  asks only for its own arrow (left for Black, Dark, Shadow). HDR bank buttons: one click left / right, left
  three, right three, or a toggle between the two threes. Bank menu: "Set Up OFFSET Toggle": OFFSET toggles the
  balls to bank 2, where the right ball is the Element Mf ball (Offset in Resolve, assumed) and its ring the
  Primary page's Master Offset knob.
- custom.16: the Offset toggle is also a link on any button's card in Resolve ("Make it the Offset toggle"),
  where nana looked for it.
- custom.17: menu bar "Record Ball Movement (15 s)" (Recorder.swift): logs ball report 5 raw values as they
  arrive, decoded events, Mouse ball moves after acceleration with the replay delay, every pointer timer tick,
  every posted pointer move (read-back, aim, target) and paced colour ball counts, with app/macOS/panel
  (USB or Bluetooth)/screen info, to ~/Library/Logs/Panel Hub Custom/Ball recording <date>.txt, shown in Finder.
- custom.18: nana's first recording (Bluetooth, Mapping open) showed the cause of the choppy Mouse ball and colour
  balls: their 240 Hz timers ran on the main queue and fired 148 times in 13.5 s, 17 to 230 ms apart, so the
  pointer jumped up to 300 points and Resolve got 161 counts at once, while the panel input itself arrived on
  time. Both now run on their own high-priority clock (Realtime in Core.swift: a userInteractive queue, strict
  timers that macOS may not bunch): the pointer state in Mouse.swift (Glide) and the colour ball pacer
  (BallPacer in App.swift). The recorder is thread-safe. Test: the clock keeps 240 a second while the main thread
  is fully busy.
- custom.19 (transport wheel pressed Stop at the start of a turn) is taken out again in custom.20: nana wants
  playback to go on, with the wheel moving the playhead on top of it, not a Stop.
- custom.21: the transport wheel while Resolve plays. Resolve ignores jog during playback (even from Blackmagic's
  Speed Editor), so: PlayWatch reads whether Resolve plays, and which way, from the timecode Resolve writes on the
  Mf display (changing steadily = playing). A turn while it plays presses Stop (Mf 14), jogs, and 0.3 s after the
  wheel rests presses Play Forward (Mf 15) or Play Reverse (Mf 13): playback goes on from where the wheel left it.
  Stopped: the wheel only jogs, as before. Play speed (J/L x2, x4) comes back as normal speed. The recorder logs
  the timecode, jog and resume. Unverified on Resolve: Mf 14 = Stop, and that Resolve updates the Mf timecode
  while it plays.
- custom.22: nana: custom.21 "did nothing" during playback, so the play state wasn't seen. PlayState: a timecode
  on any panel display line (each line its own PlayWatch, highlighted high-bit characters read plain) is trusted
  once it has shown playback; until then the play state follows the Play/Stop presses Panel Hub sees (Mf 13/14/15
  from panel buttons, its own Stop and play-on) and Space / J / K / L typed in Resolve (global key monitor,
  Accessibility). The recorder logs presses and keys too.
- custom.23 had a "Toggle two menu commands" kind with pickers; nana wanted no menu, just the two toggles: in
  custom.24 they are two button kinds for Resolve, "Color / Edit page toggle" (pageToggle) and "Selection / Trim
  toggle" (trimToggle). Each press goes to the other side: Resolve's menu items are found by title (Color and
  Edit under a menu with "Page" in its name; Selection Mode and Trim Edit Mode), read once and cached, and the
  side that isn't ticked is pressed (by count when neither is ticked). Without the menu items: Resolve's default
  keys (Shift-6 Color, Shift-4 Edit, A, T).
- custom.24: the transport wheel plays on sooner after it stops (nana: "almost a second"): at rest after 2.5 times
  its usual report gap in the turn, 0.1 to 0.3 s (was a fixed 0.3 s).
- custom.25: no wait at all (nana: "no waiting for the jog, period"): while Resolve plays, every step of the wheel
  goes as Stop, the jog, Play (same direction) in one go, so playback goes on the moment the wheel stops. A turn
  (reports under 0.3 s apart) keeps the play state it began with; a Stop press or K / Space stopping it ends it. "Stream Deck action" is no longer offered
  in a button's Does menu (nana); a button that already has one keeps it.

## Build and install on the Mac

Needs Xcode Command Line Tools and, once, the self-signed certificate "Panel Hub Local Signing"
(upstream README, "Signing for development"), so macOS keeps the Accessibility permission across builds.

```
cd ~/Documents/"PANEL AI"/PanelHub-custom-main
zsh ./build.sh install
```

Or, to download, unpack and install the newest main in one go:

```
zsh ~/Documents/"PANEL AI"/update.sh
```

`update.sh` opens the repo ZIP in the browser (the repo is private; the browser is signed in to GitHub),
waits for it in ~/Downloads (ZIP, or the folder Safari unpacks), replaces `PANEL AI/PanelHub-custom-main`,
copies itself to `PANEL AI/update.sh` and runs `build.sh install`. It touches nothing else.

Then allow Panel Hub Custom in System Settings > Privacy & Security > Accessibility.

## Taking a new upstream release

```
git remote add upstream https://github.com/Oz-Color/PanelHub   # once
git fetch upstream
git merge upstream/main
```

Conflicts, if any, are in the files above; keep both sides. Then bump the `-custom.N` version.

## Removing it

Quit Panel Hub Custom, delete `/Applications/Panel Hub Custom.app` and, if wanted,
`~/Library/Application Support/Panel Hub Custom`. The official Panel Hub was never changed.
- build.sh (26 Dec 2026, nana: the install takes too long): the tests and the app compile at the same time, and
  `build.sh install` builds only for the Mac's own chip (was three compiles one after another: tests, Apple
  Silicon, Intel). Plain build and dmg stay universal.
- custom.26: presets with custom.23's "Toggle two menu commands" didn't load in custom.24 and 25 (the kind was
  removed), and the starter preset was then written over a preset named Default. Now an unknown kind loads as
  nothing chosen, custom.23's toggles become Color / Edit or Selection / Trim, a preset that can't be read is
  copied to Application Support/Panel Hub Custom/Unreadable presets/, and a starter never replaces a file.
- custom.27: copy and paste in Mapping (nana): Cmd-C copies what the selected control does (a knob: turn and push,
  a ball: both axes), Cmd-V puts it on the selected control in the layer and bank shown, in any preset or app.
  Same kind of control, or a button onto a knob's push and back. A beep when it doesn't fit. Cmd-Z undoes it.
- custom.29: no keyboard copy and paste (nana): right-click a control in the drawing (Micro or Element) for Copy
  and Paste. Paste is greyed out when the copied control doesn't fit.
- custom.28 (nana: "never delete my presets"): the first launch of each version copies the whole Presets folder to
  Application Support/Panel Hub Custom/Preset backups/<version> <date>/ before touching any preset. Never pruned.
  Rule for every change: old preset files must keep loading (never remove an Assignment.Kind case or make a field
  required), and nothing may write over a preset file the app couldn't read.
- custom.30 (nana): one backup kept up to date instead of a new folder per version: the first launch of each version
  copies every preset file to ~/Documents/PANEL AI/backup/Panel Hub Custom/Presets, over the older copy (files are
  only added or updated there). The "Preset backups" folders custom.28 made in Application Support are left alone.
- custom.30: Shift 3 (nana): a third Shift layer like Shift 2 (Layout.shift3, Bank.shift3, Assignment.layer = 3),
  "Shift held 3" in Mapping's toolbar, Shift 3 in a Shift button's Layer switch, light "While Shift 3 is on".
  One Shift layer at a time; the last pressed wins.
- custom.31 (nana): BYPASS and DISABLE's red lights are on in the Normal layer (no Shift, Shift 2 or Shift 3 on) and
  off otherwise. Nothing else changes them (presses, modes, lights chosen in Mapping).
- custom.32 (nana: "cancel the backups, I'll take care of backups myself"): no more automatic preset backups (custom.28
  and custom.30's are gone). What stays: old preset files keep loading, a starter never writes over a file, and a
  preset that can't be read is copied to "Unreadable presets" before anything else.
- custom.33 (nana): "Window Pan / Tilt" in a ball's menu for Resolve: left/right = Pan, up/down = Tilt of the window
  selected in Resolve (Element Kb knobs 3 and 4 on the Window page, [1, 2]; the bridge opens that page first).
  Speed by the ball's sensitivity; direction by its invert switches (untested on the panel).
- custom.34 (nana: Window Pan / Tilt and Lift / Gamma / Gain move in jerks, the Mouse ball glides): the Hub socket
  had Nagle on, so the paced ball frames (one every few ms) waited for Resolve's acknowledgement of the one before
  and arrived in clumps. TCP no-delay now, and both axes of a pacer tick go in one write. Likely cause, not
  measured on nana's Mac.
