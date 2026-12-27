import Foundation

// Pure logic, no AppKit/IOKit: panel report decoding, Tangent Hub framing, controls.xml,
// profiles and the mapping engine. Compiled into tests/main.swift as well as the app.

// MARK: - Panel

/// A physical control on the Micro Color Panel. Stable string keys are used in profile files.
enum Control: Hashable {
    case button(Int)          // 0...51 (0...11 are the knob pushes)
    case knob(Int)            // 0...11
    case ballX(Int), ballY(Int), ring(Int)  // 0 lift, 1 gamma, 2 gain

    var key: String {
        switch self {
        case .button(let i): return "button \(i)"
        case .knob(let i): return "knob \(i)"
        case .ballX(let i): return "ball \(i) x"
        case .ballY(let i): return "ball \(i) y"
        case .ring(let i): return "ring \(i)"
        }
    }

    init?(key: String) {
        let p = key.split(separator: " ")
        guard p.count >= 2, let i = Int(p[1]) else { return nil }
        switch (p[0], p.count == 3 ? String(p[2]) : nil) {
        case ("button", nil): self = .button(i)
        case ("knob", nil): self = .knob(i)
        case ("ring", nil): self = .ring(i)
        case ("ball", "x"): self = .ballX(i)
        case ("ball", "y"): self = .ballY(i)
        default: return nil
        }
    }
}

enum PanelEvent: Equatable {
    case button(Int, pressed: Bool)
    case move(Control, Int)   // relative movement in panel steps
}

enum PanelReport {
    static let vendorID = 0x1EDB, productID = 0xDA0F
    static let ballStep: Int32 = 4096   // = 16 raw on the s24 value Bipedal documents
    static let knobStep: Int32 = 360    // 1 count; about 4096 counts per turn (Bipedal)
    /// Buttons that carry an LED -> LED bit in output report 4 (Bipedal's LED names matched to the button
    /// labels: Bypass, User, Offset, Disable, the two arrow keys, Play/Wipe Still, H/Lite, Viewer, Cursor).
    static let ledBit: [Int: Int] = [20: 0, 22: 1, 13: 2, 21: 3, 24: 4, 25: 5, 26: 6, 27: 7, 29: 8, 30: 9, 31: 10]

    /// Decode one input report (first byte = report ID). `buttons` keeps the last button mask.
    static func decode(_ r: [UInt8], buttons: inout UInt64) -> [PanelEvent] {
        guard let id = r.first else { return [] }
        func i32(_ at: Int) -> Int32 {
            Int32(bitPattern: UInt32(r[at]) | UInt32(r[at + 1]) << 8 | UInt32(r[at + 2]) << 16 | UInt32(r[at + 3]) << 24)
        }
        var out: [PanelEvent] = []
        switch id {
        case 2 where r.count >= 9:
            var mask: UInt64 = 0
            for i in 0..<8 { mask |= UInt64(r[1 + i]) << (8 * UInt64(i)) }
            let changed = mask ^ buttons
            buttons = mask
            for i in 0..<64 where changed >> UInt64(i) & 1 == 1 {
                out.append(.button(i, pressed: mask >> UInt64(i) & 1 == 1))
            }
        case 5 where r.count >= 37:
            for b in 0..<3 {
                let base = 1 + b * 12
                for (n, c) in [Control.ballX(b), .ballY(b), .ring(b)].enumerated() {
                    // ball axes are inverted relative to the screen; rings are clockwise = +
                    let v = i32(base + n * 4) / ballStep * (n < 2 ? -1 : 1)
                    if v != 0 { out.append(.move(c, Int(v))) }
                }
            }
        case 6 where r.count >= 65:
            for k in 0..<12 {
                let raw = i32(1 + k * 4)
                if raw != 0 { out.append(.move(.knob(k), Int(raw))) }  // raw; scaled by the mapper
            }
        default: break
        }
        return out
    }
}

// MARK: - Tangent Hub protocol

enum Hub {
    static let port: UInt16 = 64246
    // Hub -> app
    static let initiateComms: UInt32 = 0x01, parameterChange: UInt32 = 0x02, parameterReset: UInt32 = 0x03
    static let menuChange: UInt32 = 0x05, actionOn: UInt32 = 0x08, modeChange: UInt32 = 0x09
    static let actionOff: UInt32 = 0x0B, panelConnectionState: UInt32 = 0x35
    // Unmanaged panels (Resolve): raw button presses and encoder counts, the app decides what they do.
    static let buttonDown: UInt32 = 0x31, buttonUp: UInt32 = 0x32, encoderChange: UInt32 = 0x33
    // app -> Hub
    static let applicationDefinition: UInt32 = 0x81, parameterValue: UInt32 = 0x82, modeValue: UInt32 = 0x85
    static let panelConnectionStatesRequest: UInt32 = 0xA5, displayWrite: UInt32 = 0xA1
    static let displayRefresh: UInt32 = 0x34  // Hub -> app: "write this panel's displays"
    /// Panels we announce: an Element set. IDs numbered like the real Hub: type << 16 | unit number.
    static let elementTypes: [String: UInt32] = ["tk": 0x0C, "mf": 0x0D, "kb": 0x0E, "bt": 0x0F]
    static let panels: [(type: UInt32, id: UInt32)] = [0x0C, 0x0D, 0x0E, 0x0F].map { ($0, $0 << 16 | 1) }
    static func panelID(_ element: String) -> UInt32? { elementTypes[element].map { $0 << 16 | 1 } }

    enum Field { case u32(UInt32), i32(Int32), f32(Float), string(String) }

    /// One framed message: 4-byte BE length, then command and fields.
    static func frame(_ command: UInt32, _ fields: [Field] = []) -> Data {
        var body = Data()
        func put(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { body.append(contentsOf: $0) } }
        put(command)
        for f in fields {
            switch f {
            case .u32(let v): put(v)
            case .i32(let v): put(UInt32(bitPattern: v))
            case .f32(let v): put(v.bitPattern)
            case .string(let s): let d = Data(s.utf8); put(UInt32(d.count)); body.append(d)
            }
        }
        var out = Data()
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { out.append(contentsOf: $0) }
        return out + body
    }

    static func hello() -> Data {
        frame(initiateComms, [.u32(5), .u32(UInt32(panels.count))] + panels.flatMap { [Field.u32($0.type), .u32($0.id)] })
    }
}

/// Resolve's Bt page panel: Bt 12 = back to the main page, Bt 13 = next main page (found by experiment),
/// then the page's own button. A page is [main page index, page button].
enum ResolveNav {
    static let home = 12, nextMain = 13
    /// Mf keys 0-11 follow the Mf's menu: Mf 12 selects Menu A (frames, keyframes), Mf 18 Menu B (nodes, stills).
    /// Found by probing Resolve 2026-12-01. Selecting the menu it's already on does nothing.
    static let mfMenuA = 12, mfMenuB = 18
    /// Custom build: Mf 13 Play Reverse, 14 Stop, 15 Play Forward; Mf encoder 2 is the transport wheel.
    static let mfPlayReverse = 13, mfStop = 14, mfPlay = 15, mfTransport = 2

    static func press(_ n: Int, on panel: String = "bt") -> [Data] {
        guard let id = Hub.panelID(panel) else { return [] }
        return [Hub.frame(Hub.buttonDown, [.u32(id), .u32(UInt32(n))]), Hub.frame(Hub.buttonUp, [.u32(id), .u32(UInt32(n))])]
    }

    static func frames(to page: [Int]) -> [Data] {
        guard page.count == 2 else { return [] }
        return press(home) + (0..<max(0, page[0])).flatMap { _ in press(nextMain) } + press(page[1])
    }

    /// A display line holds three labels, one per column of buttons or knobs, each centred in its third
    /// of the 32-character line; long ones spill over (" Base Mem Reset        Cursor On"). Phrases are
    /// split by two or more spaces. A phrase spanning two columns ("Auto Color Switch TL") is split at the
    /// word gap that puts both parts closest to their column centres, if the right part clearly sits in
    /// the next column. Labels that aren't plain text (Resolve's drawn section headings) are dropped.
    static func columns(_ line: String) -> [String] {
        let chars = Array(line), width = Double(max(32, chars.count))
        func col(_ a: Int, _ b: Int) -> Int { min(2, Int((Double(a + b) / 2) / width * 3)) }
        func centre(_ c: Int) -> Double { (Double(c) + 0.5) * width / 3 }
        // phrases: (start, end) of runs separated by 2+ spaces
        var phrases: [(Int, Int)] = [], i = 0
        while i < chars.count {
            guard chars[i] != " " else { i += 1; continue }
            var j = i
            while j < chars.count, !(chars[j] == " " && (j + 1 >= chars.count || chars[j + 1] == " ")) { j += 1 }
            phrases.append((i, j))
            i = j
        }
        var parts: [(Int, Int)] = []
        for (a, b) in phrases {
            // Cut at one or two word gaps ("En/Dis All En/Dis Node Del Node" spans all three columns).
            var best: ([(Int, Int)], Double)?
            func consider(_ cuts: [Int]) {
                let bounds = [a - 1] + cuts + [b]
                let ps = (0..<bounds.count - 1).map { (bounds[$0] + 1, bounds[$0 + 1]) }
                let cs = ps.map { col($0.0, $0.1) }
                // Custom build: typed closure, Swift 6.2.4 (Xcode 26.3) can't type-check the shorthand form in reasonable time.
                let clear = zip(ps, cs).dropFirst().allSatisfy { (e: ((Int, Int), Int)) -> Bool in
                    let mid = Double(e.0.0 + e.0.1) / 2
                    return mid - Double(e.1) * width / 3 >= 2
                }
                guard zip(cs, cs.dropFirst()).allSatisfy({ $1 == $0 + 1 }), clear else { return }
                let score = zip(ps, cs).map { abs(Double($0.0 + $0.1) / 2 - centre($1)) }.reduce(0, +)
                if best == nil || score < best!.1 { best = (ps, score) }
            }
            let gaps = (a..<b).filter { chars[$0] == " " }
            for g in gaps { consider([g]); for h in gaps where h > g { consider([g, h]) } }
            parts += best?.0 ?? [(a, b)]
        }
        var cols = ["", "", ""]
        for (a, b) in parts {
            let text = String(chars[a..<b])
            guard text.unicodeScalars.allSatisfy({ $0.isASCII }) else { continue }
            let c = col(a, b)
            cols[c] += (cols[c].isEmpty ? "" : " ") + text
        }
        return cols
    }
}

/// What an app sent us.
enum AppMessage: Equatable {
    case definition(name: String, controlsPath: String)
    case mode(UInt32)
    case value(UInt32, Float)
    case panelStatesRequest
    case displayWrite(panel: UInt32, display: UInt32, line: UInt32, text: String)  // unmanaged panels (Resolve)
    case other(UInt32)
}

/// Accumulates bytes from one app connection and splits them into messages.
struct HubReader {
    private var buffer = Data()

    mutating func feed(_ data: Data) -> [AppMessage] {
        buffer.append(data)
        var out: [AppMessage] = []
        while buffer.count >= 4 {
            let len = Int(u32(buffer, 0))
            guard len < 1 << 20 else { buffer.removeAll(); break }  // garbage: drop rather than grow forever
            guard buffer.count >= 4 + len else { break }
            let p = Data(buffer[buffer.startIndex + 4 ..< buffer.startIndex + 4 + len])
            buffer = Data(buffer.dropFirst(4 + len))
            out += Self.parse(p)
        }
        return out
    }

