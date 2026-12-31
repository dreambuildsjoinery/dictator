import AppKit
import Security
import ServiceManagement

struct Tone { var name: String; var how: String }

struct SettingsData: Codable {
    var mode = ""                       // shared | own
    var model = ""                      // with your own key: a model you chose, or empty for automatic
    var voice = "Sulafat"               // a Google voice, or Mac
    var autoUpdate = true
    var skipVersion = ""                // an update that would not start here
    var button1 = "M61"                 // the right Option key
    var button2 = ""
    var defaultTone = "Friendly"
    var speed = "best"                  // best | fast
    var microphone = ""
    var lookAtConversation = false
    var typeLive = true
    var clickIntoBox = true
    var sounds = true
    var words = ""
    var tones = ""
}

enum Settings {
    static let bundle = "com.dreambuildsjoinery.dictator"
    static var data = SettingsData()
    static var firstRun = false

    static var folder: URL {
        if let t = test("DICTATOR_TEST_FOLDER") { return URL(fileURLWithPath: t) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dictator")
    }
    static var file: URL { folder.appendingPathComponent("settings.json") }

    // Only for testing on this same computer.
    static func test(_ name: String) -> String? {
        guard let v = ProcessInfo.processInfo.environment[name], !v.isEmpty else { return nil }
        return v
    }

    static let defaultTones = """
        Friendly = warm, kind and easy-going, like a person they like dealing with
        Professional = clear, polite and businesslike, no slang
        Assertive = direct, firm and confident, says exactly what is needed, still respectful
        Angry = clearly angry and fed up, strong blunt wording, but no threats and no slurs
        Casual = relaxed, like texting a friend
        Shorter = same tone as now but much shorter, keep only what matters
        """

    static func load() {
        if let d = try? Data(contentsOf: file) {
            // fields that are missing keep their usual value, so an older file still opens
            let base = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(SettingsData()))) as? [String: Any] ?? [:]
            let have = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            if let both = try? JSONSerialization.data(withJSONObject: base.merging(have) { $1 }),
               let s = try? JSONDecoder().decode(SettingsData.self, from: both) { data = s } else { firstRun = true }
        } else { firstRun = true }
        if data.tones.trimmed.isEmpty { data.tones = defaultTones }
    }

    static func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(data).write(to: file, options: .atomic)
    }

    // ---------- keys, kept in the Mac's own Keychain ----------

    private static var known: [String: String] = [:]
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Dictator", kSecAttrAccount as String: name]
    }
    private static func open(_ name: String) -> String {
        if let v = known[name] { return v }
        if let t = test("DICTATOR_TEST_SECRET"), name == "Gemini key" { return t }
        var q = query(name); q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { known[name] = ""; return "" }
        let v = String(decoding: d, as: UTF8.self); known[name] = v; return v
    }
    private static func lock(_ name: String, _ value: String) {
        if open(name) == value { return }
        known[name] = value
        SecItemDelete(query(name) as CFDictionary)
        if value.isEmpty { return }
        var q = query(name); q[kSecValueData as String] = Data(value.utf8); q[kSecAttrLabel as String] = "Dictator " + name
        let r = SecItemAdd(q as CFDictionary, nil)
        if r != errSecSuccess { Log.write("Keychain answered \(r)") }
    }
    static var apiKey: String { get { open("Gemini key") } set { lock("Gemini key", newValue) } }
    static var code: String { get { open("access code") } set { lock("access code", newValue) } }

    // The shared key is the default. People who only have their own key keep using it.
    static var shared: Bool { data.mode != "own" }
    static var secret: String { shared ? code : apiKey }

    static func parseTones(_ text: String) -> [Tone] {
        var list: [Tone] = []
        for raw in text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            let line = raw.trimmed
            if line.isEmpty { continue }
            let eq = line.firstIndex(of: "=")
            let name = String((eq.map { String(line[..<$0]) } ?? line).trimmed.prefix(24))
            let how = (eq.map { String(line[line.index(after: $0)...]) } ?? line).trimmed
            if name.isEmpty || list.contains(where: { $0.name.lowercased() == name.lowercased() }) { continue }
            list.append(Tone(name: name, how: how.isEmpty ? name : how))
        }
        return list
    }
    static var tones: [Tone] { parseTones(data.tones) }
    static var defaultTone: Tone {
        let all = tones
        return all.first { $0.name == data.defaultTone } ?? all.first ?? Tone(name: "Friendly", how: "warm and kind")
    }

    static var startsWithMac: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            if newValue == startsWithMac { return }
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { Log.write("Start with Mac: \(error)") }
        }
    }
}

// Errors only. What you say or type is never written here.
enum Log {
    static func write(_ s: String) {
        let f = Settings.folder.appendingPathComponent("errors.txt")
        try? FileManager.default.createDirectory(at: Settings.folder, withIntermediateDirectories: true)
        let line = Data("\(Date())  \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: f) {
            defer { try? h.close() }
            if let n = try? h.seekToEnd(), n > 200_000 { try? h.truncate(atOffset: 0) }
            try? h.write(contentsOf: line)
        } else { try? line.write(to: f) }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var words: [String] { split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\u{A0}" || $0 == "\r\n" }).map(String.init) }
}

// Always waits the full time, also when the work was cancelled, so a paste is never cut short.
func pause(_ ms: Int) async { await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) { c.resume() } } }
func clockNow() -> Double { ProcessInfo.processInfo.systemUptime }
