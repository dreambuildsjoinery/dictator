import AppKit
import QuartzCore

final class Chip {
    let text: String, run: () -> Void; var active = false, strong = false, close = false, r = CGRect.zero, hot: CGFloat = 0
    init(_ t: String, active: Bool = false, strong: Bool = false, _ f: @escaping () -> Void) { text = t; run = f; self.active = active; self.strong = strong }
    init(close f: @escaping () -> Void) { text = ""; run = f; close = true }
}

// The small floating bar. It never takes the typing cursor away from your text box.
// Drawn once per screen refresh while something moves, and not at all while it is still.
@MainActor final class Bar: NSPanel {
    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
    let ink = rgb(27, 28, 32), edge = rgb(62, 64, 72), chipC = rgb(43, 45, 52), hoverC = rgb(70, 73, 84), paper = rgb(244, 242, 237), muted = rgb(172, 174, 184),
        grey = rgb(128, 131, 142), rec = rgb(255, 98, 77), recHot = rgb(255, 128, 110)
    let font = NSFont.systemFont(ofSize: 13), live = NSFont.systemFont(ofSize: 14.5)
    let off: CGFloat = 16                       // room for the shadow

    // what is shown
    private var label = "", listening = false, dots = false, panel = false, follow = false, chips: [Chip] = []
    private var words = "", hint = "", solid = 0, text: [String] = [], spots: [CGRect] = [], textTop: CGFloat = 0, textR = CGRect.zero
    var level: () -> Float = { 0 }, seconds: () -> Double = { 0 }, readAt: () -> Double = { 0 }, tick: () -> Void = {}
    var still = false                           // nothing is moving in it

    // place
    private var caret = CGRect.null, box = CGRect.null, window0 = CGRect.null, mouseAt = CGPoint.zero, fresh = true, lastLeft: CGFloat = 0
    private var size = CGSize.zero, now = CGRect.zero, goal = CGRect.zero, shown = false, closing = false

