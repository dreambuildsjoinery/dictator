import Foundation

// Comparing and joining the words that arrive while you talk.
enum Words {
    static func bare(_ s: String) -> [String] {     // words without capitals or punctuation
        s.words.map { String($0.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)) }.filter { !$0.isEmpty }
    }
    static func start(_ s: String) -> String { String(s.drop(while: { $0.isWhitespace })) }

    // Google may send only the newest sentence, or everything so far again with small
    // corrections. When it is everything again it replaces what we had, and never adds to it.
    static func merge(_ have: String, _ next: String) -> String {
        if have.trimmed.isEmpty { return start(next) }
        if next.trimmed.isEmpty { return have }
        let a = bare(have), b = bare(next)
        if a.isEmpty { return start(next) }
        // fewest word changes that turn all of a into the start of b
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diag = row[0]; row[0] = i
            if b.isEmpty { continue }
            for j in 1...b.count {
                let up = row[j]
                row[j] = min(min(up, row[j - 1]) + 1, diag + (a[i - 1] == b[j - 1] ? 0 : 1)); diag = up
            }
        }
        return Double(row.min()!) <= Double(a.count) * 0.4 ? start(next) : join(have, next)
    }

    // A draft can start with words that are already settled. Leave those out.
    static func unrepeat(_ s: String, _ before: String) -> String {
        let a = bare(before), w = s.words, b = w.map { bare($0).first ?? "" }
        var n = min(a.count, b.count)
        while n > 0 { if Array(a.suffix(n)) == Array(b.prefix(n)) { return w.dropFirst(n).joined(separator: " ") }; n -= 1 }
        return s
    }

    static func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return start(b) }
        if b.trimmed.isEmpty { return a }
        return a.last!.isWhitespace || b.first!.isWhitespace || ".,!?;:)%".contains(b.first!) ? a + b : a + " " + b
    }

    static func swap(_ s: String, _ pattern: String, _ with: String) -> String { s.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive]) }

    // Takes the ums out of the draft early, so there is less to fix later.
    static func tidy(_ t: String, _ before: String) -> String {
        let s = start(swap(swap(t, "\\b(u+m+|u+h+|e+r+m+|h+m+)\\b[,.…]*\\s*", ""), "\\s+", " ")), b = before.trimmed
        return !s.isEmpty && (b.isEmpty || ".!?".contains(b.last!)) ? s.prefix(1).uppercased() + s.dropFirst() : s
    }

    // The words two drafts in a row agree on, except the newest one.
    static func steady(_ before: String, _ now: String) -> String {
        let a = Array(before), b = Array(now); var i = 0
        while i < min(a.count, b.count) && a[i] == b[i] { i += 1 }
        var cut = i >= b.count ? i - 1 : i
        while cut > 0 && b[cut] != " " { cut -= 1 }
        return cut <= 0 ? "" : String(b[..<cut])
    }
}

// Streams the microphone to Gemini while you talk, and collects the words as they arrive.
// Settled = finished words. Draft = words Gemini may still change.
final class Live: @unchecked Sendable {
    static let models = ["gemini-transcribe-live-1", "gemini-3.5-transcribe-live"]
    nonisolated(unsafe) static var model = 0
    nonisolated(unsafe) static var pausedUntil = 0.0        // after a failure, leave live words off for a while
    static var available: Bool { clockNow() > pausedUntil }

    private let gate = NSLock()
    private var queue: [Data] = [], chunk = Data(), ws: URLSessionWebSocketTask?, main: Task<Void, Never>?
    private var settled = "", draft = "", ended = false, turnDone = false, voiceSinceFinal = false, sentEnd = false, broken = false, count = 0
    private var endAt = 0.0, lastWord = clockNow(), lastVoice = clockNow()

    private func held<T>(_ f: () -> T) -> T { gate.lock(); defer { gate.unlock() }; return f() }
    var failed: Bool { held { broken } }
    var version: Int { held { count } }                     // goes up whenever the words change
    var read: (String, String) { held { (settled, draft) } }

    func start(_ key: String, _ shared: Bool, _ words: String) { main = Task.detached { await self.run(key, shared, words) } }

    // called many times a second by the recorder
    func push(_ pcm: Data, _ peak: Int) {
        held {
            if ended || broken { return }
            if peak > 900 { voiceSinceFinal = true; lastVoice = clockNow() }
            chunk.append(pcm)
            if chunk.count >= 3200 { queue.append(chunk); chunk = Data() }      // 100 ms
        }
    }

