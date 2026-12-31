import AVFoundation

// Records the microphone as 16 kHz speech.
final class Recorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let rate = 16000
    private let line = DispatchQueue(label: "Dictator.microphone")
    private let gate = NSLock()
    private var session: AVCaptureSession?, pcm = Data(), loud: Float = 0, top = 0, fake: DispatchSourceTimer?
    var heard: ((Data, Int) -> Void)?

    var level: Float { gate.lock(); defer { gate.unlock() }; return loud }     // 0 to 1
    var peak: Int { gate.lock(); defer { gate.unlock() }; return top }

    static func microphones() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    func start(_ id: String) throws {
        _ = stop()
        gate.lock(); pcm = Data(); loud = 0; top = 0; gate.unlock()
        if let f = Settings.test("DICTATOR_TEST_SOUND") { play(f); return }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { throw GeminiError("Dictator may not use the microphone yet. Allow it in Settings.", badKey: true) }
        guard let mic = Recorder.microphones().first(where: { $0.uniqueID == id }) ?? AVCaptureDevice.default(for: .audio) else { throw GeminiError("No microphone found. Plug one in and try again.") }
        let s = AVCaptureSession(), out = AVCaptureAudioDataOutput()
        guard let input = try? AVCaptureDeviceInput(device: mic), s.canAddInput(input), s.canAddOutput(out) else { throw GeminiError("I can't use this microphone. Choose another one in Settings.", badKey: true) }
        out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Recorder.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        out.setSampleBufferDelegate(self, queue: line)
        s.addInput(input); s.addOutput(out); session = s
        line.async { s.startRunning() }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(b) else { return }
        var d = Data(count: CMBlockBufferGetDataLength(block))
        let n = d.count
        _ = d.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
        take(d)
    }

    private func take(_ d: Data) {
        var most = 0
        d.withUnsafeBytes { for x in $0.bindMemory(to: Int16.self) { most = max(most, abs(Int(x))) } }
        gate.lock()
        pcm.append(d); top = max(top, most); loud = min(1, Float(pow(Double(most) / 32768, 0.6) * 1.5))
        gate.unlock()
        heard?(d, most)
    }

    // A sound file instead of the microphone, only for testing.
    private func play(_ f: String) {
        let all = (try? Data(contentsOf: URL(fileURLWithPath: f)))?.dropFirst(44) ?? Data(); var at = all.startIndex
        let t = DispatchSource.makeTimerSource(queue: line); t.schedule(deadline: .now(), repeating: 0.02)
        t.setEventHandler { let to = min(all.endIndex, at + 640); self.take(at < to ? Data(all[at..<to]) : Data(count: 640)); at = to }
        fake = t; t.resume()
    }

    func stop() -> [Int16] {
        fake?.cancel(); fake = nil
        if let s = session { session = nil; line.async { s.stopRunning() } }
        gate.lock(); defer { gate.unlock() }
        loud = 0
        return pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }
}

// Lossless FLAC, so uploads are about half the size.
enum Flac {
    private struct Bits {
        var b: [UInt8] = []; private var acc: UInt8 = 0, n = 0
        mutating func bit(_ v: UInt32) { acc = acc << 1 | UInt8(v & 1); n += 1; if n == 8 { b.append(acc); acc = 0; n = 0 } }
        mutating func put(_ v: UInt32, _ count: Int) { var i = count - 1; while i >= 0 { bit(v >> UInt32(i)); i -= 1 } }
        mutating func zeros(_ c: Int) { for _ in 0..<c { bit(0) } }
        mutating func align() { while n != 0 { bit(0) } }
    }
    static let block = 4096

    static func encode(_ x: [Int16], _ rate: Int) -> Data {
        var o = Bits()
        for c in "fLaC".utf8 { o.put(UInt32(c), 8) }
        o.put(0x80, 8); o.put(34, 24); o.put(UInt32(block), 16); o.put(UInt32(block), 16); o.put(0, 24); o.put(0, 24)
        o.put(UInt32(rate), 20); o.put(0, 3); o.put(15, 5); o.put(0, 4); o.put(UInt32(x.count), 32); o.zeros(128)
        var at = 0, num: UInt32 = 0
        while at < x.count { o.b += frame(x, at, min(block, x.count - at), num); at += block; num += 1 }
        return Data(o.b)
    }

