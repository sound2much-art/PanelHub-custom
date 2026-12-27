import Foundation

// Run by build.sh before every build. Uses bytes captured from the real panel and from Livegrade.
var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}
func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []; var i = s.startIndex
    while i < s.endIndex { let j = s.index(i, offsetBy: 2); out.append(UInt8(s[i..<j], radix: 16)!); i = j }
    return out
}
func cmdAndFields(_ d: Data) -> (UInt32, [UInt32]) {
    let b = [UInt8](d)
    // Custom build: typed and in steps, Swift 6.3.3 can't type-check the one-line form in reasonable time.
    let words: [UInt32] = stride(from: 4, to: b.count, by: 4).map { (i: Int) -> UInt32 in
        let hi: UInt32 = UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16
        let lo: UInt32 = UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
        return hi | lo
    }
    return (words[0], Array(words.dropFirst()))
}

// Panel reports
var buttons: UInt64 = 0
check(PanelReport.decode(hex("020010000000000000"), buttons: &buttons) == [.button(12, pressed: true)], "button press")
check(PanelReport.decode(hex("020000000000000000"), buttons: &buttons) == [.button(12, pressed: false)], "button release")
let ball = hex("0500c0ffff" + String(repeating: "00", count: 32))      // captured: left ball raw X -16384
check(PanelReport.decode(ball, buttons: &buttons) == [.move(.ballX(0), 4)], "ball X, inverted")
let ring = hex("05" + String(repeating: "00", count: 8) + "00100000" + String(repeating: "00", count: 24))
check(PanelReport.decode(ring, buttons: &buttons) == [.move(.ring(0), 1)], "ring not inverted")
let knob = hex("0620c2ffff" + String(repeating: "00", count: 60))      // captured: knob 0 raw -15840
check(PanelReport.decode(knob, buttons: &buttons) == [.move(.knob(0), -15840)], "knob raw")

// Control keys
for c in [Control.button(3), .knob(11), .ballX(2), .ballY(0), .ring(1)] { check(Control(key: c.key) == c, "key \(c.key)") }

// Hub framing
let hello = Hub.hello()
check(Array(hello.prefix(8)) == [0, 0, 0, 0x2C, 0, 0, 0, 1], "InitiateComms length + command")
var reader = HubReader()
let appDef = Data(hex("00000039") + hex("00000081000000094c6976656772616465") + hex("00000020") + Array("/Applications/Livegrade.app/defs".utf8) + hex("00000000"))
let mode = Data(hex("000000080000008500010001"))
// split in odd places to check buffering
let msgs = reader.feed(appDef.prefix(10)) + reader.feed(appDef.dropFirst(10) + mode.prefix(3)) + reader.feed(mode.dropFirst(3))
check(msgs == [.definition(name: "Livegrade", controlsPath: "/Applications/Livegrade.app/defs"), .mode(0x00010001)], "reader: \(msgs)")
check(reader.feed(Data(hex("00000004000000a5"))) == [.panelStatesRequest], "0xA5")

// controls.xml
let xml = """
<TangentWave><Modes><Mode id="0x00010001"><Name>CDL</Name></Mode></Modes><Controls><Group name="CDL">
<Parameter id="0x00033001"><Name>Offset Level</Name><Name9>Offs L</Name9><MinValue>-0.5</MinValue><MaxValue>0.5</MaxValue><StepSize>0.0001</StepSize></Parameter>
<Action id="0x200c0500"><Name>Stop</Name></Action></Group></Controls></TangentWave>
"""
let controls = AppControls.parse(Data(xml.utf8))
check(controls.parameters[0x00033001]?.step == 0.0001 && controls.parameters[0x00033001]?.name == "Offset Level", "parameter")
check(controls.actions[0x200c0500] == "Stop" && controls.modes[0x00010001] == "CDL", "action + mode")

// Mapper
let profile = Profile(app: "Livegrade", layouts: ["default": Layout(controls: [
    "ring 0": Assignment(type: .parameter, id: "0x00033001"),
    "knob 0": Assignment(type: .parameter, id: "0x00033001", sensitivity: 2, invert: true),
    "button 51": Assignment(type: .action, id: "0x200c0500"),
    "button 24": Assignment(type: .shift), "button 25": Assignment(type: .fine),
], shift: ["ring 0": Assignment(type: .reset, id: "0x00033001")])])
var m = Mapper()
var out = m.handle(.move(.ring(0), 3), profile: profile, mode: nil, controls: controls)
var (cmd, f) = cmdAndFields(out[0])
check(cmd == Hub.parameterChange && f[0] == 0x00033001 && abs(Float(bitPattern: f[1]) - Float(3 * 0.0001 * Mapper.ringBase)) < 1e-7, "ring -> ParameterChange")
out = m.handle(.move(.knob(0), 360 * 4), profile: profile, mode: nil, controls: controls)
(cmd, f) = cmdAndFields(out[0])
check(abs(Float(bitPattern: f[1]) - Float(-4 * 0.0001 * Mapper.knobBase * 2)) < 1e-7, "knob sensitivity + invert")
_ = m.handle(.button(25, pressed: true), profile: profile, mode: nil, controls: controls)
out = m.handle(.move(.ring(0), 4), profile: profile, mode: nil, controls: controls)
(cmd, f) = cmdAndFields(out[0])
check(abs(Float(bitPattern: f[1]) - Float(4 * 0.0001 * Mapper.ringBase * Mapper.fineFactor)) < 1e-7, "fine")
_ = m.handle(.button(25, pressed: false), profile: profile, mode: nil, controls: controls)
check(cmdAndFields(m.handle(.button(51, pressed: true), profile: profile, mode: nil, controls: controls)[0]).0 == Hub.actionOn, "action on")
check(cmdAndFields(m.handle(.button(51, pressed: false), profile: profile, mode: nil, controls: controls)[0]).0 == Hub.actionOff, "action off")
check(m.handle(.button(24, pressed: true), profile: profile, mode: nil, controls: controls).isEmpty, "shift sends nothing")
check(m.handle(.move(.ring(0), 1), profile: profile, mode: nil, controls: controls).isEmpty, "shifted ring: reset only on buttons")
_ = m.handle(.button(24, pressed: false), profile: profile, mode: nil, controls: controls)
check(!m.handle(.move(.ring(0), 1), profile: profile, mode: nil, controls: controls).isEmpty, "unshifted again")

let ballProfileUnit = Profile(app: "x", layouts: ["default": Layout(controls: ["ball 0 x": Assignment(type: .parameter, id: "0x00033001")])])
// Balls use Tangent Hub's fixed unit, not the step size
var bmMapper = Mapper()
let bm = bmMapper.handle(.move(.ballX(0), 2), profile: ballProfileUnit, mode: nil, controls: controls)
check(abs(Float(bitPattern: cmdAndFields(bm[0]).1[1]) - Float(2 * 1.0 * Mapper.ballRangeUnit)) < 1e-7, "ball unit: range x count")

// Separate left/right and up/down speeds
var sp = Profile(app: "x", layouts: ["default": Layout(controls: [
    "ball 0 x": Assignment(type: .parameter, id: "0x00033001"), "ball 0 y": Assignment(type: .parameter, id: "0x00033001")])])
sp.ballYSpeed = 0.25
var spm = Mapper()
let fx = Float(bitPattern: cmdAndFields(spm.handle(.move(.ballX(0), 4), profile: sp, mode: nil, controls: controls)[0]).1[1])
let fy = Float(bitPattern: cmdAndFields(spm.handle(.move(.ballY(0), 4), profile: sp, mode: nil, controls: controls)[0]).1[1])
check(abs(fy - fx * 0.25) < 1e-7, "ball Y speed")
let round = try! JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(sp))
check(round.ballYSpeed == 0.25 && round.ballXSpeed == nil, "speeds saved")

// Ring guard: ball movement right after its ring turns is ignored (custom build: a turn, 3+ counts; one count
// is a hand resting on the ring and no longer freezes the ball)
var g = Mapper()
let ballProfile = Profile(app: "x", layouts: ["default": Layout(controls: [
    "ball 0 x": Assignment(type: .parameter, id: "0x00033002"), "ring 0": Assignment(type: .parameter, id: "0x00033001"),
    "button 33": Assignment(type: .resetBall, ball: 0), "button 34": Assignment(type: .resetRing, ball: 0)])])
let t0 = Date()
_ = g.handle(.move(.ring(0), 10), profile: ballProfile, mode: nil, controls: nil, now: t0)
check(g.handle(.move(.ballX(0), 5), profile: ballProfile, mode: nil, controls: nil, now: t0.addingTimeInterval(0.1)).isEmpty, "ball muted after ring")
check(!g.handle(.move(.ballX(0), 5), profile: ballProfile, mode: nil, controls: nil, now: t0.addingTimeInterval(0.5)).isEmpty, "ball back after guard")
let resets = g.handle(.button(33, pressed: true), profile: ballProfile, mode: nil, controls: nil).map { cmdAndFields($0) }
check(resets.count == 1 && resets[0].0 == Hub.parameterReset && resets[0].1[0] == 0x00033002, "reset ball: X and Y only")
let ringResets = g.handle(.button(34, pressed: true), profile: ballProfile, mode: nil, controls: nil).map { cmdAndFields($0) }
check(ringResets.count == 1 && ringResets[0].1[0] == 0x00033001, "reset ring")
check(reader.feed(Data(hex("0000001000000082000330013e80000000000000"))) == [.value(0x00033001, 0.25)], "parameter value")

// Bindings and menus in controls.xml
let xml2 = """
<TangentWave><Controls><Group name="x"><Menu id="0x00050001"><Name>LUT</Name></Menu>
<Binding name="CDL Offset"><Member id="0x00033002"/><Member id="0x00033003"/><Member id="0x00033001"/></Binding></Group></Controls></TangentWave>
"""
let c2 = AppControls.parse(Data(xml2.utf8))
check(c2.bindings == [.init(name: "CDL Offset", members: [0x00033002, 0x00033003, 0x00033001])], "binding")
check(c2.menus[0x00050001] == "LUT", "menu")

// Editing layouts: a new mode layout copies the default, shift layer is separate
var ed = Profile(app: "x", layouts: ["default": Layout(controls: ["knob 0": Assignment(type: .parameter, id: "0x1")])])
ed.assign(Assignment(type: .action, id: "0x2"), to: "button 3", layout: "0x00010001", shift: false)
check(ed.layouts["0x00010001"]?.controls["knob 0"]?.id == "0x1" && ed.layouts["0x00010001"]?.controls["button 3"]?.id == "0x2", "mode layout copies default")
check(ed.layouts["default"]?.controls["button 3"] == nil, "default untouched")
ed.assign(Assignment(type: .reset, id: "0x1"), to: "button 0", layout: "default", shift: true)
check(ed.assignment("button 0", layout: "default", shift: true)?.type == .reset && ed.assignment("button 0", layout: "default", shift: false) == nil, "shift layer")
ed.assign(nil, to: "button 0", layout: "default", shift: true)
check(ed.layouts["default"]?.shift == nil, "empty shift layer removed")

