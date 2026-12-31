import AppKit
import Carbon.HIToolbox

// Which key makes which letter on this keyboard.
enum Keys {
    static func letter(_ code: Int) -> String? {
        guard let s = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let p = TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let d = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        var dead: UInt32 = 0, n = 0, c = [UniChar](repeating: 0, count: 4)
        let r = d.withUnsafeBytes { UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &c) }
        let t = String(utf16CodeUnits: c, count: n).trimmed
        return r == noErr && !t.isEmpty ? t : nil
    }
    static func code(_ l: String, _ usual: Int) -> Int { letter(usual) == l ? usual : (0..<50).first { letter($0) == l } ?? usual }
}

// Pretend key presses and the clipboard.
@MainActor enum Input {
    static var holding: () -> Int? = { nil }        // your own button, when it is a key like Option
    private static let source: CGEventSource? = { let s = CGEventSource(stateID: .privateState); s?.userData = ownTag; s?.localEventsSuppressionInterval = 0; return s }()
    private static let LEFT = 123, RIGHT = 124, BACK = 51

    private static func post(_ code: Int, _ on: Bool, _ f: CGEventFlags = []) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: on) else { return }
        e.flags = code == LEFT || code == RIGHT ? f.union([.maskNumericPad, .maskSecondaryFn]) : f
        e.setIntegerValueField(.eventSourceUserData, value: ownTag); e.post(tap: .cgSessionEventTap)
    }
    private static func tap(_ code: Int, _ f: CGEventFlags = []) { post(code, true, f); post(code, false, f) }

    static func modifierHeld() -> Bool {
        let mine = holding()
        return [54, 55, 56, 58, 59, 60, 61, 62].contains { $0 != mine && CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
    }
    static func modifiersUp() async { for _ in 0..<60 { if !modifierHeld() { return }; await pause(25) } }

    static func type(_ s: String) {
        var part: [UniChar] = []
        func out() {
            if part.isEmpty { return }
            for on in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: on) else { continue }
                e.flags = []; if on { e.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part) }
                e.setIntegerValueField(.eventSourceUserData, value: ownTag); e.post(tap: .cgSessionEventTap)
            }
            part = []
        }
        for c in s { let u = Array(String(c).utf16); if part.count + u.count > 18 { out() }; part += u }     // a Mac takes about 20 at a time
        out()
    }

    static func click(_ at: CGPoint) {
        for k in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: k, mouseCursorPosition: at, mouseButton: .left) else { continue }
            e.flags = []; e.setIntegerValueField(.mouseEventClickState, value: 1); e.setIntegerValueField(.eventSourceUserData, value: ownTag); e.post(tap: .cgSessionEventTap)
        }
    }

    static func bringBack(_ p: Place) async -> Bool {
        if p.pid == 0 { return false }
        if await Focus.same(p) { return true }
        guard let a = NSRunningApplication(processIdentifier: p.pid), !a.isTerminated else { return false }
        if let w = p.window {
            if Focus.role(w).isEmpty { return false }           // that window was closed
            if Focus.get(w, kAXMinimizedAttribute) as? Bool == true { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            AXUIElementPerformAction(w, kAXRaiseAction as CFString); AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        a.activate(options: [])
        AXUIElementSetAttributeValue(Focus.app(p.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        for _ in 0..<30 { if await Focus.same(p) { await pause(120); return true }; await pause(25) }
        return false
    }

    // ---- clipboard: what was there before is put back afterwards ----

    private static var board: NSPasteboard { .general }
    private static func backup() -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { old in let n = NSPasteboardItem(); for t in old.types { if let d = old.data(forType: t) { n.setData(d, forType: t) } }; return n }
    }
    private static func restore(_ old: [NSPasteboardItem]) { board.clearContents(); if !old.isEmpty { board.writeObjects(old) } }

    @discardableResult static func copy(_ s: String, hidden: Bool = false) -> Bool {
        let i = NSPasteboardItem(); i.setString(s, forType: .string)
        if hidden { for t in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"] { i.setData(Data(), forType: .init(t)) } }     // clipboard history apps leave it out
        board.clearContents(); return board.writeObjects([i])
    }

    private static func copySelection(_ patience: Int) async -> String {
        let before = board.changeCount
        tap(Keys.code("c", 8), .maskCommand)
        for _ in 0..<max(1, 24 + patience / 25) {
            await pause(25)
            if board.changeCount == before { continue }
            await pause(30)
            return board.string(forType: .string) ?? ""
        }
        return ""
    }

    // What is selected now. Most apps can say it themselves. The others are asked with a copy.
    private static func selection(_ want: String, _ patience: Int) async -> String {
        for _ in 0..<6 { if let s = await Focus.selected(), !s.isEmpty, squash(s) == want { return s }; await pause(20) }
        return await copySelection(patience)
    }

    private static func paste(_ s: String) async throws {
        if !copy(s, hidden: true) { throw GeminiError("Another program is using the clipboard. Try again.") }
        await pause(40); tap(Keys.code("v", 9), .maskCommand)
    }

    static func insert(_ p: Place, _ text: String) async throws -> Bool {
        if !(await bringBack(p)) { return false }
        await modifiersUp()
        let old = backup()
        try await paste(text); await pause(450)         // slow apps read the clipboard late
        restore(old); return true
    }

    // Asks the program for the selected text by copying it. The clipboard is put back.
    static func peek() async -> String {
        for _ in 0..<16 where modifierHeld() { await pause(25) }
        if modifierHeld() { return "" }
        let old = backup(), before = board.changeCount, s = await copySelection(-300)
        if board.changeCount == before { return "" }
        restore(old)
        // some editors copy the whole line when nothing is selected
        let t = s.trimmingCharacters(in: .newlines)
        return s.hasSuffix("\n") && !t.contains("\n") ? "" : s
    }

    // Puts new text over the selected text, after checking that it is still the same selection.
    static func replaceSelected(_ p: Place, _ was: String, _ text: String) async throws -> Bool {
        if !(await bringBack(p)) { return false }
        await modifiersUp()
        let old = backup(); defer { restore(old) }
        if squash(await selection(squash(was), 400)) != squash(was) { return false }
        try await paste(text); await pause(450)
        return true
    }

    // Without spaces and capitals, and with plain quotes and dots, because Macs change those while you type.
    static func squash(_ s: String) -> String {
        var t = s.lowercased()
        for (a, b) in [("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2026}", "..."), ("\u{2014}", "--")] { t = t.replacingOccurrences(of: a, with: b) }
        return String(t.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "\u{200B}" && $0 != "\u{FEFF}" }.map(Character.init))
    }

    // Where the text starts that we typed, counted back from the end of what is in the box. The Mac may have
    // corrected a word or two in between. Nil when it is something else.
    static func tail(_ before: String, _ text: String, _ whole: String? = nil) -> Int? {
        if before.hasSuffix(text) { return before.utf16.count - text.utf16.count }
        // more of what we typed is better proof that this is the place
        let n = text.words.count, want = Array((whole ?? text).words.suffix(max(n, 14))), all = before as NSString
        if n == 0 || text.first!.isWhitespace || text.last!.isWhitespace != (before.last?.isWhitespace ?? true) { return nil }
        let have = Array((try? NSRegularExpression(pattern: "\\S+"))?.matches(in: before, range: NSRange(location: 0, length: all.length)).suffix(want.count).map(\.range) ?? [])
        if have.count < want.count { return nil }
        let right = zip(have, want).filter { alike(squash(all.substring(with: $0.0)), squash($0.1)) }.count
        return right == want.count || want.count >= 4 && right * 4 >= want.count * 3 ? have[have.count - n].location : nil
    }
    private static func alike(_ a: String, _ b: String) -> Bool { a == b || a.count > 2 && b.count > 2 && a.commonPrefix(with: b).count * 2 >= max(a.count, b.count) }

    private static func press(_ code: Int, _ n: Int, shift: Bool) async {
        var n = n
        while n > 0 { let c = min(n, 60); for _ in 0..<c { tap(code, shift ? .maskShift : []) }; n -= c; await pause(n > 0 ? 30 : 60) }
    }

    // Selects the text just before the cursor by asking the app directly. Quick, but not every app can.
    private static func reach(_ text: String, _ whole: String, _ pid: pid_t) async -> Bool {
        guard let e = Focus.focused(pid), let r = Focus.range(e), r.length == 0 else { return false }
        let from = max(0, r.location - whole.utf16.count - 60), size = Focus.get(e, kAXNumberOfCharactersAttribute) as? Int
        guard let before = Focus.ask(e, kAXStringForRangeParameterizedAttribute, CFRange(location: from, length: r.location - from)) as? String, before.utf16.count == r.location - from,
              let at = tail(before, text, whole) else { return false }
        var to = CFRange(location: from + at, length: r.location - from - at); let have = (before as NSString).substring(from: at)
        guard let v = AXValueCreate(.cfRange, &to), AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, v) == .success else { return false }
        for _ in 0..<8 { await pause(20); if let g = Focus.range(e), g.location == to.location, g.length == to.length, Focus.string(e, kAXSelectedTextAttribute) == have { return true } }
        // The Mac may just have corrected the last word, so count the cursor's place from the end.
        var back = r; if let was = size, let now = Focus.get(e, kAXNumberOfCharactersAttribute) as? Int { back.location = max(0, r.location + now - was) }
        if let b = AXValueCreate(.cfRange, &back) { AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, b) }
        return false
    }

    // Only on a test Mac, with made-up text.
    private static func step(_ s: String) { if Settings.test("DICTATOR_TEST_FOLDER") != nil { Log.write("step " + s) } }

    // Swaps the text we typed before for a new version. It first selects the old text and
    // checks that it really is that text, so nothing else can be overwritten.
    static func replace(_ p: Place, _ oldText: String, _ newText: String) async throws -> Bool {
        if oldText == newText { return true }
        if newText.hasPrefix(oldText) { return try await insert(p, String(newText.dropFirst(oldText.count))) }
        // only touch the part that is different, from the start of the first changed word
        var a = Array(oldText), b = Array(newText), cut = 0
        for i in 0..<min(a.count, b.count) { if a[i] != b[i] { break }; if a[i] == " " || a[i] == "\n" { cut = i + 1 } }
        if cut >= b.count { cut = 0 }
        a.removeFirst(cut); b.removeFirst(cut)
        let old = String(a), new = String(b)
        step("replace [\(oldText)] by [\(newText)] cut \(cut)")
        if old.trimmed.isEmpty { return try await insert(p, new) }
        if !(await bringBack(p)) { return false }
        await modifiersUp()
        let keep = backup(); defer { restore(keep) }
        if p.isTerminal { await press(BACK, a.count, shift: false) }
        else if await reach(old, oldText, p.pid) { step("reached") }
        else if await reach(old, oldText, p.pid) { step("reached after a correction") }
        else {
            // Programs count emoji and line breaks differently, so look at what
            // got selected and stretch or shrink it until it matches.
            let want = squash(old); var ok = false, net = a.count
            await press(LEFT, net, shift: true)
            for _ in 0..<5 {
                let raw = await selection(want, min(8000, a.count * 6)), got = squash(raw)
                step("selected [\(raw)]")
                if got == want {
                    let lead = raw.prefix { $0.isWhitespace }.count - old.prefix { $0.isWhitespace }.count
                    if lead > 0 { await press(RIGHT, lead, shift: true) }       // keep the space before it
                    ok = true; break
                }
                if got.isEmpty { break }
                let fix = want.hasSuffix(got) ? want.count - got.count : got.hasSuffix(want) ? want.count - got.count : 0
                if fix == 0 { break }
                await press(fix > 0 ? LEFT : RIGHT, abs(fix), shift: true); net += fix
            }
            if !ok { await press(RIGHT, 1, shift: false); return false }        // put the cursor back where it was
        }
        if new.isEmpty { if !p.isTerminal { tap(BACK) }; await pause(60); return true }
        try await paste(new); await pause(450)
        return true
    }
}

