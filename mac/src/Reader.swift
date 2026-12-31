import AVFoundation

// Reads text aloud and knows which word is being spoken.
final class Reader: @unchecked Sendable {
    static let rate = 24000

    // A sentence or so: the words from a up to b, and when each one starts.
    final class Piece { let a: Int, b: Int, text: String; var sound: [Int16]?, start = 0, at: [Double] = []
        init(_ a: Int, _ b: Int, _ t: String) { self.a = a; self.b = b; text = t } }

    let words: [String]
    private(set) var pieces: [Piece] = []
    private let voice: String, gate = NSLock()
    private let engine = AVAudioEngine(), player = AVAudioPlayerNode(), format = AVAudioFormat(standardFormatWithSampleRate: Double(Reader.rate), channels: 1)!
    private var task: Task<Void, Never>?, written = 0, last = 0, running = false, closed = false, held = false, bad: String?, loaded = false
    private var mac: MacVoice?

    private func safe<T>(_ f: () -> T) -> T { gate.lock(); defer { gate.unlock() }; return f() }
    var trouble: String? { safe { bad } }           // set when nothing could be read
    var paused: Bool { safe { held } }

    init(_ text: String, _ voice: String) {
        self.voice = voice
        var all: [String] = [], out: [Piece] = []
        func add(_ a: Int, _ b: Int) { if b > a { out.append(Piece(a, b, all[a..<b].joined(separator: " "))) } }
        for line in text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            var a = all.count, length = 0
            for w in line.words {
                all.append(w); length += w.count + 1
                let least = out.isEmpty ? 25 : 90           // the first piece is short, so the voice starts quickly
                if ".!?…".contains(Reader.lastChar(w)) && length >= least || length > 240 { add(a, all.count); a = all.count; length = 0 }
            }
            add(a, all.count)
        }
        words = all; pieces = out
    }

    static func lastChar(_ w: String) -> Character { w.last { !"\"')”’".contains($0) } ?? " " }      // without closing quotes

    func start() { task = Task.detached { await self.load() } }

    private func load() async {
        var google = voice != "Mac", got = 0
        for i in pieces.indices {
            while i > now() + 2 { await pause(100); if Task.isCancelled { return } }       // stay a little ahead
            let p = pieces[i]; var s: [Int16]?
            if google {
                do { s = Reader.sound(try await Gemini.speak(p.text, voice)) }
                catch { if Task.isCancelled { return }; Log.write("Voice: \((error as? GeminiError)?.message ?? error.localizedDescription)"); google = false }     // carry on with the Mac's voice
            }
            if s == nil { let m = await MainActor.run { MacVoice() }; mac = m; s = await m.say(p.text) }
            if Task.isCancelled { return }
            guard let s, !s.isEmpty else { if got == 0 { safe { bad = "I can't reach a voice right now. Check your internet." }; return }; continue }
            p.at = Reader.times(s, p.text.components(separatedBy: " "))
            do { try play(p, s); got += 1 } catch { Log.write("Sound: \(error.localizedDescription)"); if got == 0 { safe { bad = "I can't play sound on this Mac." } }; return }
        }
        safe { loaded = true }
    }

    private func play(_ p: Piece, _ s: [Int16]) throws {
        let pad = Reader.rate / 8, n = s.count + pad            // a breath between pieces
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
        let f = b.floatChannelData![0]
        for i in 0..<n { f[i] = i < s.count ? Float(s[i]) / 32768 : 0 }
        let here = position()
        gate.lock(); defer { gate.unlock() }
        if closed { return }
        if !running {
            engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: format)
            try engine.start(); running = true
            if !held { player.play() }
        }
        // the clock runs on when the next piece comes late, so it starts from where the clock is now
        p.start = max(written, here); p.sound = s; written = p.start + n
        player.scheduleBuffer(b, completionHandler: nil)
    }

    private func position() -> Int {
        gate.lock(); defer { gate.unlock() }
        if running, !closed, !held, let t = player.lastRenderTime, t.isSampleTimeValid, let p = player.playerTime(forNodeTime: t) { last = max(last, Int(p.sampleTime)) }
        return last
    }
    private func current(_ pos: Int) -> Int? { safe { pieces.lastIndex { $0.sound != nil && $0.start <= pos } } }

    func now() -> Int { current(position()) ?? 0 }      // which piece is playing

    // Which word is being said. 4.5 means halfway through the fifth word.
    var at: Double {
        let pos = position(); guard let n = current(pos) else { return 0 }
        let c = pieces[n], t = Double(pos - c.start) / Double(Reader.rate); var i = 0
        while i + 1 < c.b - c.a && c.at[i + 1] <= t { i += 1 }
        return Double(c.a + i) + max(0, min(1, (t - c.at[i]) / max(0.01, c.at[i + 1] - c.at[i])))
    }
    var level: Float {
        if paused { return 0 }
        let pos = position(); guard let n = current(pos), let s = pieces[n].sound else { return 0 }
        let from = max(0, pos - pieces[n].start - 240), to = min(s.count, pos - pieces[n].start + 480); var top = 0
        if from < to { for i in stride(from: from, to: to, by: 3) { top = max(top, abs(Int(s[i]))) } }
        return Float(min(1, pow(Double(top) / 32768, 0.7) * 1.25))
    }
    var seconds: Double { Double(position()) / Double(Reader.rate) }
    var done: Bool { let p = position(); return safe { loaded && p >= written - Reader.rate / 10 } }

    func hold(_ on: Bool) {
        _ = position()
        gate.lock(); defer { gate.unlock() }
        held = on
        if running && !closed { if on { player.pause() } else { player.play() } }
    }
    func stop() {
        task?.cancel()
        gate.lock(); defer { gate.unlock() }
        if closed { return }
        closed = true
        if running { player.stop(); engine.stop() }
    }

    // ---------- sound ----------

    // Takes the samples out of a WAV file, or plain samples.
    static func sound(_ d: Data) -> [Int16]? {
        let b = [UInt8](d); var from = 0, len = b.count, rate = Reader.rate
        func n32(_ i: Int) -> Int { Int(Int32(bitPattern: UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24)) }
        if b.count > 44, b[0...3].elementsEqual("RIFF".utf8) {
            rate = n32(24); var i = 12
            while i + 8 <= b.count && !b[i...(i + 3)].elementsEqual("data".utf8) { i += 8 + max(0, n32(i + 4)) }
            from = i + 8; len = b.count - from
            if len <= 0 { return nil }
            let said = n32(i + 4); if said > 0 && said < len { len = said }
        }
        let s = (0..<(len / 2)).map { Int16(bitPattern: UInt16(b[from + $0 * 2]) | UInt16(b[from + $0 * 2 + 1]) << 8) }
        return change(s, Double(rate))
    }
    static func change(_ s: [Int16], _ rate: Double) -> [Int16] {       // to 24 kHz
        if rate == Double(Reader.rate) || rate <= 0 || s.isEmpty { return s }
        return (0..<Int(Double(s.count) * Double(Reader.rate) / rate)).map {
            let x = Double($0) * rate / Double(Reader.rate), j = min(Int(x), s.count - 1), f = x - Double(j)
            return Int16(max(-32768, min(32767, Double(s[j]) * (1 - f) + Double(s[min(j + 1, s.count - 1)]) * f)))
        }
    }

    // ---------- when is each word said ----------

    // Longer words take longer. The pauses heard in the sound are matched to the punctuation,
    // so a mistake cannot build up. Returns the start of every word and the end of the last.
    static func times(_ s: [Int16], _ words: [String]) -> [Double] {
        let step = Reader.rate / 100, n = max(1, s.count / step)        // 10 ms
        var loud = [Double](repeating: 0, count: n), top = 1.0
        for i in 0..<n {
            var sum = 0.0; let to = min(s.count, (i + 1) * step)
            if i * step < to { for j in (i * step)..<to { sum += Double(s[j]) * Double(s[j]) } }
            loud[i] = (sum / Double(step)).squareRoot(); top = max(top, loud[i])
        }
        let quiet = top * 0.035
        var first = 0, last = n - 1
        while first < last && loud[first] < quiet { first += 1 }
        while last > first && loud[last] < quiet { last -= 1 }
        last += 1
        var gaps: [(Int, Int)] = [], i = first                          // pauses inside the speech
        while i < last {
            if loud[i] >= quiet { i += 1; continue }
            var j = i; while j < last && loud[j] < quiet { j += 1 }
            if j - i >= 12 { gaps.append((i, j)) }
            i = j + 1
        }
        let breaks = words.indices.dropLast().filter { ",.;:!?…—)".contains(lastChar(words[$0])) || words[$0] == "-" || words[$0] == "–" }
        if gaps.count > breaks.count { gaps = gaps.sorted { $0.1 - $0.0 > $1.1 - $1.0 }.prefix(breaks.count).sorted { $0.0 < $1.0 } }
        var weight = [0.0]; for w in words { weight.append(weight.last! + heavy(w)) }
        let all = weight.last!, span = Double(last - first)
        var t = [Double](repeating: 0, count: words.count + 1), w = 0, at = Double(first), g = 0
        func spread(_ a: Int, _ b: Int, _ from: Double, _ to: Double) { let sum = max(0.001, weight[b] - weight[a]); for i in a..<b { t[i] = from + (to - from) * (weight[i] - weight[a]) / sum } }
        func guess(_ b: Int) -> Double { Double(first) + span * weight[breaks[b] + 1] / all }
        for b in breaks.indices where g < gaps.count {
            // is this the break where the next pause was heard?
            let here = abs(guess(b) - Double(gaps[g].0)), later = breaks.count - b > gaps.count - g ? abs(guess(b + 1) - Double(gaps[g].0)) : .infinity
            if later < here { continue }
            spread(w, breaks[b] + 1, at, Double(gaps[g].0)); w = breaks[b] + 1; at = Double(gaps[g].1); g += 1
        }
        spread(w, words.count, at, Double(last)); t[words.count] = Double(last)
        t = t.map { $0 / 100 }
        for i in 1..<t.count where t[i] < t[i - 1] { t[i] = t[i - 1] }
        return t
    }
    private static func heavy(_ w: String) -> Double {
        var x = 1.2
        for c in w {
            if c.isNumber { x += 2.6 }                                  // "2027" is said as many sounds
            else if c.isUppercase && w.count > 1 && w == w.uppercased() { x += 2.2 }     // spelled out, like DBJ
            else if c.isLetter { x += 1 } else if "$%&@+=".contains(c) { x += 4 }
        }
        return x
    }
}