// Element panel controls (Resolve): raw encoder counts and button presses on the announced panel IDs
var em = Mapper()
let ep = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "ring 1": Assignment(type: .element, panel: "tk", number: 5), "button 33": Assignment(type: .element, panel: "tk", number: 6)])])
let enc = cmdAndFields(em.handle(.move(.ring(1), 3), profile: ep, mode: nil, controls: nil)[0])
check(enc.0 == Hub.encoderChange && enc.1[0] == 0x000C0001 && enc.1[1] == 5 && Float(bitPattern: enc.1[2]) == 24, "element encoder (ring x8)")
// knob: whole counts only, fractions carried over (360 raw = 1 Micro count = 0.25 Element count)
let kp = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: ["knob 0": Assignment(type: .element, panel: "kb", number: 0)])])
var km = Mapper()
check(km.handle(.move(.knob(0), 360 * 3), profile: kp, mode: nil, controls: nil).isEmpty, "knob fraction held back")
let k1 = km.handle(.move(.knob(0), 360), profile: kp, mode: nil, controls: nil)
check(k1.count == 1 && Float(bitPattern: cmdAndFields(k1[0]).1[2]) == 1, "knob fractions add up to a whole count")
let down = cmdAndFields(em.handle(.button(33, pressed: true), profile: ep, mode: nil, controls: nil)[0])
check(down.0 == Hub.buttonDown && down.1 == [0x000C0001, 6], "element button down")
check(cmdAndFields(em.handle(.button(33, pressed: false), profile: ep, mode: nil, controls: nil)[0]).0 == Hub.buttonUp, "element button up")
check(Hub.panels.map(\.id) == [0x000C0001, 0x000D0001, 0x000E0001, 0x000F0001], "panel IDs like the real Hub")

// Colour wheels and combos
let xml3 = """
<TangentWave><Controls><Group name="x">
<Parameter id="0x20033002"><Name>Lift Hue</Name></Parameter>
<Binding name="Lift"><Member id="0x20033002"/><Member id="0x20033003"/><Member id="0x20033001"/></Binding>
<Binding name="Gamma"><Member id="0x20033012"/><Member id="0x20033013"/><Member id="0x20033011"/></Binding>
<Binding name="Gain"><Member id="0x20033022"/><Member id="0x20033023"/><Member id="0x20033021"/></Binding>
<Binding name="CDL Offset"><Member id="0x00033002"/><Member id="0x00033003"/><Member id="0x00033001"/></Binding>
</Group></Controls></TangentWave>
"""
let c3 = AppControls.parse(Data(xml3.utf8))
check(c3.combos.map(\.title) == ["CDL: Lift / Gamma / Gain"], "only complete combos offered: \(c3.combos.map(\.title))")
var wp = Profile(app: "x", layouts: ["default": Layout(controls: ["ball 0 x": Assignment(type: .parameter, id: "0x1", sensitivity: 2)])])
wp.assignWheel(c3.bindings[0], ball: 0, withRing: false, layout: "default", shift: false, names: c3.parameters)
check(wp.assignment("ball 0 x", layout: "default", shift: false)?.id == "0x20033002"
      && wp.assignment("ball 0 x", layout: "default", shift: false)?.sensitivity == 2
      && wp.assignment("ball 0 x", layout: "default", shift: false)?.name == "Lift Hue", "wheel X keeps sensitivity")
check(wp.assignment("ball 0 y", layout: "default", shift: false)?.id == "0x20033003", "wheel Y")
check(wp.assignment("ring 0", layout: "default", shift: false) == nil, "ring untouched without withRing")
for (b, w) in c3.combos[0].wheels.enumerated() { wp.assignWheel(w, ball: b, withRing: true, layout: "default", shift: false, names: c3.parameters) }
check(wp.assignment("ring 2", layout: "default", shift: false)?.id == "0x20033021", "combo sets rings")

// Resolve packs several display lines into one frame (bytes from the Ripple recording)
var dr = HubReader()
let line0 = "000000a1000c0001000000000000000000000000000000" + "20" + String(repeating: "20", count: 32)
let line2 = "000000a1000c000100000000000000020000000000000005" + "4461566e63"
let lines = dr.feed(Data(hex(String(format: "%08x", (line0.count + line2.count) / 2) + line0 + line2)))
check(lines == [.displayWrite(panel: 0x000C0001, display: 0, line: 0, text: String(repeating: " ", count: 32)),
                .displayWrite(panel: 0x000C0001, display: 0, line: 2, text: "DaVnc")], "several commands per frame: \(lines)")

// Acceleration: steady by default, faster moves count for more
check(Mapper.boost(9, nil) == 1 && Mapper.boost(9, 0.5) == 3 && Mapper.boost(0.2, 1) == 1 && Mapper.boost(1, 2) == 1 && Mapper.boost(5, 2) == 25, "acceleration curve")
var am = Mapper()
var ap = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: ["ring 2": Assignment(type: .element, panel: "mf", number: 2)])])
ap.layouts["default"]?.controls["ring 2"]?.acceleration = 1
let fast = Float(bitPattern: cmdAndFields(am.handle(.move(.ring(2), 4), profile: ap, mode: nil, controls: nil)[0]).1[2])
check(fast == 4 * 8 * 4, "accelerated element encoder")

// custom.21: whether Resolve plays, from the Mf display's timecode
check(PlayWatch.position("  01:00:12:05  ") == 361205 && PlayWatch.position("00:59:59;29") == 359_929
      && PlayWatch.position("Menu A") == nil, "timecode positions")
var pw = PlayWatch()
for i in 0..<6 { pw.timecode(String(format: "01:00:00:%02d", i), at: 10 + Double(i) * 0.04) }
check(pw.direction(at: 10.22) == 1, "timecode rising every 40 ms: playing forward")
check(pw.direction(at: 10.6) == nil, "timecode still for 0.4 s: stopped")
var pwBack = PlayWatch()
for i in 0..<4 { pwBack.timecode(String(format: "01:00:00:%02d", 20 - i), at: 10 + Double(i) * 0.04) }
check(pwBack.direction(at: 10.13) == -1, "falling timecode: playing in reverse")
var pwOne = PlayWatch()
pwOne.timecode("01:00:00:00", at: 10); pwOne.timecode("01:00:05:00", at: 10.04)
check(pwOne.direction(at: 10.05) == nil, "one jump (a click on the timeline): not playing")
var pwJog = PlayWatch()
pwJog.ignoreUntil = 11
for i in 0..<6 { pwJog.timecode(String(format: "01:00:00:%02d", i), at: 10 + Double(i) * 0.04) }
check(pwJog.direction(at: 10.22) == nil, "the wheel's own jog isn't playback")

// custom.26: a preset with a kind this build doesn't know still loads (custom.23's menuToggle stopped nana's loading)
let oldPreset = """
{"app": "DaVinci Resolve", "layouts": {"default": {"controls": {
  "b1": {"type": "menuToggle", "menuPath": ["Workspace", "Switch to Page", "Color"], "menuPath2": ["Workspace", "Switch to Page", "Edit"]},
  "b2": {"type": "menuToggle", "menuPath": ["Trim", "Selection Mode"], "menuPath2": ["Trim", "Trim Edit Mode"]},
  "b3": {"type": "someLaterKind"}, "b4": {"type": "keys"}},
  "shift": {"b5": {"type": "menuToggle", "menuPath": ["Trim", "Selection Mode"]}}}}}
"""
if var oldP = try? JSONDecoder().decode(Profile.self, from: Data(oldPreset.utf8)) {
    oldP.migrateMenuToggles()
    let oldC: [String: Assignment] = oldP.layouts["default"]?.controls ?? [:]
    let oldS: [String: Assignment] = oldP.layouts["default"]?.shift ?? [:]
    let oldKinds: [Assignment.Kind?] = [oldC["b1"]?.type, oldC["b2"]?.type, oldS["b5"]?.type, oldC["b3"]?.type, oldC["b4"]?.type]
    let wantKinds: [Assignment.Kind?] = [.pageToggle, .trimToggle, .trimToggle, .menuItem, .keys]
    check(oldKinds == wantKinds, "old and unknown kinds load: menuToggle -> page / trim toggle, unknown -> nothing chosen")
    check(oldC["b1"]?.menuPath == nil, "the old toggle's menu paths are dropped")
} else {
    check(false, "a preset with custom.23's menuToggle loads")
}

// Transport wheel while Resolve plays: each step goes Stop, jog, Play the same way, with no wait (custom.25)
func cmds(_ d: [Data]) -> [UInt32] { d.map { cmdAndFields($0).0 } }
func mfButton(_ d: [Data]) -> UInt32? { d.first.map { cmdAndFields($0).1.last ?? 0 } }
func lastButton(_ d: [Data]) -> UInt32? { d.last.map { cmdAndFields($0).1.last ?? 0 } }
let stopJogPlay: [UInt32] = [Hub.buttonDown, Hub.buttonUp, Hub.encoderChange, Hub.buttonDown, Hub.buttonUp]
var tm = Mapper()
let tStart = Date()
tm.resolvePlaying = 1
let playTurn = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart)
check(cmds(playTurn) == stopJogPlay && mfButton(playTurn) == 14 && lastButton(playTurn) == 15,
      "playing: Stop (Mf 14), the jog, Play (Mf 15) at once")
tm.resolvePlaying = nil  // the timecode of our own jog isn't read as playback: the turn keeps its state
let sameTurn = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart.addingTimeInterval(0.05))
check(cmds(sameTurn) == stopJogPlay, "same turn: every step plays on")
let againTurn = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart.addingTimeInterval(0.9))
check(lastButton(againTurn) == 15, "a new turn right after: we know it plays")
let stoppedTurn = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart.addingTimeInterval(5))
check(cmds(stoppedTurn) == [Hub.encoderChange], "stopped: just the jog, no Stop, no Play")
tm.resolvePlaying = 1
_ = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart.addingTimeInterval(10))
tm.resolvePlaying = nil
tm.playStopped()  // Stop pressed (or K / Space) right after
let afterStop = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart.addingTimeInterval(10.5))
check(cmds(afterStop) == [Hub.encoderChange], "stopped by hand right after: no Play")
tm.resolvePlaying = -1
let reverseTurn = tm.handle(.move(.ring(2), 1), profile: ap, mode: nil, controls: nil, now: tStart.addingTimeInterval(20))
check(mfButton(reverseTurn) == 14 && lastButton(reverseTurn) == 13, "playing in reverse: plays on in reverse (Mf 13)")
check(tm.transportPresses.suffix(2) == [14, 13], "the mapper reports its Stop and Play: \(tm.transportPresses)")