    private func u32(_ d: Data, _ at: Int) -> UInt32 { Self.u32(d, at) }
    static func u32(_ d: Data, _ at: Int) -> UInt32 {
        let s = d.startIndex + at
        return UInt32(d[s]) << 24 | UInt32(d[s + 1]) << 16 | UInt32(d[s + 2]) << 8 | UInt32(d[s + 3])
    }

    /// One frame can hold several commands back to back (Resolve sends its display lines that way).
    /// Commands carry no length, so an unknown one ends the frame.
    static func parse(_ p: Data) -> [AppMessage] {
        var at = 0, out: [AppMessage] = []
        func int() -> UInt32? {
            guard at + 4 <= p.count else { return nil }
            defer { at += 4 }
            return u32(p, at)
        }
        func string(latin1: Bool = false) -> String? {
            guard let n = int().map(Int.init), at + n <= p.count else { return nil }
            defer { at += n }
            let bytes = p[p.startIndex + at ..< p.startIndex + at + n]
            // Display text is one byte a character, high bit = highlighted: keep every byte as it is.
            return latin1 ? String(bytes.map { Character(Unicode.Scalar($0)) }) : String(decoding: bytes, as: UTF8.self)
        }
        while let cmd = int() {
            switch cmd {
            case Hub.applicationDefinition:
                guard let name = string(), let path = string(), string() != nil else { return out }
                out.append(.definition(name: name, controlsPath: path))
            case Hub.modeValue:
                guard let id = int() else { return out }
                out.append(.mode(id))
            case Hub.parameterValue:
                guard let id = int(), let v = int(), int() != nil else { return out }
                out.append(.value(id, Float(bitPattern: v)))
            case Hub.panelConnectionStatesRequest:
                out.append(.panelStatesRequest)
            case Hub.displayWrite:
                guard let panel = int(), let display = int(), let line = int(), int() != nil, let text = string(latin1: true) else { return out }
                out.append(.displayWrite(panel: panel, display: display, line: line, text: text))
            default:
                out.append(.other(cmd))
                return out
            }
        }
        return out
    }
}

// MARK: - App controls file (controls.xml)

struct AppControls {
    struct Parameter { var name: String; var min: Double; var max: Double; var step: Double }
    struct Binding: Equatable { var name: String; var members: [UInt32] }  // ball sets: X, Y, Z (ring)
    var parameters: [UInt32: Parameter] = [:]
    var actions: [UInt32: String] = [:]
    var modes: [UInt32: String] = [:]
    var menus: [UInt32: String] = [:]
    var bindings: [Binding] = []

    static func load(folder: String) -> AppControls? {
        guard let data = FileManager.default.contents(atPath: folder + "/controls.xml") else { return nil }
        return parse(data)
    }

    static func parse(_ data: Data) -> AppControls {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.delegate = d
        p.parse()
        return d.result
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var result = AppControls()
        var kind = "", id: UInt32 = 0, field = "", text = ""
        var values: [String: String] = [:]
        var binding: Binding?

        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if ["Parameter", "Action", "Mode", "Menu"].contains(e), let s = a["id"], let v = UInt32(hex: s) {
                kind = e; id = v; values = [:]
            } else if e == "Binding" {
                binding = Binding(name: a["name"] ?? "Binding", members: [])
            } else if e == "Member", let s = a["id"], let v = UInt32(hex: s) {
                binding?.members.append(v)
            }
            text = ""
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "Binding", let b = binding { result.bindings.append(b); binding = nil; return }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !kind.isEmpty, ["Name", "MinValue", "MaxValue", "StepSize"].contains(e), values[e] == nil { values[e] = t }
            guard e == kind else { return }
            let name = values["Name"] ?? String(format: "0x%08X", id)
            switch kind {
            case "Parameter":
                result.parameters[id] = .init(name: name, min: Double(values["MinValue"] ?? "") ?? 0,
                                              max: Double(values["MaxValue"] ?? "") ?? 1,
                                              step: Double(values["StepSize"] ?? "") ?? 0.001)
            case "Action": result.actions[id] = name
            case "Mode": result.modes[id] = name
            case "Menu": result.menus[id] = name
            default: break
            }
            kind = ""
        }
    }
}

extension UInt32 {
    init?(hex: String) {
        let s = hex.lowercased().hasPrefix("0x") ? String(hex.dropFirst(2)) : hex
        self.init(s, radix: 16)
    }
}

// MARK: - Profiles

/// What one control does. Stored in JSON as {"type": "parameter", "id": "0x00033002", ...}.
struct Assignment: Codable, Equatable {
    enum Kind: String, Codable { case parameter, reset, resetBall, resetRing, action, menu, mode, shift, fine, element, keys, menuItem, speed, streamDeck, bank,
        click, modifier, pointer,  // custom build: mouse click, held modifier keys, ball as mouse pointer
        screenDrag, screenClick,   // custom build: drag / click a spot in the app's window (Warp Engine style)
        hdrExposure, hdrZones,     // custom build: Resolve's HDR palette, an exposure on a knob / the zones shown
        mouseScroll,               // custom build: a ring or knob scrolls like a mouse wheel
        pageToggle, trimToggle     // custom build: Resolve: Color / Edit page, Selection / Trim mode, each press the other

        /// Custom build (custom.26): a kind this build doesn't know (an older or newer build wrote it) no longer makes
        /// the whole preset unreadable. custom.24 dropped custom.23's "menuToggle" and nana's Resolve preset stopped
        /// loading. "menuToggle" becomes the page toggle (Profile.migrateMenuToggles makes Selection / Trim ones
        /// trimToggle); anything else becomes a menu command with nothing chosen, which does nothing.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? (raw == "menuToggle" ? .pageToggle : .menuItem)
        }
    }
    var type: Kind
    var id: String?             // hex Tangent ID for parameter/reset/action/menu/mode; streamDeck: the MCP Deck action's ID
    var ball: Int?              // resetBall / resetRing: resets what ball n (X, Y) or ring n is assigned to; speed: wheel n, nil = all
    var panel: String?          // element: "tk", "mf", "kb" or "bt" (Element panel the control belongs to)
    var number: Int?            // element: button or encoder number on that panel
    var page: [Int]?            // element on a Resolve page: [main page index, page button]; switched to first
    var sensitivity: Double?    // multiplies the movement, default 1
    var invert: Bool?
    var acceleration: Double?   // 0 = steady; up to 3: fast moves count for more (counts ^ (1 + acceleration))
    var toggle: Bool?           // shift / fine / speed: one press turns it on, the next off (default: on while held)
    var nudge: Double?          // parameter on a button (Stream Deck): % of the parameter's range per press, signed
    var name: String?           // label only, for humans reading the file
    var keys: [Shortcut]?       // keys: a button's shortcut; knobs and rings: [clockwise, counter-clockwise]
    var menuPath: [String]?     // menuItem: the app's menu bar item, by titles ["File", "Export", "ProRes"]
    var speed: Double?          // speed: how much faster (2) or slower (0.5) the wheel's ball and ring move while on
    var title: String?          // custom name shown in Mapping and the on-screen label instead of the action's (display only)
    var step: Int?              // bank: +1 next bank, -1 previous (wraps round); nil = go to `bank`
    var bank: Int?              // bank: the bank to go to (1, 2...) when there's no step
    var group: String?          // bank: which controls change bank: "knobs", "buttons" or "balls"; nil = all three
                                // (bank's `panel`: nil = the panel the button is on, "all" = every panel)
    // Custom build (mouse):
    var mouse: Int?             // click: 0 left (default), 1 right, 2 middle
    var mods: UInt?             // modifier: CGEvent/NSEvent modifier bits held while on (⌘ ⌥ ⌃ ⇧)
    var scroll: Double?         // pointer: ring scroll speed, default 1, 0 = the ring does nothing
    var smooth: Double?         // pointer (Mouse ball): ms the pointer trails the ball to glide between the panel's
                                // bursts, nil = Mapper.pointerSmoothDefault, 0 = move at each report
    var spot: [Double]?         // screenDrag / screenClick: [x, y] points from the top-left of the app's main window
    var layer: Int?             // shift: 2 = Shift 2, 3 = Shift 3 (layers of their own), nil = Shift (1)
    var zone: Int?              // hdrExposure: 0 Black, 1 Dark, 2 Shadow, 3 Light, 4 Highlight, 5 Specular, 6 Global
                                // (hdrZones: step -1 = the left three zones, +1 = the right three)
    var hold: Bool?             // bank to a given bank: only while held, back on release;
                                // toggle = on / off with each press (back to bank 1)
                                // (pointer's `ball` = the wheel that becomes the mouse, nil = Gain;
                                //  sensitivity / acceleration = pointer speed / curve; invert = scroll direction)

    var tangentID: UInt32? { id.flatMap { UInt32(hex: $0) } }
}

/// A keyboard shortcut: macOS virtual key code, modifier flags (NSEvent/CGEvent bits) and a label.
struct Shortcut: Codable, Equatable {
    var code: UInt16; var mods: UInt; var label: String
    static let none: UInt16 = 0xFFFF  // placeholder: a knob with only its counter-clockwise key set
}

/// Custom build: a pageToggle / trimToggle press. `which` is "pages" or "trim" (ResolveMenus.toggle); `firstNext`:
/// the side counting presses would pick (Color, Selection). App goes by Resolve's own tick marks when it shows them.
struct MenuToggle: Equatable { var which: String; var firstNext: Bool; var key: String }

enum ResolveMenus {
    /// Custom build: Resolve's menu items for the toggle presets, found by title in its menu bar (`read`):
    /// "pages" = Color and Edit under a menu with "Page" in its name, "trim" = Selection Mode and Trim Edit Mode.
    /// Keyboard shortcuts for when the menus don't have them (Resolve's defaults: Shift-6 Color, Shift-4 Edit,
    /// A Selection, T Trim; Mac key codes).
    static func keys(_ which: String) -> (first: Shortcut, second: Shortcut) {
        let shift: UInt = 1 << 17
        if which == "pages" {
            return (Shortcut(code: 22, mods: shift, label: "⇧6"), Shortcut(code: 21, mods: shift, label: "⇧4"))
        }
        return (Shortcut(code: 0, mods: 0, label: "A"), Shortcut(code: 17, mods: 0, label: "T"))
    }

    static func toggle(_ which: String, in menus: [[String]]) -> (first: [String], second: [String])? {
        func leaf(_ match: (String) -> Bool, under parent: ((String) -> Bool)? = nil) -> [String]? {
            menus.first { p in
                guard let last = p.last?.lowercased(), match(last) else { return false }
                guard let parent else { return true }
                return p.dropLast().contains { parent($0.lowercased()) }
            }
        }
        if which == "pages" {
            let page: (String) -> Bool = { $0.contains("page") }
            guard let color = leaf({ $0 == "color" || $0 == "colour" }, under: page),
                  let edit = leaf({ $0 == "edit" }, under: page) else { return nil }
            return (color, edit)
        }
        guard let selection = leaf({ $0.hasPrefix("selection mode") || $0.hasPrefix("normal edit mode") }),
              let trim = leaf({ $0.hasPrefix("trim edit mode") || $0 == "trim mode" }) else { return nil }
        return (selection, trim)
    }
}

