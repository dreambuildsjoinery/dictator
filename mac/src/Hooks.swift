import AppKit

let ownTag: Int64 = 0x44494354              // marks our own key presses

// A key, a key with others, one of the keys like Option by itself, or a mouse button.
struct Hotkey: Equatable {
    enum Kind { case key, modifier, mouse }
    var kind = Kind.key, code = 0, ctrl = false, option = false, shift = false, command = false

    static let side: [Int: (String, UInt64)] = [54: ("Right Command", 0x10), 55: ("Left Command", 8), 56: ("Left Shift", 2), 60: ("Right Shift", 4),
        58: ("Left Option", 0x20), 61: ("Right Option", 0x40), 59: ("Left Control", 1), 62: ("Right Control", 0x2000), 63: ("fn", 0x800000)]
    static let names: [Int: String] = [122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20", 49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete",
        115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 123: "Left", 124: "Right", 125: "Down", 126: "Up", 50: "`"]

    static func parse(_ s: String) -> Hotkey? {
        var h = Hotkey(), found = false
        for p in s.split(separator: "+") {
            switch p {
            case "C": h.ctrl = true; case "A": h.option = true; case "S": h.shift = true; case "W": h.command = true
            default:
                guard let n = Int(p.dropFirst()), n >= 0 else { return nil }
                h.kind = p.first == "M" ? .modifier : p.first == "B" ? .mouse : .key; h.code = n; found = true
            }
        }
        return found ? h : nil
    }
    var text: String { (ctrl ? "C+" : "") + (option ? "A+" : "") + (shift ? "S+" : "") + (command ? "W+" : "") + (kind == .modifier ? "M" : kind == .mouse ? "B" : "K") + String(code) }
    var display: String {
        let m = (ctrl ? "Control + " : "") + (option ? "Option + " : "") + (shift ? "Shift + " : "") + (command ? "Command + " : "")
        if kind == .modifier { return Hotkey.side[code]?.0 ?? "Key \(code)" }
        if kind == .mouse { return m + (code == 2 ? "Mouse wheel click" : code == 3 ? "Mouse back button" : code == 4 ? "Mouse forward button" : "Mouse button \(code + 1)") }
        return m + (Hotkey.names[code] ?? Keys.letter(code)?.uppercased() ?? "Key \(code)")
    }
    // Keys that people type with need a Control, Option or Command beside them.
    var tooEasy: Bool { kind == .key && !ctrl && !option && !command && !(Hotkey.names[code]?.hasPrefix("F") == true && code != 117) }

    func fits(_ f: CGEventFlags) -> Bool { f.contains(.maskControl) == ctrl && f.contains(.maskAlternate) == option && f.contains(.maskShift) == shift && f.contains(.maskCommand) == command }
}

// Watches the keyboard and mouse for your button. Runs on its own thread so nothing slows you down.
final class Hooks: @unchecked Sendable {
    var down: (Double) -> Void = { _ in }, up: () -> Void = {}, typed: () -> Void = {}, spoiled: () -> Void = {}
    var clicked: (CGPoint) -> Void = { _ in }
    private let gate = NSLock()
    private var keys: [Hotkey] = [], tap: CFMachPort?, pressed: Hotkey?, capture: ((Hotkey?) -> Void)?, lone: Int?
    private(set) var running = false

    func use(_ k: [Hotkey]) { gate.lock(); keys = k; gate.unlock() }
    func grab(_ f: ((Hotkey?) -> Void)?) { gate.lock(); capture = f; lone = nil; gate.unlock() }
    var holding: Int? { gate.lock(); defer { gate.unlock() }; return pressed?.kind == .modifier ? pressed?.code : nil }

    var isDown: Bool { gate.lock(); defer { gate.unlock() }; return pressed != nil }

    // Works once the Mac allows it. Returns false until then.
    @discardableResult func start() -> Bool {
        if running { return true }
        let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .otherMouseUp]
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: kinds.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) },
            callback: { _, type, e, me in Unmanaged<Hooks>.fromOpaque(me!).takeUnretainedValue().see(type, e) ? Unmanaged.passUnretained(e) : nil },
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = t; running = true
        let th = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CGEvent.tapEnable(tap: t, enable: true); CFRunLoopRun()
        }
        th.name = "Dictator.keys"; th.qualityOfService = .userInteractive; th.start()
        return true
    }

    // Returns false for presses that belong to Dictator, so no other app sees them.
    private func see(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }; return true }
        if e.getIntegerValueField(.eventSourceUserData) == ownTag { return true }
        let code = Int(e.getIntegerValueField(.keyboardEventKeycode)), button = Int(e.getIntegerValueField(.mouseEventButtonNumber))
        gate.lock()
        if let c = capture {
            var h: Hotkey?, done = false, eat = false; let f = e.flags
            switch type {
            case .keyDown:
                eat = true; done = true
                if code != 53 { h = Hotkey(kind: .key, code: code, ctrl: f.contains(.maskControl), option: f.contains(.maskAlternate), shift: f.contains(.maskShift), command: f.contains(.maskCommand)) }
            case .otherMouseDown: eat = true; done = true; h = Hotkey(kind: .mouse, code: button, ctrl: f.contains(.maskControl), option: f.contains(.maskAlternate), shift: f.contains(.maskShift), command: f.contains(.maskCommand))
            case .flagsChanged:     // one of these keys by itself: pressed and let go with nothing else
                if let s = Hotkey.side[code] { if f.rawValue & s.1 != 0 { lone = lone == nil ? code : -1 } else { if lone == code { h = Hotkey(kind: .modifier, code: code); done = true }; lone = nil } }
            default: break
            }
            if done { capture = nil }
            gate.unlock()
            if done { c(h) }
            return !eat
        }
        let all = keys, now = pressed, time = clockNow()
        var call: (() -> Void)?, pass = true
        switch type {
        case .keyDown:
            if let p = now, p.kind == .key, p.code == code { pass = false }        // it repeats while held
            else if let h = all.first(where: { $0.kind == .key && $0.code == code && $0.fits(e.flags) }) { pressed = h; call = { [down] in down(time) }; pass = false }
            else if now?.kind == .modifier { call = spoiled }                       // Option + a letter is ordinary typing
            else { call = typed }
        case .keyUp: if let p = now, p.kind == .key, p.code == code { pressed = nil; call = up; pass = false }
        case .flagsChanged:
            guard let s = Hotkey.side[code] else { break }
            let on = e.flags.rawValue & s.1 != 0
            if on, now == nil, let h = all.first(where: { $0.kind == .modifier && $0.code == code }) { pressed = h; call = { [down] in down(time) }; pass = false }
            else if !on, let p = now, p.kind == .modifier, p.code == code { pressed = nil; call = up; pass = false }
        case .otherMouseDown:
            if let h = all.first(where: { $0.kind == .mouse && $0.code == button && $0.fits(e.flags) }) { pressed = h; call = { [down] in down(time) }; pass = false }
        case .otherMouseUp: if let p = now, p.kind == .mouse, p.code == button { pressed = nil; call = up; pass = false }
        case .leftMouseDown, .rightMouseDown: let at = e.location, c = clicked; call = { c(at) }
        default: break
        }
        gate.unlock()
        call?()
        return pass
    }
}