// custom.22: highlighted timecode (high bit set), and the play state from presses until the timecode shows playback
let highlightedChars: [Character] = "01:00:12:05".unicodeScalars.map { Character(Unicode.Scalar(UInt8($0.value) | 0x80)) }
let highlighted = String(highlightedChars)
check(PlayWatch.position(highlighted) == 361205, "highlighted timecode")
var ps = PlayState()
ps.press(15)
check(ps.direction(at: 1) == 1, "Play pressed: playing")
ps.press(14)
check(ps.direction(at: 1) == nil, "Stop pressed: stopped")
ps.key(49)
let afterSpace = ps.direction(at: 1)
ps.key(49)
let afterSpace2 = ps.direction(at: 1)
ps.key(38)
check(afterSpace == 1 && afterSpace2 == nil && ps.direction(at: 1) == -1, "Space toggles, J plays in reverse")
for i in 0..<6 { ps.timecode(String(format: "01:00:00:%02d", i), key: "mf 1 0", at: 10 + Double(i) * 0.04) }
check(ps.direction(at: 10.22) == 1, "timecode playing forward wins over the presses")
check(ps.direction(at: 12) == nil, "timecode shown playback once: trusted, now stopped")

// custom.23: a button toggles between two menu commands (Color / Edit page, Selection / Trim mode in Resolve)
let resolveMenus: [[String]] = [["Edit", "Undo"], ["Trim", "Selection Mode"], ["Trim", "Trim Edit Mode"], ["Trim", "Dynamic Trim Mode"],
                                ["Workspace", "Switch to Page", "Media"], ["Workspace", "Switch to Page", "Edit"],
                                ["Workspace", "Switch to Page", "Color"], ["Color", "Nodes", "Add Serial"]]
let pagesPair = ResolveMenus.toggle("pages", in: resolveMenus)
let trimPair = ResolveMenus.toggle("trim", in: resolveMenus)
check(pagesPair?.first == ["Workspace", "Switch to Page", "Color"] && pagesPair?.second == ["Workspace", "Switch to Page", "Edit"],
      "Color / Edit page found: \(String(describing: pagesPair))")
check(trimPair?.first == ["Trim", "Selection Mode"] && trimPair?.second == ["Trim", "Trim Edit Mode"], "Selection / Trim found")
check(ResolveMenus.toggle("trim", in: [["File", "Save"]]) == nil, "not in the menus: nothing")
var mt = Mapper()
let mtp = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 5": Assignment(type: .pageToggle), "button 6": Assignment(type: .trimToggle)])])
for pressed in [true, false, true, false, true] { _ = mt.handle(.button(5, pressed: pressed), profile: mtp, mode: nil, controls: nil) }
_ = mt.handle(.button(6, pressed: true), profile: mtp, mode: nil, controls: nil)
let toggleSides: [String] = mt.menuToggles.map { "\($0.which) \($0.firstNext)" }
check(toggleSides == ["pages true", "pages false", "pages true", "trim true"], "toggles alternate, each its own: \(toggleSides)")
check(ResolveMenus.keys("pages").first.code == 22 && ResolveMenus.keys("trim").second.code == 17, "fallback keys: Shift-6 Color, T Trim")

// Resolve pages: labels split into columns, and switching to an action's page before sending it
for (line, want) in [("  Sizing    Primary      Log    ", ["Sizing", "Primary", "Log"]),
                     ("   Node    Primary Adj          ", ["Node", "Primary Adj", ""]),
                     ("Base Mem  Auto Color Switch TL  ", ["Base Mem", "Auto Color", "Switch TL"]),
                     ("Base Mem Reset        Cursor On ", ["Base Mem Reset", "", "Cursor On"]),
                     ("Saturation    Hue  Master Offset", ["Saturation", "Hue", "Master Offset"]),
                     ("En/Dis All En/Dis Node Del Node ", ["En/Dis All", "En/Dis Node", "Del Node"]),
                     (" Add Ser.   Add Par.   Add Lay. ", ["Add Ser.", "Add Par.", "Add Lay."]),
                     ("  \u{FFFD}\u{FFFD}\u{FFFD}     Lum Lift            ", ["", "Lum Lift", ""])] {
    check(ResolveNav.columns(line) == want, "columns of '\(line)': \(ResolveNav.columns(line))")
}
var pm = Mapper()
let pp = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "knob 9": Assignment(type: .element, panel: "kb", number: 6, page: [0, 1]), "button 26": Assignment(type: .element, panel: "bt", number: 0)])])
let first = pm.handle(.move(.knob(9), 360 * 8), profile: pp, mode: nil, controls: nil).map { cmdAndFields($0) }
check(first.map(\.0) == [Hub.buttonDown, Hub.buttonUp, Hub.buttonDown, Hub.buttonUp, Hub.encoderChange]
      && first[0].1[1] == 12 && first[2].1[1] == 1, "switch to page [0, 1], then the knob: \(first.map { $0.1 })")
check(pm.handle(.move(.knob(9), 360 * 8), profile: pp, mode: nil, controls: nil).count == 1, "already on the page: knob only")
_ = pm.handle(.button(26, pressed: true), profile: pp, mode: nil, controls: nil)  // a plain Bt press: page unknown again
check(pm.handle(.move(.knob(9), 360 * 8), profile: pp, mode: nil, controls: nil).count == 5, "page switched again after a Bt press")

// "Open page" = just the page switch
var om = Mapper()
let op = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: ["button 27": Assignment(type: .element, panel: "bt", page: [1, 2])])])
let opened = om.handle(.button(27, pressed: true), profile: op, mode: nil, controls: nil).map { cmdAndFields($0).1[1] }
check(opened == [12, 12, 13, 13, 2, 2], "open page [1, 2]: home, next main page, page button: \(opened)")
check(om.handle(.button(27, pressed: false), profile: op, mode: nil, controls: nil).isEmpty, "open page release sends nothing")

// Mf keys 0-11 select their Mf menu first: Menu B (page [1]) = Mf 18, Menu A = Mf 12; transport keys don't
var mfm = Mapper()
let mfp = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 43": Assignment(type: .element, panel: "mf", number: 9, page: [1]), "button 45": Assignment(type: .element, panel: "mf", number: 0),
    "button 50": Assignment(type: .element, panel: "mf", number: 15)])])
let mfPress = { (b: Int) in mfm.handle(.button(b, pressed: true), profile: mfp, mode: nil, controls: nil).map { cmdAndFields($0) } }
check(mfPress(43).map { $0.1[1] } == [18, 18, 9] && mfPress(43)[0].1[0] == Hub.panelID("mf"), "Menu B, then Prev Node")
check(mfPress(45).map { $0.1[1] } == [12, 12, 0], "Menu A, then Prev Frame")
check(mfPress(50).map { $0.1[1] } == [15], "Play Forward: no menu")
check(mfm.handle(.button(43, pressed: false), profile: mfp, mode: nil, controls: nil).count == 1, "release: just the key")

// Keyboard shortcuts
let cmdS = Shortcut(code: 1, mods: 1 << 20, label: "⌘S"), right = Shortcut(code: 124, mods: 0, label: "→"), left = Shortcut(code: 123, mods: 0, label: "←")
var keyProfile = Profile(app: "Finder", layouts: ["default": Layout(controls: [
    "button 30": Assignment(type: .keys, keys: [cmdS]), "button 24": Assignment(type: .shift),
    "knob 3": Assignment(type: .keys, keys: [right, left]), "ring 1": Assignment(type: .keys, keys: [right, left]),
    "ball 0 x": Assignment(type: .keys, keys: [right, left]),
], shift: ["button 30": Assignment(type: .keys, keys: [right])])], bundleID: "com.apple.finder")
var keyMapper = Mapper()
_ = keyMapper.handle(.button(30, pressed: true), profile: keyProfile, mode: nil, controls: nil)
_ = keyMapper.handle(.button(24, pressed: true), profile: keyProfile, mode: nil, controls: nil)   // Shift while ⌘S is held
_ = keyMapper.handle(.button(30, pressed: false), profile: keyProfile, mode: nil, controls: nil)
check(keyMapper.keyPresses == [KeyPress(shortcut: cmdS, down: true), KeyPress(shortcut: cmdS, down: false)], "button key follows press, released as pressed")
keyMapper.keyPresses = []
_ = keyMapper.handle(.button(24, pressed: false), profile: keyProfile, mode: nil, controls: nil)
_ = keyMapper.handle(.move(.knob(3), 360 * 100), profile: keyProfile, mode: nil, controls: nil)
check(keyMapper.keyPresses.isEmpty, "knob: under one key's worth sends nothing")
_ = keyMapper.handle(.move(.knob(3), 360 * 30), profile: keyProfile, mode: nil, controls: nil)
check(keyMapper.keyPresses == [KeyPress(shortcut: right, down: true), KeyPress(shortcut: right, down: false)], "knob: remainder adds up to one key")
keyMapper.keyPresses = []
_ = keyMapper.handle(.move(.ring(1), -25), profile: keyProfile, mode: nil, controls: nil)
check(keyMapper.keyPresses.count == 4 && keyMapper.keyPresses[0].shortcut == left, "ring backwards: two left keys")
keyMapper.keyPresses = []
_ = keyMapper.handle(.move(.ballX(0), 500), profile: keyProfile, mode: nil, controls: nil)
check(keyMapper.keyPresses.isEmpty, "balls never send keys")
_ = keyMapper.handle(.button(30, pressed: true), profile: keyProfile, mode: nil, controls: nil)
keyMapper.releaseKeys()
check(keyMapper.keyPresses.last == KeyPress(shortcut: cmdS, down: false), "releaseKeys lets go of held keys")
check(keyProfile.keyboardOnly && !profile.keyboardOnly, "keyboard-only presets")

// A button pressed in the Shift layer is released there, even after Shift was let go first
let actionProfile = Profile(app: "Livegrade", layouts: ["default": Layout(controls: [
    "button 24": Assignment(type: .shift), "button 30": Assignment(type: .action, id: "0x00000001"),
], shift: ["button 30": Assignment(type: .action, id: "0x00000002")])])
var actionMapper = Mapper()
_ = actionMapper.handle(.button(24, pressed: true), profile: actionProfile, mode: nil, controls: nil)
let on = actionMapper.handle(.button(30, pressed: true), profile: actionProfile, mode: nil, controls: nil).map(cmdAndFields)
_ = actionMapper.handle(.button(24, pressed: false), profile: actionProfile, mode: nil, controls: nil)
let off = actionMapper.handle(.button(30, pressed: false), profile: actionProfile, mode: nil, controls: nil).map(cmdAndFields)
check(on.first?.1 == [2] && off.first?.0 == Hub.actionOff && off.first?.1 == [2], "shifted action released as pressed: \(on) \(off)")