/// A key the bridge presses or releases in the front app.
struct KeyPress: Equatable { var shortcut: Shortcut; var down: Bool }

/// Custom build: what the bridge does with the Mac's mouse. App sends them through MouseSender.
enum MouseAction: Equatable {
    case move(dx: Double, dy: Double)   // points, screen direction (+y = down)
    case scroll(Int)                    // pixels, + = content moves down (like a wheel turned away)
    case button(Int, down: Bool)        // 0 left, 1 right, 2 middle
    case drag(x: Double, y: Double, dx: Double, dy: Double)  // drag from a spot in the app's window, points
    case clickAt(x: Double, y: Double, count: Int)  // click a spot in the app's window (count times), pointer goes back
    case menu([String])                 // press an item of the spot app's menu bar, then give it a moment

    var isSpot: Bool { switch self { case .drag, .clickAt, .menu: return true; default: return false } }
}

/// Custom build: one axis of the Mouse ball, replayed a little late and drawn as straight lines between
/// the panel's reports, so the pointer glides like a mouse's. A mouse reports 125 to 1000 times a second;
/// the panel sends ball movement in bursts about every 40 ms (25 a second over USB, X and Y often in separate
/// reports 5 to 8 ms apart; about 20 a second over Bluetooth). Moving the pointer at each report jumps.
struct PointerTrack {
    /// Usual time between bursts (USB).
    static let gap = 0.04
    /// Reports closer than this to the previous one on the same axis belong to its burst.
    static let burst = 0.015
    private var points: [(t: Double, p: Double)] = []  // report time, all movement up to it
    private(set) var total = 0.0
    private var sent = 0.0
    /// Last replay time asked for (take).
    private var played = -Double.infinity

    /// A report: d points at time t (seconds, rising). `span`: the usual time between bursts (ReportCadence).
    mutating func add(_ d: Double, at t: Double, span: Double = PointerTrack.gap) {
        if let last = points.last, t - last.t < Self.burst, points.count >= 2 {
            total += d
            points[points.count - 1].p = total  // same burst: one point
            return
        }
        // Starting after a rest: glide over one burst gap instead of jumping.
        let rest = points.last.map { t - $0.t > span * 2.5 } ?? true
        var start = rest ? t - span : -Double.infinity
        // A late burst, with the replay already past the last one: glide on from where the pointer is, no jump.
        if let last = points.last, played > last.t { start = max(start, played) }
        if start > (points.last?.t ?? -Double.infinity), start < t { points.append((start, total)) }
        total += d
        points.append((t, total))
    }

    /// The movement due by time t that wasn't taken yet.
    mutating func take(at t: Double) -> Double {
        played = max(played, t)
        while points.count >= 2 && points[1].t <= t { points.removeFirst() }
        var p = total
        if points.count >= 2 {
            let a = points[0], b = points[1]
            p = t <= a.t ? a.p : a.p + (b.p - a.p) * (t - a.t) / (b.t - a.t)
        }
        let d = p - sent
        sent = p
        return d
    }

    /// Nothing left to send.
    var idle: Bool { points.count <= 1 && sent == total }
    mutating func reset() { self = PointerTrack() }
}

/// Custom build: how often the ball's bursts come (USB about 40 ms apart, Bluetooth about 50, both with jitter),
/// so the pointer is replayed late enough that the next burst is always there before it runs out. Too short a
/// delay made it stop at each burst and catch up: fragmented movement.
struct ReportCadence {
    private(set) var mean = PointerTrack.gap
    private(set) var dev = 0.004
    private var last = -Double.infinity        // last report, any axis
    private var burstStart = -Double.infinity

    mutating func report(at t: Double) {
        defer { last = t }
        guard t - last >= PointerTrack.burst else { return }  // X and Y of one burst come a few ms apart
        let i = t - burstStart
        burstStart = t
        guard i < 0.15 else { return }  // after a rest: no gap to learn from
        mean += 0.15 * (i - mean)
        dev += 0.15 * (abs(i - mean) - dev)
    }

    /// How late to replay the ball: the usual gap plus room for a late burst.
    var delay: Double { min(0.15, mean + 2.5 * dev + 0.004) }
}

/// Custom build (custom.21): whether Resolve plays, and which way, from the timecode it writes on the Mf panel's
/// display (Tangent gives no play state). Playing = the timecode keeps changing the same way at its usual rhythm.
struct PlayWatch {
    private var last: Int?
    private var changes: [(at: Double, step: Int)] = []
    /// Timecode changes before this time are the transport wheel's own (jogging), not playback.
    var ignoreUntil = -Double.infinity

    /// "01:00:12:05" (or with ";" for drop frame) as a number that rises with time; nil if the text has none.
    static func position(_ text: String) -> Int? {
        // Resolve draws highlighted characters with the high bit set (byte | 0x80): read them plain
        let c: [Character] = text.unicodeScalars.map { u -> Character in
            u.value >= 0x80 && u.value <= 0xFF ? Character(Unicode.Scalar(UInt8(u.value & 0x7F))) : Character(u)
        }
        guard c.count >= 11 else { return nil }
        for i in 0...(c.count - 11) {
            let digits = [0, 1, 3, 4, 6, 7, 9, 10].map { c[i + $0] }
            guard digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
                  [2, 5, 8].allSatisfy({ c[i + $0] == ":" || c[i + $0] == ";" }) else { continue }
            let n: [Int] = digits.compactMap { $0.wholeNumberValue }
            let hours: Int = n[0] * 10 + n[1], minutes: Int = n[2] * 10 + n[3]
            let seconds: Int = n[4] * 10 + n[5], frames: Int = n[6] * 10 + n[7]
            return (hours * 60 + minutes) * 6000 + seconds * 100 + frames
        }
        return nil
    }

    mutating func timecode(_ text: String, at t: Double) {
        guard let v = Self.position(text) else { return }
        defer { last = v }
        guard let l = last, v != l else { return }
        if t < ignoreUntil { changes = []; return }
        changes.append((t, v > l ? 1 : -1))
        changes.removeAll { t - $0.at > 2.5 }
    }

    /// +1 playing forward, -1 in reverse, nil stopped (or unknown).
    func direction(at t: Double) -> Int? {
        guard changes.count >= 2, let newest = changes.last else { return nil }
        let gaps = zip(changes.dropFirst(), changes).map { $0.at - $1.at }.sorted()
        guard t - newest.at < max(0.15, gaps[gaps.count / 2] * 2.5) else { return nil }
        guard changes.suffix(3).allSatisfy({ $0.step == newest.step }) else { return nil }
        return newest.step
    }
}

/// Custom build (custom.22): Resolve's play state from everything Panel Hub can see. The timecode on a panel
/// display (one PlayWatch per display line) is trusted once it has shown playback; until then, the play state
/// follows the Play / Stop presses Panel Hub sees (panel buttons, its own resumes, Space / J / K / L in Resolve).
struct PlayState {
    private var watches: [String: PlayWatch] = [:]
    private var timecodeProven = false
    /// From presses: +1 playing, -1 in reverse, nil stopped.
    var pressed: Int?

    mutating func timecode(_ text: String, key: String, at t: Double) {
        guard PlayWatch.position(text) != nil else { return }
        watches[key, default: PlayWatch()].timecode(text, at: t)
    }

    /// The transport wheel moved: timecode changes until `t` are its own.
    mutating func jogging(until t: Double) {
        for k in watches.keys { watches[k]?.ignoreUntil = t }
    }

    mutating func press(_ mf: Int) {
        switch mf {
        case ResolveNav.mfPlay: pressed = 1
        case ResolveNav.mfPlayReverse: pressed = -1
        case ResolveNav.mfStop: pressed = nil
        default: break
        }
    }

    /// A key pressed in Resolve: Space plays or stops, L plays, J plays in reverse, K stops (Mac key codes).
    mutating func key(_ code: UInt16) {
        switch code {
        case 49: pressed = pressed == nil ? 1 : nil
        case 37: pressed = 1
        case 38: pressed = -1
        case 40: pressed = nil
        default: break
        }
    }

    mutating func direction(at t: Double) -> Int? {
        if let d = watches.values.lazy.compactMap({ $0.direction(at: t) }).first {
            timecodeProven = true
            return d
        }
        return timecodeProven ? nil : pressed
    }
}

/// Custom build: ball counts for an Element encoder (Resolve's colour wheels), to be paced.
struct PacedCount: Equatable {
    var panel: UInt32, encoder: UInt32, amount: Double
}

/// Custom build: Micro ball counts for Resolve, spread over the time between the panel's bursts like the Mouse
/// ball's pointer, so a colour wheel moves a count at a time instead of jumping about 25 times a second (nana:
/// "the color balls are not moving smooth"). Replayed ReportCadence.delay late; Resolve takes whole counts only.
struct EncoderPacer {
    private struct Lane { var track = PointerTrack(); var rest = 0.0 }
    private var lanes: [UInt64: Lane] = [:]
    private(set) var cadence = ReportCadence()
    private var played = -Double.infinity

    mutating func add(_ c: PacedCount, at t: Double) {
        cadence.report(at: t)
        let k = UInt64(c.panel) << 32 | UInt64(c.encoder)
        lanes[k, default: Lane()].track.add(c.amount, at: t, span: cadence.mean)
    }

    /// Whole counts due by `now`, per encoder; fractions wait for the next.
    mutating func take(at now: Double) -> [PacedCount] {
        let at = max(played, now - cadence.delay)
        played = at
        var out: [PacedCount] = []
        for k in lanes.keys.sorted() {
            guard var lane = lanes[k] else { continue }
            lane.rest += lane.track.take(at: at)
            let whole = lane.rest.rounded(.towardZero)
            lane.rest -= whole
            lanes[k] = lane
            if whole != 0 { out.append(PacedCount(panel: UInt32(k >> 32), encoder: UInt32(k & 0xFFFF_FFFF), amount: whole)) }
        }
        return out
    }

    var idle: Bool { lanes.values.allSatisfy { $0.track.idle } }
}

/// Custom build: the modifier keys a held-modifier button can hold (same bits as NSEvent and CGEvent).
enum ModifierBits {
    static let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20
    static let all = shift | control | option | command
    /// In the order macOS shows them.
    static let symbols: [(UInt, String)] = [(control, "⌃"), (option, "⌥"), (shift, "⇧"), (command, "⌘")]
    static func label(_ m: UInt) -> String { symbols.filter { m & $0.0 != 0 }.map(\.1).joined() }
}

struct Layout: Codable, Equatable {
    var controls: [String: Assignment] = [:]
    var shift: [String: Assignment]? = nil   // used while a "shift" button is held
    var shift2: [String: Assignment]? = nil  // custom build: used while a Shift 2 button is held (wins over Shift)
    var shift3: [String: Assignment]? = nil  // custom build (custom.30): used while a Shift 3 button is held
    /// Banks 2, 3... ("2" -> what controls do there). Bank 1 is `controls` and `shift` above. A control a bank
    /// doesn't set does what it does in bank 1, so a bank only needs what changes.
    var banks: [String: Bank]? = nil