    private func run(_ key: String, _ shared: Bool, _ words: String) async {
        do {
            var tries = 0
            while true {
                do { try await connect(key, shared, words); break }
                catch {
                    ws?.cancel()
                    if Task.isCancelled { return }
                    tries += 1
                    if tries >= Live.models.count { throw error }
                    Log.write("Live: \(error.localizedDescription)"); Live.model = (Live.model + 1) % Live.models.count
                }
            }
            let ears = Task { try await self.listen() }
            defer { ears.cancel() }
            while !Task.isCancelled {
                let (b, finish) = held { () -> (Data?, Bool) in
                    if !queue.isEmpty { return (queue.removeFirst(), false) }
                    return (nil, ended)
                }
                if let b { try await send(["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": b.base64EncodedString()]]]) }
                else if finish {
                    try await send(["realtimeInput": ["audioStreamEnd": true]])
                    held { sentEnd = true; endAt = clockNow() }
                    break
                } else {
                    if failed { return }
                    await pause(10)
                }
            }
            try await ears.value
        } catch {
            if Task.isCancelled { return }
            held { broken = true }
            Live.pausedUntil = clockNow() + 60
            Log.write("Live: \(error.localizedDescription)")
        }
    }

    private func connect(_ key: String, _ shared: Bool, _ words: String) async throws {
        var address = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        if shared { address = "ws" + Gemini.base(true).dropFirst(4) + "/live" }
        else if let t = Settings.test("DICTATOR_TEST_LIVE"), t.hasPrefix("ws://127.0.0.1:") { address = t }
        var r = URLRequest(url: URL(string: address)!, timeoutInterval: 6)
        r.setValue(key, forHTTPHeaderField: Gemini.header(shared))
        let s = URLSession.shared.webSocketTask(with: r); s.maximumMessageSize = 8 << 20; ws = s; s.resume()
        let limit = Task { await pause(6000); if !Task.isCancelled { s.cancel() } }
        defer { limit.cancel() }
        let vocab = Array(words.components(separatedBy: CharacterSet(charactersIn: ",\r\n")).map(\.trimmed).filter { !$0.isEmpty }.prefix(100))
        var hear: [String: Any] = ["languageCodes": [String](), "mode": "SMART"]
        if !vocab.isEmpty { hear["customVocabulary"] = vocab }
        try await send(["setup": ["model": "models/" + Live.models[Live.model], "generationConfig": ["responseModalities": ["TEXT"]], "inputAudioTranscription": hear]])
        while try await receive()["setupComplete"] == nil {}
    }

    private func send(_ o: [String: Any]) async throws {
        guard let ws else { return }
        try await ws.send(.string(String(decoding: JSONSerialization.data(withJSONObject: o), as: UTF8.self)))
    }
    private func receive() async throws -> [String: Any] {
        guard let ws else { throw CancellationError() }
        let d: Data
        switch try await ws.receive() { case .data(let x): d = x; case .string(let x): d = Data(x.utf8); @unknown default: d = Data() }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    private func listen() async throws {
        while !Task.isCancelled {
            guard let c = try await receive()["serverContent"] as? [String: Any] else { continue }
            let temp = (c["interimInputTranscription"] as? [String: Any])?["text"] as? String, done = (c["inputTranscription"] as? [String: Any])?["text"] as? String
            held {
                if let done { settled = Words.merge(settled, done.replacingOccurrences(of: "\r", with: "")); draft = ""; voiceSinceFinal = false; lastWord = clockNow(); count += 1 }
                else if let temp { draft = Words.tidy(Words.unrepeat(temp, settled), settled); lastWord = clockNow(); count += 1 }
                if sentEnd && (c["turnComplete"] != nil || c["generationComplete"] != nil) { turnDone = true }
            }
        }
    }

    // Call after the microphone stops. Returns all the words, or nil if live did not work.
    func finish() async -> String? {
        held { if !chunk.isEmpty { queue.append(chunk); chunk = Data() }; ended = true }
        let began = clockNow()
        while !failed {
            await pause(15)
            let over = held { () -> Bool in
                let now = clockNow()
                if now - began > 6 { return true }
                if !sentEnd { return false }
                let wait = now - endAt, quiet = now - lastWord, pausedFirst = !voiceSinceFinal && endAt - lastVoice > 1     // you were already silent
                if draft.isEmpty {
                    if turnDone && quiet > 0.1 { return true }
                    if pausedFirst && wait > 0.2 && quiet > 0.2 { return true }
                    if !voiceSinceFinal && wait > 0.7 && quiet > 0.7 { return true }
                    if wait > 1.5 && quiet > 0.9 { return true }
                }
                return wait > 3 && quiet > 1.2      // words left over: see below
            }
            if over { break }
        }
        // If the last words never settled, the recording is written out in full instead of guessing.
        let (all, bad) = held { (settled.trimmed, broken || !draft.isEmpty) }
        abort()
        return bad || all.isEmpty ? nil : all
    }

    func abort() { held { ended = true }; main?.cancel(); ws?.cancel() }
}
