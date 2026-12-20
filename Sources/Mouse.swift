import AppKit
import ApplicationServices

/// Custom build: the Mac's mouse and modifier keys for the mouse kinds (click, modifier, pointer).
/// Moves, clicks and scrolls at the pointer, and holds modifier keys for as long as a panel button says,
/// also for the Mac's own mouse, trackpad and keyboard. Same permission as KeySender (Accessibility).
enum MouseSender {
    private static let source = CGEventSource(stateID: .hidSystemState)
    /// Marks the mouse events Panel Hub posts, so picking a spot ignores its own clicks (eventSourceUserData).
    static let tag: Int64 = 0x5048_4355
    /// Whether a mouse event came from Panel Hub, not from a hand on a mouse.
    static func isOurs(_ e: CGEvent) -> Bool { e.getIntegerValueField(.eventSourceUserData) == tag }
    /// Mouse buttons we hold down now (0 left, 1 right, 2 middle).
    private static var down: Set<Int> = []
    /// Modifier bits each panel ("micro", "element") holds; the Mac gets all of them.
    private static var owners: [String: UInt] = [:]
    /// Modifier bits held on the Mac now.
    private(set) static var held: UInt = 0
    private static var lastClick: (button: Int, time: TimeInterval, at: CGPoint, count: Int)?
    /// Seconds the pointer trails the ball (0 = move at each report). App sets it from the Mouse ball.
    static var smoothing = Mapper.pointerSmoothDefault / 1000
    /// Pointer events a second while gliding (a good mouse sends 1000).
    private static let rate = 240.0

    /// The Mouse ball's pointer, touched only on Realtime.queue (custom.18): it glides on its own clock, not
    /// the main thread's. On the main queue the 240-a-second timer fired 148 times in 13.5 s, 17 to 200 ms
    /// apart, and the pointer went in jumps of up to 300 points (nana's recording, 20 Dec 2026).
    private enum Glide {
        static let source = CGEventSource(stateID: .hidSystemState)
        static var smoothing = MouseSender.smoothing
        static var track = (x: PointerTrack(), y: PointerTrack())
        static var cadence = ReportCadence()
        /// Replay time of the last tick: never goes back, even when the delay grows.
        static var played = -Double.infinity
        static var ticker: DispatchSourceTimer?
        /// Fractions of a point not yet in the events' whole-point delta fields.
        static var remainder = CGPoint.zero
        /// Where we last put the pointer, fractions included (the Mac may keep it to the pixel), and when.
        static var aim: CGPoint?
        static var aimAt: TimeInterval = 0
        /// Copies of the main thread's mouse buttons and modifier keys held, for drags and Cmd-moves.
        static var buttons: Set<Int> = []
        static var flags = CGEventFlags(rawValue: 0)
    }