    struct Bank: Codable, Equatable {
        var controls: [String: Assignment] = [:]
        var shift: [String: Assignment]? = nil
        var shift2: [String: Assignment]? = nil
        var shift3: [String: Assignment]? = nil
    }

    /// How many banks: 1 plus the highest one made in Mapping (an empty bank still counts).
    var bankCount: Int { max(1, banks?.keys.compactMap { Int($0) }.max() ?? 1) }

    /// What a control does in a bank, Shift on or off, falling back to bank 1 and to the normal layer.
    func lookup(_ key: String, bank: Int = 1, shifted: Bool, shifted2: Bool = false, shifted3: Bool = false) -> Assignment? {
        let b = bank > 1 ? banks?[String(bank)] : nil
        if shifted3, let a = b?.shift3?[key] ?? shift3?[key] { return a }  // custom build: Shift 3
        if shifted2, let a = b?.shift2?[key] ?? shift2?[key] { return a }  // custom build: Shift 2
        if shifted, let a = b?.shift?[key] ?? shift?[key] { return a }
        return b?.controls[key] ?? controls[key]
    }
}

struct Profile: Codable, Equatable {
    var app: String                         // Tangent application name (ApplicationDefinition)
    var layouts: [String: Layout]           // key: mode ID ("0x00010001") or "default"
    /// Feel multipliers (Feel window), 1 = default. Step 2 adds acceleration curves.
    var ballXSpeed: Double? = nil, ballYSpeed: Double? = nil, ringSpeed: Double? = nil, knobSpeed: Double? = nil
    /// Preset name; it's the file name on disk, so it isn't stored inside the file.
    var name: String? = nil
    /// Apps that don't speak Tangent: matched to the front app by bundle ID (keyboard only).
    var bundleID: String? = nil
    /// Speed while Fine is on (default Mapper.fineFactor, a quarter).
    var fineSpeed: Double? = nil
    /// On-screen label for this app (default on), and for its balls and rings (default on).
    var label: Bool? = nil, labelBallsRings: Bool? = nil
    /// Which panel the preset is for: nil = the Micro, "element" = the Tangent Element (its own presets per app).
    var panel: String? = nil
    /// Custom build: Resolve's HDR palette on screen, picked in Mapping: "left" / "right" (the bank arrows),
    /// "exp1" / "exp2" / "exp3" (Exp of the three wheels shown, left to right), "global" (Global Exp).
    /// [x, y] points from the top-left of Resolve's main window.
    var hdrSpots: [String: [Double]]? = nil
    /// Custom build: how many zones one click on an HDR bank arrow moves (1, or 3 for a page). nil = 1.
    var hdrStep: Int? = nil
    /// Custom build: a light per LED button, overriding the automatic one: "off", "on", "held" (while pressed),
    /// "toggle" (on / off with each press), "shift1", "shift2" (while that Shift is on). Key: "button n".
    var lights: [String: String]? = nil

    static let element = "element"
    var isElement: Bool { panel == Self.element }
    /// Key of the app's presets for one panel in PresetStore (the app's name for the Micro).
    static func key(_ app: String, element: Bool) -> String { element ? app + " (Element)" : app }
    var storeKey: String { Self.key(app, element: isElement) }

    static let defaultLayout = "default"
    /// Used when the front app has no preset and no Tangent app is connected.
    static let anyApp = "Any Other App"
    /// Keyboard-only presets: no Tangent parameter list.
    var keyboardOnly: Bool { bundleID != nil || app == Self.anyApp }

    /// Custom build: custom.6 made "Shift 2" a button going to bank 2; Shift 2 is its own layer now. Turns those
    /// buttons into Shift 2 buttons and, when nothing else in the layout uses banks, moves bank 2 into Shift 2.
    /// Custom build (custom.26): custom.23's "menuToggle" buttons (two menu paths) load as pageToggle (Kind's
    /// decoder); those that switched Selection / Trim become trimToggle. The menu paths aren't used any more.
    mutating func migrateMenuToggles() {
        func fix(_ d: [String: Assignment]?) -> [String: Assignment]? {
            d?.mapValues { a in
                guard a.type == .pageToggle, let path = a.menuPath else { return a }
                var b = a
                let words = path.joined(separator: " ").lowercased()
                if words.contains("trim") || words.contains("selection") { b.type = .trimToggle }
                b.menuPath = nil
                return b
            }
        }
        for (name, var l) in layouts {
            l.controls = fix(l.controls) ?? [:]
            l.shift = fix(l.shift)
            l.shift2 = fix(l.shift2)
            l.shift3 = fix(l.shift3)
            l.banks = l.banks?.mapValues { b in
                var b = b
                b.controls = fix(b.controls) ?? [:]
                b.shift = fix(b.shift)
                b.shift2 = fix(b.shift2)
                b.shift3 = fix(b.shift3)
                return b
            }
            layouts[name] = l
        }
    }

    mutating func migrateShift2() {
        func isOld(_ a: Assignment?) -> Bool { a?.type == .bank && a?.title == "Shift 2" && a?.bank == 2 && a?.step == nil }
        for (name, var l) in layouts {
            let keys = l.controls.keys.filter { isOld(l.controls[$0]) }
            guard !keys.isEmpty else { continue }
            for k in keys {
                var a = Assignment(type: .shift, toggle: l.controls[k]?.toggle, title: "Shift 2")
                a.layer = 2
                l.controls[k] = a
            }
            let otherBanks = l.controls.values.contains { $0.type == .bank } || (l.shift ?? [:]).values.contains { $0.type == .bank }
            if !otherBanks, l.bankCount == 2, let b = l.banks?["2"], b.shift == nil, l.shift2 == nil {
                l.shift2 = b.controls.isEmpty ? nil : b.controls
                l.banks = nil
            }
            layouts[name] = l
        }
    }

    /// What a control does in one layout, bank and layer, without falling back (for editing).
    func assignment(_ key: String, layout: String, shift: Bool, shift2: Bool = false, shift3: Bool = false, bank: Int = 1) -> Assignment? {
        if bank > 1 {
            let b = layouts[layout]?.banks?[String(bank)]
            if shift3 { return b?.shift3?[key] }
            return shift2 ? b?.shift2?[key] : shift ? b?.shift?[key] : b?.controls[key]
        }
        let l = layouts[layout]
        if shift3 { return l?.shift3?[key] }
        return shift2 ? l?.shift2?[key] : shift ? l?.shift?[key] : l?.controls[key]
    }

    /// Set or clear (nil) what a control does. A new mode layout starts as a copy of the default one,
    /// because the bridge uses a mode's layout instead of the default, not on top of it.
    mutating func assign(_ a: Assignment?, to key: String, layout: String, shift: Bool, shift2: Bool = false, shift3: Bool = false, bank: Int = 1) {
        var l = layouts[layout] ?? layouts[Self.defaultLayout] ?? Layout()
        if bank > 1 {
            var banks = l.banks ?? [:]
            var b = banks[String(bank)] ?? Layout.Bank()
            if shift3 {
                var sh = b.shift3 ?? [:]
                sh[key] = a
                b.shift3 = sh.isEmpty ? nil : sh
            } else if shift2 {
                var sh = b.shift2 ?? [:]
                sh[key] = a
                b.shift2 = sh.isEmpty ? nil : sh
            } else if shift {
                var sh = b.shift ?? [:]
                sh[key] = a
                b.shift = sh.isEmpty ? nil : sh
            } else {
                b.controls[key] = a
            }
            banks[String(bank)] = b
            l.banks = banks
        } else if shift3 {
            var sh = l.shift3 ?? [:]
            sh[key] = a
            l.shift3 = sh.isEmpty ? nil : sh
        } else if shift2 {
            var sh = l.shift2 ?? [:]
            sh[key] = a
            l.shift2 = sh.isEmpty ? nil : sh
        } else if shift {
            var sh = l.shift ?? [:]
            sh[key] = a
            l.shift = sh.isEmpty ? nil : sh
        } else {
            l.controls[key] = a
        }
        layouts[layout] = l
    }

    /// Put a colour wheel (an app binding: X, Y, level) on a ball, keeping each control's sensitivity
    /// and invert. withRing also puts the level on that ball's ring.
    mutating func assignWheel(_ b: AppControls.Binding, ball: Int, withRing: Bool, layout: String, shift: Bool, shift2: Bool = false, shift3: Bool = false,
                              bank: Int = 1, names: [UInt32: AppControls.Parameter]) {
        var targets: [(Control, Int)] = [(.ballX(ball), 0), (.ballY(ball), 1)]
        if withRing { targets.append((.ring(ball), 2)) }
        for (c, n) in targets where n < b.members.count {
            var a = assignment(c.key, layout: layout, shift: shift, shift2: shift2, shift3: shift3, bank: bank) ?? Assignment(type: .parameter)
            a.type = .parameter
            a.id = String(format: "0x%08X", b.members[n])
            a.name = names[b.members[n]]?.name
            assign(a, to: c.key, layout: layout, shift: shift, shift2: shift2, shift3: shift3, bank: bank)
        }
    }

    /// Add a bank (empty: it does what bank 1 does until controls are set in it) to a layout. Returns its number.
    @discardableResult
    mutating func addBank(layout: String) -> Int {
        var l = layouts[layout] ?? layouts[Self.defaultLayout] ?? Layout()
        let n = l.bankCount + 1
        l.banks = (l.banks ?? [:]).merging([String(n): Layout.Bank()]) { a, _ in a }
        layouts[layout] = l
        return n
    }

    /// Remove bank n (2 or more) from a layout; the banks after it move down one.
    mutating func removeBank(_ n: Int, layout: String) {
        guard n > 1, var l = layouts[layout], let banks = l.banks else { return }
        var next: [String: Layout.Bank] = [:]
        for (k, b) in banks { if let i = Int(k), i != n { next[String(i > n ? i - 1 : i)] = b } }
        l.banks = next.isEmpty ? nil : next
        layouts[layout] = l
    }

    func layout(mode: UInt32?) -> Layout? {
        if let m = mode, let l = layouts[String(format: "0x%08X", m)] ?? layouts[String(format: "0x%08x", m)] { return l }
        return layouts["default"]
    }
}

// MARK: - Mapping engine