    // motion
    private var link: CADisplayLink?, t = 0.0, before = 0.0, alpha: CGFloat = 0, content: CGFloat = 1
    private let bars = 26; private var wave = [CGFloat](repeating: 0, count: 27), phase: CGFloat = 0, loud: CGFloat = 0
    private var clock = "0:00", clockOld = "0:00", clockAt = -9.0, scroll: CGFloat = 0, sweep: CGFloat = 0, wordsW: CGFloat = 0, solidW: CGFloat = 0, measured = "", measuredSolid = -1
    private weak var hover: Chip?
    private var wordsR = CGRect.zero, waveR = CGRect.zero, clockR = CGRect.zero, labelR = CGRect.zero
    private var greyLines: [(CGFloat, NSAttributedString)] = [], whiteLines: [(CGFloat, NSAttributedString)] = []
    private let view = BarView()

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = false; level0(); hidesOnDeactivate = false; isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]; animationBehavior = .none; becomesKeyOnlyIfNeeded = true
        sharingType = Settings.test("DICTATOR_TEST_FOLDER") == nil ? .none : .readOnly          // stays out of the conversation picture
        view.bar = self; contentView = view
    }
    private func level0() { (self as NSWindow).level = .popUpMenu }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static var top: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }         // the Mac draws from the bottom, everything else counts from the top
    static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }

    // ---------- what to show ----------

    func place(_ a: Anchor, _ mouse: CGPoint) {
        fresh = true; caret = a.caret; box = a.box; window0 = a.window; mouseAt = mouse
        if shown && !closing { arrange(); go() }
    }
    // The text grew: slide down with it, but do not move sideways.
    func moved(_ a: Anchor) {
        if !shown || closing || a.caret.isNull && a.box.isNull { return }
        caret = a.caret; box = a.box; window0 = a.window; arrange(); go()
    }
    private func clear() { wave = wave.map { _ in 0 }; loud = 0; phase = 0; clock = "0:00"; clockOld = "0:00"; clockAt = -9 }
    func listen(_ note: String, _ c: [Chip]) {
        if !listening { clear(); words = ""; solid = 0; scroll = 0; sweep = 0 }
        set(note, true, false, c)
    }
    func say(_ s: String, _ settled: Int, _ placeholder: String) { words = s; solid = min(settled, s.count); hint = placeholder }
    // One line that lights up as it is read.
    func readLine(_ s: String, _ said: Int) { if s != words { scroll = 0; sweep = 0; measuredSolid = -1 }; words = s; solid = max(0, min(said, s.count)); hint = "" }
    func follows(_ on: Bool) { follow = on }
    // A box with the whole text, lighting up as it is read.
    func showPanel(_ all: [String], _ c: [Chip]) {
        let same = panel && text == all, keep = content
        if !same { textTop = 0; clear(); text = all; spots = [] }
        set("", false, false, c, box: true)
        if same { content = keep }
    }
    func display(_ s: String, dots d: Bool = false, _ c: [Chip]) { set(s, false, d, c) }

    private func set(_ s: String, _ hear: Bool, _ d: Bool, _ c: [Chip], box b: Bool = false) {
        panel = b; still = false; if !hear { follow = false }
        if hear != listening || !chips.isEmpty || !shown { content = 0 }
        label = s; listening = hear; dots = d; chips = c; hover = nil; closing = false
        arrange()
        if !shown { shown = true; now = goal; now.origin.y += 8; alpha = 0 }
        if !isVisible { t = clockNow(); before = t; put(); orderFrontRegardless() }
        go()
    }
    func dismiss() { if shown && !closing { closing = true; hover = nil; go() } }
    func holds(_ p: CGPoint) -> Bool { shown && !closing && now.insetBy(dx: -4, dy: -4).contains(p) }
    var about: String { (panel ? "panel " : listening ? "listening " : shown ? "bar " : "hidden ") + "[" + label + "] " + chips.map { $0.close ? "x" : $0.text }.joined(separator: "/") }     // for tests
    func spot(_ name: String) -> CGPoint? { chips.first { $0.close ? name == "x" : $0.text == name }.map { CGPoint(x: now.minX + $0.r.midX, y: now.minY + $0.r.midY) } }

    // ---------- layout ----------

    private func styled(_ s: String, _ f: NSFont, _ c: NSColor) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c]) }
    private func wide(_ s: String, _ f: NSFont) -> CGFloat { s.isEmpty ? 0 : styled(s, f, .white).size().width }

    private func arrange() {
        let around = !caret.isNull ? caret.origin : !box.isNull ? CGPoint(x: box.minX + 20, y: box.maxY - 2) : mouseAt
        let screen = NSScreen.screens.first { Bar.flip($0.frame).contains(around) } ?? NSScreen.main ?? NSScreen.screens[0], wa = Bar.flip(screen.visibleFrame)
        let pad: CGFloat = 7, ch: CGFloat = 30, gap: CGFloat = 5, maxW = min(750, wa.width - 40)
        var cx = pad, cy = pad, W: CGFloat = 0, H: CGFloat = 0
        wordsR = .zero; waveR = .zero; clockR = .zero; labelR = .zero
        func w(_ c: Chip) -> CGFloat { c.close ? 28 : ceil(wide(c.text, font)) + 20 }
        func row() {        // sound wave, clock, and the buttons on the right
            waveR = CGRect(x: pad + 7, y: cy, width: CGFloat(bars) * 4, height: ch); clockR = CGRect(x: waveR.maxX + 10, y: cy, width: 50, height: ch)
            var right = W - pad
            for c in chips.reversed() { c.r = CGRect(x: right - w(c), y: cy, width: w(c), height: ch); right -= w(c) + gap }
            labelR = CGRect(x: clockR.maxX, y: cy, width: max(0, right - clockR.maxX), height: ch); H = cy + ch + pad
        }
        if panel {
            W = min(560, maxW)
            let lineH: CGFloat = 25, room = W - 2 * pad - 18
            if spots.isEmpty && !text.isEmpty {
                let space = wide(" ", live); var x: CGFloat = 0, y: CGFloat = 0, from = 0; greyLines = []; whiteLines = []
                func line(_ to: Int) { let s = text[from..<to].joined(separator: " "); greyLines.append((y, styled(s, live, grey))); whiteLines.append((y, styled(s, live, paper))); from = to }
                for (i, s) in text.enumerated() {
                    let ww = wide(s, live)
                    if x > 0 && x + ww > room { line(i); x = 0; y += lineH }
                    spots.append(CGRect(x: x, y: y, width: ww, height: lineH)); x += ww + space
                }
                line(text.count)
            }
            textR = CGRect(x: pad + 9, y: cy + 4, width: room, height: min(spots.last?.maxY ?? lineH, 9 * lineH)); cy = textR.maxY + 8
            row()
        } else if listening {
            W = min(470, maxW); wordsR = CGRect(x: pad + 7, y: cy, width: W - 2 * pad - 14, height: ch); cy += ch + 3
            row()
        } else {
            if dots { waveR = CGRect(x: cx + 6, y: cy, width: 26, height: ch); cx = waveR.maxX + 4 }
            if !label.isEmpty {
                let z = styled(label, font, paper).boundingRect(with: CGSize(width: maxW - 60, height: 9999), options: [.usesLineFragmentOrigin]).size, rowH = max(ch, ceil(z.height) + 8)
                labelR = CGRect(x: cx + 4, y: cy, width: ceil(z.width) + 2, height: rowH); cx = labelR.maxX + 6
                if rowH > ch { cx = pad; cy += rowH + gap }
            }
            var used = max(cx, labelR.maxX + 6), firstY = cy; let room = maxW - 33           // the X always sits at the end of the first row
            for c in chips where !c.close {
                if cx + w(c) + pad > room && cx > pad { cx = pad; cy += ch + gap }
                c.r = CGRect(x: cx, y: cy, width: w(c), height: ch); cx += w(c) + gap; used = max(used, cx - gap)
            }
            for c in chips where c.close { if chips.count == 1 && labelR.width > 0 { firstY = pad }; c.r = CGRect(x: used + gap, y: firstY, width: 28, height: ch); used += gap + 28 }
            if chips.count == 1 && labelR.height > ch { cy = pad + labelR.height - ch }
            W = used + pad; H = cy + ch + pad
        }
        // where: under the text, or above the box when there is no room below
        var left: CGFloat, under: CGFloat, above: CGFloat
        if !caret.isNull {
            let inBox = !box.isNull && box.contains(CGPoint(x: caret.minX, y: caret.minY + 1)), small = inBox && box.height < 260
            under = small ? box.maxY : caret.maxY; above = small ? box.minY : caret.minY; left = inBox ? box.minX : caret.minX - 40
        } else if !box.isNull { left = box.minX; under = box.maxY; above = box.minY }
        else { left = mouseAt.x - W / 3; under = mouseAt.y + 14; above = mouseAt.y - 8 }
        var y = under + 8
        if y + H > wa.maxY - 4 { y = above - H - 8 }
        if y < wa.minY + 4 { y = wa.maxY - H - 12 }
        if !fresh { left = lastLeft }
        if !window0.isNull && window0.width > W + 24 { left = max(window0.minX + 12, min(left, window0.maxX - W - 12)) }
        left = max(wa.minX + 8, min(left, wa.maxX - W - 8)); fresh = false; lastLeft = left
        goal = CGRect(x: left, y: y, width: W, height: H)
    }

    // ---------- motion ----------

    private func go() {
        if link == nil { link = view.displayLink(target: self, selector: #selector(frameNow)); link!.add(to: .main, forMode: .common); link!.isPaused = true }
        if link!.isPaused { before = clockNow(); link!.isPaused = false }
    }
    private static func near(_ a: CGFloat, _ b: CGFloat, _ dt: Double, _ time: Double) -> CGFloat { let v = b + (a - b) * CGFloat(exp(-dt / time)); return abs(v - b) < 0.004 ? b : v }
    private static func slide(_ a: CGFloat, _ b: CGFloat, _ dt: Double) -> CGFloat { let v = near(a, b, dt, 0.055); return abs(v - b) < 0.25 ? b : v }

    @objc private func frameNow() {
        if !shown { link?.isPaused = true; return }
        t = clockNow(); let dt = min(0.05, t - before); if dt < 0.003 { return }
        before = t
        if (listening || panel) && !closing { tick() }
        alpha = closing ? max(0, alpha - dt / 0.11) : min(1, alpha + dt / 0.12); content = min(1, content + dt / 0.14)
        now = CGRect(x: Bar.slide(now.minX, goal.minX, dt), y: Bar.slide(now.minY, goal.minY, dt), width: Bar.slide(now.width, goal.width, dt), height: Bar.slide(now.height, goal.height, dt))
        var busy = (listening || panel) && !still || dots || alpha < 1 || content < 1 || now != goal
        for c in chips { let to: CGFloat = c === hover ? 1 : 0; if c.hot != to { c.hot = Bar.near(c.hot, to, dt, 0.045); busy = true } }
        if listening || panel { hear(dt) }
        if panel, let end = spots.last {
            let s = spots[max(0, min(spots.count - 1, Int(min(readAt(), 1e6))))], want = max(0, min(end.maxY - textR.height, s.minY - textR.height * 0.45))
            textTop = Bar.near(textTop, want, dt, 0.18); if abs(textTop - want) > 0.3 { busy = true }
        }
        if closing && alpha <= 0 { shown = false; closing = false; listening = false; dots = false; panel = false; chips = []; link?.isPaused = true; orderOut(nil); return }
        put()
        if !busy && !closing { link?.isPaused = true }
    }

    private func put() {
        let r = Bar.flip(now.insetBy(dx: -off, dy: -off)).integral
        if r != frame { setFrame(r, display: false) }
        alphaValue = alpha * alpha * (3 - 2 * alpha); view.needsDisplay = true
    }

    private func hear(_ dt: Double) {
        let l = CGFloat(level()); loud = Bar.near(loud, l, dt, l > loud ? 0.022 : 0.09); wave[bars] = max(wave[bars], loud); phase += dt / 0.052
        while phase >= 1 { wave.removeFirst(); wave.append(loud); phase -= 1 }
        let s = Int(seconds()), c = "\(s / 60):" + String(format: "%02d", s % 60)
        if c != clock { clockOld = clock; clock = c; clockAt = t }
        if words != measured || solid != measuredSolid { wordsW = wide(words, live); solidW = wide(String(words.prefix(solid)), live); measured = words; measuredSolid = solid }
        let want = follow ? max(0, min(wordsW - wordsR.width, solidW - wordsR.width * 0.6)) : max(0, wordsW - wordsR.width)
        scroll = Bar.near(scroll, want, dt, 0.09); sweep = Bar.near(sweep, solidW, dt, 0.10)
    }

    // ---------- drawing ----------

    private func fill(_ c: NSColor, _ r: CGRect, _ rad: CGFloat) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: min(rad, r.width / 2), yRadius: min(rad, r.height / 2)).fill() }
    private func mix(_ a: NSColor, _ b: NSColor, _ f: CGFloat) -> NSColor { a.blended(withFraction: f, of: b) ?? a }
    private func middle(_ s: NSAttributedString, _ x: CGFloat, _ r: CGRect) { let h = s.size().height; s.draw(at: CGPoint(x: x, y: r.minY + (r.height - h) / 2)) }
    private func clip(_ r: CGRect, _ f: () -> Void) { NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: r).setClip2(); f(); NSGraphicsContext.restoreGraphicsState() }

    fileprivate func draw() {
        let g = NSGraphicsContext.current!.cgContext, body = CGRect(origin: CGPoint(x: off, y: off), size: now.size)
        g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -3), blur: 12, color: NSColor.black.withAlphaComponent(0.4).cgColor); fill(edge, body, 14); g.restoreGState()
        fill(ink, body.insetBy(dx: 1, dy: 1), 13)
        g.saveGState(); g.translateBy(x: off, y: off); g.clip(to: CGRect(x: 2, y: 2, width: max(0, now.width - 4), height: max(0, now.height - 4)))
        if listening { drawWords(); drawWave(); drawClock() } else if panel { drawText(); drawWave(); drawClock() } else if dots { drawDots() }
        if !label.isEmpty {
            let s = styled(label, font, (listening ? muted : paper).withAlphaComponent(content)), h = s.boundingRect(with: CGSize(width: labelR.width + 1, height: 9999), options: [.usesLineFragmentOrigin]).height
            s.draw(with: CGRect(x: labelR.minX, y: labelR.minY + max(0, (labelR.height - h) / 2), width: labelR.width + 1, height: max(h, labelR.height)), options: [.usesLineFragmentOrigin])
        }
        for c in chips {
            let bg = c.active ? paper : c.strong ? mix(rec, recHot, c.hot) : mix(c.close ? ink : chipC, hoverC, c.hot)
            fill(bg.withAlphaComponent(content), c.r, 9)
            let fg = (c.active || c.strong ? ink : c.close ? mix(muted, paper, c.hot) : paper).withAlphaComponent(content)
            if c.close {
                let p = NSBezierPath(), d: CGFloat = 4.5; p.lineWidth = 1.6; p.lineCapStyle = .round; fg.setStroke()
                p.move(to: CGPoint(x: c.r.midX - d, y: c.r.midY - d)); p.line(to: CGPoint(x: c.r.midX + d, y: c.r.midY + d)); p.move(to: CGPoint(x: c.r.midX - d, y: c.r.midY + d)); p.line(to: CGPoint(x: c.r.midX + d, y: c.r.midY - d)); p.stroke()
            } else { let s = styled(c.text, font, fg); middle(s, c.r.midX - s.size().width / 2, c.r) }
        }
        g.restoreGState()
    }

    private func fade(_ r: CGRect, _ angle: CGFloat) { NSGradient(starting: ink, ending: ink.withAlphaComponent(0))?.draw(in: r, angle: angle) }

    // Words turn from grey to white as they are said, the same as when you dictate.
    private func drawText() {
        guard let end = spots.last else { return }
        let at = readAt(), i = max(0, min(spots.count - 1, Int(min(at, 1e6)))), s = spots[i], x = s.minX + s.width * max(0, min(1, at - Double(i))), top = textR.minY - textTop
        clip(textR.insetBy(dx: -2, dy: 0)) {
            for (n, l) in greyLines.enumerated() {
                let r = CGRect(x: textR.minX, y: top + l.0, width: textR.width, height: s.height)
                if r.maxY < textR.minY || r.minY > textR.maxY { continue }
                if l.0 < s.minY { middle(whiteLines[n].1, r.minX, r) }
                else if l.0 > s.minY { middle(l.1, r.minX, r) }
                else {
                    clip(CGRect(x: r.minX - 2, y: r.minY, width: x + 2, height: r.height)) { middle(whiteLines[n].1, r.minX, r) }
                    clip(CGRect(x: r.minX + x, y: r.minY, width: r.width + 9, height: r.height)) { middle(l.1, r.minX, r) }
                }
            }
        }
        if textTop > 1 { fade(CGRect(x: textR.minX - 3, y: textR.minY, width: textR.width + 8, height: 22), 90) }          // a soft edge where the text goes on
        if end.maxY - textTop > textR.height + 1 { fade(CGRect(x: textR.minX - 3, y: textR.maxY - 22, width: textR.width + 8, height: 22), 270) }
    }

    // Grey words are still being worked out. They turn white as Gemini settles them.
    private func drawWords() {
        let r = wordsR
        clip(r) {
            if words.isEmpty { middle(styled(hint, live, grey.withAlphaComponent(content * (0.65 + 0.35 * CGFloat(sin(t * 3.2))))), r.minX, r); return }
            let x = r.minX - scroll, mid = x + sweep
            clip(CGRect(x: r.minX, y: r.minY, width: max(0, mid - r.minX), height: r.height)) { middle(styled(words, live, paper), x, r) }
            clip(CGRect(x: max(r.minX, mid), y: r.minY, width: max(0, r.maxX - max(r.minX, mid)), height: r.height)) { middle(styled(words, live, grey), x, r) }
        }
        if scroll > 0.5 { fade(CGRect(x: r.minX, y: r.minY, width: 32, height: r.height), 0) }
    }
    private func drawWave() {
        for i in 0...bars {
            let pos = CGFloat(i) - phase, h = max(2.6, (i == bars ? loud : wave[i]) * 25), a = (i == bars ? phase : 1) * max(0, min(1, (pos + 1) / 4))     // fades out on the left
            if a > 0 { fill(rec.withAlphaComponent(content * a), CGRect(x: waveR.minX + pos * 4, y: waveR.midY - h / 2, width: 2.5, height: h), 1.25) }
        }
    }
    // Digits roll up when they change.
    private func drawClock() {
        let q = CGFloat(min(1, (t - clockAt) / 0.28)), p = 1 - (1 - q) * (1 - q) * (1 - q); var x = clockR.minX; let new = Array(clock), old = clockOld.count == clock.count ? Array(clockOld) : new
        clip(clockR.insetBy(dx: -4, dy: 4)) {
            for i in new.indices {
                let w: CGFloat = new[i] == ":" ? 4.5 : 8.2
                func one(_ c: Character, _ dy: CGFloat, _ a: CGFloat) { let s = styled(String(c), font, paper.withAlphaComponent(content * a)); middle(s, x + (w - s.size().width) / 2, clockR.offsetBy(dx: 0, dy: dy)) }
                if new[i] == old[i] || p >= 1 { one(new[i], 0, 1) } else { one(old[i], -p * 11, 1 - p); one(new[i], (1 - p) * 11, p) }
                x += w
            }
        }
    }
    private func drawDots() {
        for i in 0..<3 { let f = CGFloat((sin(t * 7 - Double(i) * 0.9) + 1) / 2); fill(paper.withAlphaComponent(content * (0.3 + 0.7 * f)), CGRect(x: waveR.minX + CGFloat(i) * 8, y: waveR.midY - 2.5 - f * 2, width: 5, height: 5), 2.5) }
    }

    // ---------- mouse ----------

    private func chip(_ p: CGPoint) -> Chip? { closing ? nil : chips.first { $0.r.contains(CGPoint(x: p.x - off, y: p.y - off)) } }
    fileprivate func point(_ p: CGPoint?) {
        let h = p.flatMap(chip); (h == nil ? NSCursor.arrow : .pointingHand).set()
        if h !== hover { hover = h; go() }
    }
    fileprivate func press(_ p: CGPoint) { chip(p)?.run() }
}

private extension NSBezierPath { func setClip2() { addClip() } }

final class BarView: NSView {
    weak var bar: Bar?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func draw(_ r: NSRect) { bar?.draw() }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)); super.updateTrackingAreas()
    }
    private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func mouseMoved(with e: NSEvent) { bar?.point(at(e)) }
    override func mouseExited(with e: NSEvent) { bar?.point(nil) }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { bar?.press(at(e)) }
}
