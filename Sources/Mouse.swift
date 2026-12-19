import AppKit

/// Custom build: the Mac's mouse and modifier keys for the mouse kinds (click, modifier, pointer).
/// Moves, clicks and scrolls at the pointer, and holds modifier keys for as long as a panel button says,
/// also for the Mac's own mouse, trackpad and keyboard. Same permission as KeySender (Accessibility).
enum MouseSender {
    private static let source = CGEventSource(stateID: .hidSystemState)
    /// Mouse buttons we hold down now (0 left, 1 right, 2 middle).
    private static var down: Set<Int> = []
    /// Modifier bits each panel ("micro", "element") holds; the Mac gets all of them.
    private static var owners: [String: UInt] = [:]
    /// Modifier bits held on the Mac now.
    private(set) static var held: UInt = 0
    private static var lastClick: (button: Int, time: TimeInterval, at: CGPoint, count: Int)?
    /// Fractions of a point not yet in the events' whole-point delta fields.
    private static var remainder = CGPoint.zero
    /// Where we last put the pointer, fractions included (the Mac may keep it to the pixel).
    private static var aim: CGPoint?
    /// Seconds the pointer trails the ball (0 = move at each report). App sets it from the Mouse ball.
    static var smoothing = Mapper.pointerSmoothDefault / 1000
    private static var track = (x: PointerTrack(), y: PointerTrack())
    private static var ticker: DispatchSourceTimer?
    /// Pointer events a second while gliding (a good mouse sends 1000).
    private static let rate = 240.0

    static func post(_ a: MouseAction) {
        switch a {
        case .move(let dx, let dy): glide(dx, dy)
        case .scroll(let px): scroll(px)
        case .button(let b, let isDown): button(b, down: isDown)
        }
    }

    /// What one panel holds now; the Mac's modifier keys follow the union of all panels.
    static func setModifiers(_ m: UInt, for owner: String) {
        let m = m & ModifierBits.all
        guard owners[owner] ?? 0 != m else { return }
        owners[owner] = m == 0 ? nil : m
        apply()
    }

    /// Everything up: mouse buttons, modifier keys. Panel gone, pause, sleep, quit.
    static func releaseAll() {
        for b in down.sorted() { button(b, down: false) }
        owners = [:]
        apply()
        remainder = .zero
        stopGliding()
    }