    static func post(_ a: MouseAction) {
        switch a {
        case .move(let dx, let dy): glide(dx, dy)
        case .drag(let x, let y, let dx, let dy): drag(x, y, dx, dy)
        case .clickAt(let x, let y, let count): click(x, y, count: count)
        case .menu(let path): menu(path)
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
        Realtime.queue.async { stopGliding(); Glide.remainder = .zero }
        letGo()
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
            e.setIntegerValueField(.eventSourceUserData, value: tag)  // Mapping's Shift tap ignores it
            e.post(tap: .cghidEventTap)
        }
        let f = flags
        Realtime.queue.async { Glide.flags = f }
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
    /// a second, X and Y in one event. Called on the main thread; the pointer moves on Realtime.queue.
    private static func glide(_ dx: Double, _ dy: Double) {
        let now = ProcessInfo.processInfo.systemUptime, s = smoothing
        Realtime.queue.async { add(dx, dy, at: now, smoothing: s) }
    }

    private static func add(_ dx: Double, _ dy: Double, at now: TimeInterval, smoothing: Double) {
        Glide.smoothing = smoothing
        guard smoothing > 0 else { move(dx, dy); return }
        Glide.cadence.report(at: now)
        let c = Glide.cadence
        BallRecorder.log("add", String(format: "%.3f %.3f delay=%.4f mean=%.4f dev=%.4f smoothing=%.3f",
                                       dx, dy, max(smoothing, c.delay), c.mean, c.dev, smoothing))
        if dx != 0 { Glide.track.x.add(dx, at: now, span: c.mean) }
        if dy != 0 { Glide.track.y.add(dy, at: now, span: c.mean) }
        guard Glide.ticker == nil else { return }
        Glide.ticker = Realtime.timer(rate: rate) { tick() }
    }

    private static func tick() {
        // Smoothing is the least delay; the panel's own rhythm (measured) can need more.
        let now = ProcessInfo.processInfo.systemUptime
        let at = max(Glide.played, now - max(Glide.smoothing, Glide.cadence.delay))
        Glide.played = at
        let dx = Glide.track.x.take(at: at), dy = Glide.track.y.take(at: at)
        BallRecorder.log("tick", String(format: "%.4f %.3f %.3f", now - at, dx, dy))
        if dx != 0 || dy != 0 { move(dx, dy) }
        if Glide.track.x.idle && Glide.track.y.idle { stopGliding() }
    }

    private static func stopGliding() {
        Glide.ticker?.cancel()
        Glide.ticker = nil
        Glide.track = (PointerTrack(), PointerTrack())
        Glide.played = -Double.infinity
    }

    /// Moves the pointer by a fraction of a point too: on a Retina screen half a point is a pixel. Realtime.queue.
    private static func move(_ dx: Double, _ dy: Double) {
        let here = location
        let now = ProcessInfo.processInfo.systemUptime
        // Our own position, with its fractions, while we keep moving it. The Mac applies a posted move a moment
        // later, so reading the pointer back one tick on can still give the one before; starting from that sent
        // it a step back each time (choppy). After a pause, or far off (the Mac's own mouse moved it): where it is.
        let aim = Glide.aim
        let ours = aim.map { now - Glide.aimAt < 0.1 && abs($0.x - here.x) < 40 && abs($0.y - here.y) < 40 } ?? false
        let from = ours ? aim ?? here : here
        let to = clamp(CGPoint(x: from.x + dx, y: from.y + dy), from: from)
        BallRecorder.log("move", "\(BallRecorder.point(here)) \(BallRecorder.point(aim)) \(BallRecorder.point(to)) ours=\(ours)")
        guard to != from else { return }
        Glide.aim = to
        Glide.aimAt = now
        let r = Glide.remainder
        let want = CGPoint(x: to.x - from.x + r.x, y: to.y - from.y + r.y)
        let step = CGPoint(x: want.x.rounded(.towardZero), y: want.y.rounded(.towardZero))
        Glide.remainder = CGPoint(x: want.x - step.x, y: want.y - step.y)
        let type: CGEventType, cg: CGMouseButton
        let down = Glide.buttons
        if down.contains(0) { type = .leftMouseDragged; cg = .left }
        else if down.contains(1) { type = .rightMouseDragged; cg = .right }
        else if down.contains(2) { type = .otherMouseDragged; cg = .center }
        else { type = .mouseMoved; cg = .left }
        guard let e = CGEvent(mouseEventSource: Glide.source, mouseType: type, mouseCursorPosition: to, mouseButton: cg) else { return }
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(step.x))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(step.y))
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        e.flags = Glide.flags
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

    // MARK: Spots in the app's window (Drag / Click on screen)
    // Like Tangent's Warp Engine: Resolve gives panels no HDR palette, so the panel works its on-screen controls.
    // A drag presses the mouse on the spot, follows the control, lets go as soon as the control stops (grabHold)
    // and puts the pointer back where it was. The spot's app is brought to the front first, so nothing else gets
    // clicked. Moves go out at most `dragRate` times a second: a knob reports far more often, and Resolve redraws
    // for each move, so it fell behind and the value kept going after the knob stopped.

    /// The app the spots belong to (the preset's app). App sets it before spot actions.
    static var spotApp: NSRunningApplication?
    private static var activatedAt = Date.distantPast
    private static var grab: (spot: CGPoint, at: CGPoint, sent: CGPoint, home: CGPoint)?
    private static var grabEnd: DispatchWorkItem?
    /// Seconds without a move that end a drag (the knob stopped). A turning knob reports every few ms.
    private static let grabHold = 0.1
    private static let dragRate = 60.0
    private static var dragSentAt: TimeInterval = 0
    private static var dragFlushPending = false

