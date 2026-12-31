import AVFoundation

@main struct Unit {
    static func main() async {
        var bad = 0
        func same<T: Equatable>(_ what: String, _ a: T, _ b: T) { if a != b { bad += 1; print("FAILED \(what): \(a)\n  wanted \(b)") } }
        same("m1", Words.merge("", "Hello."), "Hello.")
        same("m2", Words.merge("Hello there.", "Hello there. How are you?"), "Hello there. How are you?")
        same("m3", Words.merge("Hello there.", "How are you?"), "Hello there. How are you?")
        same("m4", Words.merge("Come on Tuesday at 3.", "Come on Wednesday at 3. Bring Mark."), "Come on Wednesday at 3. Bring Mark.")
        same("m5", Words.merge("I need two sheets of ply.", "I need three hinges."), "I need two sheets of ply. I need three hinges.")
        same("m6", Words.merge("Where", " are the"), "Where are the")
        same("again", Words.unrepeat("hello there how are", "Hello there."), "how are")
        same("tidy", Words.tidy("um, so the uh doors", ""), "So the doors")
        same("steady", Words.steady("the doors are red", "the doors are ready now"), "the doors are")
        same("tones", Settings.parseTones("A = b\nA = c\nPlain").count, 2)
        same("keys", Hotkey.parse("C+A+K122")?.display, "Control + Option + F1")
        same("key text", Hotkey.parse("S+W+B3")?.text, "S+W+B3")
        same("option", Hotkey.parse("M61")?.display, "Right Option")
        same("easy", [Hotkey.parse("K0")!.tooEasy, Hotkey.parse("K101")!.tooEasy, Hotkey.parse("C+K0")!.tooEasy], [true, false, false])
        same("newer", [Updater.newer("1.5.10", "1.5.9"), Updater.newer("1.5.9", "1.5.9"), Updater.newer("1.4.99", "1.5.0")], [true, false, false])
        var snd = [Int16](repeating: 0, count: 72000)
        for i in snd.indices where i < 24000 || i > 36000 { snd[i] = Int16(8000 * sin(Double(i) * 0.06)) }
        let t = Reader.times(snd, "Yes, I will send all of them tomorrow".components(separatedBy: " "))
        if abs(t[1] - 1.5) > 0.03 || abs(t[8] - 3) > 0.03 { bad += 1; print("FAILED word times \(t)") }
        let r = Reader("One. Two is a longer sentence that goes on.\n\nThree \"quoted.\" ... - ok", "Mac")
        same("pieces", [r.words.count, r.pieces.last!.b], [14, 14])
        // the sound we send must open again exactly as it was
        var x: [Int16] = []; for i in 0..<50001 { let wave: Double = 9000 * sin(Double(i) * 0.05); x.append(Int16(wave) + Int16(i % 97)) }
        x[7] = 32767; x[8] = -32768
        let f = URL(fileURLWithPath: NSTemporaryDirectory() + "t.flac"); try! Flac.encode(x, 16000).write(to: f)
        let w = NSTemporaryDirectory() + "t.wav", p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert"); p.arguments = ["-f", "WAVE", "-d", "LEI16@16000", f.path, w]; try! p.run(); p.waitUntilExit()
        let raw = (try? Data(contentsOf: URL(fileURLWithPath: w))) ?? Data(), back = Data(raw.suffix(x.count * 2)).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        if back != x { bad += 1; print("FAILED flac: \(raw.count) bytes back, first difference \(zip(back, x).enumerated().first { $0.1.0 != $0.1.1 }?.0 ?? -1)") }
        same("wav", Reader.sound(Beep.wav(Array(x.prefix(900)), 24000)), Array(x.prefix(900)))
        let v = await MacVoice().say("The kitchen is ready."); print("Mac voice:", v?.count ?? 0, "samples"); if (v?.count ?? 0) < 12000 { bad += 1; print("FAILED Mac voice") }
        print(bad == 0 ? "All tests passed" : "\(bad) failed"); exit(Int32(bad))
    }
}