// LEDs and Shift / Fine toggle
let ledProfile = Profile(app: "Livegrade", layouts: ["default": Layout(controls: [
    "button 24": Assignment(type: .shift), "button 25": Assignment(type: .fine, toggle: true),
    "button 29": Assignment(type: .mode, id: "0x00010001"), "button 30": Assignment(type: .action, id: "0x200c0500"),
])])
var ledMapper = Mapper()
func bit(_ b: Int) -> UInt64 { 1 << UInt64(PanelReport.ledBit[b]!) }
let red = Mapper.redLEDs  // custom.31: BYPASS and DISABLE lit in the normal layer
check(red == bit(20) | bit(21), "the red lights are BYPASS and DISABLE")
check(ledMapper.leds(profile: ledProfile, mode: 0x00010001) == bit(29) | red, "mode button lit for the current mode")
check(ledMapper.leds(profile: ledProfile, mode: 0x00010002) == red, "other mode: off")
_ = ledMapper.handle(.button(24, pressed: true), profile: ledProfile, mode: nil, controls: nil)
check(ledMapper.leds(profile: ledProfile, mode: nil) == bit(24) && ledMapper.shiftHeld == 1, "held shift lit, the red lights off")
_ = ledMapper.handle(.button(24, pressed: false), profile: ledProfile, mode: nil, controls: nil)
_ = ledMapper.handle(.button(25, pressed: true), profile: ledProfile, mode: nil, controls: nil)
_ = ledMapper.handle(.button(25, pressed: false), profile: ledProfile, mode: nil, controls: nil)
check(ledMapper.leds(profile: ledProfile, mode: nil) == bit(25) | red && ledMapper.fineHeld == 1, "toggled fine stays on and lit")
_ = ledMapper.handle(.button(25, pressed: true), profile: ledProfile, mode: nil, controls: nil)
_ = ledMapper.handle(.button(25, pressed: false), profile: ledProfile, mode: nil, controls: nil)
check(ledMapper.fineHeld == 0 && ledMapper.leds(profile: ledProfile, mode: nil) == red, "second press turns fine off")
_ = ledMapper.handle(.button(30, pressed: true), profile: ledProfile, mode: nil, controls: nil)
check(ledMapper.leds(profile: ledProfile, mode: nil) == bit(30) | red, "LED button lit while pressed")
// custom.31: pressing BYPASS or a light chosen for it doesn't change the red lights; any Shift layer turns them off
var redMapper = Mapper()
var redProfile = ledProfile
redProfile.lights = ["button 20": "off"]
_ = redMapper.handle(.button(21, pressed: true), profile: redProfile, mode: nil, controls: nil)
check(redMapper.leds(profile: redProfile, mode: nil) & red == red, "normal layer: both red lights on, whatever else")
redMapper.shift3Held = 1
check(redMapper.leds(profile: redProfile, mode: nil) & red == 0, "Shift 3 on: red lights off")
redMapper.shift3Held = 0

// Menu command: a press queues the menu path for the app; release does nothing
var mm = Mapper()
let mp = Profile(app: "Livegrade", layouts: ["default": Layout(controls: ["button 22": Assignment(type: .menuItem, menuPath: ["View", "Show Scopes"])])])
check(mm.handle(.button(22, pressed: true), profile: mp, mode: nil, controls: nil).isEmpty && mm.menuPresses == [["View", "Show Scopes"]], "menu command queued")
mm.menuPresses = []
_ = mm.handle(.button(22, pressed: false), profile: mp, mode: nil, controls: nil)
check(mm.menuPresses.isEmpty, "menu command: nothing on release")

// Stream Deck action: a press queues it (id and name) for StreamDeckMCP; release does nothing
var sdm = Mapper()
let sda = Assignment(type: .streamDeck, id: "4253f3ab-6e9d-423a-9fa8-2cee9d2d9c29", name: "Website")
let sdp = Profile(app: "Livegrade", layouts: ["default": Layout(controls: ["button 22": sda])])
check(sdm.handle(.button(22, pressed: true), profile: sdp, mode: nil, controls: nil).isEmpty && sdm.streamDeckPresses == [sda], "Stream Deck action queued")
sdm.streamDeckPresses = []
_ = sdm.handle(.button(22, pressed: false), profile: sdp, mode: nil, controls: nil)
check(sdm.streamDeckPresses.isEmpty, "Stream Deck action: nothing on release")

// Fine speed per preset
var fineProfile = ledProfile
fineProfile.fineSpeed = 0.1
fineProfile.layouts["default"]?.controls["ring 0"] = Assignment(type: .parameter, id: "0x00033001")
var fineMapper = Mapper()
_ = fineMapper.handle(.button(25, pressed: true), profile: fineProfile, mode: nil, controls: controls)  // toggle on
let fineMsg = fineMapper.handle(.move(.ring(0), 10), profile: fineProfile, mode: nil, controls: controls)
check(abs(Float(bitPattern: cmdAndFields(fineMsg[0]).1[1]) - Float(10 * 0.0001 * Mapper.ringBase * 0.1)) < 1e-7, "fine uses the preset's speed")

// run(): one assignment without a layout (Stream Deck); nudge
var runMapper = Mapper(), handleMapper = Mapper()
let ringA = Assignment(type: .parameter, id: "0x00033001")
let ringProfile = Profile(app: "Livegrade", layouts: ["default": Layout(controls: ["ring 0": ringA])])
check(runMapper.run(ringA, event: .move(.ring(0), 3), profile: ringProfile, controls: controls)
      == handleMapper.handle(.move(.ring(0), 3), profile: ringProfile, mode: nil, controls: controls), "run = handle")
let range = controls.parameters[0x00033001].map { $0.max - $0.min } ?? 1
let up = runMapper.run(Assignment(type: .parameter, id: "0x00033001", nudge: 2), event: .button(0, pressed: true), profile: ringProfile, controls: controls)
check(up.count == 1 && abs(Float(bitPattern: cmdAndFields(up[0]).1[1]) - Float(range * 0.02)) < 1e-6, "nudge +2% of range")
let nudgeDown = runMapper.run(Assignment(type: .parameter, id: "0x00033001", nudge: -1), event: .button(0, pressed: true), profile: ringProfile, controls: controls)
check(Float(bitPattern: cmdAndFields(nudgeDown[0]).1[1]) < 0, "negative nudge goes down")
check(runMapper.run(Assignment(type: .parameter, id: "0x00033001", nudge: 2), event: .button(0, pressed: false), profile: ringProfile, controls: controls).isEmpty, "nudge only on press")

// Speed button: toggles a wheel's ball and ring speed, lights its LED, leaves other wheels alone
let speedProfile = Profile(app: "Livegrade", layouts: ["default": Layout(controls: [
    "ring 0": ringA, "ring 1": ringA,
    "button 24": Assignment(type: .speed, ball: 0, toggle: true, speed: 3)])])
var speedMapper = Mapper()
func ringInc(_ r: Int) -> Float { Float(bitPattern: cmdAndFields(speedMapper.handle(.move(.ring(r), 10), profile: speedProfile, mode: nil, controls: controls)[0]).1[1]) }
let plain = ringInc(0)
_ = speedMapper.handle(.button(24, pressed: true), profile: speedProfile, mode: nil, controls: controls)
_ = speedMapper.handle(.button(24, pressed: false), profile: speedProfile, mode: nil, controls: controls)
check(abs(ringInc(0) - plain * 3) < 1e-6, "speed x3 on its wheel")
check(abs(ringInc(1) - plain) < 1e-6, "other wheel unchanged")
check(speedMapper.leds(profile: speedProfile, mode: nil) == 1 << 4 | Mapper.redLEDs, "speed LED on")
_ = speedMapper.handle(.button(24, pressed: true), profile: speedProfile, mode: nil, controls: controls)
check(abs(ringInc(0) - plain) < 1e-6, "second press: back to normal")

// Starter profile parses and names real controls
for starter in ["Livegrade", "Silverstack"] {
let starterURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)  // build.sh runs from the project root
    .appendingPathComponent("Resources/Profiles/\(starter).json")
if let d = try? Data(contentsOf: starterURL), let p = try? JSONDecoder().decode(Profile.self, from: d) {
    let keys = p.layouts["default"]?.controls.keys ?? [:].keys
    check(keys.allSatisfy { Control(key: $0) != nil }, "starter keys valid")
    check(p.layouts["default"]?.controls.values.allSatisfy { $0.type == .shift || $0.type == .fine || $0.ball != nil || $0.tangentID != nil || $0.number != nil } == true, "starter IDs")
} else { check(false, "starter profile at \(starterURL.path)") }
}

// Element panels (captured 8 Dec 2026, see CLAUDE.md)
var eb: UInt32 = 0
check(ElementReport.decode(hex("010000" + String(repeating: "00", count: 12)), panel: .bt, buttons: &eb)
      == [ElementEvent(panel: .bt, kind: .button(0, pressed: true))], "Element button press")
check(ElementReport.decode(hex("000000" + String(repeating: "00", count: 12)), panel: .bt, buttons: &eb)
      == [ElementEvent(panel: .bt, kind: .button(0, pressed: false))], "Element button release")
check(ElementReport.decode(hex("000010" + String(repeating: "00", count: 12)), panel: .mf, buttons: &eb)
      == [ElementEvent(panel: .mf, kind: .button(20, pressed: true))], "Element button 20 (third byte)")
eb = 0
check(ElementReport.decode(hex("000000" + "eb" + "ea" + String(repeating: "00", count: 10)), panel: .mf, buttons: &eb)
      == [ElementEvent(panel: .mf, kind: .encoder(0, delta: -21)), ElementEvent(panel: .mf, kind: .encoder(1, delta: -22))], "Mf ball deltas signed")
check(ElementReport.decode(hex("000000" + String(repeating: "00", count: 11) + "25"), panel: .kb, buttons: &eb)
      == [ElementEvent(panel: .kb, kind: .encoder(11, delta: 37))], "Kb knob 11")
