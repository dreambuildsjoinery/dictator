import AppKit
import CryptoKit

// Keeps the app up to date from its GitHub releases. The old version stays until the new one
// has really started, and comes back by itself if it does not.
enum Updater {
    private static let repo = "https://github.com/dreambuildsjoinery/dictator/releases"
    nonisolated(unsafe) private static var ready: URL?          // a downloaded and checked new version
    nonisolated(unsafe) private static var readyVersion = "", swapping = false

    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    static var short: String { current.split(separator: ".").prefix(3).joined(separator: ".") }
    static var waiting: Bool { ready != nil }
    static func forget() { ready = nil }
    private static var me: URL { Bundle.main.bundleURL }
    private static var folder: URL { Settings.folder.appendingPathComponent("update") }
    private static var signal: URL { Settings.folder.appendingPathComponent("ready") }

    private static func url(_ p: String) -> URL {
        let t = Settings.test("DICTATOR_TEST_UPDATE")           // only for testing on this Mac
        return URL(string: (t?.hasPrefix("http://127.0.0.1:") == true ? t! : repo) + p)!
    }
    static func newer(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    // Returns a short sentence for the person.
    static func check(_ asked: Bool) async -> String {
        if waiting { return "Version \(readyVersion) is ready. It goes in as soon as you are not dictating." }
        do {
            var r = URLRequest(url: url("/latest/download/version-mac.json")); r.cachePolicy = .reloadIgnoringLocalCacheData
            let (d, res) = try await URLSession.shared.data(for: r), code = (res as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return "No updates for the Mac have been published yet." }
            guard code == 200, let m = try JSONSerialization.jsonObject(with: d) as? [String: String], let v = m["version"], let hash = m["sha256"] else { throw GeminiError("GitHub answered \(code)") }
            if !newer(v, current) { return "You have the newest version, \(short)." }
            if !asked && v == Settings.data.skipVersion { return "Version \(v) would not start on this Mac." }
            if !FileManager.default.isWritableFile(atPath: me.deletingLastPathComponent().path) || me.path.contains("/AppTranslocation/") { return "Version \(v) is out. Move Dictator to your Applications folder so it can update itself." }

            let (file, _) = try await URLSession.shared.download(from: url("/download/v\(v)/Dictator-Mac.zip")), zip = try Data(contentsOf: file)
            if SHA256.hash(data: zip).map({ String(format: "%02x", $0) }).joined() != hash.lowercased() { throw GeminiError("The download of \(v) was damaged.") }
            try? FileManager.default.removeItem(at: folder); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if tool("/usr/bin/ditto", ["-x", "-k", file.path, folder.path]) != 0 { throw GeminiError("The download of \(v) would not open.") }
            let app = folder.appendingPathComponent("Dictator.app"), info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            if info?["CFBundleShortVersionString"] as? String != v || info?["CFBundleIdentifier"] as? String != Settings.bundle { throw GeminiError("The download is not version \(v).") }
            if tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) != 0 { throw GeminiError("The seal on \(v) is broken.") }
            readyVersion = v; ready = app
            return "Version \(v) is ready. It goes in as soon as you are not dictating."
        } catch { Log.write("Update: \((error as? GeminiError)?.message ?? error.localizedDescription)"); return "Could not check for updates. Try again later." }
    }

    @discardableResult private static func tool(_ path: String, _ args: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardOutput = nil; p.standardError = nil
        do { try p.run() } catch { return -1 }
        p.waitUntilExit(); return p.terminationStatus
    }
    static func open(_ app: URL, _ flag: String) {
        var a = ["-n", app.path]
        for (k, v) in ProcessInfo.processInfo.environment where k.hasPrefix("DICTATOR_TEST_") { a += ["--env", "\(k)=\(v)"] }
        tool("/usr/bin/open", a + ["--args", flag])
    }

    // Runs after the app has closed its bar and let go of everything.
    @MainActor static func swap() async {
        guard let new = ready else { return }
        ready = nil; swapping = true
        let f = FileManager.default, mine = me, old = mine.deletingLastPathComponent().appendingPathComponent("." + mine.lastPathComponent + ".old"); var moved = false
        do {
            try? f.removeItem(at: old); try? f.removeItem(at: signal)
            try f.moveItem(at: mine, to: old); moved = true
            try f.copyItem(at: new, to: mine)
            open(mine, "--updated")
            for _ in 0..<120 { await pause(250); if f.fileExists(atPath: signal.path) { try? f.removeItem(at: signal); return } }        // it works
            throw GeminiError("Version \(readyVersion) did not start.")
        } catch {
            Log.write("Update: \((error as? GeminiError)?.message ?? error.localizedDescription)")
            for a in NSRunningApplication.runningApplications(withBundleIdentifier: Settings.bundle) where a.processIdentifier != getpid() { a.forceTerminate() }
            if moved && f.fileExists(atPath: old.path) { try? f.removeItem(at: mine); try? f.moveItem(at: old, to: mine) }
            Settings.data.skipVersion = readyVersion; try? Settings.save()
            open(mine, "--back")
        }
    }
    static func sayReady() { try? Data().write(to: signal) }
    static func cleanUp() {
        let old = me.deletingLastPathComponent().appendingPathComponent("." + me.lastPathComponent + ".old")
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if swapping { return }; try? FileManager.default.removeItem(at: old); if !waiting { try? FileManager.default.removeItem(at: folder) } }
    }

    // From the Downloads folder a Mac runs an app from a hidden, locked place, where it cannot update itself.
    @MainActor static func moveToApplications() -> Bool {
        let at = me.path
        if Settings.test("DICTATOR_TEST_FOLDER") != nil || at.hasPrefix("/Applications/") || at.hasPrefix(NSHomeDirectory() + "/Applications/") { return false }
        let a = NSAlert(); a.messageText = "Put Dictator in your Applications folder?"; a.informativeText = "It needs to be there to keep itself up to date."
        a.addButton(withTitle: "Move it"); a.addButton(withTitle: "Not now")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() != .alertFirstButtonReturn { return false }
        let to = URL(fileURLWithPath: "/Applications/Dictator.app"), f = FileManager.default
        do {
            if f.fileExists(atPath: to.path) { try f.trashItem(at: to, resultingItemURL: nil) }
            try f.copyItem(at: me, to: to)
            tool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", to.path])        // you already allowed this app when you opened it
            open(to, "--back"); return true
        } catch {
            let e = NSAlert(); e.messageText = "I could not move it."; e.informativeText = "In Finder, drag Dictator into your Applications folder, then open it there."; e.runModal(); return false
        }
    }
}
