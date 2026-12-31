import AppKit
import ScreenCaptureKit

struct Anchor { var caret = CGRect.null, box = CGRect.null, window = CGRect.null, needSpace = false, password = false }

// The window text goes into. Everything here counts from the top left of the main screen, as the Mac does.
struct Place: @unchecked Sendable {
    var pid: pid_t = 0, window: AXUIElement?
    var bundle: String { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "" }
    var isTerminal: Bool { ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.mitchellh.ghostty", "org.alacritty", "com.github.wez.wezterm"].contains(bundle) }
    @MainActor var inFront: Bool { Place.frontApp == pid }
    @MainActor static var frontApp: pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
}

// Finds the text box: which one the mouse is over, and where the typing cursor is.
enum Focus {
    static let system: AXUIElement = { let s = AXUIElementCreateSystemWide(); AXUIElementSetMessagingTimeout(s, 0.4); return s }()

    // Another app can be slow to answer. Give up on it instead of waiting.
    private static func limit<T>(_ ms: Int, _ other: T, _ f: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in
            let once = Once(); let q = DispatchQueue.global(qos: .userInteractive)
            q.async { let r = f(); if once.first { c.resume(returning: r) } }
            q.asyncAfter(deadline: .now() + .milliseconds(ms)) { if once.first { c.resume(returning: other) } }
        }
    }
    private final class Once: @unchecked Sendable { private var used = false; private let l = NSLock(); var first: Bool { l.lock(); defer { l.unlock(); used = true }; return !used } }

    // ---------- asking an app about its own window ----------

    static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? { guard let v = get(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }; return (v as! AXUIElement) }
    static func string(_ e: AXUIElement, _ name: String) -> String? { get(e, name) as? String }
    static func range(_ e: AXUIElement) -> CFRange? {
        guard let v = get(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange(); return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }
    static func ask(_ e: AXUIElement, _ name: String, _ r: CFRange) -> CFTypeRef? {
        var r = r, v: CFTypeRef?; guard let p = AXValueCreate(.cfRange, &r) else { return nil }
        return AXUIElementCopyParameterizedAttributeValue(e, name as CFString, p, &v) == .success ? v : nil
    }
    static func frame(_ e: AXUIElement) -> CGRect {
        guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return .null }
        var o = CGPoint.zero, z = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(s as! AXValue, .cgSize, &z), z.width > 0, z.height > 0 else { return .null }
        return CGRect(origin: o, size: z)
    }
    static func role(_ e: AXUIElement) -> String { string(e, kAXRoleAttribute) ?? "" }