let tkLine = ElementReport.line(display: 0, line: 2, ElementReport.bytes(ElementReport.centred("DaVinci Resolve")))
check(tkLine.count == 37 && tkLine.prefix(4) == [1, 0, 2, 0], "display line header")
check(Array(tkLine.dropFirst(4)) == hex("202020202020202020446156696e6369205265736f6c7665202020202020202020"), "display line matches Tangent Hub's")
check(ElementReport.line(display: 1, line: 4, Array(repeating: 0x41, count: 40)).count == 37, "long lines cut to 33")
check(ElementPanel(hubID: 0x000F0001) == .bt && ElementPanel(hubID: 0x000C0002) == nil, "panel from Hub ID")
// Resolve's highlighted page title survives as bytes (captured "Menu A" in high-bit characters)
var title = Data([0, 0, 0, 0xA1, 0, 0x0D, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0xA0, 0xCD, 0xE5, 0xEE])
title.insert(contentsOf: [0, 0, 0, UInt8(title.count)], at: 0)
var tr = HubReader()
if case .displayWrite(_, _, _, let t)? = tr.feed(title).first { check(ElementReport.bytes(t) == [0xA0, 0xCD, 0xE5, 0xEE], "high-bit text kept") }
else { check(false, "display write parsed") }

// Element presets (phase 2): Element controls on the Micro's names, its own counts back when mapped to itself
check(ElementMap.event(ElementEvent(panel: .kb, kind: .button(3, pressed: true))) == .button(3, pressed: true), "Kb push = knob push")
check(ElementMap.event(ElementEvent(panel: .bt, kind: .button(12, pressed: true))) == .button(112, pressed: true), "Bt A")
check(ElementMap.event(ElementEvent(panel: .tk, kind: .encoder(5, delta: -3))) == .move(.ring(1), -3), "Tk middle ring")
check(ElementMap.event(ElementEvent(panel: .mf, kind: .encoder(1, delta: 2))) == .move(.ballY(3), 2), "Mf ball Y")
check(ElementMap.event(ElementEvent(panel: .mf, kind: .encoder(5, delta: 2))) == nil, "unused Mf encoder")
for (c, p, n) in [(Control.button(305), ElementPanel.mf, 5), (.button(207), .tk, 7), (.knob(11), .kb, 11),
                  (.ballX(2), .tk, 6), (.ring(3), .mf, 2), (.button(13), .kb, 13)] {
    check(ElementMap.source(c).map { $0.panel == p && $0.number == n } == true, "source of \(c)")
}
var eProf = Profile(app: "DaVinci Resolve", layouts: ["default": Layout()], panel: Profile.element)
check(eProf.storeKey == "DaVinci Resolve (Element)", "Element store key")
eProf.assign(Assignment(type: .element, panel: "kb", number: 4), to: "knob 1", layout: "default", shift: false)
eProf.assign(Assignment(type: .element, panel: "tk", number: 8), to: "ring 3", layout: "default", shift: false)
eProf.assign(Assignment(type: .shift, toggle: true), to: "button 112", layout: "default", shift: false)
eProf.assign(Assignment(type: .element, panel: "mf", number: 2, name: "Transport wheel"), to: "knob 1", layout: "default", shift: true)
var eMap = Mapper(); eMap.element = true
func encoderCount(_ d: [Data]) -> Float? {
    guard let f = d.last, f.count >= 20 else { return nil }
    return Float(bitPattern: UInt32(f[16]) << 24 | UInt32(f[17]) << 16 | UInt32(f[18]) << 8 | UInt32(f[19]))
}
check(encoderCount(eMap.handle(.move(.knob(1), 7), profile: eProf, mode: nil, controls: nil)) == 7, "Kb knob to Kb knob: same counts")
check(encoderCount(eMap.handle(.move(.ring(3), -16), profile: eProf, mode: nil, controls: nil)) == -16, "Mf ring to Tk ring: same counts")
check(!eMap.handles(.move(.knob(2), 3), profile: eProf, mode: nil) && eMap.handles(.move(.knob(1), 3), profile: eProf, mode: nil), "only remapped controls")
check(eMap.handles(.button(112, pressed: true), profile: eProf, mode: nil), "Shift key handled")
_ = eMap.handle(.button(112, pressed: true), profile: eProf, mode: nil, controls: nil)
check(eMap.shiftHeld == 1 && eMap.handles(.button(112, pressed: false), profile: eProf, mode: nil), "Element Shift on, release handled")
let shifted = eMap.handle(.move(.knob(1), 5), profile: eProf, mode: nil, controls: nil)
check(shifted.count == 1 && shifted[0][9] == 0x0D && shifted[0][15] == 2 && encoderCount(shifted) == 5, "Shift layer on the Element: Mf encoder")
check(!eMap.handles(.button(105, pressed: true), profile: eProf, mode: nil), "unmapped Bt button passes through")
// Display slots: a remapped name replaces its column only
let resolveLine = [UInt8(0x20)] + ElementReport.bytes("Saturation    Hue  Master Offset")
let relabelled = ElementMap.relabel(resolveLine, [1: "Transport wheel"])
check(String(decoding: relabelled, as: UTF8.self) == " Saturation Transport ster Offset", "relabel: \(String(decoding: relabelled, as: UTF8.self))")
check(ElementMap.short("Primary · Saturation") == "Saturation" && ElementMap.slot(.kb, row: 2, column: 1) == .knob(7), "slot names")

// Several panels of one kind: unit 2 numbered past unit 1, and back
check(ElementMap.event(ElementEvent(panel: .bt, kind: .button(4, pressed: true), unit: 2)) == .button(1104, pressed: true), "Bt 2 key")
check(ElementMap.event(ElementEvent(panel: .kb, kind: .encoder(3, delta: 1), unit: 2)) == .move(.knob(15), 1), "Kb 2 knob")
check(ElementMap.event(ElementEvent(panel: .mf, kind: .encoder(2, delta: 1), unit: 2)) == .move(.ring(7), 1), "Mf 2 ring")
check(ElementMap.source(.knob(15)).map { $0.panel == .kb && $0.unit == 2 && $0.number == 3 } == true, "Kb 2 knob source")
check(ElementMap.source(.ballY(5)).map { $0.panel == .tk && $0.unit == 2 && $0.number == 4 } == true, "Tk 2 middle ball Y source")
check(ElementMap.push(ofKnob: 15) == .button(1003) && ElementMap.push(ofKnob: 4) == .button(4), "knob pushes")
check(ElementMap.slot(.bt, unit: 2, row: 1, column: 0) == .button(1103), "Bt 2 display slot")

// Banks: a bank button moves its group; bank 2 falls back to bank 1 for what it leaves alone
var bankProf = Profile(app: "Bankless", layouts: ["default": Layout(controls: [
    "button 20": Assignment(type: .bank, step: 1, group: "knobs"),
    "knob 0": Assignment(type: .action, id: "0x00000001"),
    "knob 1": Assignment(type: .action, id: "0x00000002"),
])])
check(bankProf.addBank(layout: "default") == 2, "add bank")
bankProf.assign(Assignment(type: .action, id: "0x00000009"), to: "knob 0", layout: "default", shift: false, bank: 2)
let bankLayout = bankProf.layouts["default"]!
var bankMap = Mapper()
check(bankMap.assignment(.knob(0), layout: bankLayout)?.id == "0x00000001", "bank 1 at first")
_ = bankMap.handle(.button(20, pressed: true), profile: bankProf, mode: nil, controls: nil)
_ = bankMap.handle(.button(20, pressed: false), profile: bankProf, mode: nil, controls: nil)
check(bankMap.lastBank == 2 && bankMap.assignment(.knob(0), layout: bankLayout)?.id == "0x00000009", "knob in bank 2")
check(bankMap.assignment(.knob(1), layout: bankLayout)?.id == "0x00000002", "bank 2 falls back to bank 1")
check(bankMap.bank(of: .button(30), layout: bankLayout) == 1, "buttons stay on bank 1")
_ = bankMap.handle(.button(20, pressed: true), profile: bankProf, mode: nil, controls: nil)
check(bankMap.lastBank == 1, "next bank wraps round")
bankProf.removeBank(2, layout: "default")
check(bankProf.layouts["default"]!.bankCount == 1, "remove bank")
var eBank = Mapper(); eBank.element = true
check(eBank.bankGroup(.button(1004)) == "knobs" && eBank.bankPanel(.button(1004)) == "kb2" && eBank.bankGroup(.button(104)) == "buttons", "Element bank groups")

// Custom build: mouse click, held modifier keys, ball as mouse pointer
let mouseProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 22": Assignment(type: .pointer, toggle: true),
    "button 13": Assignment(type: .modifier, mods: ModifierBits.command | ModifierBits.option),
    "button 30": Assignment(type: .click, mouse: 1),
    "button 31": Assignment(type: .click),
    "button 25": Assignment(type: .fine),
    "ball 2 x": Assignment(type: .element, panel: "tk", number: 6),
    "ball 2 y": Assignment(type: .element, panel: "tk", number: 7),
    "ring 2": Assignment(type: .element, panel: "tk", number: 8),
])])
let mouseJSON = try! JSONEncoder().encode(mouseProfile)
check((try? JSONDecoder().decode(Profile.self, from: mouseJSON)) == mouseProfile, "mouse kinds survive saving a preset")
var mouseMap = Mapper()
func mousePress(_ b: Int, _ m: inout Mapper, _ p: Profile = mouseProfile) -> [Data] {
    m.handle(.button(b, pressed: true), profile: p, mode: nil, controls: nil) + m.handle(.button(b, pressed: false), profile: p, mode: nil, controls: nil)
}
check(!mouseMap.handle(.move(.ballX(2), 5), profile: mouseProfile, mode: nil, controls: nil).isEmpty && mouseMap.mouseActions.isEmpty, "ball grades until mouse mode")
check(mousePress(22, &mouseMap).isEmpty && mouseMap.isPointer(.ballX(2)) && mouseMap.isPointer(.ring(2)) && !mouseMap.isPointer(.ballX(0)), "pointer button turns the right ball into the mouse")
check(mouseMap.leds(profile: mouseProfile, mode: nil) & bit(22) != 0, "pointer LED on")
let t1 = Date()
let pointerFrames = mouseMap.handle(.move(.ballX(2), 4), profile: mouseProfile, mode: nil, controls: nil, now: t1)
    + mouseMap.handle(.move(.ballY(2), 2), profile: mouseProfile, mode: nil, controls: nil, now: t1)
    + mouseMap.handle(.move(.ring(2), 30), profile: mouseProfile, mode: nil, controls: nil, now: t1.addingTimeInterval(1))
