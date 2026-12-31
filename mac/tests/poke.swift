// Presses keys and the mouse like a person would, for the tests.
import AppKit
let a = CommandLine.arguments, src = CGEventSource(stateID: .hidSystemState)
func option(_ on: Bool) { let e = CGEvent(keyboardEventSource: src, virtualKey: 61, keyDown: on)!; e.type = .flagsChanged; e.flags = on ? CGEventFlags(rawValue: 0x80040) : []; e.post(tap: .cghidEventTap) }
func key(_ k: Int, _ f: CGEventFlags) { for on in [true, false] { let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(k), keyDown: on)!; e.flags = f; e.post(tap: .cghidEventTap); usleep(20000) } }
func mouse(_ x: Double, _ y: Double, click: Bool, count: Int64 = 1) {
    let p = CGPoint(x: x, y: y); CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap); usleep(80000)
    if click { for t in [CGEventType.leftMouseDown, .leftMouseUp] { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!; e.setIntegerValueField(.mouseEventClickState, value: count); e.post(tap: .cghidEventTap); usleep(50000) } }
}
func app() -> AXUIElement? { NSWorkspace.shared.frontmostApplication.map { AXUIElementCreateApplication($0.processIdentifier) } }
func part(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v }
func box() -> AXUIElement? { app().flatMap { part($0, kAXFocusedUIElementAttribute) }.map { $0 as! AXUIElement } }
switch a[1] {
case "read": print(box().flatMap { part($0, kAXValueAttribute) as? String } ?? "no text box in \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")", terminator: "")
case "write": if let b = box() { AXUIElementSetAttributeValue(b, kAXValueAttribute as CFString, a[2] as CFString) }
case "window": if let w = app().flatMap({ part($0, kAXFocusedWindowAttribute) }) {
    var p = CGPoint(x: Double(a[2])!, y: Double(a[3])!), z = CGSize(width: Double(a[4])!, height: Double(a[5])!)
    AXUIElementSetAttributeValue(w as! AXUIElement, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!); AXUIElementSetAttributeValue(w as! AXUIElement, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &z)!) }
case "trust": print("may press keys:", AXIsProcessTrusted(), " may see the screen:", CGPreflightScreenCaptureAccess())
case "press": option(true); usleep(UInt32(a.count > 2 ? Int(a[2])! : 90) * 1000); option(false)
case "twice": for _ in 0..<2 { option(true); usleep(70000); option(false); usleep(120000) }
case "move": mouse(Double(a[2])!, Double(a[3])!, click: false)
case "click": mouse(Double(a[2])!, Double(a[3])!, click: true)
case "key": key(Int(a[2])!, a.count > 3 && a[3] == "cmd" ? .maskCommand : [])
default: exit(2)
}
usleep(60000)