// The voice that comes with the Mac. Works without internet.
@MainActor final class MacVoice {
    private let synth = AVSpeechSynthesizer()
    private var out: [Int16] = [], rate = 22050.0, over = false
    func say(_ text: String) async -> [Int16]? {
        synth.write(AVSpeechUtterance(string: text)) { b in
            guard let p = b as? AVAudioPCMBuffer else { return }
            var s: [Int16] = []; let n = Int(p.frameLength), step = p.stride
            if let f = p.floatChannelData { s = (0..<n).map { Int16(max(-1, min(1, f[0][$0 * step])) * 32767) } }
            else if let i = p.int16ChannelData { s = (0..<n).map { i[0][$0 * step] } }
            else if let i = p.int32ChannelData { s = (0..<n).map { Int16(i[0][$0 * step] >> 16) } }
            let r = p.format.sampleRate, end = n == 0
            DispatchQueue.main.async { self.rate = r; self.out += s; if end { self.over = true } }
        }
        var still = 0, had = 0
        for _ in 0..<800 {                                              // at most 20 seconds
            await pause(25)
            if over || Task.isCancelled { break }
            still = out.count == had ? still + 1 : 0; had = out.count
            if had > 0 && still > 60 { break }
        }
        return out.isEmpty ? nil : Reader.change(out, rate)
    }
}