check(pointerFrames.isEmpty, "mouse mode sends nothing to Resolve: \(pointerFrames.count) frames")
check(mouseMap.handles(.move(.ballX(2), 3), profile: mouseProfile, mode: nil), "Element: a pointer wheel never passes through")
if mouseMap.mouseActions.count == 3, case .move(let dx, 0) = mouseMap.mouseActions[0], case .move(0, let dy) = mouseMap.mouseActions[1], case .scroll(let px) = mouseMap.mouseActions[2] {
    check(dx > 0 && dy < 0 && px == 120, "right = +x, up = -y on screen, clockwise ring scrolls down: \(dx) \(dy) \(px)")
} else { check(false, "pointer actions: \(mouseMap.mouseActions)") }
mouseMap.mouseActions = []
_ = mouseMap.handle(.button(25, pressed: true), profile: mouseProfile, mode: nil, controls: nil)
_ = mouseMap.handle(.move(.ballX(2), 4), profile: mouseProfile, mode: nil, controls: nil, now: t1.addingTimeInterval(2))
_ = mouseMap.handle(.button(25, pressed: false), profile: mouseProfile, mode: nil, controls: nil)
if case .move(let fdx, _)? = mouseMap.mouseActions.first { check(abs(fdx - 4 * Mapper.pointerPoints * Mapper.fineFactor) < 0.001, "Fine slows the pointer: \(fdx)") }
else { check(false, "pointer under Fine: \(mouseMap.mouseActions)") }
mouseMap.mouseActions = []
check(mousePress(22, &mouseMap).isEmpty && !mouseMap.isPointer(.ballX(2)) && mouseMap.leds(profile: mouseProfile, mode: nil) & bit(22) == 0, "second press: ball grades again")
check(!mouseMap.handle(.move(.ballX(2), 5), profile: mouseProfile, mode: nil, controls: nil, now: t1.addingTimeInterval(3)).isEmpty, "ball drives Resolve again")
_ = mouseMap.handle(.button(13, pressed: true), profile: mouseProfile, mode: nil, controls: nil)
check(mouseMap.modifierFlags == ModifierBits.command | ModifierBits.option && mouseMap.leds(profile: mouseProfile, mode: nil) & bit(13) != 0, "modifier held while pressed, LED on")
_ = mouseMap.handle(.button(30, pressed: true), profile: mouseProfile, mode: nil, controls: nil)
check(mouseMap.mouseActions == [.button(1, down: true)], "right click down: \(mouseMap.mouseActions)")
_ = mouseMap.handle(.button(30, pressed: false), profile: mouseProfile, mode: nil, controls: nil)
_ = mouseMap.handle(.button(13, pressed: false), profile: mouseProfile, mode: nil, controls: nil)
check(mouseMap.mouseActions == [.button(1, down: true), .button(1, down: false)] && mouseMap.modifierFlags == 0, "click up, modifier released with its button")
mouseMap.mouseActions = []
var toggleMods = mouseProfile
toggleMods.assign(Assignment(type: .modifier, toggle: true, mods: ModifierBits.shift), to: "button 13", layout: "default", shift: false)
_ = mousePress(13, &mouseMap, toggleMods)
check(mouseMap.modifierFlags == ModifierBits.shift, "on/off modifier stays on after release")
_ = mousePress(13, &mouseMap, toggleMods)
check(mouseMap.modifierFlags == 0, "second press releases it")
// Nothing left down: switching apps releases a held click and modifier and turns the pointer off
_ = mouseMap.handle(.button(31, pressed: true), profile: mouseProfile, mode: nil, controls: nil)
_ = mouseMap.handle(.button(13, pressed: true), profile: mouseProfile, mode: nil, controls: nil)
_ = mousePress(22, &mouseMap)
mouseMap.mouseActions = []
mouseMap.releaseKeys()
check(mouseMap.mouseActions == [.button(0, down: false)] && mouseMap.modifierFlags == 0 && !mouseMap.isPointer(.ballX(2)), "releaseKeys lets go of the mouse: \(mouseMap.mouseActions)")
check(mouseMap.handle(.button(31, pressed: false), profile: mouseProfile, mode: nil, controls: nil).isEmpty && mouseMap.mouseActions.count == 1, "a late release sends no second mouse up")
_ = mouseMap.handle(.button(13, pressed: false), profile: mouseProfile, mode: nil, controls: nil)
// Panel gone: state cleared without sending (App releases the Mac's side)
_ = mouseMap.handle(.button(13, pressed: true), profile: mouseProfile, mode: nil, controls: nil)
_ = mousePress(22, &mouseMap)
mouseMap.releaseMouse()
check(mouseMap.modifierFlags == 0 && !mouseMap.isPointer(.ballX(2)) && mouseMap.leds(profile: mouseProfile, mode: nil) & bit(22) == 0, "releaseMouse clears everything")
check(ModifierBits.label(ModifierBits.command | ModifierBits.shift | ModifierBits.control) == "⌃⇧⌘", "modifier label in macOS order")
// Custom build: a ball set to Mouse (Shift layer), its ring ballMouseScroll only when Ring scroll is on
let mouseBall = Assignment(type: .pointer, acceleration: nil, name: "Mouse", scroll: 0)
var ballMouseProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 22": Assignment(type: .shift, toggle: true),
    "ball 2 x": Assignment(type: .element, panel: "tk", number: 6),
    "ball 2 y": Assignment(type: .element, panel: "tk", number: 7),
    "ring 2": Assignment(type: .element, panel: "tk", number: 8),
], shift: ["ball 2 x": mouseBall, "ball 2 y": mouseBall, "ring 2": Assignment(type: .element, panel: "mf", number: 2)])])
var ballMouseMapper = Mapper()
let ballMouseTime = Date().addingTimeInterval(100)
check(!ballMouseMapper.handle(.move(.ballX(2), 3), profile: ballMouseProfile, mode: nil, controls: nil, now: ballMouseTime).isEmpty && ballMouseMapper.mouseActions.isEmpty, "normal layer: ball grades")
_ = mousePress(22, &ballMouseMapper, ballMouseProfile)
check(ballMouseMapper.handle(.move(.ballX(2), 4), profile: ballMouseProfile, mode: nil, controls: nil, now: ballMouseTime).isEmpty
      && ballMouseMapper.mouseActions == [.move(dx: 4 * Mapper.pointerPoints, dy: 0)], "Shift layer: Mouse ball moves the pointer only: \(ballMouseMapper.mouseActions)")
ballMouseMapper.mouseActions = []
let ballMouseJog = ballMouseMapper.handle(.move(.ring(2), 5), profile: ballMouseProfile, mode: nil, controls: nil, now: ballMouseTime.addingTimeInterval(1)).map(cmdAndFields)
check(ballMouseJog.first?.0 == Hub.encoderChange && ballMouseMapper.mouseActions.isEmpty, "Ring scroll off: the ring keeps its ballMouseJog")
check(ballMouseMapper.handles(.move(.ballY(2), 1), profile: ballMouseProfile, mode: nil) && ballMouseMapper.movesMouse(.ballY(2), layout: ballMouseProfile.layouts["default"]!)
      && !ballMouseMapper.movesMouse(.ring(2), layout: ballMouseProfile.layouts["default"]!), "Mouse ball handled, ring not while scroll is off")
var ballMouseScroll = mouseBall; ballMouseScroll.scroll = 2; ballMouseScroll.invert = true
ballMouseProfile.assign(ballMouseScroll, to: "ball 2 x", layout: "default", shift: true)
check(ballMouseMapper.handle(.move(.ring(2), 5), profile: ballMouseProfile, mode: nil, controls: nil, now: ballMouseTime.addingTimeInterval(2)).isEmpty
      && ballMouseMapper.mouseActions == [.scroll(-40)], "Ring scroll on: the ring scrolls (inverted) instead: \(ballMouseMapper.mouseActions)")
ballMouseMapper.mouseActions = []
_ = mousePress(22, &ballMouseMapper, ballMouseProfile)
check(!ballMouseMapper.handle(.move(.ring(2), 5), profile: ballMouseProfile, mode: nil, controls: nil, now: ballMouseTime.addingTimeInterval(3)).isEmpty && ballMouseMapper.mouseActions.isEmpty, "Shift off: ring grades again")

check(abs(ballMouseMapper.pointerSmooth - Mapper.pointerSmoothDefault / 1000) < 1e-9, "Mouse ball: default smoothing")
// Mouse ball acceleration from X and Y together (like a mouse), smoothed: a diagonal speeds up alike on both axes
var accelBall = mouseBall; accelBall.acceleration = 0.5
let accelProfile = Profile(app: "Any", layouts: ["default": Layout(controls: ["ball 1 x": accelBall, "ball 1 y": accelBall])])
var accelMapper = Mapper()
var accelT = Date().addingTimeInterval(400)
var gainX = 0.0, gainY = 0.0
for _ in 0..<6 {
    accelMapper.mouseActions = []
    _ = accelMapper.handle(.move(.ballX(1), 4), profile: accelProfile, mode: nil, controls: nil, now: accelT)
    _ = accelMapper.handle(.move(.ballY(1), 3), profile: accelProfile, mode: nil, controls: nil, now: accelT.addingTimeInterval(0.006))
    if case .move(let dx, _)? = accelMapper.mouseActions.first, case .move(_, let dy)? = accelMapper.mouseActions.last {
        gainX = dx / 4 / Mapper.pointerPoints; gainY = -dy / 3 / Mapper.pointerPoints
    }
    accelT = accelT.addingTimeInterval(0.04)
}
check(abs(gainX - gainY) < 0.05 * gainX && abs(gainX - 5.0.squareRoot()) < 0.05, "Mouse ball: X and Y speed up alike: \(gainX) \(gainY)")

// Custom build: the Mouse ball's glide between the panel's bursts
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
var glideX = PointerTrack()
glideX.add(10, at: 1.0)                               // first report: glides in over one burst gap
check(near(glideX.take(at: 0.95), 0) && near(glideX.take(at: 0.98), 5) && near(glideX.take(at: 1.0), 5) && glideX.idle, "glide in")
glideX.add(4, at: 2.0); glideX.add(2, at: 2.006)      // two reports of one burst = one point
check(near(glideX.take(at: 1.98), 3), "one burst: \(glideX.total)")
glideX.add(8, at: 2.04)                               // next burst: a straight line to it
check(near(glideX.take(at: 2.02), 7) && !glideX.idle && near(glideX.take(at: 2.5), 4) && glideX.idle && near(glideX.total, 24), "between bursts")
glideX.add(-3, at: 2.5)
glideX.reset()
check(glideX.idle && near(glideX.take(at: 3), 0), "reset drops what's left")
var lateX = PointerTrack()
lateX.add(10, at: 5.0)
check(near(lateX.take(at: 5.0), 10) && near(lateX.take(at: 5.03), 0), "caught up, waiting for the next burst")
lateX.add(10, at: 5.06)                               // late burst: glide on from the replay, no jump
check(near(lateX.take(at: 5.035), 10.0 / 6), "late burst: no jump")
check(near(lateX.take(at: 5.06), 10 - 10.0 / 6) && lateX.idle, "late burst: all of it by its time")