/// Turns panel events into Hub messages for one app, given its profile, mode and controls file.
struct Mapper {
    /// Custom build: Shift works like Caps Lock (nana). A toggle Shift button latches its layer (1 Shift, 2 Shift 2;
    /// pressing it again, or the other layer's toggle, lets go: the last one pressed wins). A held Shift button gives
    /// its layer while held, or, when its layer is the latched one, takes the layer away while held (Shift on Caps
    /// Lock). The last held one wins.
    var shiftLatch = 0
    private var shiftHolds: [(button: Int, layer: Int)] = []
    /// The Shift layer in use now: 0 none, 1 Shift, 2 Shift 2, 3 Shift 3.
    var shiftLayer: Int {
        if let h = shiftHolds.last?.layer { return h == shiftLatch ? 0 : h }
        return shiftLatch
    }
    /// 1 while Shift (layer 1) is in use. Setting it (Mapping's toolbar, Stream Deck) latches or unlatches it.
    var shiftHeld: Int {
        get { shiftLayer == 1 ? 1 : 0 }
        set { setShiftLayer(1, on: newValue > 0) }
    }
    /// Custom build: 1 while Shift 2 is in use; setting it works like shiftHeld.
    var shift2Held: Int {
        get { shiftLayer == 2 ? 1 : 0 }
        set { setShiftLayer(2, on: newValue > 0) }
    }
    /// Custom build (custom.30): 1 while Shift 3 is in use; setting it works like shiftHeld.
    var shift3Held: Int {
        get { shiftLayer == 3 ? 1 : 0 }
        set { setShiftLayer(3, on: newValue > 0) }
    }
    /// The layer a Shift button gives: 1, 2 or 3.
    static func layerOfShift(_ a: Assignment) -> Int { a.layer == 2 || a.layer == 3 ? a.layer! : 1 }
    mutating func setShiftLayer(_ layer: Int, on: Bool) {
        guard (shiftLayer == layer) != on else { return }
        shiftHolds = []
        shiftLatch = on ? layer : 0
    }
    /// Custom build: the HDR zone in the first of the three wheels Resolve shows (0 Black ... 3 Light), as far as
    /// we know: our bank clicks move it; nil until a knob or button has put it somewhere known.
    var hdrOffset: Int?
    /// Custom build: buttons whose light is "on / off with each press" and on now.
    private(set) var lightToggled: Set<Int> = []
    var fineHeld = 0
    static let fineFactor = 0.25, wheelSpeedDefault = 2.0
    /// Speed buttons that are on: wheel (0...2, -1 = all wheels) -> factor for its ball and ring.
    var wheelSpeed: [Int: Double] = [:]
    /// Keys to press or release in the front app, from the last handle() calls; the caller sends and clears them.
    var keyPresses: [KeyPress] = []
    var menuPresses: [[String]] = []   // menu bar items for the app to press (App does it, through Accessibility)
    var menuToggles: [MenuToggle] = []  // custom build: pageToggle / trimToggle presses (App picks the side)
    var menuToggled: [String: Bool] = [:]  // custom build: per control, true = the first side is on (next: second)
    var streamDeckPresses: [Assignment] = []   // MCP Deck actions to fire (App does it, through StreamDeckMCP)
    /// Bank each panel's knobs, buttons and balls are on ("micro knobs", "kb1 knobs", "tk2 balls"), 1 if not set;
    /// allBanks: per group, set by a bank button for every panel.
    var banks: [String: Int] = [:], allBanks: [String: Int] = [:]
    static let bankGroups = ["knobs", "buttons", "balls"]
    /// The bank the last bank button went to (App shows it and turns Mapping to it).
    var lastBank: Int?

    // MARK: Custom build: mouse
    /// Mouse moves, clicks and scrolls from the last handle() calls; the caller sends and clears them.
    var mouseActions: [MouseAction] = []
    /// Held-modifier buttons that are on: panel button -> modifier bits.
    private(set) var heldModifiers: [Int: UInt] = [:]
    /// Every modifier the panel holds now (App keeps the Mac's modifier keys in step with it).
    var modifierFlags: UInt { heldModifiers.values.reduce(0, |) }
    /// Wheels that are the mouse pointer now: wheel -> the button's assignment (speed, curve, scroll).
    private(set) var pointer: [Int: Assignment] = [:]
    /// Click buttons held now: panel button -> mouse button.
    private(set) var mouseDown: [Int: Int] = [:]
    private var scrollRemainder: [Int: Double] = [:]
    /// Mouse scroll on a ring or knob: pixel fractions not sent yet, by control.
    private var scrollRest: [String: Double] = [:]
    /// A knob gives ~4096 counts a turn, a ring ~300: knobs scroll this much per count (about the same per turn).
    static let knobScrollFactor = 0.075
    /// Mouse scroll's turning speed per control (turns a second, smoothed) and when it last moved.
    private var scrollSpeed: [String: (v: Double, at: Date)] = [:]
    /// Mouse scroll acceleration when none is set: like a mouse wheel on the Mac (nana: Logitech's feel).
    static let scrollAccelerationDefault = 1.0
    /// Turns a second below which Mouse scroll isn't accelerated (a slow, notch-by-notch turn).
    static let scrollAccelFloor = 0.4

    /// Mouse scroll's acceleration, from turning speed like a mouse wheel on the Mac (not report size, which
    /// differs between rings and knobs): slow turns scroll a steady amount per count, faster ones
    /// (speed / floor) ^ a times more, at most 20x. 0 = off.
    mutating func scrollGain(_ c: Control, _ u: Double, _ acceleration: Double?) -> Double {
        let perTurn: Double
        if case .knob = c { perTurn = 4096 } else { perTurn = 300 }
        let last = scrollSpeed[c.key]
        let gap = last.map { eventTime.timeIntervalSince($0.at) } ?? 1
        let v = abs(u) / perTurn / min(0.1, max(0.004, gap))
        let speed = gap < 0.2 ? ((last?.v ?? v) + v) / 2 : v  // smoothed over reports while turning
        scrollSpeed[c.key] = (speed, eventTime)
        let a = acceleration ?? Self.scrollAccelerationDefault
        guard a > 0.01 else { return 1 }
        return min(20, max(1, pow(speed / Self.scrollAccelFloor, a)))
    }
    /// Points per ball count at pointer speed 1, pixels per ring count at scroll speed 1 (~300 counts a turn).
    /// First guesses: tuned by feel with the sliders.
    static let pointerPoints = 1.5, scrollPixels = 4.0, pointerAccelerationDefault = 0.5
    /// Smoothing of the Mouse ball, ms (see PointerTrack). The panel's bursts come about every 40 ms over USB.
    static let pointerSmoothDefault = 45.0
    /// Smoothing of the latest pointer move, seconds; App hands it to MouseSender with the moves.
    private(set) var pointerSmooth = Mapper.pointerSmoothDefault / 1000
    /// The wheel a new "Mouse pointer" button takes: the right ball (Gain).
    static let pointerWheelDefault = 2
    /// Drag on screen: points per count at sensitivity 1. Balls and rings: 1 (a ring ~300 a turn);
    /// knobs (4096 counts a turn): 0.1, about 400 points a turn. First guesses, tuned by feel.
    static func dragPoints(_ c: Control) -> Double { if case .knob = c { return 0.1 } else { return 1 } }

    /// The wheel a ball axis or ring belongs to.
    static func wheel(_ c: Control) -> Int? {
        switch c {
        case .ballX(let w), .ballY(let w), .ring(let w): return w
        case .knob, .button: return nil
        }
    }
    /// Whether a wheel is the mouse pointer now (its ball and ring send nothing to the app).
    func isPointer(_ c: Control) -> Bool { Self.wheel(c).map { pointer[$0] != nil } ?? false }
    /// Whether a control moves the mouse now: a toggled wheel, a ball set to Mouse, or its scrolling ring.
    func movesMouse(_ c: Control, layout: Layout) -> Bool {
        if isPointer(c) { return true }
        guard let w = Self.wheel(c), let p = assignment(.ballX(w), layout: layout), p.type == .pointer else { return false }
        if case .ring = c { return (p.scroll ?? 0) > 0 }
        return true
    }

    /// Let go of every mouse button and modifier and turn the pointer off, without sending anything
    /// (App releases the Mac's side with MouseSender.releaseAll): the panel went away, pause, sleep.
    mutating func releaseMouse() {
        mouseDown = [:]; heldModifiers = [:]; pointer = [:]; scrollRemainder = [:]
        for (i, a) in held where [.click, .modifier, .pointer].contains(a.type) { held[i] = nil }
    }

    /// Click, modifier and pointer buttons.
    private mutating func runMouse(_ a: Assignment, button i: Int, pressed: Bool) {
        switch a.type {
        case .click:
            if pressed {
                guard mouseDown[i] == nil else { return }
                let b = min(2, max(0, a.mouse ?? 0))
                mouseDown[i] = b
                mouseActions.append(.button(b, down: true))
            } else if let b = mouseDown.removeValue(forKey: i) {
                mouseActions.append(.button(b, down: false))
            }
        case .modifier:
            let m = (a.mods ?? 0) & ModifierBits.all
            if a.toggle == true { if pressed { heldModifiers[i] = heldModifiers[i] == nil && m != 0 ? m : nil } }
            else { heldModifiers[i] = pressed && m != 0 ? m : nil }
        case .pointer:
            let w = a.ball ?? Self.pointerWheelDefault
            if a.toggle == true { if pressed { pointer[w] = pointer[w] == nil ? a : nil } }
            else { pointer[w] = pressed ? a : nil }
            if pointer[w] == nil { scrollRemainder[w] = nil }
        default: break
        }
    }

    /// A ball or ring of a wheel that is the mouse pointer: move the pointer or scroll.
    private mutating func movePointer(_ c: Control, _ amount: Int, _ p: Assignment, profile: Profile) {
        guard let w = Self.wheel(c) else { return }
        let u = units(c, amount)
        let fine = (fineHeld > 0 ? profile.fineSpeed ?? Self.fineFactor : 1) * (wheelSpeed[w] ?? 1) * (wheelSpeed[-1] ?? 1)
        switch c {
        case .ballX, .ballY:
            let d = u * Self.pointerPoints * (p.sensitivity ?? 1) * pointerGain(w, c, u, p.acceleration) * fine
            pointerSmooth = max(0, p.smooth ?? Self.pointerSmoothDefault) / 1000
            if case .ballX = c { mouseActions.append(.move(dx: d, dy: 0)) } else { mouseActions.append(.move(dx: 0, dy: -d)) }
        case .ring:
            let speed = p.scroll ?? 1
            guard speed > 0 else { return }
            let total = (scrollRemainder[w] ?? 0) + u * Self.scrollPixels * speed * (p.invert == true ? -1 : 1) * fine
            let whole = total.rounded(.towardZero)
            scrollRemainder[w] = total - whole
            if whole != 0 { mouseActions.append(.scroll(Int(whole))) }
        case .knob, .button: break
        }
    }

    /// Custom build: a Mouse ball's latest X and Y report sizes, and the acceleration it used last.
    private struct BallRecent {
        var x = 0.0, y = 0.0, xAt = Date.distantPast, yAt = Date.distantPast, gain = 1.0, at = Date.distantPast
    }
    private var ballRecent: [Int: BallRecent] = [:]

    /// Mouse ball acceleration from the ball's speed in any direction (X and Y together, like a mouse), smoothed
    /// over reports. Per axis and per report, a diagonal sped up differently on X and Y and the speed jumped
    /// from one report to the next (choppy).
    private mutating func pointerGain(_ w: Int, _ c: Control, _ u: Double, _ acceleration: Double?) -> Double {
        guard let a = acceleration, a > 0 else { return 1 }
        var r = ballRecent[w] ?? BallRecent()
        let now = eventTime
        if case .ballX = c { r.x = abs(u); r.xAt = now } else { r.y = abs(u); r.yAt = now }
        let x = now.timeIntervalSince(r.xAt) < 0.06 ? r.x : 0  // the other axis of this burst or the last one
        let y = now.timeIntervalSince(r.yAt) < 0.06 ? r.y : 0
        let raw = Self.boost((x * x + y * y).squareRoot(), a)
        let g = now.timeIntervalSince(r.at) < 0.1 ? (r.gain + raw) / 2 : raw
        r.gain = g
        r.at = now
        ballRecent[w] = r
        return g
    }