    private static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }
    private static var flags: CGEventFlags { CGEventFlags(rawValue: UInt64(held)) }

    // MARK: Modifier keys

    /// Left-hand modifier keys: virtual key codes.
    private static let keyCodes: [(UInt, CGKeyCode)] = [
        (ModifierBits.command, 55), (ModifierBits.shift, 56), (ModifierBits.option, 58), (ModifierBits.control, 59),
    ]

    /// Press or release modifier keys so the Mac holds exactly what the panels hold. Apps see the keys
    /// change (flagsChanged), and the event tap adds them to the Mac's own clicks, scrolls and keys.
    private static func apply() {
        let want = owners.values.reduce(0, |)
        guard want != held else { return }
        if want != 0 { startTap() }
        for (bit, code) in keyCodes where (want & bit != 0) != (held & bit != 0) {
            let on = want & bit != 0
            held = on ? held | bit : held & ~bit
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: on) else { continue }
            e.type = .flagsChanged
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: held != 0) }
    }

    /// Adds the held modifiers to the Mac's own mouse and keyboard events (Cmd-click with the real mouse).
    /// Only enabled while a modifier is held.
    private static var tap: CFMachPort?

    private static func startTap() {
        guard tap == nil else { return }
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = MouseSender.tap { CGEvent.tapEnable(tap: t, enable: MouseSender.held != 0) }
                return Unmanaged.passUnretained(event)
            }
            let h = MouseSender.held
            if h != 0 { event.flags = CGEventFlags(rawValue: event.flags.rawValue | UInt64(h)) }
            return Unmanaged.passUnretained(event)
        }, userInfo: nil) else { return }  // no Accessibility yet: the flagsChanged keys still go out
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
    }

    // MARK: Pointer

    /// A ball move: straight away with no smoothing, else spread over time (PointerTrack) and sent `rate` times
    /// a second, X and Y in one event.
    private static func glide(_ dx: Double, _ dy: Double) {
        guard smoothing > 0 else { move(dx, dy); return }
        let now = ProcessInfo.processInfo.systemUptime
        if dx != 0 { track.x.add(dx, at: now) }
        if dy != 0 { track.y.add(dy, at: now) }
        guard ticker == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1 / rate, leeway: .microseconds(500))
        t.setEventHandler { tick() }
        t.resume()
        ticker = t
    }

    private static func tick() {
        let at = ProcessInfo.processInfo.systemUptime - smoothing
        let dx = track.x.take(at: at), dy = track.y.take(at: at)
        if dx != 0 || dy != 0 { move(dx, dy) }
        if track.x.idle && track.y.idle { stopGliding() }
    }

    private static func stopGliding() {
        ticker?.cancel()
        ticker = nil
        track = (PointerTrack(), PointerTrack())
    }

    /// Moves the pointer by a fraction of a point too: on a Retina screen half a point is a pixel.
    private static func move(_ dx: Double, _ dy: Double) {
        let here = location
        // Our own position, with its fractions, unless something else moved the pointer (the Mac's mouse).
        let from = aim.map { abs($0.x - here.x) < 1 && abs($0.y - here.y) < 1 ? $0 : here } ?? here
        let to = clamp(CGPoint(x: from.x + dx, y: from.y + dy), from: from)
        guard to != from else { return }
        aim = to
        let want = CGPoint(x: to.x - from.x + remainder.x, y: to.y - from.y + remainder.y)
        let step = CGPoint(x: want.x.rounded(.towardZero), y: want.y.rounded(.towardZero))
        remainder = CGPoint(x: want.x - step.x, y: want.y - step.y)
        let type: CGEventType, cg: CGMouseButton
        if down.contains(0) { type = .leftMouseDragged; cg = .left }
        else if down.contains(1) { type = .rightMouseDragged; cg = .right }
        else if down.contains(2) { type = .otherMouseDragged; cg = .center }
        else { type = .mouseMoved; cg = .left }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: to, mouseButton: cg) else { return }
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(step.x))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(step.y))
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }

    /// Keep the pointer on a screen: past an edge with no screen behind it, it stops at the edge.
    private static func clamp(_ p: CGPoint, from: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return p }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return p }
        let screens = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        if screens.contains(where: { $0.contains(p) }) { return p }
        let home = screens.first { $0.contains(from) } ?? screens[0]
        return CGPoint(x: min(max(p.x, home.minX), home.maxX - 1), y: min(max(p.y, home.minY), home.maxY - 1))
    }

    // MARK: Buttons and scrolling

    private static func button(_ b: Int, down isDown: Bool) {
        let at = location
        let type: CGEventType, cg: CGMouseButton
        switch b {
        case 1: type = isDown ? .rightMouseDown : .rightMouseUp; cg = .right
        case 2: type = isDown ? .otherMouseDown : .otherMouseUp; cg = .center
        default: type = isDown ? .leftMouseDown : .leftMouseUp; cg = .left
        }
        if isDown {
            // Apps count double-clicks from the event's click state, not from timing: keep count like a mouse.
            let now = ProcessInfo.processInfo.systemUptime
            if let l = lastClick, l.button == b, now - l.time < NSEvent.doubleClickInterval, hypot(at.x - l.at.x, at.y - l.at.y) < 5 {
                lastClick = (b, now, at, l.count + 1)
            } else {
                lastClick = (b, now, at, 1)
            }
            down.insert(b)
        } else {
            guard down.remove(b) != nil else { return }
        }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: cg) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(lastClick?.button == b ? lastClick?.count ?? 1 : 1))
        if b == 2 { e.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }

    /// `px` > 0 scrolls toward the end (down), like a mouse wheel turned toward you with natural scrolling off.
    private static func scroll(_ px: Int) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                              wheel1: Int32(clamping: -px), wheel2: 0, wheel3: 0) else { return }
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }
}
