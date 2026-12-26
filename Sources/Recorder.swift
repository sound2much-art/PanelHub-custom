import AppKit

/// Custom build (nana: "record the movement so you'll know what I'm experiencing"): 15 seconds of the panel's ball
/// and ring input as it arrives and of what Panel Hub does with it (pointer steps, counts sent to the app), with
/// timings, written to ~/Library/Logs/Panel Hub Custom and shown in Finder, to send as it is. Panel input is on the
/// main thread, the pointer and paced counts on Realtime.queue (custom.18): lines go in under a lock.
enum BallRecorder {
    private(set) static var active = false
    private static var lines: [String] = []
    private static let lock = NSLock()
    private static var start: TimeInterval = 0
    static let seconds = 15.0
    /// Called with the file when the recording is written (nil if it couldn't be).
    static var onDone: ((URL?) -> Void)?

    static func begin(header: [String]) {
        guard !active else { return }
        lock.lock()
        defer { lock.unlock() }
        lines = header.map { "# " + $0 }
        lines.append("# columns: t (s since start), kind, fields. hid = ball report 5 as it arrived (raw int32: ball 0 x y ring, ball 1 ..., ball 2 ...);"
                     + " ev = decoded event; add = Mouse ball move given to the pointer (points, after acceleration) with the replay delay;"
                     + " tick = pointer timer step (replay time behind now, dx, dy); move = pointer posted (read-back, our aim, target);"
                     + " out = colour ball count sent to the app (panel, encoder, count);"
                     + " tc = timecode Resolve wrote on the Mf display (display, line, text, playing); jog = transport wheel moved; resume = played on;"
                     + " press = Play/Stop sent (Mf 13 reverse, 14 stop, 15 play); key = Space/J/K/L typed in Resolve (key code)")
        start = ProcessInfo.processInfo.systemUptime
        active = true
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish() }
    }

    static func log(_ kind: String, _ fields: @autoclosure () -> String) {
        guard active else { return }
        let line = String(format: "%.4f ", ProcessInfo.processInfo.systemUptime - start) + kind + " " + fields()
        lock.lock()
        defer { lock.unlock() }
        guard active, lines.count < 300_000 else { return }  // never runs away
        lines.append(line)
    }

    /// An input report as the panel sent it: report 5 (balls and rings) as its nine raw values.
    static func hid(_ r: [UInt8]) {
        guard active, r.first == 5, r.count >= 37 else { return }
        let v = (0..<9).map { i -> Int32 in
            let at = 1 + i * 4
            return Int32(bitPattern: UInt32(r[at]) | UInt32(r[at + 1]) << 8 | UInt32(r[at + 2]) << 16 | UInt32(r[at + 3]) << 24)
        }
        log("hid", v.map(String.init).joined(separator: " "))
    }

    static func point(_ p: CGPoint?) -> String { p.map { String(format: "%.2f,%.2f", $0.x, $0.y) } ?? "-" }

    private static func finish() {
        lock.lock()
        guard active else { lock.unlock(); return }
        active = false
        let lines = self.lines
        self.lines = []
        lock.unlock()
        let fm = FileManager.default
        let dir = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/\(CustomBuild.name)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = dir.appendingPathComponent("Ball recording \(f.string(from: Date())).txt")
        let ok = (try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)) != nil
        onDone?(ok ? url : nil)
    }
}