    /// The bank group of a control: knobs (with their pushes), buttons, or balls and rings.
    func bankGroup(_ c: Control) -> String {
        switch c {
        case .knob: return "knobs"
        case .ballX, .ballY, .ring: return "balls"
        case .button(let i):
            if element { return ElementMap.source(c).map { $0.panel == .kb && $0.number < 12 } == true ? "knobs" : "buttons" }
            return i < 12 ? "knobs" : "buttons"
        }
    }
    /// The panel a control is on, for banks: "micro", or an Element unit ("kb1", "tk2").
    func bankPanel(_ c: Control) -> String {
        guard element, let s = ElementMap.source(c) else { return "micro" }
        return "\(s.panel.key)\(s.unit)"
    }
    /// The bank a control is on now (never past the layout's last bank).
    func bank(of c: Control, layout: Layout) -> Int {
        let g = bankGroup(c)
        return min(layout.bankCount, banks["\(bankPanel(c)) \(g)"] ?? allBanks[g] ?? 1)
    }
    /// What a control does now: its bank, the Shift layer while Shift is on, falling back to bank 1.
    func assignment(_ c: Control, layout: Layout) -> Assignment? {
        layout.lookup(c.key, bank: bank(of: c, layout: layout), shifted: shiftHeld > 0, shifted2: shift2Held > 0, shifted3: shift3Held > 0)
    }

    /// A bank button pressed (button `i`): move its panel's (or every panel's) groups to the next, previous or
    /// a given bank. Returns the bank it went to, for the on-screen label and Mapping.
    @discardableResult
    mutating func switchBank(_ a: Assignment, from i: Int, layout: Layout) -> Int {
        var a = a
        if a.toggle == true, bankIsOn(a, button: i) { a.bank = 1 }  // custom build: on / off, like Shift
        let count = layout.bankCount, here = Control.button(i)
        let groups = a.group.map { [$0] } ?? Self.bankGroups
        let all = a.panel == "all", panel = bankPanel(here)
        var to = 1
        for g in groups {
            let now = min(count, (all ? allBanks[g] : banks["\(panel) \(g)"] ?? allBanks[g]) ?? 1)
            if let s = a.step { to = ((now - 1 + s) % count + count) % count + 1 } else { to = min(count, max(1, a.bank ?? 1)) }
            if all {
                allBanks[g] = to
                for k in banks.keys where k.hasSuffix(" " + g) { banks[k] = nil }
            } else {
                banks["\(panel) \(g)"] = to
            }
        }
        return to
    }
    /// Custom build: whether a button that goes to a given bank has that bank on now (its groups, on its panel
    /// or on all panels). Lights its LED and turns an on / off bank button off.
    func bankIsOn(_ a: Assignment, button i: Int) -> Bool {
        guard a.type == .bank, a.step == nil else { return false }
        let target = max(1, a.bank ?? 1), panel = bankPanel(.button(i))
        let groups = a.group.map { [$0] } ?? Self.bankGroups
        return groups.allSatisfy { g in ((a.panel == "all" ? allBanks[g] : banks["\(panel) \(g)"] ?? allBanks[g]) ?? 1) == target }
    }
    /// Custom build: Resolve's HDR palette shows three zones; pressing its bank arrow enough times always ends at
    /// the left three (Black, Dark, Shadow) or the right three (Light, Highlight, Specular), wherever it was.
    static let hdrArrowClicks = 6
    /// Highest zone that can be in the first wheel (6 zones, 3 shown).
    static let hdrMaxOffset = 3
    /// Click a bank arrow (-1 left, +1 right) `count` times; the zones shown move `hdrStep` per click (Profile).
    mutating func bankHDR(_ direction: Int, count: Int, profile: Profile) {
        guard count > 0, let s = profile.hdrSpots?[direction < 0 ? "left" : "right"], s.count == 2 else { return }
        mouseActions.append(.clickAt(x: s[0], y: s[1], count: count))
        let step = max(1, profile.hdrStep ?? 1)
        if count >= Self.hdrArrowClicks { hdrOffset = direction < 0 ? 0 : Self.hdrMaxOffset }  // ran into the end: known
        else if let o = hdrOffset { hdrOffset = min(Self.hdrMaxOffset, max(0, o + direction * step * count)) }
    }
    /// Bank so zone z (0...5) is where its Exp was picked: Black, Dark, Shadow at the left end, Light,
    /// Highlight, Specular at the right end. Clicking an arrow at its end does nothing, so running into the end
    /// is always right, whatever Resolve showed (also after banking with the mouse).
    mutating func showHDRHome(_ z: Int, profile: Profile) {
        let home = z < 3 ? 0 : Self.hdrMaxOffset
        if hdrOffset != home { bankHDR(z < 3 ? -1 : 1, count: Self.hdrArrowClicks, profile: profile) }
    }
    /// Where zone z's Exp value is: its own pick, or (custom.8 picks) the wheel it's on at its end.
    static func hdrSpot(_ z: Int, profile: Profile) -> [Double]? {
        let s = profile.hdrSpots?["zone\(z)"] ?? profile.hdrSpots?["exp\(z % 3 + 1)"]
        return s?.count == 2 ? s : nil
    }
    /// After this long without an HDR action, the next one first brings up Resolve's Color page and HDR palette
    /// (nana: "not always choosing HDR" with 10 s: now every new turn or press).
    static let hdrPrepGap = 3.0
    private var hdrLastAction = Date.distantPast
    /// Resolve's menu item for its Color page.
    static let colorPageMenu = ["Workspace", "Switch to Page", "Color"]
    /// Custom build (nana: "it should go to the HDR tab, then to the wheel"): Color page, then the HDR palette's
    /// button, when the palette's button was picked and no HDR action came for a while.
    mutating func showHDRPalette(profile: Profile) {
        defer { hdrLastAction = eventTime }
        guard eventTime.timeIntervalSince(hdrLastAction) > Self.hdrPrepGap,
              let s = profile.hdrSpots?["palette"], s.count == 2 else { return }
        mouseActions.append(.menu(Self.colorPageMenu))
        mouseActions.append(.clickAt(x: s[0], y: s[1], count: 1))
        hdrOffset = nil  // the palette may have just opened: where its zones are isn't known
    }
    /// A pause this long ends an HDR knob turn: the next turn banks to its zone's end again.
    static let hdrGesture = 3.0
    private var hdrLastMove = Date.distantPast
    /// Custom build (custom.21, custom.25): Resolve ignores the transport wheel while it plays. When it plays (App
    /// sets resolvePlaying from PlayState), each step of the wheel goes as Stop, the jog, then Play the same way at
    /// once, so playback goes on from the new spot with no wait (nana: "no waiting, period").
    var resolvePlaying: Int?
    /// Play Reverse / Stop / Play (Mf 13, 14, 15) pressed through this mapper; App reads and clears them.
    var transportPresses: [Int] = []
    private(set) var transportLastMove = Date.distantPast
    /// Reports closer than this belong to one turn of the wheel, which keeps the play state it began with.
    static let transportTurnGap = 0.3
    /// The play state the turn began with (+1, -1, nil = stopped).
    private var turnPlaying: Int?
    /// Our own last Play, until Resolve's timecode shows it.
    private var resumed: (at: Date, direction: Int)?

    /// Resolve stopped (a Stop press or key seen): a turn right after it doesn't play on.
    mutating func playStopped() { resumed = nil; turnPlaying = nil }
    /// Time of the event being handled (handle's `now`), for run().
    private var eventTime = Date()
    static let hdrZoneNames = ["Black", "Dark", "Shadow", "Light", "Highlight", "Specular", "Global"]

    /// Custom build: a button's chosen light (Profile.lights).
    func light(_ mode: String, button: Int) -> Bool {
        switch mode {
        case "on": return true
        case "held": return pressed.contains(button)
        case "toggle": return lightToggled.contains(button)
        case "shift1": return shiftHeld > 0
        case "shift2": return shift2Held > 0
        case "shift3": return shift3Held > 0
        default: return false
        }
    }
    static let lightModes: [(id: String?, name: String)] = [
        (nil, "Automatic"), ("off", "Off"), ("on", "Always on"), ("held", "While pressed"),
        ("toggle", "On / off with each press"), ("shift1", "While Shift 1 is on"), ("shift2", "While Shift 2 is on"),
        ("shift3", "While Shift 3 is on"),
    ]

    /// Custom build: banks as they were before a held bank button was pressed, by button.
    private var bankSaved: [Int: (banks: [String: Int], all: [String: Int])] = [:]

    /// What each held button did when pressed: its release goes to the same control even if Shift changed in between.
    private var held: [Int: Assignment] = [:]
    private var pressed: Set<Int> = []
    private var keyRemainder: [String: Double] = [:]
    /// Knobs and rings sending keys: panel counts per key press at sensitivity 1
    /// (knob ~4096 counts a turn = 32 keys; ring ~300 a turn = 30 keys).
    static let knobCountsPerKey = 128.0, ringCountsPerKey = 10.0

    /// Which LEDs to light (output report 4 bits): Panel Hub's own state only, since apps don't report
    /// button states over Tangent. Shift / Fine while on, the button of the current app mode, any LED button while pressed.
    func leds(profile: Profile, mode: UInt32?) -> UInt64 {
        let layout = profile.layout(mode: mode)
        var mask: UInt64 = 0
        for (button, bit) in PanelReport.ledBit {
            let a = layout.flatMap { $0.lookup(Control.button(button).key, bank: bank(of: .button(button), layout: $0), shifted: false) }
            let on = (pressed.contains(button) && a?.type != .shift)  // custom build: Shift lights follow shiftLayer
                || (a?.type == .fine && fineHeld > 0)
                || (a?.type == .mode && mode != nil && a?.tangentID == mode)
                || (a?.type == .speed && wheelSpeed[a?.ball ?? -1] != nil)
                || (a?.type == .pointer && pointer[a?.ball ?? Self.pointerWheelDefault] != nil)
                || (a?.type == .modifier && heldModifiers[button] != nil)
            let bankOn = a.map { ($0.toggle == true || $0.hold == true) && bankIsOn($0, button: button) } ?? false  // custom build
            let shiftOn = a.map { $0.type == .shift && shiftLayer == Self.layerOfShift($0) } ?? false
            if let mode = profile.lights?[Control.button(button).key] {  // custom build: the light chosen in Mapping
                if light(mode, button: button) { mask |= 1 << UInt64(bit) }
                continue
            }
            if on || bankOn || shiftOn { mask |= 1 << UInt64(bit) }
        }
        // Custom build (custom.31, nana): BYPASS and DISABLE's red lights are on in the normal layer (no Shift on)
        // and only then; nothing else lights or darkens them.
        return shiftLayer == 0 ? mask | Self.redLEDs : mask & ~Self.redLEDs
    }
    /// BYPASS (bit 0) and DISABLE (bit 3), the panel's two red lights.
    static let redLEDs: UInt64 = 1 << 0 | 1 << 3

    /// Release every key still held, e.g. before switching to another app's preset.
    mutating func releaseKeys() {
        for (i, a) in held where a.type == .keys {
            if let s = a.keys?.first, s.code != Shortcut.none { keyPresses.append(KeyPress(shortcut: s, down: false)) }
            held[i] = nil
        }
        // Custom build: mouse buttons up, modifiers off, pointer off (App sends them with the keys).
        for b in mouseDown.values { mouseActions.append(.button(b, down: false)) }
        releaseMouse()
    }