    /// Owner of the frontmost normal window, from the window server.
    private static func frontPID() -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            return (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init)
        }
        return nil
    }

    /// Where the pointer was before a run of spot actions (page, palette, arrows, drag), to go back to at the end.
    /// Read once per run: read again right after our own moves, the Mac can still report the spot we just left,
    /// and the pointer ended up on the arrow instead of back where it was (nana).
    private static var spotHome: CGPoint?
    private static var spotHomeAt: TimeInterval = 0
    private static func homePoint() -> CGPoint {
        let now = ProcessInfo.processInfo.systemUptime
        defer { spotHomeAt = now }
        if let h = spotHome, now - spotHomeAt < 0.6 { return h }
        let h = location
        spotHome = h
        return h
    }

    /// An app's main window (its largest normal window), in screen points from the top-left.
    static func mainWindow(of pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var best: CGRect?
        for w in list where (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid
                && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            if best.map({ r.width * r.height > $0.width * $0.height }) ?? true { best = r }
        }
        return best
    }

    /// Where a spot is on screen now; nil unless the spot is inside its app's main window. The app comes to the
    /// front first (Mapping or another app may be in front while you use the panel), so the clicks reach it.
    private static func screenPoint(_ x: Double, _ y: Double) -> CGPoint? {
        guard let app = spotApp, !app.isTerminated else { return nil }
        // Asked of the window server: isActive only updates when the run loop runs, not while we wait here.
        if frontPID() != app.processIdentifier, Date().timeIntervalSince(activatedAt) > 0.3 {
            activatedAt = Date()
            if #available(macOS 14, *) { NSApp.yieldActivation(to: app) }
            app.activate(options: [])
            // macOS 14 and later may refuse a background app's activate; Accessibility's "frontmost" isn't refused
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<20 {  // up to 0.4 s for its window to come up (no run loop here: panel input would re-enter)
                if frontPID() == app.processIdentifier { break }
                usleep(20_000)
            }
            usleep(60_000)  // and to take clicks
        }
        guard let w = mainWindow(of: app.processIdentifier) else { return nil }
        let p = CGPoint(x: w.minX + x, y: w.minY + y)
        return w.contains(p) ? p : nil
    }

    private static func send(_ type: CGEventType, at p: CGPoint, delta: (Int64, Int64) = (0, 0)) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
        if type == .leftMouseDown || type == .leftMouseUp { e.setIntegerValueField(.mouseEventClickState, value: 1) }
        e.setIntegerValueField(.mouseEventDeltaX, value: delta.0)
        e.setIntegerValueField(.mouseEventDeltaY, value: delta.1)
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }

    private static func drag(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double) {
        guard down.isEmpty else { return }  // a panel button holds the mouse
        let spot = CGPoint(x: x, y: y)
        if let g = grab, g.spot != spot { letGo() }
        if grab == nil {
            guard let p = screenPoint(x, y) else { return }
            let home = homePoint()
            send(.mouseMoved, at: p)
            usleep(10_000)
            send(.leftMouseDown, at: p)
            grab = (spot, p, p, home)
        }
        guard var g = grab else { return }
        g.at = CGPoint(x: g.at.x + dx, y: g.at.y + dy)
        grab = g
        let wait = 1 / dragRate - (ProcessInfo.processInfo.systemUptime - dragSentAt)
        if wait <= 0 { flushDrag() }
        else if !dragFlushPending {
            dragFlushPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { dragFlushPending = false; flushDrag() }
        }
        grabEnd?.cancel()
        let w = DispatchWorkItem { letGo() }
        grabEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + grabHold, execute: w)
    }

    /// Send the drag's latest position, if it moved since the last one sent.
    private static func flushDrag() {
        guard var g = grab, g.at != g.sent else { return }
        let delta = (Int64(g.at.x.rounded()) - Int64(g.sent.x.rounded()), Int64(g.at.y.rounded()) - Int64(g.sent.y.rounded()))
        send(.leftMouseDragged, at: g.at, delta: delta)
        g.sent = g.at
        grab = g
        dragSentAt = ProcessInfo.processInfo.systemUptime
    }

    /// Let go of a drag and put the pointer back.
    private static func letGo() {
        grabEnd?.cancel()
        grabEnd = nil
        flushDrag()
        guard let g = grab else { return }
        grab = nil
        send(.leftMouseUp, at: g.at)
        send(.mouseMoved, at: g.home)
        Realtime.queue.async { Glide.aim = nil }
    }

    private static func click(_ x: Double, _ y: Double, count: Int) {
        letGo()
        guard down.isEmpty, let p = screenPoint(x, y) else { return }
        let home = homePoint()
        send(.mouseMoved, at: p)
        usleep(15_000)  // let the app see the pointer over the button first (it may ignore an instant click)
        for n in 0..<max(1, min(12, count)) {
            if n > 0 { usleep(30_000) }  // separate clicks for the app, not a double-click
            send(.leftMouseDown, at: p)
            usleep(12_000)
            send(.leftMouseUp, at: p)
        }
        usleep(10_000)
        send(.mouseMoved, at: home)
    }

    /// Press a menu bar item of the spot app (Resolve's Color page), then wait for it to show.
    private static func menu(_ path: [String]) {
        letGo()
        guard let app = spotApp, !app.isTerminated else { return }
        if AppMenus.press(path, in: app) { usleep(250_000) }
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
        let held = down
        Realtime.queue.async { Glide.buttons = held }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: cg) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(lastClick?.button == b ? lastClick?.count ?? 1 : 1))
        if b == 2 { e.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }

    /// `px` > 0 scrolls toward the end (down), like a mouse wheel turned toward you with natural scrolling off.
    private static func scroll(_ px: Int) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                              wheel1: Int32(clamping: -px), wheel2: 0, wheel3: 0) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }
}