    private static func zig(_ v: Int32) -> UInt32 { UInt32(bitPattern: (v << 1) ^ (v >> 31)) }

    private static func frame(_ x: [Int16], _ at: Int, _ n: Int, _ num: UInt32) -> [UInt8] {
        var o = Bits()
        o.put(0x3FFE, 14); o.put(0, 2); o.put(n == block ? 12 : 7, 4); o.put(0, 4); o.put(0, 4); o.put(4, 3); o.put(0, 1)
        if num < 0x80 { o.put(num, 8) }
        else if num < 0x800 { o.put(0xC0 | num >> 6, 8); o.put(0x80 | num & 63, 8) }
        else { o.put(0xE0 | num >> 12, 8); o.put(0x80 | num >> 6 & 63, 8); o.put(0x80 | num & 63, 8) }
        if n != block { o.put(UInt32(n - 1), 16) }
        o.put(crc8(o.b), 8)
        var best = 0, res: [Int32] = [], bestSum = Int.max
        var d = (0..<n).map { Int32(x[at + $0]) }
        for order in 0...4 where order < n {
            if order > 0 { var i = n - 1; while i >= order { d[i] -= d[i - 1]; i -= 1 } }
            var sum = 0
            for i in min(4, n - 1)..<n { sum += Int(d[i].magnitude) }
            if sum < bestSum { bestSum = sum; best = order; res = d }
        }
        o.put(UInt32(8 | best) << 1, 8)
        for i in 0..<best { o.put(UInt32(UInt16(bitPattern: x[at + i])), 16) }
        let po = n == block ? 4 : 0, len = n >> po
        o.put(0, 2); o.put(UInt32(po), 4)
        for p in 0..<(1 << po) {
            let from = p == 0 ? best : p * len, to = (p + 1) * len
            var sum = 0
            if from < to { for i in from..<to { sum += Int(zig(res[i])) } }
            let mean = to > from ? sum / (to - from) : 0
            var k = 0
            while k < 14 && (1 << (k + 1)) <= mean + 1 { k += 1 }
            o.put(UInt32(k), 4)
            if from < to { for i in from..<to { let z = zig(res[i]); o.zeros(Int(z >> UInt32(k))); o.put(1, 1); if k > 0 { o.put(z & (1 << UInt32(k) - 1), k) } } }
        }
        o.align(); o.put(crc16(o.b), 16)
        return o.b
    }
    private static func crc8(_ b: [UInt8]) -> UInt32 {
        var c: UInt32 = 0
        for x in b { c ^= UInt32(x); for _ in 0..<8 { c = c & 0x80 != 0 ? (c << 1 ^ 7) & 255 : c << 1 & 255 } }
        return c
    }
    private static func crc16(_ b: [UInt8]) -> UInt32 {
        var c: UInt32 = 0
        for x in b { c ^= UInt32(x) << 8; for _ in 0..<8 { c = c & 0x8000 != 0 ? (c << 1 ^ 0x8005) & 0xFFFF : c << 1 & 0xFFFF } }
        return c
    }
}

// Soft start and stop sounds.
@MainActor enum Beep {
    private static var up: AVAudioPlayer?, down: AVAudioPlayer?
    static func play(_ start: Bool) {
        if !Settings.data.sounds { return }
        if up == nil { up = tune(620, 880); down = tune(880, 620) }
        (start ? up : down)?.play()
    }
    private static func tune(_ a: Double, _ b: Double) -> AVAudioPlayer? {
        let rate = 22050, n = rate * 11 / 100; var s = [Int16](), ph = 0.0
        for i in 0..<n { let t = Double(i) / Double(n); ph += 2 * .pi * (t < 0.45 ? a : b) / Double(rate); s.append(Int16(sin(ph) * sin(.pi * t) * 2600)) }
        let p = try? AVAudioPlayer(data: wav(s, rate)); p?.prepareToPlay(); return p
    }
    static func wav(_ s: [Int16], _ rate: Int) -> Data {
        var d = Data("RIFF".utf8)
        func n32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func n16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        n32(36 + s.count * 2); d += Data("WAVEfmt ".utf8); n32(16); n16(1); n16(1); n32(rate); n32(rate * 2); n16(2); n16(16); d += Data("data".utf8); n32(s.count * 2)
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}