// Types the live words into your box. It only ever adds letters. When words that are already
// in the box change, mend swaps them, and only after checking what is really there.
@MainActor final class Typist {
    let place: Place, lead: String
    private(set) var typed = "", target = "", broken = false
    var touched = false                             // you typed or clicked somewhere yourself
    private(set) var mending: Task<Void, Never>?
    private var last = 0.0, busy = false

    init(_ p: Place, _ lead: String) { place = p; self.lead = lead }
    static func flat(_ s: String) -> String { s.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " ") }
    func aim(_ t: String) { target = Typist.flat(t) }
    var isBusy: Bool { busy }
    var changed: Bool { !target.hasPrefix(typed) }
    private var stopped: Bool { touched || broken }

    // One small step. Runs many times a second, so the words flow in.
    func step(hurry: Bool) {
        let now = clockNow()
        if now - last < 0.024 || stopped || busy || typed.count >= target.count || changed || !place.inFront || Input.modifierHeld() { return }
        last = now
        let left = target.count - typed.count, k = min(left, max(hurry ? 12 : 2, left / (hurry ? 3 : 7) + 1)), add = String(target.dropFirst(typed.count).prefix(k))
        Input.type((typed.isEmpty ? lead : "") + add); typed += add
    }

    // Swap what is in the box for the corrected words.
    @discardableResult func mend(_ better: String) -> Task<Void, Never>? {
        let to = Typist.flat(better)
        if stopped || busy || typed == to { return mending }
        busy = true
        let t = Task { @MainActor in
            await pause(60)                         // let the last letters land
            if (try? await Input.replace(place, typed, to)) == true { typed = to } else { broken = true; Log.write("Box check did not match (\(typed.count) letters) in \(place.bundle)") }
            busy = false
        }
        mending = t; return t
    }
    func settle() async {                           // finish typing everything
        await mending?.value
        if changed { await mend(target)?.value }
        for _ in 0..<200 where !stopped && typed != target { step(hurry: true); await pause(25) }
    }
}