    /// Acceleration curve: a report with more movement (a faster turn) counts for more than its size, while a
    /// slow move (1 count a report) keeps the plain sensitivity. So: low sensitivity for precision, high acceleration for speed.
    static func boost(_ counts: Double, _ acceleration: Double?) -> Double {
        guard let a = acceleration, a > 0 else { return 1 }
        return pow(max(1, abs(counts)), a)
    }
    /// Turning a ring nudges its ball's sensor: ignore that ball for this long after the ring moves.
    /// Custom build: only after a real turn (ringTurn counts, more than the ball moved): a hand on the ring while
    /// rolling the ball nudges the ring a count or two, and each nudge used to freeze the ball for 0.25 s (choppy).
    static let ringGuard: TimeInterval = 0.15
    static let ringTurn = 3.0
    private var lastRingMove: [Int: Date] = [:]
    /// Recent ring and ball counts per wheel, fading over about 0.1 s.
    private var wheelActivity: [Int: (ring: Double, ball: Double, at: Date)] = [:]
    /// Adds this event's counts; returns the activity just before it.
    private mutating func activity(_ w: Int, ring: Double, ball: Double) -> (ring: Double, ball: Double) {
        let last = wheelActivity[w] ?? (0, 0, eventTime)
        let k = exp(-max(0, eventTime.timeIntervalSince(last.at)) / 0.1)
        let before = (ring: last.ring * k, ball: last.ball * k)
        wheelActivity[w] = (before.ring + ring, before.ball + ball, eventTime)
        return before
    }
    /// Custom build: Micro ball counts for Resolve's colour wheels (Element encoders) go to App's EncoderPacer
    /// instead of straight out, so a wheel moves a count at a time between the panel's bursts. App turns it on.
    var paceBalls = false
    var paced: [PacedCount] = []
    /// Element encoders: fractions not sent yet, per panel/encoder. Real panels only send whole counts,
    /// and Resolve ignores fractions.
    private var elementRemainder: [String: Double] = [:]
    /// Resolve page the Bt is on, as far as we know ([main page, page button]); nil = unknown.
    /// The Micro's and the Element's mappers pass it to each other (App).
    var resolvePage: [Int]?
    /// A Bt press that didn't come through here (the Element's own Bt): Resolve's page is unknown now.
    mutating func forgetResolvePage() { resolvePage = nil }

    /// Before an action that lives on a Resolve page, switch to that page unless it's already there.
    /// A plain Bt button (no page) may change pages behind our back, so the page becomes unknown.
    private mutating func pageSwitch(for a: Assignment) -> [Data] {
        guard let page = a.page else {
            if a.panel == "bt" { resolvePage = nil }
            return []
        }
        guard page != resolvePage else { return [] }
        resolvePage = page
        return ResolveNav.frames(to: page)
    }

    /// Balls: fraction of the parameter's range per Micro ball count. Livegrade treats a ball's Hue
    /// (0 to 360) as left/right and Saturation (0 to 1) as up/down; scaled by range both feel the same.
    /// Tuned by Thomas in Livegrade, 2026-12-01: 0.062 per count on Hue felt right.
    static let ballRangeUnit = 0.062 / 360
    /// Rings and knobs: parameter step sizes per panel count (Thomas's tuning: rings 5 x 0.24).
    static let ringBase = 1.2, knobBase = 0.25

    /// Where the events come from: the Micro (default) or the Element (its own Mapper, own Shift and Fine).
    var element = false
    /// Element movement in the Micro's units, so one mapping engine serves both. Balls: the same counts.
    /// Rings: the Element gives 8 counts for one of the Micro's. Knobs: one Element count = 4 Micro knob counts.
    /// An Element control mapped to an Element control (Resolve) gets exactly its own counts back.
    static let elementRingCounts = 8.0, elementKnobCounts = 4.0

    /// Movement in Micro units: ball and ring counts, knob counts (the Micro's raw / 360).
    func units(_ c: Control, _ amount: Int) -> Double {
        switch c {
        case .knob: return element ? Double(amount) * Self.elementKnobCounts : Double(amount) / Double(PanelReport.knobStep)
        case .ring: return element ? Double(amount) / Self.elementRingCounts : Double(amount)
        default: return Double(amount)
        }
    }

    /// Whether this event goes through the preset: the control has an assignment now (Shift layer first),
    /// or a button is released that was pressed through one. Otherwise the Element passes it through as it is.
    func handles(_ event: PanelEvent, profile: Profile, mode: UInt32?) -> Bool {
        guard let layout = profile.layout(mode: mode) else { return false }
        let c: Control
        switch event {
        case .button(let i, let pressed):
            if !pressed {
                let normal = layout.lookup(Control.button(i).key, bank: bank(of: .button(i), layout: layout), shifted: false)
                return held[i] != nil || normal.map { $0.type == .shift || $0.type == .fine } == true
            }
            c = .button(i)
        case .move(let m, _): c = m
            if isPointer(m) { return true }  // custom build: the mouse, never passed through
            if case .ring(let w) = m, let p = assignment(.ballX(w), layout: layout), p.type == .pointer, (p.scroll ?? 0) > 0 { return true }
        }
        return assignment(c, layout: layout) != nil
    }

    mutating func handle(_ event: PanelEvent, profile: Profile, mode: UInt32?, controls: AppControls?, now: Date = Date()) -> [Data] {
        guard let layout = profile.layout(mode: mode) else { return [] }
        eventTime = now
        let current = self
        func assignment(_ c: Control) -> Assignment? { current.assignment(c, layout: layout) }
        switch event {
        case .button(let i, let pressed):
            if pressed { self.pressed.insert(i) } else { self.pressed.remove(i) }
            if pressed, profile.lights?[Control.button(i).key] == "toggle" { lightToggled.formSymmetricDifference([i]) }
            // shift/fine look at the normal layer so releasing works even while shifted
            if let a = layout.lookup(Control.button(i).key, bank: bank(of: .button(i), layout: layout), shifted: false),
               a.type == .shift || a.type == .fine {
                func change(_ n: inout Int) {
                    if a.toggle == true { if pressed { n = n > 0 ? 0 : 1 } }
                    else { n = max(0, n + (pressed ? 1 : -1)) }
                }
                if a.type == .shift {  // custom build: like Caps Lock, one Shift layer at a time (see shiftLatch)
                    let layer = Self.layerOfShift(a)
                    if a.toggle == true { if pressed { shiftLatch = shiftLatch == layer ? 0 : layer } }
                    else if pressed { shiftHolds.removeAll { $0.button == i }; shiftHolds.append((i, layer)) }
                    else { shiftHolds.removeAll { $0.button == i } }
                } else { change(&fineHeld) }
                return []
            }
            if pressed { held[i] = assignment(.button(i)) }
            guard let a = pressed ? held[i] : held.removeValue(forKey: i) else { return [] }
            if a.type == .bank {
                if pressed {
                    if a.hold == true, a.step == nil { bankSaved[i] = (banks, allBanks) }  // custom build: Shift 2
                    lastBank = switchBank(a, from: i, layout: layout)
                } else if let saved = bankSaved.removeValue(forKey: i) {
                    banks = saved.banks; allBanks = saved.all
                    lastBank = bank(of: .button(i), layout: layout)
                }
                return []
            }
            return run(a, event: event, profile: profile, controls: controls, lookup: assignment)
        case .move(let c, let amount):
            switch c {
            case .ring(let b):
                let act = activity(b, ring: Double(abs(amount)), ball: 0)
                if act.ring + Double(abs(amount)) >= Self.ringTurn, act.ring + Double(abs(amount)) > act.ball { lastRingMove[b] = now }
            case .ballX(let b), .ballY(let b):  // the Element's rings don't nudge its balls
                let act = activity(b, ring: 0, ball: Double(abs(amount)))  // the ball's own counts so far, not this one
                if !element, let t = lastRingMove[b], now.timeIntervalSince(t) < Self.ringGuard, act.ring > act.ball { return [] }
            default: break
            }
            // Custom build: a wheel that is the mouse pointer sends nothing to the app.
            if let w = Self.wheel(c), let p = pointer[w] {
                movePointer(c, amount, p, profile: profile)
                return []
            }
            // Custom build: a ball set to Mouse moves the pointer; its ring scrolls if that ball's Ring scroll is on.
            if case .ring(let w) = c, let p = assignment(.ballX(w)), p.type == .pointer, (p.scroll ?? 0) > 0 {
                movePointer(c, amount, p, profile: profile)
                return []
            }
            if let p = assignment(c), p.type == .pointer {
                movePointer(c, amount, p, profile: profile)
                return []
            }
            guard let a = assignment(c) else { return [] }
            return run(a, event: event, profile: profile, controls: controls, lookup: assignment)
        }
    }

