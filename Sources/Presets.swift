import AppKit
import UniformTypeIdentifiers

/// Presets on disk: Application Support/Panel Hub/Presets/<App>/<Preset>.json, one active per app; the Element's
/// in <App>/Element/<Preset>.json, one active per app too. Shared by the bridge and the mapping window.
/// Keyed by Profile.storeKey: the app's name for the Micro, "<App> (Element)" for the Element.
final class PresetStore: ObservableObject {
    @Published private(set) var presets: [String: [Profile]] = [:]   // per key, sorted by name
    @Published private(set) var active: [String: String] = [:]      // key -> preset name

    /// Apps with presets (for either panel), by name.
    var apps: [String] { Set(presets.values.joined().map(\.app)).sorted() }

    /// App name and panel of a store key.
    static func split(_ key: String) -> (app: String, element: Bool) {
        let suffix = Profile.key("", element: true)
        return key.hasSuffix(suffix) ? (String(key.dropLast(suffix.count)), true) : (key, false)
    }

    /// An app's Element presets start with one empty preset (everything passes through as it is).
    func ensureElement(_ app: String) {
        let key = Profile.key(app, element: true)
        guard !app.isEmpty, presets[key] == nil else { return }
        write(Profile(app: app, layouts: [Profile.defaultLayout: Layout()], panel: Profile.element), as: "Default")
        load()
    }

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(CustomBuild.supportName + "/Presets", isDirectory: true)  // custom build: own presets
    }

    /// The active preset of each app: what the bridge uses.
    var profiles: [String: Profile] {
        Dictionary(uniqueKeysWithValues: presets.keys.compactMap { app in current(app).map { (app, $0) } })
    }

    func current(_ app: String) -> Profile? {
        let list = presets[app] ?? []
        return list.first { $0.name == active[app] } ?? list.first
    }

    func names(_ app: String) -> [String] { (presets[app] ?? []).compactMap(\.name) }

    // MARK: Loading

    func load() {
        var found: [String: [Profile]] = [:]
        let fm = FileManager.default
        for appDir in (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] where appDir.hasDirectoryPath {
            let elementDir = appDir.appendingPathComponent("Element", isDirectory: true)
            let files = ((try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)) ?? [])
                + ((try? fm.contentsOfDirectory(at: elementDir, includingPropertiesForKeys: nil)) ?? [])
            for url in files where url.pathExtension == "json" {
                do {
                    var p = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
                    p.name = url.deletingPathExtension().lastPathComponent
                    p.panel = url.deletingLastPathComponent().lastPathComponent == "Element" ? Profile.element : nil
                    p.migrateShift2()  // custom build
                    p.migrateMenuToggles()  // custom build
                    found[p.storeKey, default: []].append(p)
                } catch {
                    NSLog("Panel Hub: skipped preset %@: %@", url.path, "\(error)")
                    Self.keepUnreadable(url)  // custom build
                }
            }
        }
        presets = found.mapValues { $0.sorted { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending } }
        active = Dictionary(uniqueKeysWithValues: presets.keys.map { app in
            (app, UserDefaults.standard.string(forKey: "activePreset.\(app)") ?? presets[app]?.first?.name ?? "")
        })
    }

    /// Custom build (custom.26): a copy of a preset file this build can't read, before anything can write over it,
    /// in Application Support/Panel Hub Custom/Unreadable presets/<App>/ (the first copy of each file is kept).
    private static func keepUnreadable(_ url: URL) {
        let fm = FileManager.default
        let relative = url.path.replacingOccurrences(of: folder.path + "/", with: "")
        let dest = folder.deletingLastPathComponent().appendingPathComponent("Unreadable presets", isDirectory: true)
            .appendingPathComponent(relative)
        guard !fm.fileExists(atPath: dest.path) else { return }
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: url, to: dest)
    }

    /// Custom build (custom.26): a starter preset never replaces a file that is there (one this build can't read):
    /// it takes "Default", else "Default 2"... Before, a preset that didn't load was overwritten by the starter.
    private func writeStarter(_ p: Profile, as name: String = "Default") {
        var free = name, n = 2
        while FileManager.default.fileExists(atPath: file(p.storeKey, free).path) { free = "\(name) \(n)"; n += 1 }
        write(p, as: free)
    }

    /// Custom build (nana: "never delete my presets"; custom.30: one backup, kept up to date, in PANEL AI): the first
    /// time a version runs, before it reads or writes any preset, every preset file is copied to
    /// ~/Documents/PANEL AI/backup/Panel Hub Custom/Presets, over the older copy of the same file. Files are only
    /// added or updated there, never removed. Nothing is written if the PANEL AI folder isn't there.
    static var backupFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/PANEL AI", isDirectory: true)
            .appendingPathComponent("backup/Panel Hub Custom/Presets", isDirectory: true)
    }

    private static func backupOnNewVersion() {
        let d = UserDefaults.standard, fm = FileManager.default
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        guard d.string(forKey: "custom.presetsBackedUp") != version else { return }
        let panelAI = backupFolder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard fm.fileExists(atPath: panelAI.path) else { return }  // tried again at the next launch
        guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        var ok = true
        for case let url as URL in files where url.pathExtension == "json" {
            let relative = url.path.replacingOccurrences(of: folder.path + "/", with: "")
            let dest = backupFolder.appendingPathComponent(relative)
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(contentsOf: url).write(to: dest, options: .atomic)
            } catch {
                ok = false
                NSLog("Panel Hub: could not back up %@: %@", url.path, "\(error)")
            }
        }
        if ok { d.set(version, forKey: "custom.presetsBackedUp") }
    }

    /// First launch: bring over BlackTangent's profiles and settings, then add starters for apps with no preset.
    func prepare() {
        Self.backupOnNewVersion()  // custom build
        // Tangent Emulator (the name until 2026-12-01) kept its presets and Resolve pages here: move them once.
        let support = Self.folder.deletingLastPathComponent().deletingLastPathComponent()
        let old = support.appendingPathComponent("Tangent Emulator"), new = support.appendingPathComponent("Panel Hub")
        _ = (old, new)  // custom build: never move the official app's folders (CustomBuild copies them once)
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        load()
        migrateFromBlackTangent()
        load()  // so the starters below see the migrated presets and don't overwrite them
        for url in Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: "Profiles") ?? [] {
            if let p = try? JSONDecoder().decode(Profile.self, from: Data(contentsOf: url)), presets[p.app] == nil {
                writeStarter(p)
            }
        }
        if presets[Profile.anyApp] == nil {
            writeStarter(Profile(app: Profile.anyApp, layouts: [Profile.defaultLayout: Layout()]))
        }
        load()
    }

    private func migrateFromBlackTangent() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromBlackTangent") else { return }
        defaults.set(true, forKey: "migratedFromBlackTangent")
        if let old = UserDefaults(suiteName: "fr.oz-color.blacktangent") {
            for (key, value) in old.dictionaryRepresentation()
            where key == "loginAsked" || key.hasPrefix("controlsPath.") {  // not "paused": a temporary state
                if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
            }
        }
        let oldFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BlackTangent/Profiles")
        for url in (try? FileManager.default.contentsOfDirectory(at: oldFolder, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "json" {
            if let p = try? JSONDecoder().decode(Profile.self, from: Data(contentsOf: url)), presets[p.app] == nil {
                write(p, as: "Default")
            }
        }
    }

    // MARK: Editing

    /// Change the active preset of an app now and save it.
    func update(_ app: String, _ change: (inout Profile) -> Void) {
        guard var p = current(app), let name = p.name else { return }
        change(&p)
        p.name = name
        replace(p)
        write(p, as: name)
    }

    /// A keyboard-only app, matched by bundle ID; starts with one empty preset. Returns the app's preset name.
    @discardableResult
    func addApp(name: String, bundleID: String) -> String {
        if let existing = presets.values.joined().first(where: { $0.bundleID == bundleID }) { return existing.app }
        var app = name, n = 2
        while presets[app] != nil { app = "\(name) \(n)"; n += 1 }  // don't clash with a Tangent app's presets
        writeStarter(Profile(app: app, layouts: [Profile.defaultLayout: Layout()], bundleID: bundleID))
        load()
        return app
    }

    func select(_ app: String, _ name: String) {
        active[app] = name
        UserDefaults.standard.set(name, forKey: "activePreset.\(app)")
    }

    /// New preset: a copy of the current one, or empty.
    func create(_ app: String, named name: String, copy: Bool) {
        let name = uniqueName(app, name)
        let (appName, element) = Self.split(app)
        var p = copy ? (current(app) ?? Profile(app: appName, layouts: [:]))
            : Profile(app: appName, layouts: [Profile.defaultLayout: Layout()], bundleID: current(app)?.bundleID)
        p.panel = element ? Profile.element : nil
        p.name = name
        write(p, as: name)
        load()
        select(app, name)
    }

    func rename(_ app: String, from old: String, to new: String) {
        guard var p = presets[app]?.first(where: { $0.name == old }), !new.isEmpty, new != old else { return }
        let new = uniqueName(app, new)
        p.name = new
        write(p, as: new)  // app here is the store key: p's own file
        try? FileManager.default.removeItem(at: file(app, old))
        load()
        if active[app] == old { select(app, new) }
    }

    func delete(_ app: String, _ name: String) {
        guard (presets[app]?.count ?? 0) > 1 else { return }  // an app always keeps one preset
        try? FileManager.default.removeItem(at: file(app, name))
        load()
        if active[app] == name, let first = presets[app]?.first?.name { select(app, first) }
    }

    func export(_ app: String, _ name: String, to url: URL) throws {
        guard let p = presets[app]?.first(where: { $0.name == name }) else { return }
        try encode(p).write(to: url, options: .atomic)
    }

    /// Adds a preset from a file (its app and panel are inside it) and makes it active. Returns its store key.
    @discardableResult
    func importPreset(from url: URL) throws -> String {
        var p = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
        let name = uniqueName(p.storeKey, url.deletingPathExtension().lastPathComponent)
        p.name = name
        write(p, as: name)
        load()
        select(p.storeKey, name)
        return p.storeKey
    }

    // MARK: Files

    /// A Tangent app with no preset yet starts from a copy of the app whose name starts its own
    /// ("Livegrade Frontier" from "Livegrade": same Pomfort driver, same controls file).
    func adopt(_ app: String) {
        for element in [false, true] {
            let key = Profile.key(app, element: element)
            guard !app.isEmpty, presets[key] == nil,
                  let base = presets.values.joined().filter({ $0.isElement == element && $0.app != app && app.lowercased().hasPrefix($0.app.lowercased()) })
                    .map(\.storeKey).max(by: { $0.count < $1.count }),
                  var p = current(base) else { continue }
            p.app = app
            writeStarter(p, as: p.name ?? "Default")
            load()
        }
    }

    private func replace(_ p: Profile) {
        guard var list = presets[p.storeKey], let i = list.firstIndex(where: { $0.name == p.name }) else { return }
        list[i] = p
        presets[p.storeKey] = list
    }

    private func uniqueName(_ app: String, _ wanted: String) -> String {
        let base = wanted.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        let taken = Set(names(app))
        var name = base.isEmpty ? "Preset" : base, n = 2
        while taken.contains(name) { name = "\(base) \(n)"; n += 1 }
        return name
    }

    private func file(_ key: String, _ name: String) -> URL {
        let (app, element) = Self.split(key)
        var dir = Self.folder.appendingPathComponent(app, isDirectory: true)
        if element { dir.appendPathComponent("Element", isDirectory: true) }
        return dir.appendingPathComponent("\(name).json")
    }

    private func encode(_ p: Profile) throws -> Data {
        var copy = p
        copy.name = nil  // the file name is the preset name
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(copy)
    }

    private func write(_ p: Profile, as name: String) {
        let url = file(p.storeKey, name)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encode(p).write(to: url, options: .atomic)
        } catch {
            NSLog("Panel Hub: could not save %@: %@", url.path, "\(error)")
        }
    }
}