// Custom build: colour balls for Resolve, paced a count at a time between the panel's bursts
var pacer = EncoderPacer()
pacer.add(PacedCount(panel: 0x000C0001, encoder: 0, amount: 5), at: 1.0)
let paced0 = pacer.take(at: 1.0), paced1 = pacer.take(at: 1.034), paced2 = pacer.take(at: 1.07)
check(paced0.isEmpty && paced1.map(\.amount) == [2] && paced2.map(\.amount) == [3] && pacer.idle
      && paced1.first?.panel == 0x000C0001 && paced1.first?.encoder == 0, "5 counts spread over the burst gap: \(paced1) \(paced2)")
var paceMapper = Mapper(); paceMapper.paceBalls = true
let paceProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "ball 0 x": Assignment(type: .element, panel: "tk", number: 0), "ring 0": Assignment(type: .element, panel: "tk", number: 2),
])])
let paceT = Date().addingTimeInterval(500)
check(paceMapper.handle(.move(.ballX(0), 3), profile: paceProfile, mode: nil, controls: nil, now: paceT).isEmpty
      && paceMapper.paced == [PacedCount(panel: 0x000C0001, encoder: 0, amount: 3)], "ball counts paced, not sent at once: \(paceMapper.paced)")
check(!paceMapper.handle(.move(.ring(0), 1), profile: paceProfile, mode: nil, controls: nil, now: paceT.addingTimeInterval(1)).isEmpty, "rings go straight out")

// Custom build: a ring nudged while rolling the ball doesn't freeze the ball; a real ring turn still does
var nudgeMapper = Mapper()
let nudgeT = Date().addingTimeInterval(600)
_ = nudgeMapper.handle(.move(.ring(0), 1), profile: paceProfile, mode: nil, controls: nil, now: nudgeT)
check(!nudgeMapper.handle(.move(.ballX(0), 3), profile: paceProfile, mode: nil, controls: nil, now: nudgeT.addingTimeInterval(0.01)).isEmpty, "ring nudge: ball still moves")
_ = nudgeMapper.handle(.move(.ring(0), 10), profile: paceProfile, mode: nil, controls: nil, now: nudgeT.addingTimeInterval(0.5))
check(nudgeMapper.handle(.move(.ballX(0), 1), profile: paceProfile, mode: nil, controls: nil, now: nudgeT.addingTimeInterval(0.52)).isEmpty, "ring turn: ball nudge ignored")

// Custom build: the ball's rhythm sets how late the pointer replays it
var usb = ReportCadence()
for n in 0..<40 { usb.report(at: Double(n) * 0.04); usb.report(at: Double(n) * 0.04 + 0.006) }  // X then Y, 6 ms apart
check(abs(usb.mean - 0.04) < 0.002 && usb.delay > 0.04 && usb.delay < 0.06, "USB: bursts 40 ms apart: \(usb.mean) \(usb.delay)")
var bt = ReportCadence()
for n in 0..<40 { bt.report(at: Double(n) * 0.05 + (n % 2 == 0 ? 0 : 0.008)) }  // 50 ms with jitter
check(bt.delay > 0.055 && bt.delay < 0.09, "Bluetooth: replays later: \(bt.mean) \(bt.delay)")
var rested = usb
rested.report(at: 100); rested.report(at: 100.04)
check(abs(rested.mean - usb.mean) < 0.002, "a rest isn't a gap")

// Custom build: Drag / Click on screen (HDR palette): spots in the app's window, nothing sent to the app
let spotProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "knob 0": Assignment(type: .screenDrag, spot: [100, 200]),
    "ball 1 x": Assignment(type: .screenDrag, spot: [300, 400]),
    "ball 1 y": Assignment(type: .screenDrag, invert: true, spot: [300, 400]),
    "button 30": Assignment(type: .screenClick, spot: [50, 60]),
    "button 31": Assignment(type: .screenClick),
])])
var spotMapper = Mapper()
let spotTime = Date().addingTimeInterval(200)
check(spotMapper.handle(.move(.knob(0), 360 * 10), profile: spotProfile, mode: nil, controls: nil, now: spotTime).isEmpty
      && spotMapper.mouseActions == [.drag(x: 100, y: 200, dx: 10 * Mapper.dragPoints(.knob(0)), dy: 0)], "knob drags its spot left/right: \(spotMapper.mouseActions)")
spotMapper.mouseActions = []
_ = spotMapper.handle(.move(.ballX(1), 3), profile: spotProfile, mode: nil, controls: nil, now: spotTime)
_ = spotMapper.handle(.move(.ballY(1), 2), profile: spotProfile, mode: nil, controls: nil, now: spotTime)
check(spotMapper.mouseActions == [.drag(x: 300, y: 400, dx: 3, dy: 0), .drag(x: 300, y: 400, dx: 0, dy: 2)], "ball drags X and Y (up = up, Y inverted here): \(spotMapper.mouseActions)")
check(spotMapper.mouseActions.allSatisfy(\.isSpot), "drags are spot actions")
spotMapper.mouseActions = []
check(spotMapper.handle(.button(30, pressed: true), profile: spotProfile, mode: nil, controls: nil, now: spotTime).isEmpty
      && spotMapper.handle(.button(30, pressed: false), profile: spotProfile, mode: nil, controls: nil, now: spotTime).isEmpty
      && spotMapper.mouseActions == [.clickAt(x: 50, y: 60, count: 1)], "button clicks its spot once: \(spotMapper.mouseActions)")
spotMapper.mouseActions = []
_ = spotMapper.handle(.button(31, pressed: true), profile: spotProfile, mode: nil, controls: nil, now: spotTime)
check(spotMapper.mouseActions.isEmpty, "no spot picked: nothing")

// Custom build: Shift 2 = a button that goes to bank 2 while held (LOOP) or on / off (◢)
var shift2Hold = Assignment(type: .bank, title: "Shift 2", bank: 2); shift2Hold.hold = true
var shift2Profile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 23": shift2Hold,
    "button 25": Assignment(type: .bank, toggle: true, title: "Shift 2", bank: 2),
    "button 20": Assignment(type: .click),
])])
shift2Profile.addBank(layout: "default")
shift2Profile.assign(Assignment(type: .click, mouse: 1), to: "button 20", layout: "default", shift: false, bank: 2)
let shift2Layout = shift2Profile.layouts["default"]!
var shift2 = Mapper()
func shift2Press(_ b: Int, _ down: Bool) { _ = shift2.handle(.button(b, pressed: down), profile: shift2Profile, mode: nil, controls: nil) }
shift2Press(23, true)
check(shift2.bank(of: .button(20), layout: shift2Layout) == 2 && shift2.assignment(.button(20), layout: shift2Layout)?.mouse == 1, "LOOP held: Shift 2 (bank 2)")
shift2Press(23, false)
check(shift2.bank(of: .button(20), layout: shift2Layout) == 1, "LOOP released: back to bank 1")
shift2Press(25, true); shift2Press(25, false)
check(shift2.bank(of: .knob(0), layout: shift2Layout) == 2 && shift2.leds(profile: shift2Profile, mode: nil) & (1 << 5) != 0, "◢ on: bank 2, its light on")
shift2Press(25, true); shift2Press(25, false)
check(shift2.bank(of: .knob(0), layout: shift2Layout) == 1 && shift2.leds(profile: shift2Profile, mode: nil) & (1 << 5) == 0, "◢ again: off")

// Custom build: Shift 2 is its own layer (wins over Shift), its buttons work like Shift's and light up
var layerShift2 = Assignment(type: .shift, toggle: true, title: "Shift 2"); layerShift2.layer = 2
var layersProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 22": Assignment(type: .shift, toggle: true),
    "button 25": layerShift2,
    "button 20": Assignment(type: .click),
])])
layersProfile.assign(Assignment(type: .click, mouse: 1), to: "button 20", layout: "default", shift: true)
layersProfile.assign(Assignment(type: .click, mouse: 2), to: "button 20", layout: "default", shift: false, shift2: true)
check(layersProfile.assignment("button 20", layout: "default", shift: false, shift2: true)?.mouse == 2
      && layersProfile.assignment("button 20", layout: "default", shift: true)?.mouse == 1, "Shift 2 layer stored apart")
var layers = Mapper()
func layersPress(_ b: Int) { for d in [true, false] { _ = layers.handle(.button(b, pressed: d), profile: layersProfile, mode: nil, controls: nil) } }
let layersLayout = layersProfile.layouts["default"]!
layersPress(25)
check(layers.shift2Held == 1 && layers.assignment(.button(20), layout: layersLayout)?.mouse == 2
      && layers.leds(profile: layersProfile, mode: nil) & (1 << 5) != 0 && layers.leds(profile: layersProfile, mode: nil) & (1 << 1) == 0,
      "Shift 2 on: its layer, ◢ lit, USER not")
layersPress(22)
check(layers.shiftHeld == 1 && layers.shift2Held == 0 && layers.assignment(.button(20), layout: layersLayout)?.mouse == 1, "Shift pressed last: Shift 2 off")
layersPress(25)
check(layers.shift2Held == 1 && layers.shiftHeld == 0 && layers.assignment(.button(20), layout: layersLayout)?.mouse == 2, "Shift 2 pressed last: Shift off")
layersPress(25)
check(layers.shift2Held == 0 && layers.shiftHeld == 0 && layers.assignment(.button(20), layout: layersLayout)?.mouse == nil, "Shift 2 again: both off")
// custom.30: Shift 3, a third layer of its own, works like Shift 2 (one Shift layer at a time)
var layerShift3 = Assignment(type: .shift, toggle: true, title: "Shift 3"); layerShift3.layer = 3
layersProfile.assign(layerShift3, to: "button 21", layout: "default", shift: false)
layersProfile.assign(Assignment(type: .click, title: "three"), to: "button 20", layout: "default", shift: false, shift3: true)
_ = layersProfile.addBank(layout: "default")
layersProfile.assign(Assignment(type: .click, title: "three, bank 2"), to: "button 19", layout: "default", shift: false, shift3: true, bank: 2)
let stored3 = layersProfile.assignment("button 20", layout: "default", shift: false, shift3: true)?.title
let stored2 = layersProfile.assignment("button 20", layout: "default", shift: false, shift2: true)?.mouse
check(stored3 == "three" && stored2 == 2, "Shift 3 layer stored apart from Shift 2")
check(layersProfile.assignment("button 19", layout: "default", shift: false, shift3: true, bank: 2)?.title == "three, bank 2",
      "Shift 3 in bank 2")
let layers3Layout = layersProfile.layouts["default"]!
var layers3 = Mapper()
func layers3Press(_ b: Int) { for d in [true, false] { _ = layers3.handle(.button(b, pressed: d), profile: layersProfile, mode: nil, controls: nil) } }
layers3Press(21)
check(layers3.shift3Held == 1 && layers3.shiftLayer == 3 && layers3.assignment(.button(20), layout: layers3Layout)?.title == "three",
      "Shift 3 on: its layer")