    /// What one assignment does for one event, without looking it up in a layout: the Micro's mapping and
    /// Stream Deck keys and dials both end here. `lookup` finds what other controls do (reset a ball).
    mutating func run(_ a: Assignment, event: PanelEvent, profile: Profile, controls: AppControls?,
                      lookup: (Control) -> Assignment? = { _ in nil }) -> [Data] {
        switch event {
        case .button(let index, let pressed):
            if a.type == .click || a.type == .modifier || a.type == .pointer {  // custom build
                runMouse(a, button: index, pressed: pressed)
                return []
            }
            if a.type == .screenClick {  // custom build
                if pressed, let s = a.spot, s.count == 2 { mouseActions.append(.clickAt(x: s[0], y: s[1], count: 1)) }
                return []
            }
            if a.type == .hdrZones {  // custom build: Resolve's HDR bank left / right arrow, one click
                if pressed {
                    showHDRPalette(profile: profile)
                    let step = a.step ?? -1
                    switch step {
                    case 0:  // toggle: the left three, then the right three
                        bankHDR(hdrOffset == 0 ? 1 : -1, count: Self.hdrArrowClicks, profile: profile)
                    case ...(-2), 2...:  // run into that end: the left or right three
                        bankHDR(step < 0 ? -1 : 1, count: Self.hdrArrowClicks, profile: profile)
                    default: bankHDR(step < 0 ? -1 : 1, count: 1, profile: profile)
                    }
                }
                return []
            }
            if a.type == .speed {
                let w = a.ball ?? -1
                if a.toggle == true { if pressed { wheelSpeed[w] = wheelSpeed[w] == nil ? a.speed ?? Self.wheelSpeedDefault : nil } }
                else { wheelSpeed[w] = pressed ? a.speed ?? Self.wheelSpeedDefault : nil }
                return []
            }
            if a.type == .pageToggle || a.type == .trimToggle {  // custom build
                if pressed {
                    let key = "button \(index)"
                    let firstOn = menuToggled[key] ?? false
                    menuToggles.append(MenuToggle(which: a.type == .pageToggle ? "pages" : "trim", firstNext: !firstOn, key: key))
                    menuToggled[key] = !firstOn
                }
                return []
            }
            if a.type == .menuItem {
                if pressed, let m = a.menuPath { menuPresses.append(m) }
                return []
            }
            if a.type == .streamDeck {
                if pressed, a.id != nil { streamDeckPresses.append(a) }
                return []
            }
            if a.type == .keys {
                if let s = a.keys?.first, s.code != Shortcut.none { keyPresses.append(KeyPress(shortcut: s, down: pressed)) }
                return []
            }
            if a.type == .element {
                if a.number == nil, a.page != nil { return pressed ? pageSwitch(for: a) : [] }  // "Open page"
                guard let p = a.panel.flatMap(Hub.panelID), let n = a.number else { return [] }
                let before: [Data]
                if !pressed { before = [] }
                else if a.panel == "mf", n < 12 {  // select its Mf menu every time: page [1] = Menu B, else Menu A
                    before = ResolveNav.press(a.page == [1] ? ResolveNav.mfMenuB : ResolveNav.mfMenuA, on: "mf")
                } else { before = pageSwitch(for: a) }
                if pressed, a.panel == "mf", [ResolveNav.mfPlayReverse, ResolveNav.mfStop, ResolveNav.mfPlay].contains(n) {
                    transportPresses.append(n)  // custom build: App keeps the play state it knows of
                    if n == ResolveNav.mfStop { playStopped() }
                }
                return before + [Hub.frame(pressed ? Hub.buttonDown : Hub.buttonUp, [.u32(p), .u32(UInt32(n))])]
            }
            if a.type == .resetBall || a.type == .resetRing, pressed, let b = a.ball {
                let targets: [Control] = a.type == .resetBall ? [.ballX(b), .ballY(b)] : [.ring(b)]
                return targets.compactMap { lookup($0)?.tangentID }.map { Hub.frame(Hub.parameterReset, [.u32($0)]) }
            }
            guard let id = a.tangentID else { return [] }
            if a.type == .parameter, pressed, let n = a.nudge {
                let range = controls?.parameters[id].map { $0.max - $0.min } ?? 1
                return [Hub.frame(Hub.parameterChange, [.u32(id), .f32(Float(range * n / 100))])]
            }
            switch a.type {
            case .action: return [Hub.frame(pressed ? Hub.actionOn : Hub.actionOff, [.u32(id)])]
            case .reset where pressed: return [Hub.frame(Hub.parameterReset, [.u32(id)])]
            case .mode where pressed: return [Hub.frame(Hub.modeChange, [.u32(id)])]
            case .menu where pressed: return [Hub.frame(Hub.menuChange, [.u32(id), .i32(1)])]
            default: return []
            }
        case .move(let c, let amount):
            let u = units(c, amount)
            let sign: Double = a.invert == true ? -1 : 1
            var fine = fineHeld > 0 ? profile.fineSpeed ?? Self.fineFactor : 1
            switch c {  // a Speed button on this wheel, or on all wheels
            case .ballX(let w), .ballY(let w), .ring(let w): fine *= (wheelSpeed[w] ?? 1) * (wheelSpeed[-1] ?? 1)
            default: break
            }
            if a.type == .mouseScroll {  // custom build: scroll wherever the pointer is
                var perCount = Self.scrollPixels
                if case .knob = c { perCount *= Self.knobScrollFactor }
                let gain = scrollGain(c, u, a.acceleration)
                let total = (scrollRest[c.key] ?? 0) + u * perCount * (a.sensitivity ?? 1) * gain * sign * fine
                let whole = total.rounded(.towardZero)
                scrollRest[c.key] = total - whole
                if whole != 0 { mouseActions.append(.scroll(Int(whole))) }
                return []
            }
            if a.type == .hdrExposure {  // custom build: drag that zone's Exp, showing its three zones first
                let z = min(6, max(0, a.zone ?? 0))
                let spot = z == 6 ? profile.hdrSpots?["global"] : Self.hdrSpot(z, profile: profile)
                guard let s = spot, s.count == 2 else { return [] }
                showHDRPalette(profile: profile)
                if z < 6 {  // a new turn: make sure its zone is where it was picked
                    if eventTime.timeIntervalSince(hdrLastMove) > Self.hdrGesture { hdrOffset = nil }
                    hdrLastMove = eventTime
                    showHDRHome(z, profile: profile)
                }
                let d = u * Self.dragPoints(c) * (a.sensitivity ?? 1) * Self.boost(u, a.acceleration) * sign * fine
                mouseActions.append(.drag(x: s[0], y: s[1], dx: d, dy: 0))
                return []
            }
            if a.type == .screenDrag {  // custom build: balls drag X/Y, rings and knobs left/right
                guard let s = a.spot, s.count == 2 else { return [] }
                let d = u * Self.dragPoints(c) * (a.sensitivity ?? 1) * Self.boost(u, a.acceleration) * sign * fine
                if case .ballY = c { mouseActions.append(.drag(x: s[0], y: s[1], dx: 0, dy: -d)) }
                else { mouseActions.append(.drag(x: s[0], y: s[1], dx: d, dy: 0)) }
                return []
            }
            if a.type == .keys {
                let counts: Double, perKey: Double
                switch c {
                case .knob: counts = u; perKey = Self.knobCountsPerKey / (profile.knobSpeed ?? 1)
                case .ring: counts = u; perKey = Self.ringCountsPerKey / (profile.ringSpeed ?? 1)
                default: return []  // balls never send keys
                }
                let total = (keyRemainder[c.key] ?? 0) + counts / perKey * (a.sensitivity ?? 1) * Self.boost(counts, a.acceleration) * sign * fine
                let whole = total.rounded(.towardZero)
                keyRemainder[c.key] = total - whole
                guard whole != 0, let keys = a.keys, let s = whole > 0 ? keys.first : keys.dropFirst().first, s.code != Shortcut.none else { return [] }
                for _ in 0..<min(20, Int(abs(whole))) {  // a wild spin shouldn't fire hundreds of keys
                    keyPresses += [KeyPress(shortcut: s, down: true), KeyPress(shortcut: s, down: false)]
                }
                return []
            }
            if a.type == .element {
                // Element encoders take whole counts. Balls: Micro counts match the Ripple's. Rings: the Micro
                // gives ~300 counts a turn, the Ripple several times more, so x8. Knobs: 4096 a turn, so / 4.
                // shortcut: ring x8 and knob / 4 are first guesses from one Ripple recording; tune in Resolve.
                guard let p = a.panel.flatMap(Hub.panelID), let n = a.number else { return [] }
                let speed: Double
                switch c {
                case .ballX: speed = profile.ballXSpeed ?? 1
                case .ballY: speed = profile.ballYSpeed ?? 1
                case .ring: speed = Self.elementRingCounts * (profile.ringSpeed ?? 1)
                case .knob: speed = (profile.knobSpeed ?? 1) / Self.elementKnobCounts
                case .button: return []
                }
                let amount = u * speed * (a.sensitivity ?? 1) * Self.boost(u, a.acceleration) * sign * fine
                var ball = false
                if case .ballX = c { ball = true } else if case .ballY = c { ball = true }
                if ball, paceBalls, !element {  // custom build: paced (see paceBalls)
                    paced.append(PacedCount(panel: p, encoder: UInt32(n), amount: amount))
                    return pageSwitch(for: a)
                }
                // Custom build: the transport wheel while Resolve plays (see resolvePlaying)
                let transport = a.panel == "mf" && n == ResolveNav.mfTransport
                if transport {
                    if eventTime.timeIntervalSince(transportLastMove) > Self.transportTurnGap {  // a new turn
                        // just played on by us: Resolve's timecode may not show it yet
                        let ours = resumed.flatMap { eventTime.timeIntervalSince($0.at) < 1 ? $0.direction : nil }
                        turnPlaying = resolvePlaying ?? ours
                    }
                    transportLastMove = eventTime
                }
                let key = "\(p)/\(n)"
                let total = (elementRemainder[key] ?? 0) + amount
                let whole = total.rounded(.towardZero)
                elementRemainder[key] = total - whole
                guard whole != 0 else { return [] }
                let jog = pageSwitch(for: a) + [Hub.frame(Hub.encoderChange, [.u32(p), .u32(UInt32(n)), .f32(Float(whole))])]
                guard transport, let d = turnPlaying else { return jog }
                let play = d > 0 ? ResolveNav.mfPlay : ResolveNav.mfPlayReverse
                transportPresses += [ResolveNav.mfStop, play]
                resumed = (eventTime, d)
                return ResolveNav.press(ResolveNav.mfStop, on: "mf") + jog + ResolveNav.press(play, on: "mf")
            }
            guard let id = a.tangentID else { return [] }
            switch a.type {
            case .parameter:
                let step = controls?.parameters[id]?.step ?? 0.001
                let base: Double
                let units: Double
                switch c {
                case .ballX, .ballY:
                    let range = controls?.parameters[id].map { $0.max - $0.min } ?? 1
                    let axis = { if case .ballX = c { return profile.ballXSpeed ?? 1 } else { return profile.ballYSpeed ?? 1 } }()
                    let inc = u * range * Self.ballRangeUnit * axis * (a.sensitivity ?? 1)
                        * Self.boost(u, a.acceleration) * sign * fine
                    return [Hub.frame(Hub.parameterChange, [.u32(id), .f32(Float(inc))])]
                case .ring: base = Self.ringBase * (profile.ringSpeed ?? 1); units = u
                case .knob: base = Self.knobBase * (profile.knobSpeed ?? 1); units = u
                case .button: return []
                }
                let inc = units * step * base * (a.sensitivity ?? 1) * Self.boost(units, a.acceleration) * sign * fine
                return inc == 0 ? [] : [Hub.frame(Hub.parameterChange, [.u32(id), .f32(Float(inc))])]
            case .menu:
                // shortcut: one menu step per knob step, no accumulation of fractions yet
                let steps = Int32(u * sign)
                return steps == 0 ? [] : [Hub.frame(Hub.menuChange, [.u32(id), .i32(steps)])]
            default: return []
            }
        }
    }
}

extension AppControls {
    /// Ready-made sets for all three balls and rings, offered when the app has those wheels.
    static let comboNames: [(title: String, wheels: [String])] = [
        ("CDL: Lift / Gamma / Gain", ["Lift", "Gamma", "Gain"]),
        ("CDL: Offset / Power / Slope", ["CDL Offset", "CDL Power", "CDL Slope"]),
    ]

    var combos: [(title: String, wheels: [Binding])] {
        Self.comboNames.compactMap { title, names in
            let found = names.compactMap { n in bindings.first { $0.name == n } }
            return found.count == names.count ? (title, found) : nil
        }
    }

    /// Wheels a ball can take: bindings with at least an X and a Y.
    var wheels: [Binding] { bindings.filter { $0.members.count >= 2 } }
}

/// Custom build (custom.18): a steady clock for what has to move smoothly (the Mouse ball's pointer, the colour
/// balls' counts to Resolve), on its own high-priority queue. On the main queue these 240-a-second timers waited
/// behind the app's own work (windows, the on-screen label, Mapping) and fired 17 to 200 ms apart. `.strict`:
/// macOS may not bunch these timers to save power.
enum Realtime {
    static let queue = DispatchQueue(label: "local.panelhub.custom.realtime", qos: .userInteractive)

    /// A repeating timer on `queue`, first fire now. Cancel it on `queue`.
    static func timer(rate: Double, _ handler: @escaping () -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1 / rate, leeway: .microseconds(250))
        t.setEventHandler(handler: handler)
        t.resume()
        return t
    }
}