    static func editable(_ e: AXUIElement) -> Bool {
        let r = role(e)
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(r) {
            var can: DarwinBoolean = true
            // text that is only shown says its value cannot be set
            return AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &can) != .success || can.boolValue || get(e, kAXFocusedAttribute) as? Bool == true && r != kAXTextFieldRole && settable(e, kAXSelectedTextAttribute)
        }
        return r != "AXWebArea" && settable(e, kAXSelectedTextAttribute) && settable(e, kAXValueAttribute)
    }
    static func settable(_ e: AXUIElement, _ name: String) -> Bool { var can: DarwinBoolean = false; return AXUIElementIsAttributeSettable(e, name as CFString, &can) == .success && can.boolValue }

    static func app(_ pid: pid_t) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(a, 0.4)
        return a
    }
    static func focused(_ pid: pid_t) -> AXUIElement? { element(app(pid), kAXFocusedUIElementAttribute) ?? element(system, kAXFocusedUIElementAttribute) }

    @MainActor static func front() async -> Place {
        let pid = Place.frontApp
        return await limit(500, Place(pid: pid)) {
            let a = app(pid)
            AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue)       // apps built like a web page stay silent without this
            return Place(pid: pid, window: element(a, kAXFocusedWindowAttribute))
        }
    }
    @MainActor static func same(_ p: Place) async -> Bool {
        if !p.inFront { return false }
        guard let w = p.window else { return true }
        return await limit(400, true) { element(app(p.pid), kAXFocusedWindowAttribute).map { CFEqual($0, w) } ?? true }
    }
    static func title(_ pid: pid_t) -> String { element(app(pid), kAXFocusedWindowAttribute).flatMap { string($0, kAXTitleAttribute) } ?? "" }

    // ---------- questions ----------

    static var mouse: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private static func owner(_ at: CGPoint) -> pid_t {         // whose window is under this point
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in all {
            guard w[kCGWindowLayer as String] as? Int == 0, let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.contains(at) else { continue }
            return w[kCGWindowOwnerPID as String] as? pid_t ?? 0
        }
        return 0
    }
    @MainActor static func mouseInFront(_ at: CGPoint) -> Bool { owner(at) == Place.frontApp }

    // Should we click to put the typing cursor in the box under the mouse?
    // Never clicks on buttons, links or anything that is not a place to type.
    @MainActor static func shouldClick(_ at: CGPoint) async -> Bool {
        let pid = Place.frontApp, under = owner(at)
        if under == 0 || under == getpid() { return false }
        return await limit(600, false) {
            if under == pid, let f = focused(pid), editable(f), frame(f).contains(at) { return false }      // already typing here
            var e: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app(under), Float(at.x), Float(at.y), &e) == .success else { return false }
            for _ in 0..<6 { guard let x = e else { return false }; if editable(x) { return true }; e = element(x, kAXParentAttribute) }
            return false
        }
    }

    // Is the typing cursor in a place where text can go?
    @MainActor static func canType(_ unsure: Bool) async -> Bool {
        let pid = Place.frontApp
        return await limit(700, unsure) { if title(pid).contains("Google Docs") { return true }; return focused(pid).map(editable) ?? false }
    }

    // The selected text. "" means nothing is selected, nil means the app could not say.
    @MainActor static func selected() async -> String? {
        let pid = Place.frontApp
        return await limit(500, nil) {
            if title(pid).contains("Google Docs") { return nil }             // draws its own page, so only a copy can tell
            var e = focused(pid)
            if let f = e, string(f, kAXSubroleAttribute) == kAXSecureTextFieldSubrole { return "" }     // never a password
            let typing = e.map(editable) ?? false
            for _ in 0..<5 {
                guard let x = e else { break }
                if let s = string(x, kAXSelectedTextAttribute), !s.isEmpty || typing { return s }
                e = element(x, kAXParentAttribute)
            }
            return nil
        }
    }

    // Programs where a copy without selected text would do something else.
    @MainActor static func copyIsSafe(_ p: Place) async -> Bool {
        if p.isTerminal || ["com.apple.finder", "com.microsoft.Excel", "com.apple.iWork.Numbers", "com.trimble.sketchup"].contains(where: { p.bundle.hasPrefix($0) }) { return false }
        let pid = p.pid
        return await limit(400, true) { !title(pid).contains("Google Sheets") }
    }

    @MainActor static func find() async -> Anchor {
        let pid = Place.frontApp
        return await limit(700, Anchor()) {
            var a = Anchor()
            if let w = element(app(pid), kAXFocusedWindowAttribute) { a.window = frame(w) }
            guard let e = focused(pid) else { return a }
            a.password = string(e, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            if editable(e) { a.box = frame(e) }
            guard let r = range(e) else { return a }
            func rect(_ r: CFRange) -> CGRect {
                guard let v = ask(e, kAXBoundsForRangeParameterizedAttribute, r), CFGetTypeID(v) == AXValueGetTypeID() else { return .null }
                var b = CGRect.zero; return AXValueGetValue(v as! AXValue, .cgRect, &b) && b.height > 3 && b.height < 300 ? b : .null
            }
            let end = r.location + r.length
            if end > 0 {
                var last = ask(e, kAXStringForRangeParameterizedAttribute, CFRange(location: end - 1, length: 1)) as? String
                if last == nil, let all = string(e, kAXValueAttribute) as NSString?, end <= all.length { last = all.substring(with: NSRange(location: end - 1, length: 1)) }
                if let c = last?.first { a.needSpace = !c.isWhitespace && !"([{\"'\u{201C}\u{2018}/\u{FFFC}\u{200B}".contains(c) }
                let b = rect(CFRange(location: end - 1, length: 1))         // the letter before the cursor
                if !b.isNull && last?.first?.isNewline != true { a.caret = CGRect(x: b.maxX, y: b.minY, width: 2, height: b.height) }
            }
            if a.caret.isNull { let b = rect(CFRange(location: end, length: 0)); if !b.isNull { a.caret = CGRect(x: b.minX, y: b.minY, width: 2, height: b.height) } }
            if !a.box.isNull && !a.caret.isNull && !a.box.insetBy(dx: -8, dy: -8).intersects(a.caret) { a.caret = .null }      // some apps answer nonsense
            return a
        }
    }

    // A picture of one window only, never the whole screen.
    static func picture(_ p: Place) async -> Data? {
        guard CGPreflightScreenCaptureAccess(), let all = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
        let at = p.window.map(frame) ?? .null
        let mine = all.windows.filter { $0.owningApplication?.processID == p.pid && $0.windowLayer == 0 && $0.frame.width > 40 && $0.frame.height > 40 }
        guard let w = mine.first(where: { abs($0.frame.minX - at.minX) < 3 && abs($0.frame.minY - at.minY) < 3 && abs($0.frame.width - at.width) < 3 }) ?? mine.first else { return nil }
        let c = SCStreamConfiguration(), k = min(2, 1600 / max(w.frame.width, w.frame.height))
        c.width = Int(w.frame.width * k); c.height = Int(w.frame.height * k); c.showsCursor = false
        guard let i = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) else { return nil }
        return NSBitmapImageRep(cgImage: i).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }
}