layers3Press(25)
check(layers3.shift3Held == 0 && layers3.shift2Held == 1, "Shift 2 pressed last: Shift 3 off")
layers3Press(21); layers3Press(21)
check(layers3.shiftLayer == 0, "Shift 3 again: off")
layers3.shift3Held = 1
check(layers3.shiftLayer == 3, "Mapping's Shift held 3 turns the bridge's Shift 3 on")

// Custom build: Shift like Caps Lock (nana): USER latches Shift, holding ◤ takes it away while held,
// holding ◢ gives Shift 2 while held and Shift comes back on release
var capsHold2 = Assignment(type: .shift); capsHold2.layer = 2
let capsProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "button 22": Assignment(type: .shift, toggle: true), "button 24": Assignment(type: .shift), "button 25": capsHold2,
])])
var caps = Mapper()
func capsButton(_ b: Int, _ down: Bool) { _ = caps.handle(.button(b, pressed: down), profile: capsProfile, mode: nil, controls: nil) }
capsButton(22, true); capsButton(22, false)
check(caps.shiftLayer == 1, "USER latches Shift")
capsButton(24, true)
check(caps.shiftLayer == 0 && caps.leds(profile: capsProfile, mode: nil) & (bit(22) | bit(24)) == 0, "holding ◤ on latched Shift: off while held, its lights dark")
capsButton(24, false)
check(caps.shiftLayer == 1, "◤ released: Shift back")
capsButton(25, true)
check(caps.shiftLayer == 2 && caps.shift2Held == 1 && caps.shiftHeld == 0, "holding ◢: Shift 2 while held")
capsButton(25, false)
check(caps.shiftLayer == 1, "◢ released: Shift back")
capsButton(22, true); capsButton(22, false)
capsButton(24, true)
check(caps.shiftLayer == 1, "nothing latched: ◤ is a plain held Shift")
capsButton(24, false)
caps.shift2Held = 1
check(caps.shiftLayer == 2 && caps.shiftLatch == 2, "Mapping's toolbar latches Shift 2")

// Custom build: lights chosen per button
layersProfile.lights = ["button 25": "shift1", "button 30": "toggle", "button 31": "off"]
layersPress(22)
var lit = layers.leds(profile: layersProfile, mode: nil)
check(lit & (1 << 5) != 0 && lit & (1 << 1) != 0, "◢ set to light with Shift 1")
layersPress(30)
check(layers.leds(profile: layersProfile, mode: nil) & (1 << 9) != 0, "VIEWER toggled on")
layersPress(30)
check(layers.leds(profile: layersProfile, mode: nil) & (1 << 9) == 0, "VIEWER toggled off")
_ = layers.handle(.button(31, pressed: true), profile: layersProfile, mode: nil, controls: nil)
check(layers.leds(profile: layersProfile, mode: nil) & (1 << 10) == 0, "CURSOR set to off stays dark while pressed")
_ = layers.handle(.button(31, pressed: false), profile: layersProfile, mode: nil, controls: nil)

// custom.6's bank-2 "Shift 2" buttons become Shift 2, bank 2 becomes the Shift 2 layer
var oldShift2 = Assignment(type: .bank, title: "Shift 2", bank: 2); oldShift2.hold = true
var migrated = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: ["button 23": oldShift2])])
migrated.addBank(layout: "default")
migrated.assign(Assignment(type: .click), to: "knob 3", layout: "default", shift: false, bank: 2)
migrated.migrateShift2()
let migratedLayout = migrated.layouts["default"]!
check(migratedLayout.controls["button 23"]?.type == .shift && migratedLayout.controls["button 23"]?.layer == 2
      && migratedLayout.controls["button 23"]?.toggle == nil && migratedLayout.shift2?["knob 3"]?.type == .click && migratedLayout.banks == nil,
      "custom.6 Shift 2 migrated: \(migratedLayout)")

// Custom build: HDR palette. A turn of an exposure knob runs Resolve into its zone's end (Black, Dark, Shadow
// left; Light, Highlight, Specular right) unless it's known to be there, then drags that zone's Exp; Global needs
// no banking; bank buttons click once; a pause starts a new turn, which checks the end again.
var hdrShadow = Assignment(type: .hdrExposure); hdrShadow.zone = 2
var hdrHighlight = Assignment(type: .hdrExposure); hdrHighlight.zone = 4
var hdrGlobal = Assignment(type: .hdrExposure); hdrGlobal.zone = 6
var hdrProfile = Profile(app: "DaVinci Resolve", layouts: ["default": Layout(controls: [
    "knob 0": hdrShadow, "knob 1": hdrHighlight, "knob 2": hdrGlobal,
    "button 40": Assignment(type: .hdrZones, step: 1), "button 41": Assignment(type: .hdrZones, step: -1),
    "ring 0": Assignment(type: .mouseScroll), "knob 3": Assignment(type: .mouseScroll, invert: true),
])])
// Shadow has its own pick; Highlight falls back to the middle wheel's (custom.8)
hdrProfile.hdrSpots = ["left": [10, 10], "right": [20, 10], "zone2": [300, 300], "exp2": [200, 300], "global": [400, 300]]
var hdr = Mapper()
var hdrNow = Date().addingTimeInterval(300)
func hdrRun(_ e: PanelEvent, after: TimeInterval = 0.05) -> [MouseAction] {
    hdr.mouseActions = []
    hdrNow = hdrNow.addingTimeInterval(after)
    _ = hdr.handle(e, profile: hdrProfile, mode: nil, controls: nil, now: hdrNow)
    return hdr.mouseActions
}
let knobStep = Int(PanelReport.knobStep)
let hdrLeft6 = MouseAction.clickAt(x: 10, y: 10, count: Mapper.hdrArrowClicks)
let hdrRight6 = MouseAction.clickAt(x: 20, y: 10, count: Mapper.hdrArrowClicks)
check(hdrRun(.move(.knob(0), knobStep * 10)) == [hdrLeft6, .drag(x: 300, y: 300, dx: 1, dy: 0)], "Shadow: to the left end, its own Exp")
check(hdrRun(.move(.knob(0), knobStep * 10)) == [.drag(x: 300, y: 300, dx: 1, dy: 0)], "Shadow, same turn: no banking")
check(hdrRun(.move(.knob(1), -knobStep * 10)) == [hdrRight6, .drag(x: 200, y: 300, dx: -1, dy: 0)], "Highlight: to the right end")
check(hdrRun(.move(.knob(2), knobStep * 10)) == [.drag(x: 400, y: 300, dx: 1, dy: 0)], "Global: no banking")
check(hdrRun(.button(41, pressed: true)) == [.clickAt(x: 10, y: 10, count: 1)], "Bank left: one click")
check(hdrRun(.move(.knob(1), knobStep * 10)) == [hdrRight6, .drag(x: 200, y: 300, dx: 1, dy: 0)], "Highlight after banking left: back to the right end")
check(hdrRun(.move(.knob(1), knobStep * 10), after: 4) == [hdrRight6, .drag(x: 200, y: 300, dx: 1, dy: 0)], "a new turn checks the end again")
// bank buttons: both ends and a toggle between them
hdrProfile.layouts["default"]?.controls["button 42"] = Assignment(type: .hdrZones, step: 0)
hdrProfile.layouts["default"]?.controls["button 43"] = Assignment(type: .hdrZones, step: 3)
check(hdrRun(.button(43, pressed: true)) == [hdrRight6], "Right three: to the right end")
check(hdrRun(.button(42, pressed: true)) == [hdrLeft6] && hdrRun(.button(42, pressed: true)) == [hdrRight6], "toggle: left three, then right three")
// with the palette button picked, a new turn first goes to the Color page and the HDR palette
hdrProfile.hdrSpots?["palette"] = [5, 5]
check(hdrRun(.move(.knob(2), knobStep * 10), after: 4) == [.menu(Mapper.colorPageMenu), .clickAt(x: 5, y: 5, count: 1), .drag(x: 400, y: 300, dx: 1, dy: 0)],
      "Global after a pause: Color page, HDR palette, then its Exp")
check(hdrRun(.move(.knob(2), knobStep * 10)) == [.drag(x: 400, y: 300, dx: 1, dy: 0)], "same turn: straight to it")
hdrProfile.hdrSpots?["palette"] = nil
check(hdrRun(.move(.ring(0), 5)) == [.scroll(Int(5 * Mapper.scrollPixels))], "ring: Mouse scroll")
check(hdrRun(.move(.knob(3), knobStep * 10)) == [.scroll(-3)], "knob: Mouse scroll, inverted")
// Mouse scroll accelerates by turning speed (default on, like a mouse wheel): a fast spin goes much further
let spin = (0..<4).map { _ in hdrRun(.move(.ring(0), 5), after: 0.005) }
func scrolled(_ a: [MouseAction]) -> Int { if case .scroll(let px)? = a.first { return px } else { return 0 } }
check(spin[0] == [.scroll(20)] && scrolled(spin[3]) > 100, "fast spin accelerates: \(spin)")
var steadyScroll = Assignment(type: .mouseScroll); steadyScroll.acceleration = 0
hdrProfile.layouts["default"]?.controls["ring 1"] = steadyScroll
let steadySpin = (0..<4).map { _ in hdrRun(.move(.ring(1), 5), after: 0.005) }
check(steadySpin.allSatisfy { $0 == [.scroll(20)] }, "acceleration 0: steady: \(steadySpin)")

// custom.18: the pointer and colour-ball clock keeps its pace while the main thread is busy (on the main queue it
// fired 148 times in 13.5 s, up to 200 ms apart)
final class TickLog { var times: [Double] = [] }  // only touched on Realtime.queue
let clockTicks = TickLog()
let clock = Realtime.timer(rate: 240) { clockTicks.times.append(ProcessInfo.processInfo.systemUptime) }
let busyUntil = ProcessInfo.processInfo.systemUptime + 0.5
var busy = 0.0
while ProcessInfo.processInfo.systemUptime < busyUntil { busy += sin(busy) }  // main thread fully taken
let clockSeen: [Double] = Realtime.queue.sync { clock.cancel(); return clockTicks.times }
let clockGap = zip(clockSeen.dropFirst(), clockSeen).map { $0 - $1 }.max() ?? 1
check(clockSeen.count >= 80 && clockGap < 0.05,
      "clock while main is busy: \(clockSeen.count) ticks in 0.5 s (240 a second wanted), longest gap \(Int(clockGap * 1000)) ms")
print("clock: \(clockSeen.count) ticks in 0.5 s, longest gap \(String(format: "%.1f", clockGap * 1000)) ms")

if failures > 0 { print("\(failures) test(s) failed"); exit(1) }
print("tests ok")
