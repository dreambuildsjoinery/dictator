import AVFoundation
import CryptoKit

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
        let r1 = await MainActor.run { Input.tail("Before. Hi mark, can you come by on Tuesday no wait", "can you come by on tuesday no wait") }, r2 = await MainActor.run { Input.tail("My own words that must stay here", "can you come by on tuesday no wait") }
        let r3 = await MainActor.run { Input.tail("the cabinets are ready for you", "the cabinets are reddy for you") }, r4 = await MainActor.run { Input.tail("the red door", "the blue door") }, r5 = await MainActor.run { Input.tail("don\u{2019}t go", "don't go") }
        let w = "the cabinets are ready. Can you come by on tuesday no wai"
        let r6 = await MainActor.run { Input.tail("Before. The cabinets are ready. Can you come by on Tuesday no way", "tuesday no wai", w) }, r7 = await MainActor.run { Input.tail("I will not see him on Tuesday no way", "tuesday no wai", w) }
        same("auto-correct 2", [r6, r7], [51, nil])
        same("auto-correct", [r1, r2, r3, r4, r5], [17, nil, 0, nil, 0])
        var snd = [Int16](repeating: 0, count: 72000)
        for i in snd.indices where i < 24000 || i > 36000 { snd[i] = Int16(8000 * sin(Double(i) * 0.06)) }
        let t = Reader.times(snd, "Yes, I will send all of them tomorrow".components(separatedBy: " "))
        if abs(t[1] - 1.5) > 0.03 || abs(t[8] - 3) > 0.03 { bad += 1; print("FAILED word times \(t)") }
        let r = Reader("One. Two is a longer sentence that goes on.\n\nThree \"quoted.\" ... - ok", "Mac")
        same("pieces", [r.words.count, r.pieces.last!.b], [14, 14])
        // the sound we send must open again exactly as it was
        var x: [Int16] = []; for i in 0..<50001 { let wave: Double = 9000 * sin(Double(i) * 0.05); x.append(Int16(wave) + Int16(i % 97)) }
        x[7] = 32767; x[8] = -32768
        // the Windows app makes exactly this file from the same sound, and other programs open it without loss
        same("flac", SHA256.hash(data: Flac.encode(x, 16000)).map { String(format: "%02x", $0) }.joined(), "b26b3f9003e59a97623c83fe1ddb684c0be610ea52d5be6fad04b66cbf005702")
        same("wav", Reader.sound(Beep.wav(Array(x.prefix(900)), 24000)), Array(x.prefix(900)))
        let v = await MacVoice().say("The kitchen is ready."); print("Mac voice:", v?.count ?? 0, "samples"); if (v?.count ?? 0) < 12000 { bad += 1; print("FAILED Mac voice") }
        print(bad == 0 ? "All tests passed" : "\(bad) failed"); exit(Int32(bad))
    }
}
