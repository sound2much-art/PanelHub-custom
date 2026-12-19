import AppKit

/// Custom build: "Panel Hub Custom" installs and runs next to the official Panel Hub, with its own name,
/// bundle ID, settings and presets, so the two can be compared. Only one can hold the panel at a time.
enum CustomBuild {
    static let officialID = "fr.oz-color.tangentemulator"
    static let name = "Panel Hub Custom"
    /// Folder in Application Support (the official app's is "Panel Hub").
    static let supportName = "Panel Hub Custom"

    /// At launch, before the app delegate exists (it reads settings and opens the panel).
    static func prepare() {
        copyFromOfficialOnce()
        quitOfficialIfRunning()
    }

    /// First launch: start from a copy of the official app's settings and presets. The official files stay untouched.
    private static func copyFromOfficialOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "custom.copiedFromOfficial") else { return }
        if let official = d.persistentDomain(forName: officialID) {
            for (k, v) in official where k != "paused" && d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let from = support.appendingPathComponent("Panel Hub"), to = support.appendingPathComponent(supportName)
        if !fm.fileExists(atPath: to.path), fm.fileExists(atPath: from.path) { try? fm.copyItem(at: from, to: to) }
        d.set(true, forKey: "custom.copiedFromOfficial")
    }

    /// Both apps want the panel and the Hub port: offer to quit the official one, or don't start.
    private static func quitOfficialIfRunning() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: officialID)
        guard !running.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Panel Hub is running"
        alert.informativeText = "Only one of them can use the panel at a time. Quit Panel Hub and start \(name)?"
        alert.addButton(withTitle: "Quit Panel Hub")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { exit(0) }
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(8)
        while running.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))  // let the panel and the Hub port go
    }

    /// The official app, if installed (menu item to switch to it).
    static var officialInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: officialID) != nil }

    /// Quit this app and open the official one once this one has let go of the panel.
    static func switchToOfficial() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 2; /usr/bin/open -b \(officialID)"]
        try? p.run()
        NSApp.terminate(nil)
    }
}
